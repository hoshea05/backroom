'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { EventEmitter } = require('events');

const tailscale = require('../src/tailscale');
const { createHost } = require('../src/host');
const { RemoteClient } = require('../src/remote');
const { TerminalManager, REMOTE_ALLOWED } = require('../src/terminals');

function tmpDir(prefix = 'backroom-remote-') {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

function waitFor(predicate, timeoutMs = 3000) {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const tick = () => {
      let ok = false;
      try {
        ok = predicate();
      } catch {}
      if (ok) return resolve();
      if (Date.now() - started > timeoutMs) return reject(new Error('waitFor timed out'));
      setTimeout(tick, 20);
    };
    tick();
  });
}

function fakeStore(initial = {}) {
  const store = new EventEmitter();
  store.state = { selectionKey: 'new:p:t', projects: [], ...initial };
  store.sess = { key: 'new:p:t', state: { items: [] } };
  store.sessions = new Map();
  store.serializeState = () => JSON.parse(JSON.stringify(store.state));
  store.activeSessionState = () => JSON.parse(JSON.stringify(store.sess));
  store.emitState = () => store.emit('state', store.serializeState());
  store.emitActiveSession = () => store.emit('session', store.activeSessionState());
  store.pushAll = () => {
    store.emitState();
    store.emitActiveSession();
  };
  return store;
}

function hostDispatch(handlers) {
  return (name, payload) => {
    if (!REMOTE_ALLOWED.has(name)) throw new Error('Action not allowed: ' + name);
    const fn = handlers[name];
    if (!fn) throw new Error('Unknown action: ' + name);
    return fn(payload);
  };
}

test('tailscale: parseStatus picks online peers and self IPv4', () => {
  const parsed = tailscale.parseStatus({
    Self: { HostName: 'R7', DNSName: 'r7.tail.ts.net.', OS: 'windows', TailscaleIPs: ['fd7a::1', '100.100.18.38'] },
    Peer: {
      'nodekey:a': { HostName: 'mac', DNSName: 'mac.tail.ts.net.', OS: 'macOS', TailscaleIPs: ['100.105.193.107', 'fd7a::2'], Online: true },
      'nodekey:b': { HostName: 'off', OS: 'linux', TailscaleIPs: ['100.90.0.1'], Online: false },
      'nodekey:c': { HostName: 'bad', OS: 'linux', TailscaleIPs: [], Online: true },
    },
  });
  assert.equal(parsed.self.ip, '100.100.18.38');
  assert.equal(parsed.self.name, 'R7');
  assert.equal(parsed.peers.length, 2);
  assert.deepEqual(parsed.peers[0], { id: '100.105.193.107', name: 'mac', dnsName: 'mac.tail.ts.net', os: 'macOS', ip: '100.105.193.107', online: true });
  assert.equal(tailscale.parseStatus(null), null);
  assert.equal(tailscale.parseStatus({}), null);
});

