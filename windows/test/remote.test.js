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
const { TerminalManager, countRunning, REMOTE_ALLOWED } = require('../src/terminals');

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
  // Yesterday: with spend from today only, there is no pace in the first hour of the day.
  const day = new Date();
  day.setDate(day.getDate() - 1);
  const key = localDayKey(day);
  const remoteUsage = new UsageLog(tmpDir());
  remoteUsage.add(3, day);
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
  localUsage.add(1, day);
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
    assert.deepEqual(localUsage.combinedDays(), { [key]: 4 });
    // Viewing the remote terminal merges its usable state and advertises the combined pace.
    await manager.switch({ id: '127.0.0.1', force: true });
    const shown = states[states.length - 1];
    const expectedPace = localUsage.combinedPace();
    assert.equal(shown.pace.days, expectedPace.days);
    assert.ok(Math.abs(shown.pace.perDay - expectedPace.perDay) < 1e-3);
    // This PC pushes its own raw daily spend, so the remote host's pace includes it too.
    assert.equal(pushed.length, 1);
    assert.equal(pushed[0].id, '100.64.0.1');
    assert.deepEqual(pushed[0].days, { [key]: 1 });
    assert.deepEqual(remoteUsage.combinedDays(), { [key]: 4 });
  } finally {
    manager.stop();
    await host.close();
  }
});

// --- Incremental session snapshots (GET /events?patch=1) ---

function sseReader(response) {
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buf = '';
  const queue = [];
  let pending = null;
  let closed = false;
  (async () => {
    try {
      for (;;) {
        const { value, done } = await reader.read();
        if (done) break;
        buf += decoder.decode(value, { stream: true });
        let idx;
        while ((idx = buf.search(/\r?\n\r?\n/)) >= 0) {
          const sep = buf.slice(idx).match(/^\r?\n\r?\n/)[0];
          const block = buf.slice(0, idx);
          buf = buf.slice(idx + sep.length);
          let event = 'message';
          const dataLines = [];
          for (const raw of block.split(/\r?\n/)) {
            if (!raw || raw.startsWith(':')) continue;
            const i = raw.indexOf(':');
            const field = i < 0 ? raw : raw.slice(0, i);
            let v = i < 0 ? '' : raw.slice(i + 1);
            if (v.startsWith(' ')) v = v.slice(1);
            if (field === 'event') event = v;
            else if (field === 'data') dataLines.push(v);
          }
          if (!dataLines.length) continue;
          const item = { event, data: JSON.parse(dataLines.join('\n')) };
          if (pending) {
            const p = pending;
            pending = null;
            p.resolve(item);
          } else {
            queue.push(item);
          }
        }
      }
    } catch {}
    closed = true;
    if (pending) {
      const p = pending;
      pending = null;
      p.reject(new Error('stream closed'));
    }
  })();
  return {
    next(timeoutMs = 1000) {
      if (queue.length) return Promise.resolve(queue.shift());
      if (closed) return Promise.reject(new Error('stream closed'));
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          if (pending) pending = null;
          reject(new Error('timeout waiting for event'));
        }, timeoutMs);
        pending = {
          resolve: (v) => {
            clearTimeout(timer);
            resolve(v);
          },
          reject: (e) => {
            clearTimeout(timer);
            reject(e);
          },
        };
      });
    },
    async nextNothing(ms = 120) {
      const got = await this.next(ms).catch(() => null);
      if (got) throw new Error('unexpected event: ' + JSON.stringify(got));
    },
    cancel() {
      try {
        Promise.resolve(reader.cancel()).catch(() => {});
      } catch {}
    },
  };
}

