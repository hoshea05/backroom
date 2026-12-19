'use strict';
// Embedded Backroom host: lets another Backroom on the same Tailscale network view and
// control this machine's store. Plain HTTP + Server-Sent Events, bound to the Tailscale
// address only (no other interface can reach it).
//
//   GET  /ping    -> { app, version, name, os, running, usage }
//   GET  /events  -> SSE: first `state` and `session`, then live updates. Compressed with
//                    streaming gzip when the request sends `Accept-Encoding: gzip`.
//                    With `?patch=1`, session pushes after the first full snapshot are
//                    incremental: { key, state (no items), itemsFrom, items } replaces the
//                    items from `itemsFrom` onward, and user images are sent as `data: ""`
//                    placeholders fetched separately from /image. Clients without the query
//                    get full snapshots with inline images.
//   GET  /image   -> raw image bytes for ?key=<session key>&item=<item id>&index=<n>
//   POST /rpc     -> { name, payload } -> { ok, result } | { ok: false, error }

const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const zlib = require('zlib');

const MAX_BODY = 64 * 1024 * 1024;

function sseWrite(client, event, data) {
  clientWrite(client, sseFrame(event, JSON.stringify(data)));
}

// Write one raw SSE frame to a client, through its gzip stream when it asked for one.
function clientWrite(client, frame) {
  try {
    if (client.gz) client.gz.write(frame);
    else client.res.write(frame);
  } catch {}
}

// Patch-capable clients fetch user images separately via /image, so their session
// snapshots carry only the image count/metadata without the (large) base64 bytes.
// Items are replaced, never edited, so the stripped copy and its JSON are kept per item:
// a streamed reply re-encodes only the item that grew, not the whole history.
const strippedItems = new WeakMap();
const itemTexts = new WeakMap();

function stripItem(item) {
  if (!item || typeof item !== 'object' || !Array.isArray(item.images) || !item.images.length) return item;
  let out = strippedItems.get(item);
  if (!out) {
    out = { ...item, images: item.images.map((img) => (img && typeof img === 'object' ? { ...img, data: '' } : img)) };
    strippedItems.set(item, out);
  }
  return out;
}

function stripImageData(payload) {
  if (!payload || typeof payload !== 'object' || !payload.state || typeof payload.state !== 'object') return payload;
  if (!Array.isArray(payload.state.items)) return payload;
  return { ...payload, state: { ...payload.state, items: payload.state.items.map(stripItem) } };
}

function itemText(item) {
  if (!item || typeof item !== 'object') return canonicalJson(item);
  let text = itemTexts.get(item);
  if (text === undefined) {
    text = canonicalJson(item);
    itemTexts.set(item, text);
  }
  return text;
}

// The host has no login: it trusts the tailnet. A web page must not get in by pointing its own
// domain name at this address (DNS rebinding), so only IPs and tailnet names are served.
function hostAllowed(header) {
  let name;
  try {
    name = new URL('http://' + String(header || '')).hostname.toLowerCase().replace(/\.$/, '');
  } catch {
    return false;
  }
  return !name.includes('.') || /^\d+\.\d+\.\d+\.\d+$/.test(name) || name.endsWith('.ts.net');
}

