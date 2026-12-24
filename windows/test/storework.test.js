'use strict';
// The project's chat hands out work, tasks run in their own copy, and end merged or discarded.
// Real git repositories and the fake `claude`; nothing leaves the machine.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');

const { createPaths } = require('../src/paths');
const { Prefs } = require('../src/prefs');
const { AppStore, GENERAL_ID, selKey } = require('../src/store');
const { ClaudeFlags } = require('../src/proc');
const { WORK_FENCE, PLAN_FENCE } = require('../src/blocks');

const FAKE = path.join(__dirname, 'fixtures', 'fake-claude.js');
const PROJECT = 'AAAAAAAA-0000-0000-0000-000000000001';
const sh = (dir, ...args) => execFileSync('git', args, { cwd: dir, encoding: 'utf8' }).trim();
const work = (o) => `I will hand it out.\n${WORK_FENCE}\n${JSON.stringify(o)}\n\`\`\``;
const plan = (parts) => `This is larger.\n${PLAN_FENCE}\n${JSON.stringify({ parts })}\n\`\`\``;

async function waitFor(cond, label, timeout = 10000) {
  const start = Date.now();
  while (!cond()) {
    if (Date.now() - start > timeout) throw new Error('timeout waiting for ' + label);
    await new Promise((r) => setTimeout(r, 15));
  }
}

function open(t, { replies = [], prefs = {}, project = {}, git = true } = {}) {
  const home = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-work-')));
  const configDir = path.join(home, '.claude-ds');
  const dir = path.join(home, 'my project');
  fs.mkdirSync(configDir, { recursive: true });
  fs.mkdirSync(dir);
  if (git) {
    sh(dir, 'init', '-q', '-b', 'main');
    for (const [k, v] of [['user.email', 't@example.com'], ['user.name', 'T'], ['core.autocrlf', 'false']]) sh(dir, 'config', k, v);
    fs.writeFileSync(path.join(dir, 'a.txt'), 'one\n');
    fs.writeFileSync(path.join(dir, '.gitignore'), '.env\n');
    sh(dir, 'add', '-A');
    sh(dir, 'commit', '-qm', 'first');
    fs.writeFileSync(path.join(dir, '.env'), 'LOCAL=1\n');
  }
  const save = (name, value) => fs.writeFileSync(path.join(configDir, name), JSON.stringify(value));
  save('backroom-projects.json', [{ id: PROJECT, name: 'mine', path: dir, ...project }]);
  save('backroom-providers.json', [{ id: 'P', name: 'P', baseURL: 'http://127.0.0.1:9', keychainService: '', mainModel: 'm', proModel: 'm', fastModel: 'm' }]);
  const rules = path.join(home, 'replies.json');
  const args = path.join(home, 'args.jsonl');
  fs.writeFileSync(rules, JSON.stringify(replies));
  Object.assign(process.env, { FAKE_REPLIES: rules, FAKE_SESSION_ID: 'random', FAKE_ARGS_FILE: args });
  const flags = new ClaudeFlags();
  flags.probeNow(FAKE);
  const store = new AppStore({
    paths: createPaths({ home, configDir }),
    prefs: new Prefs(path.join(home, 'prefs.json'), { activeProvider: 'P', ...prefs }),
    keyStore: { hasKey: () => true, readKey: () => 'k' },
    deps: { claudePath: FAKE, flags, fetchImpl: async () => ({ status: 200, json: async () => ({ content: [{ text: 'low' }] }) }) },
  });
  store.reportDelay = 30;
  const notices = [];
  store.on('notice', (n) => notices.push(n));
  t.after(() => {
    store.stopAll();
    store.destroy();
    for (const k of ['FAKE_REPLIES', 'FAKE_SESSION_ID', 'FAKE_ARGS_FILE']) delete process.env[k];
  });
  const sent = () => (fs.existsSync(args) ? fs.readFileSync(args, 'utf8').trim().split('\n').map(JSON.parse).filter((x) => x.text) : []);
  const byTitle = (title) => store.tasks.find((x) => x.title === title);
  const state = (title) => byTitle(title) && store.stateOf(byTitle(title));
  return { home, dir, store, notices, sent, byTitle, state };
}

