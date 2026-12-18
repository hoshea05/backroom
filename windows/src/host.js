'use strict';
// Embedded Backroom host: lets another Backroom on the same Tailscale network view and
// control this machine's store. Plain HTTP + Server-Sent Events, bound to the Tailscale
// address only (no other interface can reach it).
//
//   GET  /ping    -> { app, version, name, os, running, usage }
//   GET  /events  -> SSE: first `state` and `session`, then live updates.
//                    With `?patch=1`, session pushes after the first full snapshot are
//                    incremental: { key, state (no items), itemsFrom, items } replaces the
//                    items from `itemsFrom` onward. Clients without the query get full snapshots.
//   POST /rpc     -> { name, payload } -> { ok, result } | { ok: false, error }

const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const MAX_BODY = 64 * 1024 * 1024;

function sseWrite(res, event, data) {
  try {
    res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
  } catch {}
}

// Canonical JSON (sorted keys) so equal objects always compare equal across pushes.
function canonicalJson(value) {
  if (value === null || typeof value !== 'object') return JSON.stringify(value) ?? 'null';
  if (Array.isArray(value)) return '[' + value.map(canonicalJson).join(',') + ']';
  const keys = Object.keys(value)
    .filter((k) => value[k] !== undefined)
    .sort();
  return '{' + keys.map((k) => JSON.stringify(k) + ':' + canonicalJson(value[k])).join(',') + '}';
}

// One SSE frame; data is already JSON text.
function sseFrame(event, jsonText) {
  return `event: ${event}\ndata: ${jsonText}\n\n`;
}

