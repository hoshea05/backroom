'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const { createPaths } = require('../src/paths');
const { Prefs } = require('../src/prefs');
const providers = require('../src/providers');
const { AppStore, GENERAL_ID, selKey } = require('../src/store');

const FAKE = path.join(__dirname, 'fixtures', 'fake-claude.js');
const SID = 'bbbbbbbb-2222-3333-4444-555555555555';

function setup(t, { providerNeedsKey = false, fetchImpl = null } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-store-'));
  const configDir = path.join(home, '.claude-ds');
  fs.mkdirSync(configDir, { recursive: true });
  const projA = path.join(home, 'work', 'alpha');
  const projB = path.join(home, 'work', 'beta');
  fs.mkdirSync(projA, { recursive: true });
  fs.mkdirSync(projB, { recursive: true });
  const idA = 'AAAAAAAA-0000-0000-0000-000000000001';
  const idB = 'BBBBBBBB-0000-0000-0000-000000000002';
  fs.writeFileSync(
    path.join(configDir, 'backroom-projects.json'),
    JSON.stringify([
      { id: idA, name: 'alpha', path: projA },
      { id: idB, name: 'beta', path: projB },
    ])
  );
  const prov = {
    id: 'TESTPROV',
    name: 'TestProvider',
    baseURL: 'https://api.deepseek.com/anthropic',
    keychainService: providerNeedsKey ? 'test-key' : '',
    mainModel: 'deepseek-flash[1m]',
    proModel: 'deepseek-v4-pro',
    fastModel: 'deepseek-flash',
    mainPrice: { cacheHit: 0.04, input: 2.0, output: 8.0 },
    proPrice: { cacheHit: 0, input: 0, output: 0 },
    offPeakHalfPrice: false,
  };
  fs.writeFileSync(path.join(configDir, 'backroom-providers.json'), JSON.stringify([prov]));
  const paths = createPaths({ home, configDir });
  const prefs = new Prefs(path.join(home, 'prefs.json'), { activeProvider: 'TESTPROV', permMode: 'default' });
  const keyStore = new providers.KeyStore(configDir);
  const trashed = [];
  const store = new AppStore({
    paths,
    prefs,
    keyStore,
    deps: {
      claudePath: FAKE,
      fetchImpl: fetchImpl || globalThis.fetch,
      trashItem: async (file) => {
        trashed.push(file);
        try {
          fs.unlinkSync(file);
        } catch {}
      },
    },
  });
  if (t && t.after) {
    t.after(() => {
      store.stopAll();
      if (process.env.FAKE_SESSION_ID) delete process.env.FAKE_SESSION_ID;
    });
  }
  return { home, configDir, projA, projB, idA, idB, paths, prefs, keyStore, store, trashed };
}

async function waitFor(cond, timeout = 8000, label = 'condition') {
  const start = Date.now();
  while (Date.now() - start < timeout) {
    if (cond()) return;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error('timeout waiting for ' + label);
}

test('store: new task becomes a saved session after claude init', async (t) => {
  const ctx = setup(t);
  process.env.FAKE_SESSION_ID = SID;
  const { store } = ctx;
  assert.equal(store.projects.length, 2);
  assert.equal(store.projects[0].id, ctx.idA);
  assert.equal(store.selection.kind, 'newTask');
  assert.equal(store.selection.projectId, ctx.idA);
  const s = store.sessionFor(store.selection);
  assert.ok(s);
  store.sendActive('hello', []);
  await waitFor(() => store.selection.kind === 'session', 8000, 'selection becomes session');
  assert.equal(store.selection.id, SID);
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'assistant' && i.text === 'Done.'), 8000, 'turn end');
  const state = store.serializeState();
  assert.ok(state.projects[0].id === GENERAL_ID);
  assert.equal(state.selectionKey, `s:${ctx.idA}:${SID}`);
  assert.equal(state.prefs.effort, 'natural');
  assert.equal(state.activeProviderId, 'TESTPROV');
  const sess = store.activeSessionState();
  assert.equal(sess.key, `s:${ctx.idA}:${SID}`);
  assert.equal(sess.state.sessionID, SID);
  assert.ok(sess.state.items.length >= 2);
});

test('store: missing API key adds a note instead of spawning', async (t) => {
  const ctx = setup(t, { providerNeedsKey: true });
  ctx.store.sendActive('hi', []);
  const s = ctx.store.sessionFor(ctx.store.selection);
  assert.ok(s.items.some((i) => i.type === 'note' && i.text.includes('No API key for TestProvider')));
  assert.equal(s.running, false);
  await ctx.store.saveKey('TESTPROV', ' abc123 ');
  assert.equal(ctx.keyStore.readKey('test-key'), 'abc123');
  assert.equal(ctx.store.providerHasKey('TESTPROV'), true);
});