test('the chat hands out a task, hears how it ended, and Merge takes it over', async (t) => {
  const c = open(t, {
    replies: [
      { match: '<backroom-report>', say: 'It works now.' },
      { match: 'Please add b', say: work({ tasks: [{ title: 'Add b', request: 'Write b.txt with two' }], notes: ['Use tabs.'] }) },
      { match: 'Write b.txt', write: { 'b.txt': 'two\n' }, say: 'b.txt is there.' },
    ],
  });
  const { store } = c;
  assert.ok(store.isTriage(store.selection), 'the project opens on its chat');
  assert.equal(store.sendActive('Please add b', []), true);
  await waitFor(() => c.state('Add b') === 'ready', 'the task to end');
  const task = c.byTitle('Add b');
  assert.equal(fs.readFileSync(path.join(task.worktree, '.env'), 'utf8'), 'LOCAL=1\n');
  assert.equal(fs.existsSync(path.join(c.dir, 'b.txt')), false, 'the project itself is untouched');
  await waitFor(() => c.sent().some((m) => m.text.includes('<backroom-report>')), 'the report');
  const report = c.sent().find((m) => m.text.includes('<backroom-report>'));
  assert.match(report.text, /“Add b” has ended: Ready/);
  assert.match(report.text, /1 files changed, \+1 -0/);
  assert.match(report.text, /b\.txt is there\./);
  assert.equal(store.setup(PROJECT).notes, 'Use tabs.');
  // The chat is the project's saved one, and no title is made for it.
  const chat = store.project(PROJECT).triageSession;
  assert.ok(chat);
  assert.deepEqual(store.chatSelection(PROJECT), { kind: 'session', projectId: PROJECT, id: chat });
  // The window hides the block and shows the card.
  const view = store.serializeState().tasks[0];
  assert.deepEqual(view.changes, { files: 1, added: 1, deleted: 0 });

  const outcome = await store.mergeTask(task.id, 'Add b');
  assert.ok(outcome.merged, JSON.stringify(outcome));
  assert.equal(fs.readFileSync(path.join(c.dir, 'b.txt'), 'utf8'), 'two\n');
  assert.equal(sh(c.dir, 'log', '-1', '--format=%s'), 'Add b');
  assert.equal(fs.existsSync(task.worktree), false);
  assert.equal(c.state('Add b'), 'merged');
  // Everything is on disk for the next launch.
  assert.equal(store.taskStore.load()[0].phase, 'merged');
  store.forgetTask(task.id);
  assert.equal(store.tasks.length, 0);
  assert.deepEqual(c.notices, []);
});

test('tasks wait for the one they need, and for room', async (t) => {
  const names = ['One', 'Two', 'Three'];
  const c = open(t, {
    replies: [
      { match: '<backroom-report>', say: 'ok' },
      {
        match: 'Do it all',
        say: work({ tasks: [...names.map((n) => ({ title: n, request: 'Work on ' + n })), { title: 'Last', request: 'Finish', after: ['One'] }] }),
      },
      ...names.map((n) => ({ match: 'Work on ' + n, write: { [n + '.txt']: n }, say: 'done', wait: true })),
      { match: 'Finish', say: 'finished' },
    ],
  });
  c.store.sendActive('Do it all', []);
  await waitFor(() => c.state('One') === 'working' && c.state('Two') === 'working', 'two tasks at work');
  assert.equal(c.state('Three'), 'waiting');
  assert.equal(c.state('Last'), 'waiting');
  c.store.taskSession(c.byTitle('One').id).interrupt();
  await waitFor(() => c.state('Three') === 'working', 'the third to start');
  assert.equal(c.state('Last'), 'waiting', 'One is not merged yet');
  // Stopped by hand: the chat is not told, so it does not send it back to work.
  await new Promise((r) => setTimeout(r, 120));
  assert.equal(c.sent().some((m) => m.text.includes('<backroom-report>')), false);
  await c.store.discardTask(c.byTitle('Two').id);
  assert.ok((await c.store.mergeTask(c.byTitle('One').id, 'One')).merged);
  await waitFor(() => c.state('Last') === 'ready', 'the last one');
  // The discarded work is still on its branch, and comes back.
  const two = c.byTitle('Two');
  assert.equal(two.phase, 'discarded');
  assert.equal(fs.existsSync(two.worktree), false);
  assert.equal(sh(c.dir, 'show', two.branch + ':Two.txt'), 'Two');
  await c.store.reopenTask(two.id);
  assert.equal(c.byTitle('Two').phase, 'active');
  assert.equal(fs.readFileSync(path.join(two.worktree, 'Two.txt'), 'utf8'), 'Two');
});