test('host patches: same-session changes send only the tail, unchanged sends nothing, key change and resync send full', async () => {
  const store = fakeStore();
  const item = (text) => ({ type: 'note', text });
  store.state.selectionKey = 'new:p:t';
  store.sess = { key: 'new:p:t', state: { items: [item('a'), item('b')], draft: '' } };
  let host;
  const handlers = {
    resyncSession: () => {
      host.resync();
      return null;
    },
  };
  host = createHost({
    store,
    dispatch: hostDispatch(handlers),
    bindAddress: '127.0.0.1',
    port: 0,
    info: { name: 'host-pc', os: 'win32', version: '0.3.0' },
    uploadDir: tmpDir(),
    pushMs: 10,
    heartbeatMs: 60000,
  });
  const bound = await host.start();
  const base = `http://127.0.0.1:${bound.port}`;
  const ctl = new AbortController();
  const res = await fetch(base + '/events?patch=1', { signal: ctl.signal });
  const stream = sseReader(res);
  const legacyRes = await fetch(base + '/events', { signal: ctl.signal });
  const legacy = sseReader(legacyRes);
  try {
    // First push: full snapshot, with the state event before it.
    const firstState = await stream.next();
    assert.equal(firstState.event, 'state');
    assert.equal(firstState.data.selectionKey, 'new:p:t');
    const first = await stream.next();
    assert.equal(first.event, 'session');
    assert.equal(first.data.key, 'new:p:t');
    assert.equal(first.data.itemsFrom, undefined);
    assert.deepEqual(first.data.state.items.map((x) => x.text), ['a', 'b']);

    // The old client got the full snapshot too.
    await legacy.next();
    const legacyFirst = await legacy.next();
    assert.equal(legacyFirst.data.itemsFrom, undefined);
    assert.equal(legacyFirst.data.state.items.length, 2);

    // Appending an item sends only the metadata and the new tail from index 2.
    store.sess.state.items.push(item('c'));
    store.sess.state.draft = 'typing';
    store.emitActiveSession();
    const p1 = await stream.next();
    assert.equal(p1.event, 'session');
    assert.equal(p1.data.key, 'new:p:t');
    assert.equal(p1.data.itemsFrom, 2);
    assert.deepEqual(p1.data.items, [item('c')]);
    assert.equal(p1.data.state.items, undefined);
    assert.equal(p1.data.state.draft, 'typing');
    // The old client still receives a full snapshot.
    const legacy2 = await legacy.next();
    assert.equal(legacy2.data.itemsFrom, undefined);
    assert.deepEqual(legacy2.data.state.items.map((x) => x.text), ['a', 'b', 'c']);

    // Changing the last item patches from the first differing index.
    store.sess.state.items[2] = item('c2');
    store.emitActiveSession();
    const p2 = await stream.next();
    assert.equal(p2.data.itemsFrom, 2);
    assert.deepEqual(p2.data.items.map((x) => x.text), ['c2']);

    // Nothing changed: nothing is sent.
    store.emitActiveSession();
    await stream.nextNothing();

    // A different conversation is always sent in full.
    store.state.selectionKey = 's:other';
    store.sess = { key: 's:other', state: { items: [item('z')], draft: '' } };
    store.emitState();
    store.emitActiveSession();
    const st3 = await stream.next();
    assert.equal(st3.event, 'state');
    const full3 = await stream.next();
    assert.equal(full3.data.key, 's:other');
    assert.equal(full3.data.itemsFrom, undefined);
    assert.deepEqual(full3.data.state.items.map((x) => x.text), ['z']);

    // resyncSession resets baselines and pushes the current conversation in full.
    store.sess.state.draft = 'after resync';
    const rpc = await (await fetch(base + '/rpc', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: 'resyncSession', payload: null }),
    })).json();
    assert.equal(rpc.ok, true);
    const stR = await stream.next();
    assert.equal(stR.event, 'state');
    assert.equal(stR.data.selectionKey, 's:other');
    const re = await stream.next();
    assert.equal(re.event, 'session');
    assert.equal(re.data.key, 's:other');
    assert.equal(re.data.itemsFrom, undefined);
    assert.deepEqual(re.data.state.items.map((x) => x.text), ['z']);
    assert.equal(re.data.state.draft, 'after resync');

    // A queued push that was older than the resync is dropped, not sent after it.
    store.sess.state.draft = 'queued before resync';
    store.emitActiveSession();
    host.resync();
    const stQ = await stream.next();
    assert.equal(stQ.event, 'state');
    const q = await stream.next();
    assert.equal(q.event, 'session');
    assert.equal(q.data.itemsFrom, undefined);
    assert.equal(q.data.state.draft, 'queued before resync');
    await stream.nextNothing(150);

    // A session snapshot for a conversation that is no longer selected is dropped; the
    // state event for the new selection goes out without the stale snapshot.
    store.emit('session', { key: 's:stale', state: { items: [item('old')] } });
    store.state.selectionKey = 's:fresh';
    store.sess = { key: 's:fresh', state: { items: [item('fresh')], draft: '' } };
    store.emitState();
    const stF = await stream.next();
    assert.equal(stF.event, 'state');
    assert.equal(stF.data.selectionKey, 's:fresh');
    await stream.nextNothing(150);
    // The new conversation itself still arrives (in full, since its key changed).
    store.emitActiveSession();
    const fresh = await stream.next();
    assert.equal(fresh.event, 'session');
    assert.equal(fresh.data.key, 's:fresh');
    assert.equal(fresh.data.itemsFrom, undefined);
    assert.deepEqual(fresh.data.state.items.map((x) => x.text), ['fresh']);
  } finally {
    ctl.abort();
    stream.cancel();
    legacy.cancel();
    await host.close();
  }
});