test('store: projects add, rename, reorder, remove and blocked folders', async (t) => {
  const ctx = setup(t);
  const { store } = ctx;
  assert.equal(store.addProjectPath(ctx.projA), null); // duplicate
  assert.ok(store.addProjectPath(ctx.home).includes('General'));
  const blocked = path.join(ctx.home, 'secret');
  fs.mkdirSync(blocked, { recursive: true });
  fs.writeFileSync(path.join(ctx.configDir, 'blocked-paths.txt'), blocked + '\n');
  assert.ok(store.addProjectPath(blocked).includes('blocked'));
  const projC = path.join(ctx.home, 'work', 'gamma');
  fs.mkdirSync(projC, { recursive: true });
  assert.equal(store.addProjectPath(projC), null);
  assert.equal(store.projects.length, 3);
  const c = store.projects.find((p) => p.path === projC);
  assert.equal(store.selection.projectId, c.id);
  assert.equal(store.selection.kind, 'newTask');
  store.renameProject(c.id, 'Gamma');
  assert.equal(store.project(c.id).name, 'Gamma');
  store.renameProject(c.id, '   ');
  assert.equal(store.project(c.id).name, 'Gamma');
  // Reorder: drop gamma onto General moves it to the top; a project dragged down lands behind the row,
  // so that the last place can be reached.
  assert.equal(store.drop([`project:${c.id}`], GENERAL_ID), true);
  assert.equal(store.projects[0].id, c.id);
  assert.equal(store.drop([`project:${ctx.idA}`], ctx.idB), true);
  assert.equal(store.projects.findIndex((p) => p.id === ctx.idA), 2);
  assert.equal(store.drop([`project:${ctx.idA}`], ctx.idB), true);
  assert.equal(store.projects.findIndex((p) => p.id === ctx.idA), 1);
  // Blocked destination refuses a move.
  const fileA = path.join(ctx.home, '.claude-ds', 'projects', 'x.jsonl');
  fs.mkdirSync(path.dirname(fileA), { recursive: true });
  fs.writeFileSync(fileA, JSON.stringify({ type: 'user', message: { content: 'hi' } }));
  const info = { id: 's1', title: 'hi', date: Date.now(), file: fileA, size: 10, fromClaude: false };
  fs.writeFileSync(path.join(ctx.configDir, 'blocked-paths.txt'), ctx.projB + '\n');
  assert.ok(store.move(info, ctx.idA, ctx.idB).includes('blocked'));
  // Remove project switches to General and keeps the folder.
  store.removeProject(c.id);
  assert.equal(store.projects.some((p) => p.id === c.id), false);
  assert.equal(store.selection.projectId, GENERAL_ID);
  assert.equal(fs.existsSync(projC), true);
});

test('store: moving a saved conversation moves its transcript file', async (t) => {
  const ctx = setup(t);
  const { store } = ctx;
  const dirA = store.sessionIndex.folderFor(ctx.projA);
  fs.mkdirSync(dirA, { recursive: true });
  const fileA = path.join(dirA, 's1.jsonl');
  fs.writeFileSync(fileA, JSON.stringify({ type: 'user', message: { content: 'move me' } }));
  store.refresh(ctx.idA);
  const info = store.sessionLists[ctx.idA][0];
  assert.equal(info.title, 'move me');
  assert.equal(store.drop([`session:${ctx.idA}|b|s1`], ctx.idB), true);
  const dst = path.join(store.sessionIndex.folderFor(ctx.projB), 's1.jsonl');
  assert.equal(fs.existsSync(dst), true);
  assert.equal(fs.existsSync(fileA), false);
  assert.equal(store.selection.kind, 'session');
  assert.equal(store.selection.projectId, ctx.idB);
  // Delete goes through trash and clears the list.
  await store.deleteSession(store.sessionLists[ctx.idB][0], ctx.idB);
  assert.equal(ctx.trashed.includes(dst), true);
  assert.equal(store.selection.kind, 'newTask');
  assert.equal((store.sessionLists[ctx.idB] || []).length, 0);
});

test('store: bypass mode needs the setting and is cleared when the setting is turned off', (t) => {
  const ctx = setup(t);
  const { store } = ctx;
  store.setMode('bypassPermissions');
  assert.equal(store.modeRaw, 'backroom-auto');
  store.setPref('allowBypass', true);
  store.setMode('bypassPermissions');
  assert.equal(store.modeRaw, 'bypassPermissions');
  store.setPref('allowBypass', false);
  assert.equal(store.modeRaw, 'backroom-auto');
  store.setMode('nonsense-mode');
  assert.equal(store.modeRaw, 'backroom-auto');
});