test('a conflict leaves both sides alone and goes to the agent', async (t) => {
  const c = open(t, {
    replies: [
      { match: '<backroom-report>', say: 'ok' },
      { match: 'Change a', say: work({ tasks: [{ title: 'A', request: 'Edit it' }] }) },
      { match: 'Edit it', write: { 'a.txt': 'agent\n' }, say: 'done' },
      { match: 'conflicts in', say: 'solved' },
    ],
  });
  c.store.sendActive('Change a', []);
  await waitFor(() => c.state('A') === 'ready', 'the task');
  fs.writeFileSync(path.join(c.dir, 'a.txt'), 'owner\n');
  sh(c.dir, 'commit', '-qam', 'mine');
  const { id } = c.byTitle('A');
  const outcome = await c.store.mergeTask(id, 'A');
  assert.deepEqual(outcome.conflicts, ['a.txt']);
  assert.equal(fs.readFileSync(path.join(c.dir, 'a.txt'), 'utf8'), 'owner\n');
  assert.equal(c.byTitle('A').phase, 'active');
  c.store.resolveConflicts(id, outcome.conflicts);
  await waitFor(() => c.sent().some((m) => m.text.includes('Merge main into your branch')), 'the request to resolve');
});

test('a failed setup command can be tried again or skipped', async (t) => {
  const c = open(t, {
    project: { setupCommand: 'echo preparing && exit 3' },
    replies: [
      { match: '<backroom-report>', say: 'ok' },
      { match: 'Go', say: work({ tasks: [{ title: 'S', request: 'Start' }] }) },
      { match: 'Start', say: 'done' },
    ],
  });
  c.store.sendActive('Go', []);
  await waitFor(() => c.state('S') === 'setupFailed', 'the setup to fail');
  const { id } = c.byTitle('S');
  assert.match(c.byTitle('S').setupError, /The setup command failed \(exit 3\)/);
  assert.match(c.store.taskSetupLog.get(id), /preparing/);
  c.store.setUpTask(id, { skipCommand: true });
  await waitFor(() => c.state('S') === 'ready', 'the task without the command');
});

test('a larger task goes on part by part, checks itself and repairs once', async (t) => {
  const c = open(t, {
    replies: [
      { match: '<backroom-report>', say: 'ok' },
      { match: 'Build', say: work({ tasks: [{ title: 'Big', request: 'Big job' }] }) },
      { match: 'Big job', say: plan([{ title: 'First', files: ['x.txt'] }, { title: 'Second', files: ['y.txt'] }]) },
      { match: 'The check failed', write: { 'x.txt': 'good' }, say: 'repaired' },
      { match: 'First', write: { 'x.txt': 'bad' }, say: 'first done' },
      { match: 'Second', write: { 'y.txt': 'good' }, say: 'second done' },
    ],
  });
  const { store } = c;
  const check = `"${process.execPath}" -e "process.exit(require('fs').readFileSync('x.txt','utf8')==='good'?0:1)"`;
  store.editSetup(PROJECT, { check });
  store.sendActive('Build', []);
  await waitFor(() => (c.byTitle('Big') || {}).plan && c.byTitle('Big').plan.current === 1 && c.byTitle('Big').plan.state === 'review', 'both parts');
  const { plan: p, worktree, id } = c.byTitle('Big');
  assert.equal(p.result.check.ok, true);
  assert.equal(p.failures, 0);
  const texts = c.sent().map((m) => m.text);
  assert.ok(texts.some((x) => x.includes('First')));
  assert.ok(texts.some((x) => x.includes('(exit 1)')), 'the failed check went back to the agent');
  // Undo puts back the files as they were before the last part.
  store.undoPart(id);
  await waitFor(() => c.byTitle('Big').plan.state === 'proposed', 'undo');
  assert.equal(fs.existsSync(path.join(worktree, 'y.txt')), false);
  assert.equal(fs.readFileSync(path.join(worktree, 'x.txt'), 'utf8'), 'good');
});

