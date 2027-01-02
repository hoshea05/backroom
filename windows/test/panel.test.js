'use strict';
// What the window shows: the project's chat with a thread beside it, General, the order of the tabs,
// and that an action lands in the conversation it was meant for.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const { GENERAL_ID, selKey } = require('../src/store');
const { Prefs } = require('../src/prefs');
const { open, waitFor, work, PROJECT } = require('./fixtures/workspace');

test('panel: a thread beside the chat, folded away and back, and the way out of it', async (t) => {
  const c = open(t, { replies: [{ match: 'go', say: work({ tasks: [{ title: 'One', request: 'DO it' }] }) }, { match: 'DO', say: 'Done.' }] });
  const { store } = c;
  store.openChat(PROJECT, 'go');
  await waitFor(() => c.byTitle('One') && ['ready', 'done'].includes(c.state('One')), 'the task');
  const task = { kind: 'task', projectId: PROJECT, id: c.byTitle('One').id };
  const chat = selKey(store.chatSelection(PROJECT));
  assert.equal(store.chatBeside(), null, 'the chat itself is selected');

  store.select(task);
  assert.deepEqual([store.isThread(store.selection), selKey(store.chatBeside())], [true, chat]);
  assert.equal(store.chatBesideState().key, chat);
  store.setThreadFull(true);
  assert.equal(store.chatBeside(), null, 'nothing beside a thread on all of the window');
  store.setThreadFull(false);

  store.togglePanel();
  assert.deepEqual([store.panelShown, selKey(store.selection)], [false, chat]);
  store.togglePanel();
  assert.deepEqual([store.panelShown, store.selection.id], [true, task.id], 'it comes back with what it showed');
  store.closeThread();
  assert.equal(selKey(store.selection), chat);

  // From the board a thread goes back to the board. What was asked for shows, also when folded.
  store.togglePanel();
  store.select({ kind: 'board', projectId: PROJECT });
  assert.equal(store.panelShown, true);
  store.select(task);
  store.closeThread();
  assert.equal(store.selection.kind, 'board');
});

test('panel: an action goes to the conversation it names, or nowhere', async (t) => {
  const c = open(t, { replies: [{ match: 'go', say: work({ tasks: [{ title: 'One', request: 'DO it' }] }) }, { match: 'DO', say: 'Done.' }, { match: 'MORE', say: 'More done.' }] });
  const { store } = c;
  store.openChat(PROJECT);
  const first = selKey(store.selection);
  store.sendActive('go', [], first);
  await waitFor(() => c.byTitle('One') && ['ready', 'done'].includes(c.state('One')), 'the task');
  // The chat was new and has its real key by now; a click made before that still lands in it.
  assert.notEqual(selKey(store.chatSelection(PROJECT)), first);
  assert.equal(selKey(store.inView(first)), selKey(store.chatSelection(PROJECT)));

  const chat = selKey(store.chatSelection(PROJECT));
  store.select({ kind: 'task', projectId: PROJECT, id: c.byTitle('One').id });
  const thread = selKey(store.selection);
  store.setThinking('max', chat);
  store.setThinking('low', thread);
  const depth = (sel) => store.sessionFor(sel).fixedThinking;
  assert.deepEqual([depth(store.chatSelection(PROJECT)), depth(store.selection)], ['max', 'low']);
  assert.equal(store.sendActive('x', [], 't:' + PROJECT + ':gone'), false, 'what is not in view gets nothing');
  const words = c.sent().length;
  store.tellTask(c.byTitle('One').id, ' ');
  assert.equal(c.sent().length, words);
  store.tellTask(c.byTitle('One').id, ' MORE please ');
  await waitFor(() => c.sent().some((m) => m.text.endsWith('MORE please')), 'the words from the board');
});

test('General opens where the owner was, and projects keep their order', async (t) => {
  const c = open(t, { replies: [{ match: 'hello', say: 'Hi.' }] });
  const { store } = c;
  store.openProject(GENERAL_ID);
  assert.deepEqual([store.page, store.selection.kind, store.chatBeside()], [GENERAL_ID, 'newTask', null]);
  store.sendActive('hello', []);
  await waitFor(() => store.selection.kind === 'session', 'its id');
  const talk = selKey(store.selection);
  store.openProject(PROJECT);
  assert.equal(store.isTriage(store.selection), true);
  store.openProject(GENERAL_ID);
  assert.equal(selKey(store.selection), talk);
  assert.equal(store.prefs.get('lastGeneral').kind, 'session');
  // Not where an incognito session was: that is written nowhere.
  store.newIncognito();
  assert.equal(store.prefs.get('lastGeneral'), null);

  for (const name of ['b', 'c']) {
    fs.mkdirSync(path.join(c.home, name));
    store.addProjectPath(path.join(c.home, name));
  }
  const names = () => store.projects.map((p) => p.name).join();
  assert.equal(names(), 'mine,b,c');
  const id = (name) => store.projects.find((p) => p.name === name).id;
  assert.equal(store.moveProject(id('c'), 0), true);
  assert.equal(names(), 'c,mine,b');
  assert.equal(store.moveProject(id('c'), 3), true);
  assert.equal(names(), 'mine,b,c');
  assert.equal(store.moveProject(id('b'), 1), false, 'it is there already');
  assert.equal(store.moveProject(id('b'), 2), false);
  const saved = JSON.parse(fs.readFileSync(path.join(store.paths.configDir, 'backroom-projects.json'), 'utf8'));
  assert.equal(saved.map((p) => p.name).join(), 'mine,b,c');
});

test('prefs: the limit of an earlier version is not taken for a choice', () => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-prefs-')), 'prefs.json');
  const read = (data) => {
    fs.writeFileSync(file, JSON.stringify(data));
    return new Prefs(file);
  };
  assert.equal(read({ partLines: 150, showDetails: true }).get('partLines'), 400);
  assert.equal(read({ partLines: 200 }).get('partLines'), 200);
  const p = read({ partLines: 150, version: 2 });
  assert.equal(p.get('partLines'), 150, 'chosen since');
  p.set('askBeforePro', false);
  const now = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.deepEqual([now.version, now.askBeforePro], [2, false]);
});
