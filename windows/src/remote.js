'use strict';
// Client for another Backroom's embedded host (src/host.js): one SSE stream for state and
// session pushes, POST /rpc for actions.

const { EventEmitter } = require('events');
const { DEFAULT_PORT } = require('./tailscale');

function parseSseBlock(block) {
  let event = 'message';
  const dataLines = [];
  for (const raw of block.split(/\r?\n/)) {
    if (!raw || raw.startsWith(':')) continue;
    const i = raw.indexOf(':');
    const field = i < 0 ? raw : raw.slice(0, i);
    let value = i < 0 ? '' : raw.slice(i + 1);
    if (value.startsWith(' ')) value = value.slice(1);
    if (field === 'event') event = value;
    else if (field === 'data') dataLines.push(value);
  }
  if (!dataLines.length) return null;
  try {
    return { event, data: JSON.parse(dataLines.join('\n')) };
  } catch {
    return null;
  }
}

class RemoteClient extends EventEmitter {
  constructor({ id, ip, port = DEFAULT_PORT, name = '', fetchImpl = globalThis.fetch, retryMs = 1500, imageRetryMs = 2000 }) {
    super();
    this.id = id || ip;
    this.ip = ip;
    this.port = port;
    this.name = name || ip;
    this.fetchImpl = fetchImpl;
    this.retryMs = retryMs;
    this.imageRetryMs = imageRetryMs;
    this.status = 'offline'; // 'offline' | 'connecting' | 'online'
    this.lastState = null;
    this.lastSession = null;
    this.stopped = false;
    this.started = false;
    this.abort = null;
    this.retryTimer = null;
    this.onlineWaiters = [];
    this.lastResyncAt = 0;
    // Lazy user images: a patch-capable host (host.js with ?patch=1) sends image data as
    // "" placeholders; fetch the bytes from /image and fill them into the held snapshot.
    this.imageKey = null;
    this.imageCache = new Map(); // `${key}#${item}#${index}` -> base64
    this.imageRequests = new Set();
    this.imageAttempts = new Map();
    this.imageTimers = new Map();
    this.imageControllers = new Map();
  }

  get baseUrl() {
    return `http://${this.ip}:${this.port}`;
  }

  setStatus(next, error) {
    if (this.status === next) return;
    const prev = this.status;
    this.status = next;
    this.emit('status', { status: next, error: error || null, previous: prev });
  }

  async ping(timeoutMs = 1000) {
    try {
      const ctl = new AbortController();
      const timer = setTimeout(() => ctl.abort(), timeoutMs);
      const res = await this.fetchImpl(`${this.baseUrl}/ping`, { signal: ctl.signal });
      clearTimeout(timer);
      if (!res.ok) return null;
      const json = await res.json();
      return json && json.app === 'backroom' ? json : null;
    } catch {
      return null;
    }
  }

  start() {
    if (this.started) return;
    this.started = true;
    this.stopped = false;
    this._loop();
  }

  async _loop() {
    while (!this.stopped) {
      this.setStatus('connecting');
      try {
        await this._connectOnce();
      } catch (err) {
        if (this.stopped) break;
        this.setStatus('offline', err && err.message ? err.message : String(err));
      }
      if (this.stopped) break;
      await new Promise((resolve) => {
        this._retryResolve = resolve;
        this.retryTimer = setTimeout(() => {
          this.retryTimer = null;
          this._retryResolve = null;
          resolve();
        }, this.retryMs);
      });
    }
  }