test('after every part: the plan waits for the owner', async (t) => {
  const c = open(t, {
    prefs: { effort: 'steps' },
    replies: [
      { match: '<backroom-report>', say: 'ok' },
      { match: 'Build', say: work({ tasks: [{ title: 'Big', request: 'Big job' }] }) },
      { match: 'Big job', say: plan([{ title: 'First', files: ['x.txt'] }, { title: 'Second', files: ['y.txt'] }]) },
      { match: 'First', write: { 'x.txt': '1' }, say: 'first done' },
    ],
  });
  c.store.sendActive('Build', []);
  await waitFor(() => (c.byTitle('Big') || {}).plan, 'the plan');
  await new Promise((r) => setTimeout(r, 100));
  const { id } = c.byTitle('Big');
  assert.equal(c.byTitle('Big').plan.state, 'proposed');
  const s = c.store.taskSession(id);
  assert.ok(s.editGate(path.join(c.byTitle('Big').worktree, 'x.txt')), 'no file may change before the part has started');
  assert.equal(c.store.taskView(c.byTitle('Big')).planWaits, 'Its plan waits for you.');
  await waitFor(() => c.sent().some((x) => x.text.includes('It is not finished. Its plan waits for you.')), 'the chat to hear that it waits');
  c.store.startPart(id);
  await waitFor(() => c.byTitle('Big').plan.state === 'review' && c.byTitle('Big').plan.result, 'the first part');
  await new Promise((r) => setTimeout(r, 100));
  assert.equal(c.byTitle('Big').plan.current, 0, 'the next part waits');
  assert.match(c.store.taskView(c.byTitle('Big')).planWaits, /^Part 1 of 2 is finished/);
});

test('the setup: a draft is offered, accepted, and given to the agents', async (t) => {
  const c = open(t);
  const { store } = c;
  const draft = store.teamStore.draftFile(PROJECT);
  const write = (o) => {
    fs.mkdirSync(path.dirname(draft), { recursive: true });
    fs.writeFileSync(draft, typeof o === 'string' ? o : JSON.stringify(o));
    store.loadTeam(PROJECT);
  };
  write('{ broken');
  assert.ok(store.serializeState().team.draft.error);
  write({ summary: 'A web shop', check: 'npm test', roles: [{ name: 'reviewer', description: 'Reviews', prompt: 'Review it' }] });
  assert.equal(store.serializeState().team.draft.team.summary, 'A web shop');
  assert.match(store.chatContext(PROJECT), /The setup you proposed waits/);
  store.acceptDraft(PROJECT);
  assert.equal(fs.existsSync(draft), false);
  assert.equal(store.teamView(PROJECT).introduced, true);
  assert.match(store.agentSetup(PROJECT, 'coder').prompt, /A web shop/);
  assert.match(store.agentSetup(PROJECT, 'coder').agents, /reviewer/);
  assert.match(store.agentSetup(PROJECT, 'triage').prompt, /COORDINATOR/);
  store.removeRole(PROJECT, 'reviewer');
  assert.deepEqual(store.roles(PROJECT), []);
});

test('incognito leaves nothing in the lists or on disk', async (t) => {
  const c = open(t, { replies: [{ match: 'secret', say: 'ok' }] });
  const { store } = c;
  store.newIncognito();
  const { token } = store.selection;
  assert.equal(store.selection.projectId, GENERAL_ID);
  store.newIncognito();
  assert.equal(store.selection.token, token, 'the empty one is used again');
  const key = selKey(store.selection);
  store.sendActive('secret', []);
  const s = store.sessions.get(key);
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'assistant' && i.text === 'ok'), 'the answer');
  assert.equal(selKey(store.selection), key, 'it does not become a saved session');
  assert.deepEqual(store.sessionIndex.efforts(), {});
  store.newIncognito();
  assert.deepEqual(store.serializeState().incognito.map((i) => i.title), ['Incognito', 'Incognito 2']);
  const { folder } = s.incognito;
  await store.endIncognito(token);
  assert.equal(fs.existsSync(folder), false);
  assert.equal(store.incognito.length, 1);
});