test('host + remote client: ping, snapshot, live events, rpc and uploads', async () => {
  const uploads = tmpDir();
  const store = fakeStore({ hello: 1 });
  const received = {};
  const handlers = {
    setEffort: (v) => {
      store.state.effort = v;
      store.emitState();
      return 'ok:' + v;
    },
    send: (p) => {
      received.send = p;
      return null;
    },
    select: (sel) => {
      store.state.selectionKey = 's:' + sel.id;
      store.emitState();
      store.sess = { key: store.state.selectionKey, state: { items: [{ type: 'note', text: sel.id }] } };
      store.emitActiveSession();
    },
  };
  const host = createHost({
    store,
    dispatch: hostDispatch(handlers),
    bindAddress: '127.0.0.1',
    port: 0,
    info: { name: 'host-pc', os: 'win32', version: '0.2.3', running: () => 2, usage: () => ({ '2026-12-18': 1.5 }) },
    uploadDir: uploads,
    heartbeatMs: 50,
  });
  const bound = await host.start();
  assert.ok(bound.port > 0);
  const base = `http://127.0.0.1:${bound.port}`;

  const ping = await (await fetch(base + '/ping')).json();
  assert.deepEqual(ping, { app: 'backroom', version: '0.2.3', name: 'host-pc', os: 'win32', running: 2, usage: { '2026-12-18': 1.5 } });

  const client = new RemoteClient({ id: '127.0.0.1', ip: '127.0.0.1', port: bound.port, name: 'host-pc', retryMs: 100 });
  const states = [];
  const sessions = [];
  client.on('state', (s) => states.push(s));
  client.on('session', (s) => sessions.push(s));
  client.start();
  try {
    await client.waitOnline(2000);
    await waitFor(() => sessions.length >= 1);
    assert.equal(client.lastState.hello, 1);
    assert.equal(client.status, 'online');
    assert.equal(sessions[0].key, 'new:p:t');

    // Live state push from the host reaches the client.
    assert.equal(await client.rpc('setEffort', 'quick'), 'ok:quick');
    await waitFor(() => client.lastState.effort === 'quick');
    assert.ok(states.some((s) => s.effort === 'quick'));

    // Bursts of session changes are coalesced on the way out (streaming emits many per second).
    const beforeBurst = states.length;
    for (let i = 0; i < 30; i++) {
      store.state.burst = i;
      store.emitState();
    }
    await waitFor(() => client.lastState.burst === 29);
    await new Promise((r) => setTimeout(r, 120));
    assert.ok(states.length - beforeBurst < 10, 'burst was coalesced, got ' + (states.length - beforeBurst));

    // Live session push.
    await client.rpc('select', { id: 'abc' });
    await waitFor(() => client.lastSession && client.lastSession.key === 's:abc');
    assert.equal(sessions[sessions.length - 1].state.items[0].text, 'abc');

    // Uploaded attachment is written to a real file on the host.
    const b64 = Buffer.from('attachment body').toString('base64');
    await client.rpc('send', { text: 'hi', attachments: [{ name: 'notes.txt', isImage: false, upload: b64 }] });
    assert.ok(received.send.attachments[0].path);
    assert.equal(received.send.attachments[0].upload, undefined);
    assert.equal(fs.readFileSync(received.send.attachments[0].path, 'utf8'), 'attachment body');
    assert.ok(received.send.attachments[0].path.startsWith(uploads));

    // Actions outside the allow list are refused by the host.
    await assert.rejects(() => client.rpc('pickFiles', {}), /not allowed/i);

    // Cross-origin browser posts (Origin header) and non-JSON bodies are refused.
    const withOrigin = await fetch(base + '/rpc', {
      method: 'POST',
      headers: { Origin: 'http://evil.example', 'Content-Type': 'text/plain' },
      body: JSON.stringify({ name: 'setEffort', payload: 'quick' }),
    });
    assert.equal(withOrigin.status, 403);
    const plainBody = await fetch(base + '/rpc', {
      method: 'POST',
      headers: { 'Content-Type': 'text/plain' },
      body: JSON.stringify({ name: 'setEffort', payload: 'quick' }),
    });
    assert.equal(plainBody.status, 415);

    // A dropped connection is reported and the client reconnects when the host returns.
    await host.close();
    await waitFor(() => client.status !== 'online', 2000);
  } finally {
    client.stop();
    await host.close();
  }
});