  async _connectOnce() {
    const ctl = new AbortController();
    this.abort = ctl;
    let res;
    try {
      res = await this.fetchImpl(`${this.baseUrl}/events?patch=1`, {
        signal: ctl.signal,
        headers: { Accept: 'text/event-stream' },
      });
    } catch (err) {
      if (ctl.signal.aborted) return;
      throw err;
    }
    if (!res || !res.ok || !res.body) throw new Error('Host refused the connection');
    const reader = res.body.getReader ? res.body.getReader() : null;
    if (!reader) throw new Error('No stream from host');
    const decoder = new TextDecoder();
    let buf = '';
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
          const msg = parseSseBlock(block);
          if (msg) this._handleEvent(msg.event, msg.data);
        }
      }
    } catch (err) {
      if (ctl.signal.aborted) return;
      throw err;
    } finally {
      try {
        reader.releaseLock();
      } catch {}
      if (this.abort === ctl) this.abort = null;
    }
    if (!this.stopped) this.setStatus('offline', 'Connection closed');
  }

  _handleEvent(event, data) {
    if (event === 'state') {
      this.lastState = data;
      const was = this.status;
      this.setStatus('online');
      this.emit('state', data);
      if (was !== 'online') {
        // A fresh connection: give images that failed while the host was away another chance.
        this.imageAttempts.clear();
        for (const timer of this.imageTimers.values()) clearTimeout(timer);
        this.imageTimers.clear();
        this._maybeResolveOnline();
      }
    } else if (event === 'session') {
      if (data && data.itemsFrom !== undefined && data.itemsFrom !== null) {
        // Incremental snapshot: relative to the full snapshot held for the same key.
        const base = this.lastSession;
        const from = data.itemsFrom;
        const baseItems = base && base.state && Array.isArray(base.state.items) ? base.state.items : null;
        const tail = Array.isArray(data.items) ? data.items : null;
        if (!base || base.key !== data.key || !baseItems || !tail || !Number.isInteger(from) || from < 0 || from > baseItems.length) {
          this.requestResync();
          return;
        }
        const merged = {
          key: data.key,
          state: { ...(data.state || {}), items: baseItems.slice(0, from).concat(tail) },
        };
        this.lastSession = this._prepareSession(merged);
        this.emit('session', this.lastSession);
      } else {
        this.lastSession = this._prepareSession(data);
        this.emit('session', this.lastSession);
      }
      this._maybeResolveOnline();
    }
  }

  // Connected and ready to show: the host sends `state` and then the first `session`
  // snapshot. With streaming gzip they can arrive in separate chunks, so waiters only
  // resolve once both are here.
  _maybeResolveOnline() {
    if (this.status !== 'online' || !this.lastState || !this.lastSession) return;
    const waiters = this.onlineWaiters.splice(0);
    for (const w of waiters) w.resolve();
  }

  _imageTag(key, itemID, index) {
    return `${key}#${String(itemID).toLowerCase()}#${index}`;
  }

  _clearImages() {
    for (const timer of this.imageTimers.values()) clearTimeout(timer);
    this.imageTimers.clear();
    for (const ctl of this.imageControllers.values()) {
      try {
        ctl.abort();
      } catch {}
    }
    this.imageControllers.clear();
    this.imageCache.clear();
    this.imageRequests.clear();
    this.imageAttempts.clear();
  }

  // Fill cached images into a snapshot and start fetching any placeholder that has no data.
  // Called before the snapshot is stored and emitted.
  _prepareSession(session) {
    if (!session || !session.state || !Array.isArray(session.state.items)) return session;
    const key = session.key;
    if (key !== this.imageKey) {
      this._clearImages();
      this.imageKey = key || null;
    }
    if (!key) return session;
    for (const item of session.state.items) {
      if (!item || typeof item !== 'object' || !Array.isArray(item.images) || !item.images.length) continue;
      if (typeof item.id !== 'string' || !item.id) continue;
      item.images.forEach((img, index) => {
        if (!img || typeof img !== 'object' || img.data) return;
        const tag = this._imageTag(key, item.id, index);
        const hit = this.imageCache.get(tag);
        if (hit) {
          img.data = hit;
        } else {
          this._requestImage(key, item.id, index);
        }
      });
    }
    return session;
  }

  _requestImage(key, itemID, index) {
    if (this.stopped) return;
    const tag = this._imageTag(key, itemID, index);
    if (this.imageRequests.has(tag) || this.imageTimers.has(tag)) return;
    const attempts = this.imageAttempts.get(tag) || 0;
    if (attempts >= 3) return;
    this.imageAttempts.set(tag, attempts + 1);
    this.imageRequests.add(tag);
    const ctl = new AbortController();
    this.imageControllers.set(tag, ctl);
    const failed = () => {
      if (this.stopped || this.imageKey !== key) return;
      if ((this.imageAttempts.get(tag) || 0) >= 3) return;
      if (this.imageTimers.has(tag)) return;
      const timer = setTimeout(() => {
        this.imageTimers.delete(tag);
        if (!this.stopped && this.imageKey === key) this._requestImage(key, itemID, index);
      }, this.imageRetryMs);
      if (timer.unref) timer.unref();
      this.imageTimers.set(tag, timer);
    };
    this.fetchImage(key, itemID, index, ctl.signal)
      .then((b64) => {
        this.imageRequests.delete(tag);
        this.imageControllers.delete(tag);
        if (this.stopped || this.imageKey !== key) return;
        if (!b64) {
          failed();
          return;
        }
        this.imageCache.set(tag, b64);
        const filled = this._applyImage(this.lastSession, key, itemID, index, b64);
        if (filled) {
          this.lastSession = filled;
          this.emit('session', filled);
        }
      })
      .catch(() => {
        this.imageRequests.delete(tag);
        this.imageControllers.delete(tag);
        failed();
      });
  }

  _applyImage(session, key, itemID, index, b64) {
    if (!session || session.key !== key || !session.state || !Array.isArray(session.state.items)) return null;
    const want = String(itemID).toLowerCase();
    let changed = false;
    const items = session.state.items.map((item) => {
      if (!item || typeof item.id !== 'string' || item.id.toLowerCase() !== want) return item;
      if (!Array.isArray(item.images) || !item.images[index]) return item;
      const img = item.images[index];
      if (img.data) return item;
      const images = item.images.slice();
      images[index] = { ...img, data: b64 };
      changed = true;
      return { ...item, images };
    });
    if (!changed) return null;
    return { ...session, state: { ...session.state, items } };
  }

  async fetchImage(key, itemID, index, signal, timeoutMs = 120000) {
    const qs = new URLSearchParams({ key, item: itemID, index: String(index) });
    const timer = setTimeout(() => {
      try {
        if (signal) signal.abort();
      } catch {}
    }, timeoutMs);
    if (timer.unref) timer.unref();
    try {
      const res = await this.fetchImpl(`${this.baseUrl}/image?${qs}`, signal ? { signal } : {});
      if (!res || !res.ok) return null;
      const buf = Buffer.from(await res.arrayBuffer());
      return buf.length ? buf.toString('base64') : null;
    } catch {
      return null;
    } finally {
      clearTimeout(timer);
    }
  }

  // A patch could not be applied (late state, changed key, missing base): ask the host to
  // reset its baselines and send a full snapshot, at most once a second.
  requestResync() {
    const now = Date.now();
    if (now - this.lastResyncAt < 1000) return;
    this.lastResyncAt = now;
    if (this.stopped || !this.started) return;
    this.rpc('resyncSession', null, 5000).catch(() => {});
  }

  waitOnline(timeoutMs = 6000) {
    if (this.status === 'online' && this.lastState && this.lastSession) return Promise.resolve();
    return new Promise((resolve, reject) => {
      const entry = {
        resolve: () => {
          clearTimeout(timer);
          resolve();
        },
        reject: (err) => {
          clearTimeout(timer);
          reject(err);
        },
      };
      const timer = setTimeout(() => {
        const i = this.onlineWaiters.indexOf(entry);
        if (i >= 0) this.onlineWaiters.splice(i, 1);
        reject(new Error(`Timed out connecting to ${this.name}`));
      }, timeoutMs);
      this.onlineWaiters.push(entry);
    });
  }

  async rpc(name, payload, timeoutMs = 120000) {
    if (this.stopped) throw new Error(`${this.name} is not connected`);
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), timeoutMs);
    let res;
    try {
      res = await this.fetchImpl(`${this.baseUrl}/rpc`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name, payload: payload === undefined ? null : payload }),
        signal: ctl.signal,
      });
    } catch (err) {
      clearTimeout(timer);
      throw new Error(`Cannot reach ${this.name}`);
    }
    clearTimeout(timer);
    let json = null;
    try {
      json = await res.json();
    } catch {}
    if (!json) throw new Error(`${this.name} sent an invalid reply`);
    if (!json.ok) throw new Error(json.error || `${this.name} rejected ${name}`);
    return json.result;
  }

  stop() {
    this.stopped = true;
    this.started = false;
    this._clearImages();
    this.imageKey = null;
    if (this.retryTimer) {
      clearTimeout(this.retryTimer);
      this.retryTimer = null;
    }
    if (this._retryResolve) {
      const wake = this._retryResolve;
      this._retryResolve = null;
      wake();
    }
    if (this.abort) {
      try {
        this.abort.abort();
      } catch {}
      this.abort = null;
    }
    const waiters = this.onlineWaiters.splice(0);
    for (const w of waiters) w.reject(new Error('Stopped'));
    this.setStatus('offline');
  }
}

module.exports = { RemoteClient, parseSseBlock };
