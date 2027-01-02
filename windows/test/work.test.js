'use strict';
// Tasks, their worktrees, plans in parts, what the project's chat hands out, and costs.
// Everything that uses git runs against real repositories in a temporary folder.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');

const { createPaths } = require('../src/paths');
const git = require('../src/worktree');
const { parseChanges, commentMessage } = require('../src/changes');
const blocks = require('../src/blocks');
const plans = require('../src/taskplan');
const { TaskStore, taskState, slugName } = require('../src/taskstore');
const team = require('../src/team');
const { coordinatorPrompt } = require('../src/coordinator');
const { UsageMeter, savedTotal } = require('../src/usagemeter');
const { Job, ClaudeFlags } = require('../src/proc');
const { IncognitoFiles } = require('../src/incognito');
const providers = require('../src/providers');
const models = require('../src/models');

const tmp = (name) => fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), name)));
const sh = (dir, ...args) => execFileSync('git', args, { cwd: dir, encoding: 'utf8' }).trim();

function repo() {
  const root = tmp('backroom-git-');
  const dir = path.join(root, 'my project');
  fs.mkdirSync(dir);
  sh(dir, 'init', '-q', '-b', 'main');
  sh(dir, 'config', 'user.email', 't@example.com');
  sh(dir, 'config', 'user.name', 'T');
  sh(dir, 'config', 'core.autocrlf', 'false');
  fs.writeFileSync(path.join(dir, 'a.txt'), 'one\ntwo\nthree\n');
  fs.writeFileSync(path.join(dir, '.gitignore'), '.env\n');
  sh(dir, 'add', '-A');
  sh(dir, 'commit', '-qm', 'first');
  const write = (base, f, text) => {
    fs.mkdirSync(path.dirname(path.join(base, f)), { recursive: true });
    fs.writeFileSync(path.join(base, f), text);
  };
  const task = async (name) => {
    const worktree = path.join(root, 'wt', name);
    const commit = await git.add(worktree, { branch: 'backroom/' + name, base: 'main', repo: dir });
    return { worktree, commit, branch: 'backroom/' + name };
  };
  return { root, dir, write, task };
}

test('worktree: inspect names the reason a folder cannot have tasks', async () => {
  const r = repo();
  fs.mkdirSync(path.join(r.dir, 'sub'));
  fs.writeFileSync(path.join(r.dir, 'new.txt'), 'x');
  const info = await git.inspect(path.join(r.dir, 'sub'));
  assert.equal(fs.realpathSync.native(info.top), r.dir);
  assert.equal(info.subdir, 'sub');
  assert.equal(info.current, 'main');
  assert.deepEqual(info.branches, ['main']);
  assert.equal(info.changed, 1);
  assert.equal(git.isRepository(path.join(r.dir, 'sub')), true);
  const plain = tmp('backroom-plain-');
  await assert.rejects(git.inspect(plain), /Run git init/);
  sh(plain, 'init', '-q');
  await assert.rejects(git.inspect(plain), /at least one commit/);
  await assert.rejects(git.inspect(path.join(plain, 'gone')), /does not exist/);
});

test('worktree: changes list edits, new and renamed files, and leave the staging area alone', async () => {
  const r = repo();
  const t = await r.task('1224-aaaa');
  r.write(t.worktree, 'a.txt', 'one\nTWO\nthree\n');
  r.write(t.worktree, '新文件.txt', 'hello\r\nyou\r\n');
  const c = await git.changes(t.worktree, { baseBranch: 'main', baseCommit: t.commit });
  assert.deepEqual(c.files.map((f) => [f.status, f.path, f.added, f.deleted]), [['M', 'a.txt', 1, 1], ['A', '新文件.txt', 2, 0]]);
  assert.deepEqual(c.files[0].lines.map((l) => [l.kind, l.old, l.new, l.text]), [
    ['same', 1, 1, 'one'],
    ['removed', 2, null, 'two'],
    ['added', null, 2, 'TWO'],
    ['same', 3, 3, 'three'],
  ]);
  assert.equal(c.files[1].lines[0].text, 'hello');
  assert.match(sh(t.worktree, 'status', '--short'), /M a.txt[\s\S]*\?\?/);
  // The base branch moves on: only the task's own work counts.
  r.write(r.dir, 'other.txt', 'x');
  sh(r.dir, 'add', '-A');
  sh(r.dir, 'commit', '-qm', 'second');
  assert.equal((await git.changes(t.worktree, { baseBranch: 'main', baseCommit: t.commit })).files.length, 2);
});