test('remote client: merges incremental snapshots and asks to resync when out of step', async () => {
  const rpcCalls = [];
  const client = new RemoteClient({
    id: '127.0.0.1',
    ip: '127.0.0.1',
    port: 1,
    name: 'host-pc',
    fetchImpl: async (url, opts) => {
      const body = JSON.parse(opts.body);
      rpcCalls.push(body);
      return { ok: true, json: async () => ({ ok: true, result: null }) };
    },
  });
  client.started = true;
  const seen = [];
  client.on('session', (s) => seen.push(s));
  const full = { key: 's:p:x', state: { items: [{ text: 'a' }, { text: 'b' }], draft: '' } };
  client._handleEvent('session', full);
  assert.equal(client.lastSession.state.items.length, 2);

  // Valid patch: keep the prefix, replace the tail, update metadata.
  client._handleEvent('session', { key: 's:p:x', state: { draft: 'd' }, itemsFrom: 1, items: [{ text: 'B' }, { text: 'c' }] });
  assert.equal(client.lastSession.state.draft, 'd');
  assert.deepEqual(client.lastSession.state.items.map((x) => x.text), ['a', 'B', 'c']);
  assert.equal(seen[seen.length - 1].key, 's:p:x');

  // itemsFrom past the held items cannot be applied: keep the old snapshot and request resync.
  client._handleEvent('session', { key: 's:p:x', state: {}, itemsFrom: 9, items: [] });
  assert.deepEqual(client.lastSession.state.items.map((x) => x.text), ['a', 'B', 'c']);
  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, 'resyncSession');

  // A patch for another key is rejected too (and throttled within a second).
  client._handleEvent('session', { key: 's:p:y', state: {}, itemsFrom: 0, items: [] });
  assert.equal(client.lastSession.key, 's:p:x');
  assert.equal(rpcCalls.length, 1);

  // A full snapshot resets the base for the new key.
  client._handleEvent('session', { key: 's:p:y', state: { items: [{ text: 'new' }] } });
  assert.equal(client.lastSession.key, 's:p:y');
  assert.equal(client.lastSession.state.items[0].text, 'new');
});