test('store: continueFresh opens a new session with the hand-off note in the draft', async (t) => {
  const fetchImpl = async (url) => {
    if (String(url).includes('/user/balance')) return { status: 200, json: async () => ({ balance_infos: [] }) };
    return { status: 200, json: async () => ({ content: [{ text: '- Goal: finish\n- Next: tests' }] }) };
  };
  const ctx = setup(t, { fetchImpl });
  const { store } = ctx;
  const dir = store.sessionIndex.folderFor(ctx.projA);
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'old.jsonl');
  fs.writeFileSync(
    file,
    [JSON.stringify({ type: 'user', message: { content: 'long task' } }), JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'progress' }] } })].join('\n')
  );
  store.refresh(ctx.idA);
  store.expand = null;
  const sel = { kind: 'session', projectId: ctx.idA, id: 'old' };
  store.selection = sel;
  const s = store.sessionFor(sel);
  assert.equal(s.sessionID, 'old');
  let lastSessionEvent = null;
  store.on('session', (e) => {
    lastSessionEvent = e;
  });
  const ok = await store.continueFresh(s, store.project(ctx.idA));
  assert.equal(ok, true);
  assert.equal(store.selection.kind, 'newTask');
  assert.equal(store.selection.projectId, ctx.idA);
  assert.ok(lastSessionEvent && lastSessionEvent.state);
  assert.ok(lastSessionEvent.state.draft.startsWith('Continuing from'));
  assert.ok(lastSessionEvent.state.draft.includes('- Goal: finish'));
});

test('store: providers, keys and DeepSeek balance', async (t) => {
  const requests = [];
  const fetchImpl = async (url, opts) => {
    requests.push({ url, opts });
    return {
      status: 200,
      json: async () => ({ balance_infos: [{ currency: 'CNY', total_balance: '12.50' }] }),
    };
  };
  const ctx = setup(t, { providerNeedsKey: true, fetchImpl });
  const { store } = ctx;
  assert.equal(store.updateProvider({ ...store.providers[0], name: 'Renamed', mainPrice: { cacheHit: '0.1', input: 'x', output: 3 } }), undefined);
  assert.equal(store.providers[0].name, 'Renamed');
  assert.equal(store.providers[0].mainPrice.input, 0);
  assert.equal(store.providers[0].mainPrice.output, 3);
  const id = store.addProvider('custom');
  assert.ok(store.providers.some((p) => p.id === id));
  store.removeProvider(id);
  store.useProvider('TESTPROV');
  await store.saveKey('TESTPROV', 'secret-key');
  await store.refreshBalance();
  assert.equal(requests.at(-1).url, 'https://api.deepseek.com/user/balance');
  assert.equal(requests.at(-1).opts.headers.Authorization, 'Bearer secret-key');
  assert.deepEqual(store.balances.TESTPROV, { text: '¥12.50', cny: 12.5 });
  // Provider edits persist.
  store.updateProvider({ ...store.providers[0], fastModel: 'changed-fast' });
  const onDisk = JSON.parse(fs.readFileSync(path.join(ctx.configDir, 'backroom-providers.json'), 'utf8'));
  assert.equal(onDisk[0].fastModel, 'changed-fast');
});

test('store: titles are summarized and rename updates the list', async (t) => {
  const fetchImpl = async (url) => {
    if (String(url).includes('/user/balance')) return { status: 200, json: async () => ({ balance_infos: [] }) };
    return { status: 200, json: async () => ({ content: [{ text: '  "Fix build"  ' }] }) };
  };
  const ctx = setup(t, { fetchImpl });
  const { store } = ctx;
  const dirA = store.sessionIndex.folderFor(ctx.projA);
  fs.mkdirSync(dirA, { recursive: true });
  const file = path.join(dirA, 't1.jsonl');
  fs.writeFileSync(
    file,
    [
      JSON.stringify({ type: 'user', message: { content: 'fix the build please' } }),
      JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'sure' }] } }),
    ].join('\n')
  );
  store.refresh(ctx.idA);
  const info = store.sessionLists[ctx.idA][0];
  store.summarizeTitle(info, ctx.idA);
  assert.equal(store.titling.has(info.id), true);
  await waitFor(() => !store.titling.has(info.id), 5000, 'title done');
  assert.equal(store.sessionIndex.names()[info.id], 'Fix build');
  assert.equal(store.sessionLists[ctx.idA][0].title, 'Fix build');
  store.rename(info, ctx.idA, 'My Title');
  assert.equal(store.sessionIndex.names()[info.id], 'My Title');
  store.rename(info, ctx.idA, ' ');
  assert.equal(store.sessionIndex.names()[info.id], undefined);
});