test('worktree: merging makes one commit and updates the project folder', async () => {
  const r = repo();
  const t = await r.task('1224-bbbb');
  r.write(t.worktree, 'src/new.js', 'x\n');
  const done = await git.merge(t.worktree, { base: 'main', message: 'Add it', repo: r.dir });
  assert.equal(done.merged, sh(r.dir, 'rev-parse', 'main'));
  assert.equal(fs.readFileSync(path.join(r.dir, 'src/new.js'), 'utf8'), 'x\n');
  assert.equal(sh(r.dir, 'log', '-1', '--format=%s'), 'Add it');
  assert.equal(sh(r.dir, 'status', '--short'), '');
  assert.deepEqual(await git.merge(t.worktree, { base: 'main', message: 'Again', repo: r.dir }), { nothing: true });
  assert.equal(await git.close(t.worktree, { branch: t.branch, message: 'm', repo: r.dir }), t.branch);
  assert.equal(fs.existsSync(t.worktree), false);
});

test('worktree: a conflict or unsaved work in the project folder changes nothing', async () => {
  const r = repo();
  const t = await r.task('1224-cccc');
  r.write(t.worktree, 'a.txt', 'task\n');
  r.write(r.dir, 'a.txt', 'unsaved\n');
  await assert.rejects(git.merge(t.worktree, { base: 'main', message: 'm', repo: r.dir }), /Nothing was merged/);
  assert.equal(fs.readFileSync(path.join(r.dir, 'a.txt'), 'utf8'), 'unsaved\n');
  sh(r.dir, 'commit', '-qam', 'mine');
  const before = sh(r.dir, 'rev-parse', 'main');
  assert.deepEqual(await git.merge(t.worktree, { base: 'main', message: 'm', repo: r.dir }), { conflicts: ['a.txt'] });
  assert.equal(sh(r.dir, 'rev-parse', 'main'), before);
});

test('worktree: closing keeps the work on a branch, also when the agent left its own', async () => {
  const r = repo();
  const t = await r.task('1224-dddd');
  sh(t.worktree, 'checkout', '-q', '--detach');
  r.write(t.worktree, 'a.txt', 'left over\n');
  const kept = await git.close(t.worktree, { branch: t.branch, message: 'Unfinished', repo: r.dir });
  assert.match(kept, /^backroom\/1224-dddd-saved-/);
  assert.equal(sh(r.dir, 'show', kept + ':a.txt'), 'left over');
  // Reopening after the folder was deleted by hand.
  const u = await r.task('1224-eeee');
  fs.rmSync(u.worktree, { recursive: true });
  assert.equal(await git.add(u.worktree, { branch: u.branch, base: 'main', repo: r.dir }), u.commit);
});

test('worktree: undo goes back to a snapshot and keeps the undone work in the history', async () => {
  const r = repo();
  const t = await r.task('1224-ffff');
  r.write(t.worktree, 'b.txt', 'before\n');
  const tree = await git.snapshot(t.worktree);
  r.write(t.worktree, 'b.txt', 'after\n');
  r.write(t.worktree, 'c.txt', 'after\n');
  await git.restore(t.worktree, tree, 'Part one');
  assert.equal(fs.readFileSync(path.join(t.worktree, 'b.txt'), 'utf8'), 'before\n');
  assert.equal(fs.existsSync(path.join(t.worktree, 'c.txt')), false);
  assert.equal(await git.snapshot(t.worktree), tree);
  assert.equal(sh(t.worktree, 'show', 'HEAD~1:c.txt'), 'after');
});