test('host: gzip event stream, stripped images for patch clients and GET /image', async () => {
  const imageBytes = Buffer.from([1, 2, 3, 4]);
  const imageB64 = imageBytes.toString('base64');
  const itemId = '11111111-2222-3333-4444-555555555555';
  const store = fakeStore();
  store.state.selectionKey = 'new:p:t';
  store.sess = {
    key: 'new:p:t',
    state: {
      items: [{ type: 'user', id: itemId, text: 'look', images: [{ mediaType: 'image/png', data: imageB64 }], files: [] }],
      draft: '',
    },
  };
  const host = createHost({
    store,
    dispatch: hostDispatch({}),
    bindAddress: '127.0.0.1',
    port: 0,
    info: { name: 'host-pc', os: 'win32', version: '0.3.0' },
    uploadDir: tmpDir(),
    pushMs: 10,
    heartbeatMs: 60000,
  });
  const bound = await host.start();
  const base = `http://127.0.0.1:${bound.port}`;
  const ctl = new AbortController();
  const patchRes = await fetch(base + '/events?patch=1', { signal: ctl.signal, headers: { 'Accept-Encoding': 'gzip' } });
  assert.equal(patchRes.headers.get('content-encoding'), 'gzip');
  assert.match(String(patchRes.headers.get('vary') || ''), /accept-encoding/i);
  const patchStream = sseReader(patchRes);
  const legacyRes = await fetch(base + '/events', { signal: ctl.signal, headers: { 'Accept-Encoding': 'identity' } });
  assert.equal(legacyRes.headers.get('content-encoding'), null);
  const legacy = sseReader(legacyRes);
  try {
    const ps = await patchStream.next();
    assert.equal(ps.event, 'state');
    const p = await patchStream.next();
    assert.equal(p.event, 'session');
    assert.deepEqual(p.data.state.items[0].images, [{ mediaType: 'image/png', data: '' }]);

    // Clients without ?patch=1 keep inline base64 images.
    await legacy.next();
    const l = await legacy.next();
    assert.equal(l.data.state.items[0].images[0].data, imageB64);

    // /image returns raw bytes; item ids match UUIDs case-insensitively.
    for (const id of [itemId, itemId.toUpperCase()]) {
      const r = await fetch(`${base}/image?key=new:p:t&item=${id}&index=0`);
      assert.equal(r.status, 200);
      assert.equal(r.headers.get('content-type'), 'image/png');
      assert.deepEqual(Buffer.from(await r.arrayBuffer()), imageBytes);
    }
    assert.equal((await fetch(`${base}/image?key=wrong&item=${itemId}&index=0`)).status, 404);
    assert.equal((await fetch(`${base}/image?key=new:p:t&item=${itemId}&index=1`)).status, 404);
    assert.equal((await fetch(`${base}/image?key=new:p:t&item=other&index=0`)).status, 404);
    assert.equal((await fetch(`${base}/image?key=new:p:t&item=${itemId}`)).status, 400);
    assert.equal((await fetch(`${base}/image?key=new:p:t&item=${itemId}&index=abc`)).status, 400);
    assert.equal((await fetch(`${base}/image?key=new:p:t&item=${itemId}&index=-1`)).status, 400);

    // A new image item in a patch also arrives as a placeholder; /image serves its bytes.
    const itemId2 = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
    const bytes2 = Buffer.from([9, 8]);
    store.sess.state.items.push({
      type: 'user',
      id: itemId2,
      text: 'more',
      images: [{ mediaType: 'image/jpeg', data: bytes2.toString('base64') }],
      files: [],
    });
    store.emitActiveSession();
    const p1 = await patchStream.next();
    assert.equal(p1.event, 'session');
    assert.equal(p1.data.itemsFrom, 1);
    assert.deepEqual(p1.data.items[0].images, [{ mediaType: 'image/jpeg', data: '' }]);
    const legacy2 = await legacy.next();
    assert.equal(legacy2.data.itemsFrom, undefined);
    assert.equal(legacy2.data.state.items[1].images[0].data, bytes2.toString('base64'));
    const r2 = await fetch(`${base}/image?key=new:p:t&item=${itemId2}&index=0`);
    assert.equal(r2.status, 200);
    assert.equal(r2.headers.get('content-type'), 'image/jpeg');
    assert.deepEqual(Buffer.from(await r2.arrayBuffer()), bytes2);
  } finally {
    ctl.abort();
    patchStream.cancel();
    legacy.cancel();
    await host.close();
  }
});

test('remote client: fetches stripped images from /image once and fills snapshots', async () => {
  const imageBytes = Buffer.from([5, 6, 7]);
  const imageB64 = imageBytes.toString('base64');
  const itemId = '11111111-2222-3333-4444-555555555555';
  const store = fakeStore();
  store.state.selectionKey = 'new:p:t';
  store.sess = {
    key: 'new:p:t',
    state: {
      items: [{ type: 'user', id: itemId, text: 'pic', images: [{ mediaType: 'image/png', data: imageB64 }], files: [] }],
      draft: '',
    },
  };
  const host = createHost({
    store,
    dispatch: hostDispatch({}),
    bindAddress: '127.0.0.1',
    port: 0,
    info: { name: 'host-pc', os: 'win32', version: '0.3.0' },
    uploadDir: tmpDir(),
    pushMs: 10,
    heartbeatMs: 60000,
  });
  const bound = await host.start();
  const imageCalls = [];
  const fetchImpl = (url, opts) => {
    if (String(url).includes('/image?')) imageCalls.push(String(url));
    return fetch(url, opts);
  };
  const client = new RemoteClient({ id: '127.0.0.1', ip: '127.0.0.1', port: bound.port, name: 'host-pc', retryMs: 100, fetchImpl });
  const sessions = [];
  client.on('session', (s) => sessions.push(s));
  client.start();
  try {
    await client.waitOnline(2000);
    await waitFor(() => client.lastSession && client.lastSession.state && client.lastSession.state.items[0].images[0].data === imageB64);
    assert.equal(imageCalls.length, 1);

    // Unchanged images stay filled across later pushes and are not fetched again.
    store.sess.state.draft = 'typing';
    store.emitActiveSession();
    await waitFor(() => client.lastSession && client.lastSession.state && client.lastSession.state.draft === 'typing');
    assert.equal(client.lastSession.state.items[0].images[0].data, imageB64);
    assert.equal(imageCalls.length, 1);

    // A new image item in a patch is fetched the same way.
    const itemId2 = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
    const b64b = Buffer.from([10, 11]).toString('base64');
    store.sess.state.items.push({
      type: 'user',
      id: itemId2,
      text: 'second',
      images: [{ mediaType: 'image/png', data: b64b }],
      files: [],
    });
    store.emitActiveSession();
    await waitFor(() => {
      const items = client.lastSession && client.lastSession.state && client.lastSession.state.items;
      return items && items.length === 2 && items[1].images[0].data === b64b;
    });
    assert.equal(imageCalls.length, 2);
    assert.ok(sessions.some((s) => s.state && s.state.items && s.state.items[0].images[0].data === imageB64));
  } finally {
    client.stop();
    await host.close();
  }
});

