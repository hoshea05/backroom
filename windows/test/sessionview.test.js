'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { SessionView } = require('../src/sessionview');
const { ClaudeSession } = require('../src/session');
const { AppStore } = require('../src/store');
const { Prefs } = require('../src/prefs');
const { createPaths } = require('../src/paths');
const { hostAllowed } = require('../src/host');
const { readJson, writeJson } = require('../src/jsonfile');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-view-'));
const snap = (key, items, extra = {}) => ({ key, state: { busy: true, ...extra, items } });

// What the window does with the messages (renderer/app.js onSessionUpdate).
function apply(held, msg) {
  if (msg.itemsFrom === undefined) return msg;
  assert.equal(held.key, msg.key);
  return { key: msg.key, state: { ...msg.state, items: held.state.items.slice(0, msg.itemsFrom).concat(msg.items) } };
}

test('session view: full snapshot first, then only the changed tail', async () => {
  const sent = [];
  const view = new SessionView({ send: (m) => sent.push(m), minMs: 5 });
  const items = [{ id: 'a' }, { id: 'b' }, { id: 'c', text: 'x' }];
  view.push(snap('k', items));
  assert.equal(sent[0].itemsFrom, undefined);
  let held = { key: 'k', state: { ...sent[0].state, items: items.slice() } };
  await sleep(10);
  items[2] = { id: 'c', text: 'xy' };
  items.push({ id: 'd' });
  view.push(snap('k', items, { busy: false }));
  assert.equal(sent[1].itemsFrom, 2);
  assert.deepEqual(sent[1].items, [{ id: 'c', text: 'xy' }, { id: 'd' }]);
  assert.equal('items' in sent[1].state, false);
  held = apply(held, sent[1]);
  assert.deepEqual(held.state, { busy: false, items });
  await sleep(10);
  items.splice(1, 1); // a provisional block removed from the middle
  view.push(snap('k', items));
  held = apply(held, sent[2]);
  assert.deepEqual(held.state.items, items);
  view.resend();
  assert.equal(sent[3].itemsFrom, undefined);
});

test('session view: fast updates are merged, another conversation shows at once', async () => {
  const sent = [];
  const view = new SessionView({ send: (m) => sent.push(m), minMs: 30 });
  const items = [];
  for (let i = 0; i < 20; i++) {
    items.push({ id: String(i) });
    view.push(snap('k', items));
  }
  assert.equal(sent.length, 1);
  await sleep(60);
  assert.equal(sent.length, 2);
  assert.equal(sent[1].items.length, 19);
  view.push(snap('other', [{ id: 'z' }]));
  assert.equal(sent.length, 3);
  assert.equal(sent[2].itemsFrom, undefined);
  view.push({ key: null, state: null });
  assert.deepEqual(sent[3], { key: null, state: null });
  view.stop();
});

function makeSession(judge) {
  const home = tmp();
  const s = new ClaudeSession({
    project: { id: 'P', name: 'p', path: home },
    paths: createPaths({ home }),
    prefs: new Prefs(path.join(home, 'prefs.json')),
    deps: { fetchImpl: judge },
  });
  s.provider = { mainModel: 'm', baseURL: 'http://x', keychainService: '' };
  s.writes = [];
  s.write = (o) => s.writes.push(o);
  return s;
}
const ask = (id, tool = 'Bash') => ({ type: 'control_request', request_id: id, request: { subtype: 'can_use_tool', tool_name: tool, input: { command: 'x' } } });

test('session: a cancelled or stopped turn leaves no approval behind', async () => {
  const s = makeSession();
  s.mode = 'plan';
  s.busy = true;
  s.handle(ask('r1'));
  s.handle(ask('r2'));
  s.handle({ type: 'control_cancel_request', request_id: 'r1' });
  assert.deepEqual(s.pending.map((p) => p.id), ['r2']);
  s.interrupt();
  s.handle({ type: 'result', subtype: 'error_during_execution' });
  assert.equal(s.pending.length, 0);
  s.interrupt(); // idle: must not make the next turn look stopped
  assert.equal(s.interrupted, false);
});

test('session: an Auto check that ends after the process is gone is dropped', async () => {
  let reply;
  const s = makeSession(() => new Promise((r) => (reply = r)));
  s.handle(ask('late'));
  await sleep(5);
  s.compacting = true;
  s.endRun();
  reply({ status: 200, json: async () => ({ content: [{ text: '{"decision":"ask","reason":"r"}' }] }) });
  await sleep(10);
  assert.equal(s.pending.length, 0);
  assert.equal(s.writes.length, 0);
  assert.equal(s.compacting, false);
});

test('session: lines split across chunks are joined', () => {
  const s = makeSession();
  const got = [];
  s.handle = (o) => got.push(o);
  const bytes = Buffer.from('{"a":"é中"}\n{"b":2}\n{"c"');
  for (const b of bytes) s.consume(Buffer.from([b]));
  s.consume(':3}\n');
  assert.deepEqual(got, [{ a: 'é中' }, { b: 2 }, { c: 3 }]);
});

test('store: turning bypass off reaches background conversations too', () => {
  const home = tmp();
  const store = new AppStore({
    paths: createPaths({ home }),
    prefs: new Prefs(path.join(home, 'prefs.json'), { allowBypass: true, permMode: 'bypassPermissions' }),
    keyStore: { hasKey: () => true, readKey: () => 'k' },
  });
  const background = store.sessionFor(store.selection);
  store.newTask(store.general.id);
  const active = store.sessionFor(store.selection);
  assert.equal(background.mode, 'bypassPermissions');
  store.setPref('allowBypass', false);
  assert.equal(background.mode, 'backroom-auto');
  assert.equal(active.mode, 'backroom-auto');
  store.destroy();
});

test('host: only IPs and tailnet names are served', () => {
  for (const ok of ['100.64.0.1:47810', '127.0.0.1:5', 'localhost:1', 'my-mac:47810', 'mac.tail1234.ts.net:47810']) assert.equal(hostAllowed(ok), true, ok);
  for (const bad of ['evil.example:47810', 'x.ts.net.evil.com', '100.64.0.1.evil.com', '', undefined]) assert.equal(hostAllowed(bad), false, String(bad));
});

test('json files: replaced in one step, broken ones fall back', () => {
  const dir = tmp();
  const file = path.join(dir, 'sub', 'a.json');
  assert.equal(writeJson(file, { a: 1 }), true);
  assert.equal(writeJson(file, { a: 2 }), true);
  assert.deepEqual(readJson(file, {}), { a: 2 });
  assert.deepEqual(fs.readdirSync(path.dirname(file)), ['a.json']);
  fs.writeFileSync(file, '{"a":');
  assert.deepEqual(readJson(file, { d: 1 }), { d: 1 });
});
