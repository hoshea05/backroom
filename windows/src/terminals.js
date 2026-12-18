'use strict';
// Terminal switching: this PC's own store, or another Backroom on the Tailscale network
// (its embedded host, src/host.js). All renderer actions and state events pass through here.

const { EventEmitter } = require('events');
const fs = require('fs');
const path = require('path');
const os = require('os');
const tailscale = require('./tailscale');
const { RemoteClient } = require('./remote');

// Actions that only make sense on the machine running the window (dialogs, clipboard, links).
const LOCAL_ONLY_ACTIONS = new Set(['ready', 'addProject', 'pickFiles', 'openExternal', 'openTempImage', 'copyText']);

// Actions forwarded to the selected terminal. On the host side the same list decides what /rpc accepts.
const REMOTE_ALLOWED = new Set([
  'select',
  'newTask',
  'toggleProject',
  'addProjectPath',
  'renameProject',
  'removeProject',
  'drop',
  'renameSession',
  'summarizeTitle',
  'summarizeAll',
  'deleteSession',
  'moveSession',
  'continueClaude',
  'continueFresh',
  'send',
  'removeQueued',
  'resumeQueue',
  'clearQueue',
  'compact',
  'interrupt',
  'stopProcess',
  'answer',
  'answerQuestion',
  'skipQuestion',
  'setMode',
  'setEffort',
  'setDefaultEffort',
  'setProvider',
  'setPref',
  'setDraft',
  'refreshBalance',
  'shareUsage',
  'resyncSession',
  'saveProvider',
  'addProvider',
  'removeProvider',
  'useProvider',
  'saveKey',
  'hasKey',
  'importClaudeConfig',
  'openPath',
  'showInFolder',
  'openConfigFolder',
  'editBlocked',
]);

// Actions handled by the terminal manager itself rather than by a store handler.
const TERMINAL_ACTIONS = new Set(['switchTerminal', 'listTerminals', 'setLocalHost']);

const MAX_UPLOAD = 30 * 1024 * 1024;

function countRunning(store) {
  let n = 0;
  const sessions = store && store.sessions;
  if (!sessions || typeof sessions.values !== 'function') return 0;
  for (const s of sessions.values()) {
    if (s && (s.busy || s.running)) n += 1;
  }
  return n;
}

class TerminalManager extends EventEmitter {
  constructor({
    store,
    handlers = {},
    info = {},
    port = tailscale.DEFAULT_PORT,
    tailscale: ts = tailscale,
    fetchImpl = globalThis.fetch,
    prefs = null,
    clientFactory = null,
    connectTimeoutMs = 6000,
    listTtlMs = 4000,
    pollMs = 15000,
  }) {
    super();
    this.store = store;
    this.handlers = handlers;
    this.info = { name: info.name || os.hostname(), os: info.os || process.platform };
    this.port = port;
    this.ts = ts;
    this.fetchImpl = fetchImpl;
    this.prefs = prefs;
    this.clientFactory = clientFactory;
    this.connectTimeoutMs = connectTimeoutMs;
    this.listTtlMs = listTtlMs;
    this.pollMs = pollMs;
    this.active = 'local';
    this.client = null;
    this.selfIp = '';
    this.list = [this.localEntry()];
    this.listAt = 0;
    this.listPromise = null;
    this.tailscaleError = null;
    this.hostStatus = { enabled: false, running: false, address: '', port, error: '' };
    this.onSetHost = null;
    this.pollTimer = null;
  }

  localEntry() {
    return { id: 'local', name: this.info.name, os: this.info.os, ip: this.selfIp, self: true, online: true, available: true, running: 0 };
  }

  get activeId() {
    return this.active;
  }

  get isRemote() {
    return this.active !== 'local';
  }

  setHostStatus(status) {
    this.hostStatus = { ...this.hostStatus, ...status, port: status.port || this.hostStatus.port || this.port };
    this.reemit();
  }

  decorate(state) {
    const remote = this.isRemote && this.client ? { id: this.client.id, name: this.client.name, status: this.client.status } : null;
    const out = { ...(state || {}) };
    // The host's raw daily spend joins the shared pace (keyed by its terminal id). An older
    // host without a raw `usage` map keeps its own `pace` value.
    if (remote && this.store && this.store.usageLog && state && state.usage && typeof state.usage === 'object') {
      this.store.usageLog.mergePeer(this.client.id, state.usage);
      out.pace = this.store.usageLog.combinedPace();
    }
    return {
      ...out,
      terminals: {
        active: this.active,
        list: this.list && this.list.length ? this.list : [this.localEntry()],
        localHost: this.hostStatus,
        remote,
        tailscaleError: this.tailscaleError || '',
      },
    };
  }