test('worktree: only ignored local files are copied', async () => {
  const r = repo();
  const t = await r.task('1224-1111');
  r.write(r.dir, '.env', 'KEY=1');
  r.write(r.dir, 'CLAUDE.local.md', 'mine');
  assert.deepEqual(await git.copyLocalFiles(['.env', 'CLAUDE.local.md', '../x', 'gone'], r.dir, t.worktree), ['CLAUDE.local.md']);
  assert.equal(fs.readFileSync(path.join(t.worktree, '.env'), 'utf8'), 'KEY=1');
  assert.equal(fs.existsSync(path.join(t.worktree, 'CLAUDE.local.md')), false);
});

test('auto mode: git commands that reach other tasks need the owner', async () => {
  const risky = ['git stash', 'cd x && git -C "a" stash pop', 'git worktree remove x', 'git config user.name x', 'git branch -D x', 'git branch new --force', 'git gc'];
  const fine = ['git status', 'git stash list', 'git worktree list', 'git config --get user.name', 'git branch', 'git commit -m "stash it"', 'npm test'];
  for (const c of risky) assert.ok(git.sharedRepoRisk(c), c);
  for (const c of fine) assert.equal(git.sharedRepoRisk(c), null, c);
  const task = { branch: 'backroom/x', repo: '/repo' };
  const base = { project: '/repo', provider: providers.ollama(), paths: createPaths({ home: '/home/me' }), keyStore: null };
  assert.equal((await providers.autoJudge({ ...base, tool: 'Bash', input: { command: 'git stash' }, task })).allow, false);
  // The project's chat may write its setup and nothing else.
  const allowedFile = path.resolve('/x/draft.json');
  const edit = (file_path) => providers.autoJudge({ ...base, tool: 'Write', input: { file_path }, allowedFile });
  assert.equal((await edit(allowedFile)).allow, true);
  assert.deepEqual(await edit(path.resolve('/repo/a.js')), { allow: false, reason: 'changes to files belong in a task' });
});

test('thinking depth: a clear "high" counts, everything else is low', async () => {
  let answer = 'High';
  let calls = 0;
  const deps = {
    fetchImpl: async () => {
      calls += 1;
      return { status: 200, json: async () => ({ content: [{ text: answer }] }) };
    },
  };
  const judge = (text) => providers.judgeDepth(text, providers.ollama(), null, deps);
  assert.equal(await judge('why does it crash?'), 'max');
  answer = 'no idea';
  assert.equal(await judge('why does it crash?'), 'low');
  assert.equal(await judge('ok'), 'low');
  assert.equal(await judge('/compact now'), 'low');
  assert.equal(calls, 2);
});

test('changes: comments become one message', () => {
  const text = commentMessage([{ path: 'a.js', line: 3, removed: true, code: '  x()', text: 'why?\nsay' }]);
  assert.ok(text.endsWith('- a.js:3 (removed line) `x()`\n  why?\n  say'));
  const c = parseChanges('1\t1\tb\0' + '-\t-\tp.png\0' + '0\t0\t\0old\0new\0', 'diff --git a/b b/b\n@@ -1 +1 @@\n-x\n+y\n\\ No newline at end of file\n@@ -9,2 +9,2 @@ f\n z\n');
  assert.deepEqual(c.files.map((f) => [f.path, f.oldPath, f.status, f.binary]), [['b', null, 'M', false], ['p.png', null, 'M', true], ['new', 'old', 'R', false]]);
  assert.deepEqual(c.files[0].lines.map((l) => l.kind), ['removed', 'added', 'gap', 'same']);
});

