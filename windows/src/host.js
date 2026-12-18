'use strict';
// Embedded Backroom host: lets another Backroom on the same Tailscale network view and
// control this machine's store. Plain HTTP + Server-Sent Events, bound to the Tailscale
// address only (no other interface can reach it).
//
//   GET  /ping    -> { app, version, name, os, running, usage }
//   GET  /events  -> SSE: first `state` and `session`, then live updates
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
  const clients = new Set();
  const version = info.version || '';
  const hostName = info.name || os.hostname();
  const hostOs = info.os || process.platform;
  const running = typeof info.running === 'function' ? info.running : () => 0;
  // This machine's own daily spend history (raw, { 'yyyy-MM-dd': CNY }), for the shared pace.
  const usage = typeof info.usage === 'function' ? info.usage : () => ({});
  const uploads = uploadDir || path.join(os.tmpdir(), 'backroom-uploads');

  function broadcast(event, data) {
    for (const res of clients) sseWrite(res, event, data);
  }

  // Streaming emits a session change per stdout chunk (dozens a second, each a full snapshot).
  // Coalesce pushes to at most one pair per pushMs so the network and the other machine's UI
  // only ever see the newest snapshot.
  let pendingState = null;
  let pendingSession = null;
  let flushTimer = null;

  function flushPending() {
    flushTimer = null;
    const s = pendingState;
    const se = pendingSession;
    pendingState = null;
    pendingSession = null;
    if (!clients.size) return;
    if (s !== null) broadcast('state', s);
    if (se !== null) broadcast('session', se);
  }

  function schedule(event, data) {
    if (event === 'state') pendingState = data;
    else pendingSession = data;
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
        clients.add(res);
        // Send a full snapshot first so a fresh client can render right away.
        sseWrite(res, 'state', store.serializeState());
        sseWrite(res, 'session', store.activeSessionState());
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
      for (const res of clients) {
        try {
          res.end();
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