  async probe(ip) {
    try {
      const ctl = new AbortController();
      const timer = setTimeout(() => ctl.abort(), 900);
      const res = await this.fetchImpl(`http://${ip}:${this.port}/ping`, { signal: ctl.signal });
      clearTimeout(timer);
      if (!res || !res.ok) return null;
      const json = await res.json();
      return json && json.app === 'backroom' ? json : null;
    } catch {
      return null;
    }
  }

  async refreshTerminals() {
    const res = await this.ts.getStatus();
    this.tailscaleError = res && res.error ? res.error : null;
    this.selfIp = res && res.self ? res.self.ip : '';
    const seenSelf = this.selfIp;
    const peers = ((res && res.peers) || []).filter((p) => p && p.online && p.ip && p.ip !== seenSelf);
    let usageChanged = false;
    const probed = await Promise.all(
      peers.map(async (d) => {
        const ping = await this.probe(d.ip);
        // Peers' raw daily spend joins the shared pace; last seen map is kept when a peer is off.
        if (ping && ping.usage && this.store && this.store.usageLog) {
          if (this.store.usageLog.mergePeer(d.ip, ping.usage)) usageChanged = true;
        }
        return {
          id: d.ip,
          name: d.name || d.ip,
          os: d.os || '',
          ip: d.ip,
          self: false,
          online: true,
          available: !!(ping && ping.app === 'backroom'),
          running: ping && typeof ping.running === 'number' ? ping.running : 0,
        };
      })
    );
    this.list = [this.localEntry(), ...probed];
    this.listAt = Date.now();
    if (usageChanged) {
      if (this.active === 'local') this.store.emitState();
      else this.reemit();
    }
    return this.list;
  }

  // While controlling another terminal, send this PC's raw daily spend to its host so both
  // machines' pace/ETA include both machines even when this PC's host is off.
  async pushUsage() {
    if (!this.client || this.active === 'local' || !this.store || !this.store.usageLog) return;
    // Keyed by the Tailscale IPv4 the host also sees in /ping; without one, skip rather than
    // inventing a second key that would double count this machine's spend.
    if (!this.selfIp) return;
    try {
      await this.client.rpc('shareUsage', { id: this.selfIp, days: this.store.usageLog.days() }, 5000);
    } catch {}
  }

  async listTerminals({ fresh = true } = {}) {
    if (!fresh && this.listAt && Date.now() - this.listAt < this.listTtlMs) return this.list;
    if (this.listPromise) return this.listPromise;
    this.listPromise = this.refreshTerminals()
      .catch(() => this.list)
      .finally(() => {
        this.listPromise = null;
      });
    return this.listPromise;
  }

  makeClient(target) {
    if (this.clientFactory) return this.clientFactory(target);
    return new RemoteClient({ id: target.id, ip: target.ip, port: this.port, name: target.name, fetchImpl: this.fetchImpl });
  }

  onLocalState(s) {
    if (this.active === 'local') this.emit('state', this.decorate(s));
  }

  onLocalSession(s) {
    if (this.active === 'local') this.emit('session', s);
  }

  reemit() {
    if (this.active === 'local') {
      this.store.emitState();
      this.store.emitActiveSession();
    } else if (this.client && this.client.lastState) {
      this.emit('state', this.decorate(this.client.lastState));
      this.emit('session', this.client.lastSession || { key: null, state: null });
    }
  }

  startPolling() {
    if (this.pollTimer || !this.pollMs) return;
    this.pollTimer = setInterval(async () => {
      const before = JSON.stringify(this.list);
      try {
        await this.refreshTerminals();
      } catch {
        return;
      }
      if (JSON.stringify(this.list) !== before) this.reemit();
      await this.pushUsage();
    }, this.pollMs);
    if (this.pollTimer.unref) this.pollTimer.unref();
  }

  stop() {
    if (this.pollTimer) clearInterval(this.pollTimer);
    this.pollTimer = null;
    if (this.client) this.client.stop();
    this.client = null;
  }

