'use strict';
// What stays after the work: progress, side chats, pictures, costs of the week, and branches that are
// done with.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const git = require('../src/worktree');
const pictures = require('../src/taskpictures');
const { excerpt } = require('../src/changes');
const { open, waitFor, sh, work, PROJECT } = require('./fixtures/workspace');

const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', 'base64');
const folder = () => fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-records-')));

test('progress: the last words of each task, and the notes of the owner', async (t) => {
  const c = open(t, { replies: [{ match: 'go', say: work({ tasks: [{ title: 'One', request: 'DO it' }] }) }, { match: 'AGAIN', say: 'Second result.' }, { match: 'DO', say: 'First result.' }] });
  const { store } = c;
  store.openChat(PROJECT, 'go');
  const entries = () => store.progressOf(PROJECT).entries;
  await waitFor(() => entries().length, 'an entry');
  assert.deepEqual([entries()[0].title, entries()[0].role, entries()[0].what], ['One', 'coder', 'First result.']);
  await waitFor(() => c.state('One') !== 'working', 'its end');
  store.taskSession(c.byTitle('One').id).sendWhenLoaded('AGAIN', store.activeProvider);
  await waitFor(() => entries()[0].what === 'Second result.', 'the newer words');
  assert.equal(entries().length, 1, 'one entry for each task');
  store.renameTask(c.byTitle('One').id, 'Uno');
  store.saveProgressNotes(PROJECT, 'Next: the map');
  const before = store.progressOf(PROJECT);
  assert.equal(before.entries[0].title, 'Uno');
  const saved = JSON.parse(fs.readFileSync(store.progressFile(PROJECT), 'utf8'));
  assert.ok(Math.abs(saved.entries[0].date + 978307200 - Date.now() / 1000) < 60, 'the Mac reads the same file');
  store.progress.delete(PROJECT);
  store.loadProgress(PROJECT);
  assert.equal(store.progressOf(PROJECT).notes, 'Next: the map');
  assert.equal(store.progressOf(PROJECT).entries[0].what, 'Second result.');
});

test('side chat: each task keeps its own, until it is gone', async (t) => {
  const c = open(t, { replies: [{ match: 'go', say: work({ tasks: [{ title: 'One', request: 'DO it' }] }) }, { match: 'has ended', say: 'It is done.' }, { match: 'DO', say: 'Done.', write: { 'x.txt': 'x' } }] });
  const { store } = c;
  store.openChat(PROJECT, 'go');
  await waitFor(() => c.state('One') === 'ready', 'the task');
  const { id } = c.byTitle('One');
  store.select({ kind: 'task', projectId: PROJECT, id });
  store.toggleSideChat();
  assert.equal(store.sideChatOpen, true);
  store.askSideActive('Why?');
  const file = path.join(store.paths.configDir, 'backroom-side-chats.json');
  const saved = () => (fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : {});
  await waitFor(() => (saved()['task:' + id] || []).length === 1, 'the answer on disk');
  assert.equal(saved()['task:' + id][0].question, 'Why?');
  assert.equal(c.sent().some((m) => m.text.includes('Why?')), false, 'it is no message of the conversation');
  // After a restart it is there again.
  store.loadSides();
  assert.equal(store.sideChats.get('task:' + id).length, 1);
  store.toggleSideChat();
  assert.equal(store.sideChatOpen, false);
  await store.discardTask(id);
  store.forgetTask(id);
  assert.equal(saved()['task:' + id], undefined);
});

test('pictures: the ones that come with a request, and the ones an agent names', async (t) => {
  const dir = folder();
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const task = { id: 'ABCDEF00-1', worktree: dir, subdir: '', createdAt: Date.now() - 5000 };
  const given = Array.from({ length: 6 }, () => ({ name: 'P', isImage: true, mediaType: 'image/png', data: PNG.toString('base64') }));
  const files = pictures.savePictures(given, task, path.join(dir, 'in'));
  assert.equal(files.length, pictures.MOST);
  assert.ok(pictures.mention(files).includes(files[0]));
  assert.equal(pictures.mention([]), '');
  assert.deepEqual(pictures.loadPictures([files[0], path.join(dir, 'none.png')]).map((p) => [p.mediaType, p.data]), [['image/png', PNG.toString('base64')]]);

  for (const name of ['new shot.png', 'b.png', 'old.png']) fs.writeFileSync(path.join(dir, name), PNG);
  const past = new Date(Date.now() - 3600000);
  fs.utimesSync(path.join(dir, 'old.png'), past, past);
  const said = 'See `new shot.png` and b.png, like old.png; none.png and b.pngx are not there. Again b.png.';
  const named = (text, blocked) => pictures.namedPictures(text, task, blocked).map((f) => path.basename(f));
  assert.deepEqual(named(said), ['new shot.png', 'b.png']);
  assert.deepEqual(named(said, (f) => f.endsWith('b.png')), ['new shot.png']);
  if (process.platform === 'win32') {
    const bash = '/' + dir[0].toLowerCase() + dir.slice(2).replaceAll('\\', '/') + '/b.png';
    assert.deepEqual(named(`Saved as "${bash}"`), ['b.png'], 'as Git Bash writes it');
  }
  pictures.removePictures(files);
  assert.equal(fs.existsSync(files[0]), false);
  const sees = (baseURL) => pictures.seesPictures({ baseURL });
  assert.deepEqual(['https://api.deepseek.com/anthropic', 'http://localhost:11434', 'http://my-mac.local:1', 'nonsense'].map(sees), [true, false, false, false]);
});