test('terminals: list, confirm when local tasks run, switch, proxy actions, switch back', async () => {
  const remoteStore = fakeStore({ machine: 'remote', effort: 'standard' });
  const remoteCalls = [];
  const remoteHandlers = {
    select: (sel) => {
      remoteCalls.push(['select', sel]);
      remoteStore.state.selectionKey = 's:' + sel.id;
      remoteStore.emitState();
      remoteStore.sess = { key: remoteStore.state.selectionKey, state: { items: [{ type: 'note', text: 'remote ' + sel.id }] } };
      remoteStore.emitActiveSession();
    },
    send: (p) => {
      remoteCalls.push(['send', p]);
      return null;
    },
  };
  const host = createHost({
    store: remoteStore,
    dispatch: hostDispatch(remoteHandlers),
    bindAddress: '127.0.0.1',
    port: 0,
    info: { name: 'mac', os: 'darwin', version: '0.2.3', running: () => 0 },
    uploadDir: tmpDir(),
  });
  const bound = await host.start();

  const localStore = fakeStore({ machine: 'local', effort: 'standard' });
  const localCalls = [];
  const localHandlers = {
    select: (sel) => {
      localCalls.push(['select', sel]);
      localStore.state.selectionKey = 's:' + sel.id;
      localStore.emitState();
    },
  };
  const fakeTs = {
    getStatus: async () => ({
      self: { ip: '100.64.0.1', name: 'r7' },
      peers: [
        { id: '127.0.0.1', ip: '127.0.0.1', name: 'mac', os: 'macOS', online: true },
        { id: '100.64.0.9', ip: '100.64.0.9', name: 'sleepy', os: 'linux', online: false },
      ],
      error: null,
    }),
  };
  const manager = new TerminalManager({
    store: localStore,
    handlers: localHandlers,
    info: { name: 'r7', os: 'win32' },
    port: bound.port,
    tailscale: fakeTs,
    pollMs: 0,
    connectTimeoutMs: 2000,
  });
  const states = [];
  const sessions = [];
  manager.on('state', (s) => states.push(s));
  manager.on('session', (s) => sessions.push(s));
  localStore.on('state', (s) => manager.onLocalState(s));
  localStore.on('session', (s) => manager.onLocalSession(s));

  try {
    const list = await manager.listTerminals();
    assert.equal(list.length, 2);
    assert.equal(list[0].id, 'local');
    assert.equal(list[0].self, true);
    assert.equal(list[1].name, 'mac');
    assert.equal(list[1].available, true);
    assert.equal(list[1].os, 'macOS');

    // Local mode routes actions to the local handlers and decorates state.
    localStore.pushAll();
    await manager.action('select', { id: 'one' });
    assert.deepEqual(localCalls, [['select', { id: 'one' }]]);
    assert.equal(states[states.length - 1].terminals.active, 'local');

    // A busy local task asks for confirmation first.
    localStore.sessions.set('s:p:one', { busy: true });
    const confirm = await manager.switch({ id: '127.0.0.1' });
    assert.equal(confirm.needsConfirm, true);
    assert.equal(confirm.running, 1);
    assert.equal(manager.activeId, 'local');
    assert.equal(remoteCalls.length, 0);

    // Forced switch shows the remote machine's data and marks the terminal remote.
    const res = await manager.switch({ id: '127.0.0.1', force: true });
    assert.equal(res.switched, true);
    assert.equal(manager.activeId, '127.0.0.1');
    await waitFor(() => states.length && states[states.length - 1].terminals.remote);
    const last = states[states.length - 1];
    assert.equal(last.machine, 'remote');
    assert.equal(last.terminals.active, '127.0.0.1');
    assert.equal(last.terminals.remote.status, 'online');
    assert.equal(sessions[sessions.length - 1].key, 'new:p:t');

    // Local events are not shown while the remote terminal is selected.
    const before = states.length;
    localStore.emitState();
    assert.equal(states.length, before);

    // Actions are proxied to the remote host.
    await manager.action('select', { id: 'two' });
    assert.deepEqual(remoteCalls, [['select', { id: 'two' }]]);
    await waitFor(() => sessions[sessions.length - 1].key === 's:two');
    assert.equal(sessions[sessions.length - 1].state.items[0].text, 'remote two');

    // Local-only actions are refused for a remote terminal.
    await assert.rejects(() => manager.action('copyText', 'x'), /not available/i);

    // File attachments from this PC are uploaded when sent to the remote terminal.
    const f = path.join(tmpDir(), 'doc.txt');
    fs.writeFileSync(f, 'hello remote');
    await manager.action('send', { text: 'read this', attachments: [{ name: 'doc.txt', isImage: false, path: f }] });
    const sent = remoteCalls.find((c) => c[0] === 'send')[1];
    assert.ok(sent.attachments[0].path.startsWith(os.tmpdir()));
    assert.equal(fs.readFileSync(sent.attachments[0].path, 'utf8'), 'hello remote');

    // Files that cannot be uploaded are reported instead of leaking a local path to the host.
    await assert.rejects(
      () => manager.action('send', { text: 'x', attachments: [{ name: 'gone.txt', isImage: false, path: path.join(tmpDir(), 'missing.txt') }] }),
      /not on this PC/
    );
    await assert.rejects(
      () => manager.action('send', { text: 'x', attachments: [{ name: 'dir', isImage: false, path: tmpDir() }] }),
      /only files/
    );

    // Switching back restores local data and routing.
    const back = await manager.switch({ id: 'local' });
    assert.equal(back.switched, true);
    assert.equal(manager.activeId, 'local');
    const localState = states[states.length - 1];
    assert.equal(localState.machine, 'local');
    assert.equal(localState.terminals.active, 'local');
    assert.equal(localState.terminals.remote, null);
  } finally {
    manager.stop();
    await host.close();
  }
});