  async ready() {
    // Send the current snapshot right away, then refresh the machine list in the background.
    this.listTerminals({ fresh: true })
      .then(() => {
        const changed = this.list.length > 0;
        if (changed) this.reemit();
      })
      .catch(() => {});
    if (this.active === 'local') this.store.pushAll();
    else this.reemit();
    return true;
  }

  async uploadAttachments(attachments) {
    if (!Array.isArray(attachments)) return attachments;
    const target = this.client ? this.client.name : 'the other terminal';
    return Promise.all(
      attachments.map(async (a) => {
        if (!a || typeof a !== 'object' || a.isImage || a.data || a.upload || !a.path) return a;
        const label = a.name || path.basename(a.path);
        let st;
        try {
          st = fs.statSync(a.path);
        } catch {
          throw new Error(`Cannot send ${label} to ${target}: the file is not on this PC`);
        }
        if (!st.isFile()) throw new Error(`Cannot send ${label} to ${target}: only files can be sent`);
        if (st.size > MAX_UPLOAD) throw new Error(`${label} is too large to send to ${target} (max 30 MB)`);
        let data;
        try {
          data = fs.readFileSync(a.path).toString('base64');
        } catch {
          throw new Error(`Cannot read ${label} to send it to ${target}`);
        }
        return { name: label, isImage: false, upload: data };
      })
    );
  }

  async switch({ id, force = false } = {}) {
    if (!id) throw new Error('No terminal selected');
    const list = await this.listTerminals({ fresh: true });
    const target = list.find((t) => (id === 'local' ? t.self : t.id === id));
    if (!target) throw new Error('That machine is not on Tailscale now');
    if ((target.self && this.active === 'local') || (!target.self && this.active === target.id)) return { switched: false, active: this.active };

    if (target.self) {
      const prev = this.client;
      this.client = null;
      this.active = 'local';
      if (prev) prev.stop();
      this.store.pushAll();
      return { switched: true, active: 'local' };
    }

    if (this.active === 'local' && !force) {
      const running = countRunning(this.store);
      if (running > 0) return { needsConfirm: true, running, id: target.id, name: target.name };
    }

    if (!target.available) {
      throw new Error(`${target.name}: open Backroom there and turn on Settings → Allow other devices on Tailscale`);
    }
    const client = this.makeClient(target);
    client.on('state', (s) => {
      if (this.client === client) this.emit('state', this.decorate(s));
    });
    client.on('session', (s) => {
      if (this.client === client) this.emit('session', s);
    });
    client.on('status', (st) => {
      if (this.client === client && st.status === 'offline' && client.lastState) this.emit('state', this.decorate(client.lastState));
    });
    client.start();
    try {
      await client.waitOnline(this.connectTimeoutMs);
    } catch {
      client.stop();
      throw new Error(`Could not connect to ${target.name}`);
    }
    const prev = this.client;
    this.client = client;
    this.active = client.id;
    if (prev) prev.stop();
    this.emit('state', this.decorate(client.lastState));
    this.emit('session', client.lastSession || { key: null, state: null });
    await this.pushUsage();
    return { switched: true, active: this.active };
  }

  async action(name, payload) {
    if (name === 'switchTerminal') return this.switch(payload || {});
    if (name === 'listTerminals') return this.listTerminals({ fresh: true });
    if (name === 'setLocalHost') {
      const enabled = !!(payload && payload.enabled);
      if (this.prefs) this.prefs.set('allowRemote', enabled);
      if (this.onSetHost) await this.onSetHost(enabled);
      this.reemit();
      return this.hostStatus;
    }
    if (this.active === 'local') {
      const fn = this.handlers[name];
      if (!fn) throw new Error('Unknown action: ' + name);
      return await fn(payload);
    }
    if (!REMOTE_ALLOWED.has(name)) throw new Error(`“${name}” is not available while controlling another terminal`);
    let body = payload;
    if (name === 'send' && payload && typeof payload === 'object') {
      body = { ...payload, attachments: await this.uploadAttachments(payload.attachments) };
    }
    return await this.client.rpc(name, body);
  }
}

module.exports = { TerminalManager, countRunning, REMOTE_ALLOWED, LOCAL_ONLY_ACTIONS, TERMINAL_ACTIONS };