test('changes: an excerpt for Triage says what it leaves out', () => {
  const file = (p, n) => ({ path: p, status: 'M', added: n, deleted: 1, cut: false, lines: [{ kind: 'gap' }, { kind: 'removed', text: 'old' }, ...Array.from({ length: n }, () => ({ kind: 'added', text: 'x'.repeat(50) }))] });
  const short = excerpt({ files: [file('a.js', 2)] });
  assert.match(short, /^=== a\.js \(M, \+2 -1\)\n {2}…\n- old\n\+ x{50}\n/);
  assert.equal(short.includes('cut here'), false);
  const long = excerpt({ files: [file('a.js', 200), file('b.js', 200), file('c.js', 1)] }, { perFile: 1000, total: 1500 });
  assert.equal(long.split('(cut here').length - 1, 2);
  assert.match(long, /Not shown, read them yourself: c\.js$/);
});

test('branches: only one of a task, whose work is all on the base, is deleted', async (t) => {
  const c = open(t);
  const { dir } = c;
  const commit = (name) => {
    fs.writeFileSync(path.join(dir, name), name);
    sh(dir, 'add', '-A');
    sh(dir, 'commit', '-qm', name);
  };
  sh(dir, 'branch', 'mine');
  await assert.rejects(git.deleteBranch('mine', 'main', dir), /not a branch of a Backroom task/);
  sh(dir, 'checkout', '-qb', 'backroom/a');
  commit('new.txt');
  await assert.rejects(git.deleteBranch('backroom/a', 'main', dir), /still checked out/);
  sh(dir, 'checkout', '-q', 'main');
  await assert.rejects(git.deleteBranch('backroom/a', 'main', dir), /changes that are not in main/);
  assert.equal(sh(dir, 'branch', '--list', 'backroom/a'), 'backroom/a');

  // What Triage hears about newer work elsewhere.
  sh(dir, 'checkout', '-q', 'mine');
  process.env.GIT_COMMITTER_DATE = '2035-01-01T10:00:00Z';
  try {
    commit('later.txt');
  } finally {
    delete process.env.GIT_COMMITTER_DATE;
  }
  sh(dir, 'checkout', '-q', 'main');
  const news = await git.baseNews(dir, 'main');
  assert.match(news, /^New work starts from main, last commit \d{4}-\d\d-\d\d: first\. Newer branches: mine \(2035-01-01, 1 commits that are not in main\)\.$/);
  assert.equal(await git.baseNews(os.tmpdir(), 'main'), null);

  // One commit with the same changes, as Merge makes it.
  sh(dir, 'merge', '--squash', '-q', 'backroom/a');
  sh(dir, 'commit', '-qm', 'The task');
  await git.deleteBranch('backroom/a', 'main', dir);
  assert.equal(sh(dir, 'branch', '--list', 'backroom/a'), '');
});

test('costs: what the last seven days went to', (t) => {
  const { store } = open(t);
  const now = Date.now();
  const turn = (session, cost, days = 1, more) =>
    store.turnLog.add({ start: now - days * 86400000 - 60000, end: now - days * 86400000, project: PROJECT, session, kind: 'turn', deepSeek: true, use: [{ model: 'm', miss: 10, hit: 0, out: 10, cost }], ...more });
  store.projects[0].triageSession = 'chat';
  store.tasks = [{ id: 'T', projectID: PROJECT, title: 'Map', conversations: [{ id: 'a' }, { id: 'b' }] }];
  turn('a', 1);
  turn('b', 2);
  turn('chat', 5);
  turn('gone', 0.5);
  turn(null, 0.25, 1, { kind: 'incognito' });
  turn('a', 100, 8);
  const week = store.usageWeek(3);
  assert.equal(week.total, 8.75);
  assert.deepEqual(week.top.map((i) => [i.title, i.cost]), [['Triage, mine', 5], ['Map', 3], ['Other conversations, mine', 0.5]]);
  assert.deepEqual(week.top.map((i) => i.place), [{ chat: PROJECT }, { kind: 'task', projectId: PROJECT, id: 'T' }, null]);
  store.tasks = [];
});