test('blocks: plans and handed out work are read and hidden', () => {
  const plan = 'I will do it.\n```backroom-plan\n{"parts":[{"title":" A ","files":["src/a.js"],"effort":"max"},{"title":""}]}\n```\nDone.';
  assert.deepEqual(blocks.parsePlan(plan), [{ title: 'A', files: ['src/a.js'], done: '', effort: 'max' }]);
  assert.equal(blocks.visibleText(plan), 'I will do it.\n\nDone.');
  assert.equal(blocks.visibleText('Text\n```backroom-plan\n{"parts":[{"ti'), 'Text');
  assert.equal(blocks.visibleText('```backroom-plan\nnot json\n```'), '```backroom-plan\nnot json\n```');
  const work = 'On it.\n```backroom-work\n{"tasks":[{"request":"Fix ```x``` now\\nplease","after":"B"},{"title":"no request"}],"messages":[{"task":"ab12cd","text":"hi"}],"notes":[" n "]}\n```';
  const w = blocks.parseWork(work);
  assert.deepEqual(w.tasks, [{ title: 'Fix ```x``` now', request: 'Fix ```x``` now\nplease', role: null, about: null, after: ['B'], model: 'auto', commit: null }]);
  assert.deepEqual([w.messages, w.notes], [[{ task: 'ab12cd', text: 'hi' }], ['n']]);
  assert.equal(blocks.visibleText(work), 'On it.');
  assert.equal(blocks.parseWork('nothing here'), null);
});

test('plan: parts, their files and a new proposal', () => {
  const part = (title, files = []) => ({ title, files, done: '', effort: 'low' });
  let p = plans.newPlan([part('one', ['src/a.js', 'test/', 'docs/*.md']), part('two')]);
  const one = p.parts[0];
  for (const f of ['src/a.js', '/w/src/a.js', 'test/x/y.js', 'docs/a.md', '/w/pkg/docs/b.md']) assert.ok(plans.covers(one, f), f);
  for (const f of ['src/ab.js', 'a.js', 'docs/a.txt']) assert.equal(plans.covers(one, f), false, f);
  assert.ok(plans.covers(p.parts[1], 'anything'));
  assert.match(plans.objection(p, 'src/a.js'), /not been started/);
  p = plans.begin(p, 0, 'tree');
  assert.equal(plans.objection(p, 'src/a.js'), null);
  assert.match(plans.objection(p, 'x.js'), /not in the plan/);
  p = plans.propose({ ...p, state: 'review' }, [part('new')]);
  assert.deepEqual([p.parts.map((x) => x.title), p.current, p.state, p.before], [['one', 'new'], 1, 'proposed', null]);
  assert.match(plans.partMessage(p, 1, { agents: 1, undone: true }), /^Part 2 of 2: new\nThe owner undid/);
});

test('tasks: states, names and an unreadable file', () => {
  const home = tmp('backroom-tasks-');
  const store = new TaskStore(createPaths({ home }));
  assert.deepEqual(store.load(), []);
  const t = { id: 'A1', projectID: 'P', worktree: '/w', branch: 'b', phase: 'setup' };
  store.save([t, { ...t, id: 'A2', queued: true }]);
  const [a, b] = store.load();
  assert.match(a.setupError, /was closed while/);
  assert.equal(taskState(b, {}), 'waiting');
  assert.equal(taskState({ ...t, phase: 'active', wasRunning: true }, {}), 'interrupted');
  assert.equal(taskState({ ...t, phase: 'active' }, { working: true, waiting: true }), 'needsYou');
  fs.writeFileSync(store.file, '[{"broken"');
  assert.deepEqual(store.load(), []);
  assert.ok(fs.readdirSync(path.dirname(store.file)).some((f) => f.includes('.unreadable-')));
  assert.ok(store.folder({ id: 'ABCD-1', name: '我的 App!' }).endsWith('app-abcd'));
  assert.equal(slugName(' Rules Checker! '), 'rules-checker');
});