test('a project with open tasks cannot be removed, and without git the chat works itself', async (t) => {
  const c = open(t, {
    replies: [
      { match: '<backroom-report>', say: 'ok' },
      { match: 'Go', say: work({ tasks: [{ title: 'S', request: 'Start' }] }) },
      { match: 'Start', say: 'done' },
    ],
  });
  c.store.sendActive('Go', []);
  await waitFor(() => c.state('S') === 'ready', 'the task');
  c.store.removeProject(PROJECT);
  assert.match(c.notices[0], /This project has 1 open task\. Discard it first\./);
  await c.store.discardTask(c.byTitle('S').id);
  c.store.removeProject(PROJECT);
  assert.equal(c.store.projects.length, 0);
  assert.equal(c.store.tasks.length, 0);
});

test('/clear in the project chat starts it over and leaves the open tasks alone', async (t) => {
  const { store, state } = open(t, { replies: [{ match: 'Please do one', say: work({ tasks: [{ title: 'One', request: 'Say something' }] }) }] });
  store.openChat(PROJECT, 'Please do one');
  await waitFor(() => state('One') === 'ready' && !store.sessionFor(store.selection).busy, 'the task');
  const old = store.project(PROJECT).triageSession;
  store.clearActive();
  assert.equal(store.project(PROJECT).triageSession, undefined);
  assert.ok(store.isTriage(store.selection), 'the new conversation is the chat');
  assert.equal(store.sessionFor(store.selection).items.length, 0);
  assert.ok(![...store.sessions.keys()].some((k) => k.endsWith(old)));
  assert.equal(store.tasks.length, 1);
});

test('without git the chat works in the folder itself', (t) => {
  const c = open(t, { git: false });
  const s = c.store.sessionFor(c.store.selection);
  assert.equal(s.role, 'triage');
  assert.equal(s.allowedFile || null, null);
  assert.match(c.store.agentSetup(PROJECT, 'triage').prompt, /not a git repository/);
  assert.equal(c.store.serializeState().team.isRepo, false);
});

test('work is ordered by what it waits for, at most eight at once, and a waiting task takes additions', async (t) => {
  const many = Array.from({ length: 9 }, (_, i) => ({ title: 'T' + i, request: 'Task ' + i }));
  many[0].after = ['T3'];
  const c = open(t, {
    replies: [
      { match: '<backroom-report>', say: 'ok' },
      { match: 'Start many', say: work({ tasks: many }) },
      { match: 'Tell T7', say: work({ messages: [{ task: 'T7', text: 'In blue.' }] }) },
      { match: 'Task ', wait: true, say: 'on it' },
    ],
  });
  c.store.sendActive('Start many', []);
  await waitFor(() => c.store.tasks.length === 8 && c.state('T2') === 'working', 'the tasks');
  assert.deepEqual(c.store.tasks.map((x) => x.title), ['T1', 'T2', 'T3', 'T0', 'T4', 'T5', 'T6', 'T7']);
  assert.deepEqual(c.byTitle('T0').after, [c.byTitle('T3').id]);
  const chat = c.store.sessionFor(c.store.chatSelection(PROJECT));
  assert.ok(chat.items.some((i) => i.type === 'note' && i.text.startsWith('Only the first 8 of 9 tasks')));
  c.store.sendActive('Tell T7', []);
  await waitFor(() => c.byTitle('T7').request.endsWith('Added later: In blue.'), 'the addition');
  assert.equal(c.store.workingCount, 2);
  // Nobody is here: nothing new starts by itself.
  c.store.ownerSeen.set(PROJECT, 0);
  await c.store.discardTask(c.byTitle('T1').id);
  assert.notEqual(c.state('T3'), 'waiting', 'closing a task is a sign of the owner');
  // After a restart a waiting task still waits.
  const again = c.store.taskStore.load();
  assert.equal(again.find((x) => x.title === 'T7').setupError, null);
});

test('a Claude Code that is killed in mid-turn is reported, and the chat is free again', async (t) => {
  const c = open(t);
  const s = c.store.sessionFor(c.store.selection);
  s.interrupt(); // at rest: does nothing to the next turn
  c.store.sendActive('DIE_NOW', []);
  await waitFor(() => !s.running, 'its end');
  const notes = s.items.filter((i) => i.type === 'note').map((i) => i.text);
  assert.ok(notes.includes('找不到文件'), JSON.stringify(notes));
  assert.ok(notes.some((n) => n.startsWith('Claude Code stopped in the middle of its work')));
  c.store.sendActive('again', []);
  await waitFor(() => s.running && !s.busy, 'the next turn');
  assert.equal(s.turnOutcome.kind, 'finished');
});