// Item ids are compared as lowercase UUIDs so a controller using uppercase UUIDs still
// finds the image stored here.
function canonicalImageId(id) {
  return String(id || '').toLowerCase();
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
    c.patchItems = items.map(itemText);
    c.patchMeta = canonicalJson(meta);
  }

  // Frame for a patch-capable client: full on first send or key change, otherwise only the
  // metadata plus items from the first difference onward. Null when nothing changed.
  // `payload` must already be stripped of image data (stripImageData).
  function sessionFrame(c, payload) {
    const full = () => sseFrame('session', JSON.stringify(payload));
    if (!payload || typeof payload !== 'object' || typeof payload.key !== 'string' || !payload.state || typeof payload.state !== 'object') {
      setPatchBaseline(c, payload);
      return full();
    }
    const items = Array.isArray(payload.state.items) ? payload.state.items : [];
    const texts = items.map(itemText);
    const { items: _drop, ...meta } = payload.state;
    const metaText = canonicalJson(meta);
    if (c.patchKey === payload.key && c.patchItems) {
      let from = 0;
      const n = Math.min(c.patchItems.length, texts.length);
      while (from < n && c.patchItems[from] === texts[from]) from += 1;
      if (from === c.patchItems.length && from === texts.length && c.patchMeta === metaText) return null;
      c.patchItems = texts;
      c.patchMeta = metaText;
      const json = `{"key":${JSON.stringify(payload.key)},"state":${metaText},"itemsFrom":${from},"items":[${texts.slice(from).join(',')}]}`;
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
      let patchPayload = null;
      for (const c of clients.values()) {
        if (c.patchCapable) {
          if (patchPayload === null) patchPayload = stripImageData(data);
          const frame = sessionFrame(c, patchPayload);
          if (frame === null) continue;
          clientWrite(c, frame);
        } else {
          if (fullText === null) fullText = JSON.stringify(data);
          clientWrite(c, sseFrame('session', fullText));
        }
      }
      return;
    }
    const frame = sseFrame(event, JSON.stringify(data));
    for (const c of clients.values()) clientWrite(c, frame);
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

  // Raw bytes + media type for GET /image from the active conversation's items.
  function resolveImage(key, itemID, index) {
    let payload;
    try {
      payload = store.activeSessionState();
    } catch {
      return null;
    }
    if (!payload || payload.key !== key || !payload.state || !Array.isArray(payload.state.items)) return null;
    const want = canonicalImageId(itemID);
    for (const item of payload.state.items) {
      if (!item || typeof item.id !== 'string' || canonicalImageId(item.id) !== want) continue;
      const images = Array.isArray(item.images) ? item.images : [];
      if (!Number.isInteger(index) || index < 0 || index >= images.length) return null;
      const img = images[index];
      if (!img || typeof img !== 'object' || typeof img.data !== 'string' || !img.data) return null;
      const body = Buffer.from(img.data, 'base64');
      if (!body.length) return null;
      const mediaType = typeof img.mediaType === 'string' && img.mediaType ? img.mediaType : 'image/png';
      return { body, mediaType };
    }
    return null;
  }

  async function call(name, payload) {
    if (name === 'send' && payload && typeof payload === 'object') {
      payload = { ...payload, attachments: materializeUploads(payload.attachments, uploads) };
    }
    return await dispatch(name, payload);
  }

  const server = http.createServer(async (req, res) => {
    try {
      if (!hostAllowed(req.headers.host)) {
        res.writeHead(403, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'Host not allowed' }));
        return;
      }
      const url = new URL(req.url || '/', 'http://localhost');
      if (req.method === 'GET' && url.pathname === '/ping') {
        res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
        res.end(JSON.stringify({ app: 'backroom', version, name: hostName, os: hostOs, running: running(), usage: usage() }));
        return;
      }
      if (req.method === 'GET' && url.pathname === '/events') {
        const patchCapable = url.searchParams.get('patch') === '1';
        const wantsGzip = /\bgzip\b/i.test(String(req.headers['accept-encoding'] || ''));
        const headers = {
          'Content-Type': 'text/event-stream; charset=utf-8',
          'Cache-Control': 'no-cache, no-transform',
          Connection: 'keep-alive',
          'X-Accel-Buffering': 'no',
        };
        if (wantsGzip) {
          headers['Content-Encoding'] = 'gzip';
          headers['Vary'] = 'Accept-Encoding';
        }
        res.writeHead(200, headers);
        // Flush after every SSE frame so compressed events stay incremental.
        const gz = wantsGzip ? zlib.createGzip({ flush: zlib.constants.Z_SYNC_FLUSH }) : null;
        if (gz) {
          gz.on('error', () => {});
          gz.pipe(res);
        }
        const client = { res, gz, patchCapable, patchKey: null, patchItems: null, patchMeta: null };
        clients.set(res, client);
        clientWrite(client, ': connected\n\n');
        // Send a full snapshot first so a fresh client can render right away.
        const state = store.serializeState();
        const session = store.activeSessionState();
        const wireSession = patchCapable ? stripImageData(session) : session;
        if (patchCapable) setPatchBaseline(client, wireSession);
        sseWrite(client, 'state', state);
        sseWrite(client, 'session', wireSession);
        let cleaned = false;
        const beat = setInterval(() => {
          clientWrite(client, ': ping\n\n');
        }, heartbeatMs);
        if (beat.unref) beat.unref();
        const cleanup = () => {
          if (cleaned) return;
          cleaned = true;
          clearInterval(beat);
          clients.delete(res);
          if (gz) {
            try {
              gz.destroy();
            } catch {}
          }
        };
        req.on('close', cleanup);
        res.on('close', cleanup);
        res.on('error', cleanup);
        if (gz) gz.on('error', cleanup);
        return;
      }
      if (req.method === 'GET' && url.pathname === '/image') {
        const key = url.searchParams.get('key');
        const itemID = url.searchParams.get('item');
        const indexRaw = url.searchParams.get('index');
        const index = indexRaw !== null && /^\d+$/.test(indexRaw) ? Number(indexRaw) : NaN;
        if (!key || !itemID || !Number.isInteger(index)) {
          res.writeHead(400, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ error: 'Bad image request' }));
          return;
        }
        const img = resolveImage(key, itemID, index);
        if (!img) {
          res.writeHead(404, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ error: 'No image' }));
          return;
        }
        res.writeHead(200, {
          'Content-Type': img.mediaType,
          'Content-Length': img.body.length,
          'Cache-Control': 'no-store',
        });
        res.end(img.body);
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
    resync,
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
          if (c.gz) c.gz.end();
          else c.res.end();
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

module.exports = { createHost, materializeUploads, hostAllowed, MAX_BODY };