test('store: messages sent while busy are queued, removable and resumable', async (t) => {
  const ctx = setup(t);
  const { store } = ctx;
  store.sendActive('first SLOW', []);
  const s = store.sessionFor(store.selection);
  await waitFor(() => s.busy, 4000, 'busy');
  store.sendActive('second', []);
  store.sendActive('third', []);
  assert.equal(s.queue.length, 2);
  assert.equal(store.activeSessionState().state.queue.length, 2);
  store.removeQueuedActive(s.queue[0].id);
  assert.equal(s.queue.length, 1);
  await waitFor(() => !s.busy && s.queue.length === 0, 8000, 'queued turn done');
  assert.deepEqual(
    s.items.filter((i) => i.type === 'user').map((i) => i.text),
    ['first SLOW', 'third']
  );
  store.sendActive('SLOW ERROR_RESULT', []);
  await waitFor(() => s.busy, 4000, 'busy again');
  store.sendActive('later', []);
  store.clearQueueActive();
  assert.equal(s.queue.length, 0);
  store.sendActive('later', []);
  await waitFor(() => !s.busy && s.queue.length === 1, 8000, 'error pauses queue');
  store.resumeQueueActive();
  await waitFor(() => !s.busy && s.queue.length === 0, 8000, 'queue resumed');
  assert.ok(s.items.some((i) => i.type === 'user' && i.text === 'later'));
});

test('store: effort is per conversation; Settings keeps the default for new ones', async (t) => {
  const ctx = setup(t);
  const { store } = ctx;
  const s = store.sessionFor(store.selection);
  assert.equal(s.effort, store.effort);
  const before = store.effort;
  store.setEffort('steps');
  assert.equal(s.effort, 'steps');
  assert.equal(store.effort, before); // the default did not change
  s.sessionID = SID;
  store.setEffort('natural');
  store.setEffort('steps');
  assert.equal(ctx.store.sessionIndex.efforts()[SID], 'steps');
  // A fresh conversation starts from the default, not the last session's choice.
  store.setDefaultEffort('natural');
  assert.equal(store.effort, 'natural');
  const s2 = store.sessionFor({ kind: 'newTask', projectId: ctx.idA, token: 'another' });
  assert.equal(s2.effort, 'natural');
  assert.equal(s.effort, 'steps');
});

test('store: a list that cannot be read is kept, and a rested conversation stops its process', async (t) => {
  const ctx = setup(t);
  const file = path.join(ctx.configDir, 'backroom-projects.json');
  const { store } = ctx;
  process.env.FAKE_SESSION_ID = SID;
  store.newTask(ctx.idA);
  const s = store.sessionFor(store.selection);
  store.sendActive('hello', []);
  await waitFor(() => s.running && !s.busy && store.selection.kind === 'session', 8000, 'turn');
  assert.equal([...store.sessions.values()].filter((x) => x === s).length, 1, 'one row for one conversation');
  store.stopIdle(Date.now() + 1000);
  assert.equal(s.running, true, 'the one on screen stays');
  store.newTask(GENERAL_ID);
  store.stopIdle(Date.now() - 60000);
  assert.equal(s.running, true, 'used a moment ago');
  store.stopIdle(Date.now() + 1000);
  assert.equal(s.running, false);
  assert.equal(s.sessionID, SID, 'the next message goes on there');
  fs.writeFileSync(file, '[{"id": "x"');
  const again = new AppStore({ paths: ctx.paths, prefs: ctx.prefs, keyStore: ctx.keyStore });
  t.after(() => again.destroy());
  assert.equal(again.projects.length, 0);
  const kept = fs.readdirSync(ctx.configDir).find((f) => f.startsWith('backroom-projects.json.unreadable-'));
  assert.equal(fs.readFileSync(path.join(ctx.configDir, kept), 'utf8'), '[{"id": "x"');
});

test('providers: small calls are charged from the usage in the answer', async (t) => {
  const usage = { input_tokens: 1_000_000, cache_read_input_tokens: 0, output_tokens: 0 };
  const ctx = setup(t, { fetchImpl: async () => ({ status: 200, json: async () => ({ usage, content: [{ text: 'low' }] }) }) });
  await providers.judgeDepth('Please find out why the build fails', ctx.store.activeProvider, ctx.keyStore, { fetchImpl: ctx.store.fetchImpl, usageLog: ctx.store.usageLog });
  assert.deepEqual(Object.values(JSON.parse(fs.readFileSync(ctx.store.usageLog.file, 'utf8'))), [2]);
});