test('terminals: unreachable host and missing host errors are reported', async () => {
  const localStore = fakeStore();
  const fakeTs = {
    getStatus: async () => ({
      self: { ip: '100.64.0.1', name: 'r7' },
      peers: [{ id: '100.64.0.50', ip: '100.64.0.50', name: 'ghost', os: 'linux', online: true }],
      error: null,
    }),
  };
  const manager = new TerminalManager({
    store: localStore,
    handlers: {},
    info: { name: 'r7', os: 'win32' },
    port: 47810,
    tailscale: fakeTs,
    pollMs: 0,
    connectTimeoutMs: 300,
    fetchImpl: async () => {
      throw new Error('fetch failed');
    },
  });
  const list = await manager.listTerminals();
  assert.equal(list[1].available, false);
  await assert.rejects(() => manager.switch({ id: '100.64.0.50' }), /open Backroom there/i);
  await assert.rejects(() => manager.switch({ id: 'nope' }), /not on Tailscale/i);
});

test('usage: daily spend is shared across terminals (ping, state and push)', async () => {
  const { UsageLog } = require('../src/usage');
  const now = new Date();
  const todayKey = localDayKey(now);
  const remoteUsage = new UsageLog(tmpDir());
  remoteUsage.add(3, now);
  const pushed = [];
  const remoteStore = fakeStore({ machine: 'remote' });
  remoteStore.usageLog = remoteUsage;
  remoteStore.serializeState = () => ({ ...remoteStore.state, usage: remoteUsage.days(), pace: remoteUsage.combinedPace() });
  const host = createHost({
    store: remoteStore,
    dispatch: async (name, payload) => {
      if (name === 'shareUsage') {
        pushed.push(payload);
        if (remoteUsage.mergePeer(payload.id, payload.days)) remoteStore.emitState();
        return null;
      }
      if (!REMOTE_ALLOWED.has(name)) throw new Error('Action not allowed: ' + name);
      return null;
    },
    bindAddress: '127.0.0.1',
    port: 0,
    info: { name: 'mac', os: 'darwin', version: '0.2.3', running: () => 0, usage: () => remoteUsage.days() },
    uploadDir: tmpDir(),
  });
  const bound = await host.start();

  const localUsage = new UsageLog(tmpDir());
  localUsage.add(1, now);
  const localStore = fakeStore({ machine: 'local' });
  localStore.usageLog = localUsage;
  const fakeTs = {
    getStatus: async () => ({
      self: { ip: '100.64.0.1', name: 'r7' },
      peers: [{ id: '127.0.0.1', ip: '127.0.0.1', name: 'mac', os: 'macOS', online: true }],
      error: null,
    }),
  };
  const manager = new TerminalManager({
    store: localStore,
    handlers: {},
    info: { name: 'r7', os: 'win32' },
    port: bound.port,
    tailscale: fakeTs,
    pollMs: 0,
    connectTimeoutMs: 2000,
  });
  const states = [];
  manager.on('state', (s) => states.push(s));
  localStore.on('state', (s) => manager.onLocalState(s));
  try {
    // The ping poll learns the peer's raw daily spend; the shared pace sums both machines.
    await manager.listTerminals();
    assert.deepEqual(localUsage.combinedDays(), { [todayKey]: 4 });
    // Viewing the remote terminal merges its usable state and advertises the combined pace.
    await manager.switch({ id: '127.0.0.1', force: true });
    const shown = states[states.length - 1];
    const expectedPace = localUsage.combinedPace();
    assert.equal(shown.pace.days, expectedPace.days);
    assert.ok(Math.abs(shown.pace.perDay - expectedPace.perDay) < 1e-3);
    // This PC pushes its own raw daily spend, so the remote host's pace includes it too.
    assert.equal(pushed.length, 1);
    assert.equal(pushed[0].id, '100.64.0.1');
    assert.deepEqual(pushed[0].days, { [todayKey]: 1 });
    assert.deepEqual(remoteUsage.combinedDays(), { [todayKey]: 4 });
  } finally {
    manager.stop();
    await host.close();
  }
});

function localDayKey(date) {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}