test('remote client: retries failed image fetches, resets on reconnect, aborts on stop, keeps inline images', async () => {
  const b64 = Buffer.from([1, 2, 3]).toString('base64');
  const sessionFor = (key, id) => ({
    key,
    state: { items: [{ type: 'user', id, text: '', images: [{ mediaType: 'image/png', data: '' }], files: [] }] },
  });
  let calls = 0;
  let mode = 'ok';
  let lastSignal = null;
  const client = new RemoteClient({
    id: '127.0.0.1',
    ip: '127.0.0.1',
    port: 1,
    name: 'host-pc',
    imageRetryMs: 10,
    fetchImpl: async (url, opts) => {
      calls += 1;
      lastSignal = opts && opts.signal;
      if (mode === 'fail-once' && calls === 1) return { ok: false };
      if (mode === 'always-fail') return { ok: false };
      if (mode === 'hang') {
        return new Promise((_resolve, reject) => {
          if (opts && opts.signal) opts.signal.addEventListener('abort', () => reject(new Error('aborted')));
        });
      }
      return { ok: true, arrayBuffer: async () => Uint8Array.from([1, 2, 3]).buffer };
    },
  });
  client.started = true;

  // Inline image data from a host that does not strip images needs no /image request.
  client._handleEvent('session', {
    key: 's:p:inline',
    state: { items: [{ type: 'user', id: '00000000-0000-0000-0000-000000000000', text: '', images: [{ mediaType: 'image/png', data: b64 }], files: [] }] },
  });
  assert.equal(client.lastSession.state.items[0].images[0].data, b64);
  assert.equal(calls, 0);

  // A transient failure is retried after the backoff and fills the image.
  mode = 'fail-once';
  client._handleEvent('session', sessionFor('s:p:x', '11111111-2222-3333-4444-555555555555'));
  await waitFor(() => client.lastSession.state.items[0].images[0].data === b64);
  assert.equal(calls, 2);

  // Three failures stop the retries; reconnecting to the same host/session resets them.
  mode = 'always-fail';
  calls = 0;
  client._handleEvent('session', sessionFor('s:p:y', '22222222-3333-4444-5555-666666666666'));
  await waitFor(() => calls === 3);
  await new Promise((r) => setTimeout(r, 50));
  assert.equal(calls, 3);
  mode = 'ok';
  client.setStatus('offline');
  client._handleEvent('state', { selectionKey: 's:p:y' });
  client._handleEvent('session', sessionFor('s:p:y', '22222222-3333-4444-5555-666666666666'));
  await waitFor(() => client.lastSession.state.items[0].images[0].data === b64);
  assert.equal(calls, 4);

  // Stopping the client aborts an in-flight image request.
  mode = 'hang';
  client._handleEvent('session', sessionFor('s:p:z', '33333333-4444-5555-6666-777777777777'));
  await waitFor(() => calls === 5);
  const ctl = lastSignal;
  assert.equal(ctl.aborted, false);
  client.stop();
  assert.equal(ctl.aborted, true);
});

function localDayKey(date) {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

test('running count: each working conversation once, idle ones not at all', () => {
  const fresh = { busy: true };
  const sessions = new Map([
    ['new:p:t', fresh],
    ['s:p:file', fresh],
    ['s:p:idle', { busy: false, running: true, bgTasks: [] }],
    ['s:p:background', { busy: false, running: true, bgTasks: [{ id: 'b', status: 'running' }] }],
  ]);
  assert.equal(countRunning({ sessions }), 2);
  assert.equal(countRunning(null), 0);
});