test('team: a proposed setup is cleaned, and reviewers think harder', () => {
  const t = team.cleanTeam({
    summary: ' S ',
    roles: [
      { name: 'Rules Checker', description: 'd', prompt: 'p', tools: ['Read'] },
      { name: 'coder', description: 'd', prompt: 'p' },
      { name: 'builder', description: 'b', prompt: 'p', tools: ['Read', 'Edit'] },
    ],
  });
  assert.deepEqual(t.roles.map((r) => r.name), ['rules-checker', 'builder']);
  const agents = JSON.parse(team.agentsJSON(t));
  assert.equal(agents['rules-checker'].effort, 'high');
  assert.equal(agents.builder.effort, undefined);
  assert.match(team.teamPrompt(t, 'builder'), /project's Builder: p[\s\S]*- rules-checker: d$/);
  assert.throws(() => team.cleanTeam({}), /no summary/);
  // One role that cannot be used does not cost the rest.
  const loose = team.cleanTeam({ summary: 's', roles: [{ name: 'x' }, { name: 'y', prompt: 'Read it.\nAll', tools: 'Read, Grep' }] });
  assert.deepEqual(loose.roles, [{ name: 'y', description: 'Read it.', prompt: 'Read it.\nAll', tools: ['Read', 'Grep'] }]);
  const home = tmp('backroom-team-');
  const store = new team.TeamStore(createPaths({ home }));
  assert.equal(store.read(store.file('P1')), null);
  store.save('P1', t);
  assert.deepEqual(store.read(store.file('P1')).team, t);
  fs.mkdirSync(path.join(home, '.claude', 'agents'), { recursive: true });
  fs.writeFileSync(path.join(home, '.claude', 'agents', 'x.md'), '---\r\nname: looker\r\ndescription: "Looks"\r\n---\r\nBody');
  assert.deepEqual(team.ownAgents(home), [{ name: 'looker', description: 'Looks', prompt: '', tools: null }]);
  const base = { project: '/p', team: t, roles: t.roles, draft: '/d', current: null, language: 'Chinese' };
  assert.match(coordinatorPrompt({ ...base, isRepo: true }), /backroom-work[\s\S]*\n- rules-checker: d\n[\s\S]*THE BOARD/);
  assert.doesNotMatch(coordinatorPrompt({ ...base, isRepo: false }), /"tasks"/);
});

test('costs: a resumed conversation is not charged again', () => {
  const use = (n) => ({ m: { inputTokens: n, cacheReadInputTokens: 0, outputTokens: 0 } });
  const of = (r) => (r.m ? r.m.inputTokens : 0);
  const meter = new UsageMeter();
  assert.equal(of(meter.charge({ modelUsage: use(100) })), 100);
  assert.equal(of(meter.charge({ modelUsage: use(150) })), 50);
  assert.equal(of(meter.charge({ modelUsage: use(0) })), 0);
  // Resumed: goes on from the saved total.
  meter.processStarted();
  assert.equal(of(meter.charge({ modelUsage: use(180) }, () => use(150))), 30);
  // Killed in the middle of a turn: what that turn used is in the next total.
  meter.processStarted();
  assert.equal(of(meter.charge({ modelUsage: use(260) }, () => use(200))), 80);
  // Killed without saving: the total starts again.
  meter.processStarted();
  assert.equal(of(meter.charge({ modelUsage: use(20) }, () => ({}))), 20);
  meter.processStarted();
  assert.equal(of(meter.charge({ modelUsage: use(500), model_usage_since_last_result: use(7) })), 480);
  const file = path.join(tmp('backroom-cost-'), 'x.jsonl');
  fs.writeFileSync(file, `{"type":"cost-state","modelUsage":{"m":{"inputTokens":1}}}\n{"type":"cost-state","modelUsage":{"m":{"inputTokens":2}}}\n{"a":1}`);
  assert.equal(of(savedTotal(file)), 2);
  assert.deepEqual(savedTotal('/nope'), {});
});

test('jobs: output, exit code, and stopping what the command started', async () => {
  const dir = tmp('backroom-job-');
  const node = JSON.stringify(process.execPath);
  let out = '';
  const job = new Job();
  assert.equal(await job.run(`${node} -e "console.log('中文');process.exit(3)"`, dir, (t) => (out = t)), 3);
  assert.equal(out.trim(), '中文');
  const long = new Job();
  const file = path.join(dir, 'late.txt');
  fs.writeFileSync(path.join(dir, 'w.js'), `setTimeout(()=>require('fs').writeFileSync(${JSON.stringify(file)},'x'),900)`);
  const running = long.run(`${node} w.js`, dir);
  setTimeout(() => long.stop(), 200);
  assert.notEqual(await running, 0);
  await new Promise((r) => setTimeout(r, 1000));
  assert.equal(fs.existsSync(file), false);
  assert.equal(await long.run('echo no', dir), -1);

  // One that does not listen, and what it started, end as well.
  const deaf = new Job();
  const pids = path.join(dir, 'pids.txt');
  fs.writeFileSync(path.join(dir, 'child.js'), "process.on('SIGTERM',()=>{});require('fs').appendFileSync('pids.txt',process.pid+'\\n');setInterval(()=>{},1000)");
  fs.writeFileSync(path.join(dir, 'deaf.js'), "require('child_process').spawn(process.execPath,['child.js'],{stdio:'inherit'});require('./child.js')");
  const ended = deaf.run(`${node} deaf.js`, dir);
  const list = () => (fs.existsSync(pids) ? fs.readFileSync(pids, 'utf8').trim().split('\n').map(Number) : []);
  const until = async (ok) => {
    for (let i = 0; i < 200 && !ok(); i++) await new Promise((r) => setTimeout(r, 25));
    assert.ok(ok());
  };
  await until(() => list().length === 2);
  deaf.stop();
  assert.notEqual(await ended, 0);
  const alive = (pid) => {
    try {
      return process.kill(pid, 0);
    } catch {
      return false;
    }
  };
  await until(() => !list().some(alive));
});

test('efforts of earlier versions, limits, and the options Claude Code knows', () => {
  assert.deepEqual(['quick', 'standard', 'thorough', 'steps', 'x'].map(models.asEffort), ['natural', 'natural', 'steps', 'steps', null]);
  const limit = new models.WorkLimit({ minutes: 10, lines: 100 });
  assert.equal(limit.used(300, 80), 0.8);
  assert.equal(limit.reason(600), 'it took longer than 10 minutes');
  assert.match(models.protocolText('steps', { inTask: true, limit }), /at most 10 minutes and 100 changed lines[\s\S]*THIS TASK IN PARTS/);
  assert.doesNotMatch(models.protocolText('natural'), /IN PARTS/);
  assert.deepEqual(ClaudeFlags.parse('  --effort <level>\n --agents <json>'), {
    promptSnapshot: false, agents: true, agentsFile: false, effort: true, replayMessages: false, noPersistence: false,
  });
});

test('incognito: long outputs of an unsaved session go, those of a saved one stay', () => {
  const cfg = tmp('backroom-cfg-');
  const id = '11111111-2222-3333-4444-555555555555';
  const dirs = ['p1', 'p2'].map((p) => path.join(cfg, 'projects', p, id, 'tool-results'));
  for (const d of dirs) fs.mkdirSync(d, { recursive: true });
  fs.writeFileSync(path.join(cfg, 'projects', 'p2', id + '.jsonl'), '');
  const files = new IncognitoFiles(cfg);
  files.create();
  for (const d of dirs) files.noteOutput(`Output saved to: ${path.join(d, 'x.txt')}\nmore`);
  files.remove();
  assert.deepEqual([files.folder, ...dirs].map((d) => fs.existsSync(d)), [false, false, true]);
});
