'use strict';
// The git commands behind tasks: every task works in its own worktree and branch, so tasks and
// the project folder never overwrite each other. Backroom runs git itself instead of using
// Claude Code's `--worktree`, which always starts from the remote's default branch.
// Nothing here forces a removal or touches the project folder's files, except a merge, which git
// itself refuses when files are in the way. Only `deleteBranch` deletes a branch: a merged task's
// own, once the base branch has all of it. Mirrors GitWorktree.swift.

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawn } = require('child_process');
const { parseChanges } = require('./changes');
const { ENGLISH } = require('./say');

const isWin = process.platform === 'win32';
const COPY_FILES = ['.env', '.env.local', 'CLAUDE.local.md'];

// MARK: Running git

// Resolves with { status, out, err, ok, message }; never rejects.
function run(args, dir, extraEnv = {}) {
  if (args[0] !== 'worktree') return start(args, dir, extraEnv);
  // Git reads the entry of every worktree, and fails on one that another command is just writing.
  worktrees = worktrees.then(() => start(args, dir, extraEnv));
  return worktrees;
}
let worktrees = Promise.resolve();

function start(args, dir, extraEnv) {
  return new Promise((resolve) => {
    const env = {};
    for (const [k, v] of Object.entries(process.env)) if (!k.toUpperCase().startsWith('GIT_')) env[k] = v;
    Object.assign(env, { LC_ALL: 'C', GIT_TERMINAL_PROMPT: '0' }, extraEnv);
    const out = [];
    const err = [];
    let failed = '';
    const child = spawn('git', isWin ? ['-c', 'core.longpaths=true', ...args] : args, {
      cwd: dir,
      env,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    child.stdout.on('data', (d) => out.push(d));
    child.stderr.on('data', (d) => err.push(d));
    child.on('error', (e) => {
      failed = e.code === 'ENOENT' && fs.existsSync(dir) ? 'Git was not found. Install Git and start Backroom again.' : e.message;
    });
    child.on('close', (code) => {
      const r = { status: failed ? -1 : code, out: Buffer.concat(out).toString('utf8'), err: failed || Buffer.concat(err).toString('utf8') };
      r.ok = r.status === 0;
      // What git said, for an error message.
      r.message = (r.err || r.out).trim() || `git failed (exit ${r.status})`;
      resolve(r);
    });
  });
}

// The output without its line end; throws what git said when it failed.
async function value(args, dir, env) {
  const r = await run(args, dir, env);
  if (!r.ok) throw new Error(r.message);
  return r.out.replace(/[\r\n]+$/, '');
}

const line = (args, dir) => value(args, dir).catch(() => null);

function isFolder(p) {
  try {
    return fs.statSync(p).isDirectory();
  } catch {
    return false;
  }
}

// MARK: Looking at a project

// { top, subdir, current, branches, changed }; throws the reason when tasks cannot be used here.
async function inspect(project) {
  if (!isFolder(project)) throw new Error('The project folder does not exist.');
  const top = await run(['rev-parse', '--show-toplevel'], project);
  if (!top.ok) {
    throw new Error(
      top.err.includes('not a git repository')
        ? 'Tasks need a git repository. Run git init and make a first commit here.'
        : top.message
    );
  }
  const root = path.normalize(top.out.replace(/[\r\n]+$/, ''));
  if ((await line(['rev-parse', '--verify', '-q', 'HEAD^{commit}'], project)) === null) {
    throw new Error('Tasks need at least one commit in this repository.');
  }
  // git refuses to remove a worktree with submodules, so a task could never be closed.
  if (fs.existsSync(path.join(root, '.gitmodules'))) throw new Error('Tasks do not support repositories with submodules yet.');
  const [prefix, branches, status, current] = await Promise.all([
    line(['rev-parse', '--show-prefix'], project),
    line(['for-each-ref', '--sort=-committerdate', '--format=%(refname:short)', 'refs/heads'], project),
    line(['--no-optional-locks', 'status', '--porcelain'], root),
    line(['symbolic-ref', '--short', '-q', 'HEAD'], project),
  ]);
  const lines = (s) => (s || '').split('\n').filter(Boolean);
  return {
    top: root,
    // The project folder relative to the repository ('' when they are the same).
    subdir: (prefix || '').replace(/\/$/, ''),
    // Checked-out branch; '' when HEAD is detached.
    current: current || '',
    branches: lines(branches),
    changed: lines(status).length,
  };
}

// The folder is in a repository. Looks at files only, so it is quick.
function isRepository(folder) {
  for (let dir = path.resolve(folder); ; dir = path.dirname(dir)) {
    if (fs.existsSync(path.join(dir, '.git'))) return true;
    if (path.dirname(dir) === dir) return false;
  }
}

async function branchExists(branch, repo) {
  return (await run(['show-ref', '--verify', '-q', 'refs/heads/' + branch], repo)).ok;
}

// True when `worktree` is a checkout of its own. A folder without its own git data must never
// count: git, and the agent, would then work on whatever repository lies around it.
function isWorktree(worktree) {
  try {
    return fs.statSync(path.join(worktree, '.git')).isFile();
  } catch {
    return false;
  }
}

// Where new work starts, and which other branches have something newer. null without a repository.
async function baseNews(dir, base, say = ENGLISH) {
  const fields = ['refname', 'refname:short', 'committerdate:unix', 'committerdate:short', 'subject'].map((f) => `%(${f})`).join('%09');
  const list = await run(['for-each-ref', '--sort=-committerdate', '--format=' + fields, 'refs/heads', 'refs/remotes'], dir);
  if (!list.ok) return null;
  const refs = list.out.split('\n').filter(Boolean).map((l) => {
    const [ref, name, time, day, ...subject] = l.split('\t');
    return { ref, name, time: Number(time) || 0, day, subject: subject.join('\t') };
  });
  const current = await line(['symbolic-ref', '--short', '-q', 'HEAD'], dir);
  const start = [base, current].filter(Boolean).map((n) => refs.find((r) => r.ref === 'refs/heads/' + n)).find(Boolean);
  if (!start) return null;
  const newer = [];
  // Only the newest few: an old repository can have hundreds.
  for (const r of refs.slice(0, 12)) {
    if (newer.length >= 3 || r === start || r.time <= start.time || r.name.startsWith('backroom/') || r.ref.endsWith('/HEAD')) continue;
    const more = Number(await line(['rev-list', '--count', `${start.ref}..${r.ref}`], dir)) || 0;
    if (more) newer.push(say(`${r.name} (${r.day}, ${more} commits that are not in ${start.name})`, `${r.name}（${r.day}，有 ${more} 个提交不在 ${start.name} 里）`));
  }
  const subject = start.subject.slice(0, 100);
  return (
    say(`New work starts from ${start.name}, last commit ${start.day}: ${subject}.`, `新任务从 ${start.name} 开始，最后一次提交 ${start.day}：${subject}。`) +
    (newer.length ? say(` Newer branches: ${newer.join('; ')}.`, `更新的分支：${newer.join('；')}。`) : '')
  );
}

// MARK: Creating

// Makes the worktree on a new branch, or on the task's branch if that already exists (after the
// folder was removed). Does nothing when the worktree is there. Returns its commit.
async function add(worktree, { branch, base, repo }) {
  if (!isWorktree(worktree)) {
    if (fs.existsSync(worktree)) {
      if (!isFolder(worktree) || fs.readdirSync(worktree).length) throw new Error(`${worktree} already exists and is not a worktree.`);
    } else {
      // The folder was deleted by hand: git still lists it and would refuse the path.
      await run(['worktree', 'remove', worktree], repo);
    }
    fs.mkdirSync(path.dirname(worktree), { recursive: true });
    await value(
      (await branchExists(branch, repo))
        ? ['worktree', 'add', worktree, branch]
        : ['worktree', 'add', '--no-track', '-b', branch, worktree, 'refs/heads/' + base],
      repo
    );
  }
  const head = await line(['rev-parse', 'HEAD'], worktree);
  if (!head) throw new Error('The new worktree cannot be read.');
  return head;
}

// Copies local files such as `.env`, which a fresh checkout does not have. A file that git does
// not ignore is left out, so a key can never be committed by accident. Returns those.
async function copyLocalFiles(files, project, workdir) {
  const skipped = [];
  for (const f of files) {
    if (!f || path.isAbsolute(f) || f.split(/[\\/]/).includes('..')) continue;
    const target = path.join(workdir, f);
    if (!fs.existsSync(path.join(project, f)) || fs.existsSync(target)) continue;
    if (!(await run(['check-ignore', '-q', '--', f], workdir)).ok) {
      skipped.push(f);
      continue;
    }
    try {
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.cpSync(path.join(project, f), target, { recursive: true, dereference: true });
    } catch {}
  }
  return skipped;
}

// MARK: Closing

// A commit needs a name; a machine without one must not block closing or merging a task.
async function identity(dir) {
  const known = await line(['config', 'user.email'], dir);
  return ['-c', 'commit.gpgsign=false', ...(known ? [] : ['-c', 'user.name=Backroom', '-c', 'user.email=backroom@localhost'])];
}

// Commits everything that is not committed yet.
async function commitAll(worktree, message) {
  await value(['add', '-A'], worktree);
  if ((await run(['diff', '--cached', '--quiet'], worktree)).ok) return;
  await value([...(await identity(worktree)), 'commit', '--no-verify', '-q', '-m', message], worktree);
}

async function listed(worktree, repo) {
  const same = (p) => (isWin ? path.resolve(p).toLowerCase() : path.resolve(p));
  const real = (p) => {
    try {
      return same(fs.realpathSync.native(p));
    } catch {
      return same(p);
    }
  };
  const all = await value(['worktree', 'list', '--porcelain'], repo);
  return all.split('\n').some((l) => l.startsWith('worktree ') && real(l.slice(9).trim()) === real(worktree));
}

async function removeFolder(worktree, repo) {
  const r = await run(['worktree', 'remove', worktree], repo);
  if (r.ok) return;
  // Windows keeps a folder that another program has open. By then git has let go of the
  // worktree (it checked before that nothing is uncommitted), so only the rest has to go.
  if (await listed(worktree, repo)) throw new Error(r.message);
  try {
    await fs.promises.rm(worktree, { recursive: true, force: true, maxRetries: 8, retryDelay: 150 });
  } catch (err) {
    throw new Error(`Some files are still in use by another program. Close it and delete the folder: ${worktree}\n\n${err.message}`);
  }
}

// Commits what is left in the worktree and removes the folder. The work stays on a branch, whose
// name is returned. Throws, and keeps the folder, whenever git is not sure.
async function close(worktree, { branch, message, repo }) {
  if (!isWorktree(worktree)) {
    // Deleted by hand: only git's own entry is left.
    if (!fs.existsSync(worktree)) await run(['worktree', 'remove', worktree], repo);
    return branch;
  }
  await commitAll(worktree, message);
  // The agent may have left the task's branch, or HEAD detached (a stopped rebase): make sure a
  // branch holds this commit before the folder goes.
  let kept = (await line(['symbolic-ref', '--short', '-q', 'HEAD'], worktree)) || '';
  if (!kept) {
    const head = await line(['rev-parse', 'HEAD'], worktree);
    if (!head) throw new Error("The task's last commit cannot be read.");
    if ((await line(['rev-parse', 'refs/heads/' + branch], repo)) === head) kept = branch;
    else {
      kept = `${branch}-saved-${head.slice(0, 7)}`;
      if (!(await branchExists(kept, repo))) await value(['branch', kept, head], repo);
    }
  }
  await removeFolder(worktree, repo);
  return kept;
}

// MARK: Changes

// The files as they are now, as a git tree. Touches neither the files nor the staging area.
async function snapshot(worktree) {
  const index = path.join(os.tmpdir(), 'backroom-index-' + crypto.randomUUID());
  try {
    const own = await line(['rev-parse', '--path-format=absolute', '--git-path', 'index'], worktree);
    if (own && fs.existsSync(own)) {
      fs.copyFileSync(own, index);
      // git looks again at files changed in the second the index was written; a copy with a newer
      // date would make it miss such a change when the size is the same.
      const { atime, mtime } = fs.statSync(own);
      fs.utimesSync(index, atime, mtime);
    }
    const env = { GIT_INDEX_FILE: index };
    await value(['add', '-A'], worktree, env);
    return await value(['write-tree'], worktree, env);
  } finally {
    fs.rmSync(index, { force: true });
  }
}

// Puts the files back as they were in `tree`. What is there now is committed first, so it can
// always be found again on the task's branch.
async function restore(worktree, tree, name) {
  await commitAll(worktree, 'Before undoing: ' + name);
  await value(['read-tree', '-u', '--reset', tree], worktree);
  await commitAll(worktree, 'Undo: ' + name);
}

async function changesBetween(worktree, from, tree) {
  const range = ['--no-color', '--no-ext-diff', '--no-textconv', '-M', from, tree, '--'];
  const stat = await run(['diff', '--numstat', '-z', ...range], worktree);
  if (!stat.ok) throw new Error(stat.message);
  const patch = await run(['diff', ...range], worktree);
  if (!patch.ok) throw new Error(patch.message);
  return parseChanges(stat.out, patch.out);
}

// Everything the task changed since it left the base branch: commits, uncommitted edits and new
// files. Uses an index of its own, so the agent's staging area stays as it is.
async function changes(worktree, { baseBranch, baseCommit }) {
  const from = (await line(['merge-base', 'refs/heads/' + baseBranch, 'HEAD'], worktree)) || baseCommit;
  return changesBetween(worktree, from, await snapshot(worktree));
}

// MARK: Merging

// The folder in which a branch is checked out.
async function checkoutOf(ref, repo) {
  const { out } = await run(['worktree', 'list', '--porcelain'], repo);
  for (const entry of out.split(/\r?\n\r?\n/)) {
    const lines = entry.split(/\r?\n/);
    if (!lines.includes('branch ' + ref) || !lines[0].startsWith('worktree ')) continue;
    const folder = lines[0].slice(9);
    if (fs.existsSync(folder)) return folder;
  }
  return null;
}

// Puts the task's work on its base branch as one commit. Nothing is changed when both sides
// conflict or when files in the owner's checkout are in the way; git checks both.
// Resolves with { merged: commit }, { nothing: true } or { conflicts: [files] }.
async function merge(worktree, { base, message, repo }) {
  if (!isWorktree(worktree)) throw new Error("The task's folder is missing.");
  const unmerged = await run(['ls-files', '-u'], worktree);
  if (!unmerged.ok || unmerged.out) {
    throw new Error('The task has conflicts that are not resolved yet. Ask the agent to finish that first.');
  }
  for (const name of ['rebase-merge', 'rebase-apply']) {
    const dir = await line(['rev-parse', '--path-format=absolute', '--git-path', name], worktree);
    if (dir && fs.existsSync(dir)) throw new Error('The agent stopped in the middle of a rebase. Ask it to finish that first.');
  }
  await commitAll(worktree, message);

  const ref = 'refs/heads/' + base;
  const head = await value(['rev-parse', 'HEAD'], worktree);
  if (!(await branchExists(base, repo))) throw new Error(`The branch ${base} no longer exists.`);
  const tip = await value(['rev-parse', ref], repo);
  const combined = await run(
    ['-c', 'core.quotePath=false', 'merge-tree', '--write-tree', '--name-only', '--no-messages', tip, head],
    repo
  );
  const [tree, ...files] = combined.out.split('\n').filter(Boolean);
  if (combined.status === 1 && files.length) return { conflicts: files };
  if (!combined.ok || !tree) {
    throw new Error(combined.err.includes('usage:') ? 'Merging needs Git 2.38 or later. Update Git.' : combined.message);
  }
  if ((await value(['rev-parse', tip + '^{tree}'], repo)) === tree) return { nothing: true };
  const commit = await value([...(await identity(repo)), 'commit-tree', tree, '-p', tip, '-m', message], repo);

  // The branch is usually checked out in the project folder: git then has to bring the files
  // along, and refuses if that would overwrite uncommitted work.
  const checkout = await checkoutOf(ref, repo);
  if (checkout) {
    const r = await run(['-c', 'merge.autoStash=false', 'merge', '--ff-only', '--no-overwrite-ignore', '-q', commit], checkout);
    if (!r.ok) {
      throw new Error(`Nothing was merged: ${base} is open in ${path.normalize(checkout)}, and git could not update it.\n\n${r.message}`);
    }
  } else {
    await value(['update-ref', '-m', 'Backroom: merge task', ref, commit, tip], repo);
  }
  return { merged: commit };
}

// Deletes a task's branch after its work is on `base`. Only Backroom's own branches (`backroom/…`),
// never one that is checked out, and only when merging it into `base` again would change nothing: a
// task becomes one new commit, so git's own `branch -d` cannot tell. Throws, and leaves the branch,
// when anything is not sure.
async function deleteBranch(branch, base, repo) {
  if (!branch.startsWith('backroom/')) throw new Error(`${branch} is not a branch of a Backroom task.`);
  const ref = 'refs/heads/' + branch;
  const open = (await value(['worktree', 'list', '--porcelain'], repo)).split(/\r?\n/);
  if (open.includes('branch ' + ref)) throw new Error(`${branch} is still checked out.`);
  const tip = await value(['rev-parse', '--verify', ref], repo);
  const onto = await value(['rev-parse', '--verify', 'refs/heads/' + base], repo);
  const combined = await run(['merge-tree', '--write-tree', '--no-messages', onto, tip], repo);
  if (!combined.ok || (await value(['rev-parse', onto + '^{tree}'], repo)) !== combined.out.trim()) {
    throw new Error(`${branch} has changes that are not in ${base}.`);
  }
  // Only if it is still at the commit that was looked at.
  await value(['update-ref', '-d', ref, tip], repo);
}

// MARK: Auto mode

const GIT = String.raw`\bgit(?:\.exe)?(?:\s+(?:-[cC]\s+\S+|--?[A-Za-z][\w-]*(?:=\S+)?))*\s+`;
const RISKS = [
  [String.raw`stash\b(?!\s+(?:list|show)\b)`, 'the git stash is shared by all tasks'],
  [String.raw`worktree\b(?!\s+list\b)`, 'changes the worktrees of other tasks'],
  [String.raw`config\b(?!\s+(?:--get\b|--get-all\b|--list\b|-l\b|get\b|list\b))`, 'git settings are shared by all tasks'],
  [String.raw`branch\b[^|;&\n]*\s(?:-[a-zA-Z]*[dDmMcCf][a-zA-Z]*|--delete|--move|--copy|--force)\b`, 'deletes or moves a branch'],
  [
    String.raw`(?:update-ref|symbolic-ref|gc|prune|reflog\s+(?:expire|delete)|filter-branch|filter-repo)\b`,
    'changes the shared repository',
  ],
].map(([pattern, why]) => [new RegExp(GIT + pattern), why]);

// Worktrees share one repository, so some git commands reach past the task: the stash and the
// settings are common to all, and other branches belong to other tasks. Returns why such a
// command needs the owner, or null. Extra questions are fine here; a missed one is not, so the
// command is only searched, not parsed (the Auto check still looks at what passes).
function sharedRepoRisk(command) {
  const hit = RISKS.find(([re]) => re.test(command));
  return hit ? hit[1] : null;
}

module.exports = {
  COPY_FILES,
  run,
  inspect,
  isRepository,
  baseNews,
  deleteBranch,
  branchExists,
  isWorktree,
  add,
  copyLocalFiles,
  commitAll,
  close,
  snapshot,
  restore,
  changesBetween,
  changes,
  merge,
  sharedRepoRisk,
};