function readBody(req, limit = MAX_BODY) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) {
        reject(new Error('Request too large'));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

// File attachments chosen on the client arrive as base64 (`upload`); write them to a temp file
// on this machine so Claude Code can read them by path, like a locally attached file.
function materializeUploads(attachments, dir) {
  if (!Array.isArray(attachments)) return attachments;
  return attachments.map((a) => {
    if (!a || typeof a !== 'object' || !a.upload || a.isImage) return a;
    try {
      fs.mkdirSync(dir, { recursive: true });
      const base = path.basename(String(a.name || 'file')).replace(/[^\w.\- ]+/g, '_') || 'file';
      const file = path.join(dir, crypto.randomUUID().slice(0, 8) + '-' + base);
      fs.writeFileSync(file, Buffer.from(String(a.upload), 'base64'));
      const { upload, ...rest } = a;
      return { ...rest, isImage: false, path: file };
    } catch {
      return a;
    }
  });
}

function createHost({ store, dispatch, bindAddress, port, info = {}, heartbeatMs = 15000, uploadDir, pushMs = 60 }) {
  // res -> { res, patchCapable, patchKey, patchItems, patchMeta } (one per SSE connection)
  const clients = new Map();
  const version = info.version || '';
  const hostName = info.name || os.hostname();
  const hostOs = info.os || process.platform;
  const running = typeof info.running === 'function' ? info.running : () => 0;
  // This machine's own daily spend history (raw, { 'yyyy-MM-dd': CNY }), for the shared pace.
  const usage = typeof info.usage === 'function' ? info.usage : () => ({});
  const uploads = uploadDir || path.join(os.tmpdir(), 'backroom-uploads');

  // Remember what this client was last sent as its session baseline (full or patch).
  function setPatchBaseline(c, payload) {
    if (!payload || typeof payload !== 'object' || typeof payload.key !== 'string' || !payload.state || typeof payload.state !== 'object') {
      c.patchKey = null;
      c.patchItems = null;
      c.patchMeta = null;
      return;
    }
    const items = Array.isArray(payload.state.items) ? payload.state.items : [];
    const { items: _drop, ...meta } = payload.state;
    c.patchKey = payload.key;
    c.patchItems = items.map(canonicalJson);
    c.patchMeta = canonicalJson(meta);
  }

  // Frame for a patch-capable client: full on first send or key change, otherwise only the
  // metadata plus items from the first difference onward. Null when nothing changed.
  function sessionFrame(c, payload) {
    const full = () => sseFrame('session', JSON.stringify(payload));
    if (!payload || typeof payload !== 'object' || typeof payload.key !== 'string' || !payload.state || typeof payload.state !== 'object') {
      setPatchBaseline(c, payload);
      return full();
    }
    const items = Array.isArray(payload.state.items) ? payload.state.items : [];
    const itemTexts = items.map(canonicalJson);
    const { items: _drop, ...meta } = payload.state;
    const metaText = canonicalJson(meta);
    if (c.patchKey === payload.key && c.patchItems) {
      let from = 0;
      const n = Math.min(c.patchItems.length, itemTexts.length);
      while (from < n && c.patchItems[from] === itemTexts[from]) from += 1;
      if (from === c.patchItems.length && from === itemTexts.length && c.patchMeta === metaText) return null;
      c.patchItems = itemTexts;
      c.patchMeta = metaText;
      const json = `{"key":${JSON.stringify(payload.key)},"state":${metaText},"itemsFrom":${from},"items":[${itemTexts.slice(from).join(',')}]}`;
      return sseFrame('session', json);
    }
    setPatchBaseline(c, payload);
    return full();
  }

  // Forget every client's incremental baseline so the next session push is a full snapshot.
  function resetPatchBaselines() {
    for (const c of clients.values()) {
      c.patchKey = null;
      c.patchItems = null;
      c.patchMeta = null;
    }
  }

  // A client asks for a full snapshot: drop any queued push (it could be older than the
  // current store state and arrive after the resync), then send state + session in full.
  function resync() {
    if (flushTimer) {
      clearTimeout(flushTimer);
      flushTimer = null;
    }
    pendingState = null;
    pendingSession = null;
    resetPatchBaselines();
    if (!clients.size) return;
    broadcast('state', store.serializeState());
    broadcast('session', store.activeSessionState());
  }

  function broadcast(event, data) {
    if (!clients.size) return;
    if (event === 'session') {
      let fullText = null;
      for (const c of clients.values()) {
        if (c.patchCapable) {
          const frame = sessionFrame(c, data);
          if (frame === null) continue;
          try {
            c.res.write(frame);
          } catch {}
        } else {
          if (fullText === null) fullText = JSON.stringify(data);
          try {
            c.res.write(sseFrame('session', fullText));
          } catch {}
        }
      }
      return;
    }
    const text = JSON.stringify(data);
    const frame = sseFrame(event, text);
    for (const c of clients.values()) {
      try {
        c.res.write(frame);
      } catch {}
    }
  }

  // Streaming emits a session change per stdout chunk (dozens a second, each a full snapshot).
  // Coalesce pushes to at most one pair per pushMs so the network and the other machine's UI
  // only ever see the newest snapshot.
  let pendingState = null;
  let pendingSession = null;
  let flushTimer = null;
  // Selection announced by the newest state event; a session snapshot for another key is stale.
  let latestStateKey;
  let haveStateKey = false;

  function flushPending() {
    flushTimer = null;
    const s = pendingState;
    const se = pendingSession;
    pendingState = null;
    pendingSession = null;
    if (!clients.size) return;
    if (s !== null) broadcast('state', s);
    if (se !== null) {
      // Never let a session snapshot for an old conversation overtake its state event.
      if (haveStateKey && (se.key === undefined ? null : se.key) !== latestStateKey) return;
      broadcast('session', se);
    }
  }

  function schedule(event, data) {
    if (event === 'state') {
      pendingState = data;
      haveStateKey = !!(data && Object.prototype.hasOwnProperty.call(data, 'selectionKey'));
      latestStateKey = haveStateKey ? data.selectionKey : null;
    } else {
      pendingSession = data;
    }
    if (clients.size && !flushTimer) flushTimer = setTimeout(flushPending, pushMs);
  }

  function onState(s) {
    schedule('state', s);
  }
  function onSession(s) {
    schedule('session', s);
  }

  async function call(name, payload) {
    if (name === 'send' && payload && typeof payload === 'object') {
      payload = { ...payload, attachments: materializeUploads(payload.attachments, uploads) };
    }
    return await dispatch(name, payload);
  }

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url || '/', 'http://localhost');
      if (req.method === 'GET' && url.pathname === '/ping') {
        res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
        res.end(JSON.stringify({ app: 'backroom', version, name: hostName, os: hostOs, running: running(), usage: usage() }));
        return;
      }
      if (req.method === 'GET' && url.pathname === '/events') {
        res.writeHead(200, {
          'Content-Type': 'text/event-stream; charset=utf-8',
          'Cache-Control': 'no-cache, no-transform',
          Connection: 'keep-alive',
          'X-Accel-Buffering': 'no',
        });
        res.write(': connected\n\n');
        const patchCapable = url.searchParams.get('patch') === '1';
        const client = { res, patchCapable, patchKey: null, patchItems: null, patchMeta: null };
        clients.set(res, client);
        // Send a full snapshot first so a fresh client can render right away.
        const state = store.serializeState();
        const session = store.activeSessionState();
        if (patchCapable) setPatchBaseline(client, session);
        sseWrite(res, 'state', state);
        sseWrite(res, 'session', session);
        const beat = setInterval(() => {
          try {
            res.write(': ping\n\n');
          } catch {}
        }, heartbeatMs);
        if (beat.unref) beat.unref();
        const cleanup = () => {
          clearInterval(beat);
          clients.delete(res);
        };
        req.on('close', cleanup);
        res.on('close', cleanup);
        res.on('error', cleanup);
        return;
      }
      if (req.method === 'POST' && url.pathname === '/rpc') {
        // Only Backroom's own main process may call this: browsers always send Origin on a
        // cross-origin POST, and it sends JSON. Refuse anything else (blocks drive-by pages).
        if (req.headers.origin) {
          res.writeHead(403, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: 'Origin not allowed' }));
          return;
        }
        if (!/^application\/json\b/i.test(String(req.headers['content-type'] || ''))) {
          res.writeHead(415, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: 'Expected JSON' }));
          return;
        }
        let body;
        try {
          body = JSON.parse((await readBody(req)) || '{}');
        } catch (err) {
          res.writeHead(400, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: 'Bad request' }));
          return;
        }
        const name = String((body && body.name) || '');
        try {
          const result = await call(name, body ? body.payload : undefined);
          res.writeHead(200, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: true, result: result === undefined ? null : result }));
        } catch (err) {
          res.writeHead(200, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: err && err.message ? err.message : String(err) }));
        }
        return;
      }
      res.writeHead(404, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: 'Not found' }));
    } catch (err) {
      try {
        res.writeHead(500, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: String(err && err.message ? err.message : err) }));
      } catch {}
    }
  });

  let started = false;
  let closed = false;

  return {
    server,
    async start() {
      if (started) return { address: bindAddress, port };
      started = true;
      store.on('state', onState);
      store.on('session', onSession);
      await new Promise((resolve, reject) => {
        const onErr = (err) => reject(err);
        server.once('error', onErr);
        server.listen(port, bindAddress, () => {
          server.removeListener('error', onErr);
          resolve();
        });
      }).catch((err) => {
        store.removeListener('state', onState);
        store.removeListener('session', onSession);
        started = false;
        throw err;
      });
      return { address: bindAddress, port: this.port() };
    },
    port() {
      const a = server.address();
      return a && typeof a === 'object' ? a.port : port;
    },
    resetPatchBaselines,
    resync,
    broadcast,
    async close() {
      if (closed) return;
      closed = true;
      if (flushTimer) {
        clearTimeout(flushTimer);
        flushTimer = null;
      }
      pendingState = null;
      pendingSession = null;
      store.removeListener('state', onState);
      store.removeListener('session', onSession);
      for (const c of clients.values()) {
        try {
          c.res.end();
        } catch {}
      }
      clients.clear();
      await new Promise((resolve) => {
        try {
          server.close(() => resolve());
          if (typeof server.closeAllConnections === 'function') server.closeAllConnections();
        } catch {
          resolve();
        }
      });
    },
  };
}

module.exports = { createHost, materializeUploads, MAX_BODY };
