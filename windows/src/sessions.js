'use strict';
// Past conversations from Claude Code's transcript files
// (~/.claude-ds/projects/<slug>/<session id>.jsonl). Mirrors SessionIndex.swift.

const fs = require('fs');
const path = require('path');

function chars(s) {
  return [...String(s || '')];
}

function prefixChars(s, n) {
  const c = chars(s);
  return c.length > n ? c.slice(0, n).join('') : String(s || '');
}

function slug(p) {
  let out = '';
  for (const ch of String(p)) {
    out += /[\p{L}\p{N}]/u.test(ch) ? ch : '-';
  }
  return out;
}


function readHistory(file) {
  let data;
  try {
    data = fs.readFileSync(file, 'utf8');
  } catch {
    return [];
  }
  const out = [];
  for (const line of data.split('\n')) {
    if (!line) continue;
    let o;
    try {
      o = JSON.parse(line);
    } catch {
      continue;
    }
    if (!o || o.isSidechain === true || o.isMeta === true) continue;
    if (o.type === 'user' || o.type === 'assistant') out.push(o);
  }
  return out;
}

function excerptText(o) {
  const msg = o.message;
  if (!msg || typeof msg !== 'object') return '';
  let text = '';
  if (typeof msg.content === 'string') text = msg.content;
  else if (Array.isArray(msg.content)) {
    text = msg.content
      .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
      .map((b) => b.text)
      .filter((t) => !t.startsWith('<'))
      .join(' ');
  }
  text = text.trim();
  if (!text || text.startsWith('<')) return '';
  return text;
}

// Reads a file line by line in chunks and passes each complete line to `onLine`; stops at the
// first line where `onLine` returns a truthy value and returns it. A line longer than `maxLine`
// (e.g. a pasted image in the first message) is skipped as a whole instead of breaking parsing
// of that line or the ones after it.
function scanLines(file, onLine, { maxLine = 32 * 1024 * 1024, maxBytes = 64 * 1024 * 1024 } = {}) {
  let fd;
  try {
    fd = fs.openSync(file, 'r');
  } catch {
    return undefined;
  }
  const chunkSize = 64 * 1024;
  const buf = Buffer.alloc(chunkSize);
  let parts = [];
  let lineLen = 0;
  let tooLong = false;
  let offset = 0;
  let eof = false;
  try {
    while (offset < maxBytes) {
      let n;
      try {
        n = fs.readSync(fd, buf, 0, Math.min(chunkSize, maxBytes - offset), offset);
      } catch {
        eof = true;
        break;
      }
      if (n <= 0) {
        eof = true;
        break;
      }
      offset += n;
      let start = 0;
      for (let i = 0; i < n; i++) {
        if (buf[i] !== 0x0a) continue;
        let line = null;
        if (!tooLong) {
          const last = buf.subarray(start, i);
          line = (parts.length ? Buffer.concat([...parts, last]) : last).toString('utf8');
        }
        start = i + 1;
        parts = [];
        lineLen = 0;
        tooLong = false;
        if (line !== null) {
          const r = onLine(line);
          if (r) return r;
        }
      }
      if (start < n && !tooLong) {
        const piece = Buffer.from(buf.subarray(start, n));
        lineLen += piece.length;
        if (lineLen > maxLine) {
          parts = [];
          tooLong = true;
        } else {
          parts.push(piece);
        }
      }
    }
    // Only a line that ended with the file (not one cut off by maxBytes) is complete.
    if (eof && parts.length && !tooLong) {
      const r = onLine(Buffer.concat(parts).toString('utf8'));
      if (r) return r;
    }
  } finally {
    try {
      fs.closeSync(fd);
    } catch {}
  }
  return undefined;
}

function titleFromLine(line) {
  let o;
  try {
    o = JSON.parse(line);
  } catch {
    return null;
  }
  if (!o || o.type !== 'user' || o.isSidechain === true || o.isMeta === true) return null;
  const msg = o.message;
  if (!msg || typeof msg !== 'object') return null;
  let text = '';
  let hasImage = false;
  if (typeof msg.content === 'string') text = msg.content;
  else if (Array.isArray(msg.content)) {
    text = msg.content
      .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
      .map((b) => b.text)
      .filter((t) => !t.startsWith('<backroom-hint>'))
      .join(' ');
    hasImage = msg.content.some((b) => b && b.type === 'image');
  }
  text = text.trim();
  if (!text || text.startsWith('<')) return hasImage ? 'Image' : null;
  const one = text.replace(/\n/g, ' ');
  const c = chars(one);
  return c.length > 24 ? c.slice(0, 24).join('') + '…' : one;
}

function tail(file, limit = 14000) {
  const parts = [];
  let size = 0;
  for (const o of readHistory(file).slice().reverse()) {
    const text = excerptText(o);
    if (!text) continue;
    const line = (o.type === 'user' ? 'User: ' : 'Assistant: ') + prefixChars(text, 1500);
    parts.push(line);
    size += chars(line).length;
    if (size > limit) break;
  }
  return parts.reverse().join('\n');
}

function excerpt(file, limit = 2500) {
  let out = '';
  for (const o of readHistory(file)) {
    const text = excerptText(o);
    if (!text) continue;
    out += (o.type === 'user' ? 'User: ' : 'Assistant: ') + prefixChars(text, 600) + '\n';
    if (chars(out).length > limit) break;
  }
  return prefixChars(out, limit);
}

function createSessionIndex(paths) {
  const namesFile = path.join(paths.configDir, 'backroom-session-names.json');
  const effortsFile = path.join(paths.configDir, 'backroom-session-efforts.json');
  const titleCache = new Map();

  function folderFor(projectPath) {
    return path.join(paths.configDir, 'projects', slug(projectPath));
  }

  function names() {
    try {
      const d = JSON.parse(fs.readFileSync(namesFile, 'utf8'));
      return d && typeof d === 'object' ? d : {};
    } catch {
      return {};
    }
  }

  function rename(id, to) {
    const d = { ...names() };
    if (!to || !String(to).trim()) delete d[id];
    else d[id] = String(to);
    try {
      fs.mkdirSync(path.dirname(namesFile), { recursive: true });
      fs.writeFileSync(namesFile, JSON.stringify(d));
    } catch {
      // ignore
    }
  }

  function efforts() {
    try {
      const d = JSON.parse(fs.readFileSync(effortsFile, 'utf8'));
      return d && typeof d === 'object' && !Array.isArray(d) ? d : {};
    } catch {
      return {};
    }
  }

  // Remembers the Effort level chosen in one conversation (shared file name with the Mac line).
  function setEffort(id, raw) {
    if (!id) return;
    const d = { ...efforts() };
    if (d[id] === raw) return;
    d[id] = String(raw);
    try {
      fs.mkdirSync(path.dirname(effortsFile), { recursive: true });
      fs.writeFileSync(effortsFile, JSON.stringify(d));
    } catch {
      // ignore
    }
  }

  function messageText(msg, filterHint) {
    if (!msg) return '';
    if (typeof msg.content === 'string') return msg.content;
    if (Array.isArray(msg.content)) {
      return msg.content
        .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
        .map((b) => b.text)
        .filter((t) => !(filterHint && t.startsWith('<backroom-hint>')))
        .join(' ');
    }
    return '';
  }

  function firstPrompt(file) {
    return scanLines(file, titleFromLine) || null;
  }

  // Transcript events for showing an old conversation.
  function history(file) {
    return readHistory(file);
  }

  function tail(file, limit = 14000) {
    return tailFn(file, limit);
  }

  function excerpt(file, limit = 2500) {
    return excerptFn(file, limit);
  }

  function list(projectPath) {
    const dir = folderFor(projectPath);
    let files;
    try {
      files = fs.readdirSync(dir);
    } catch {
      return [];
    }
    const custom = names();
    const out = [];
    for (const f of files) {
      if (!f.endsWith('.jsonl')) continue;
      const file = path.join(dir, f);
      const id = f.slice(0, -6);
      let stat;
      try {
        stat = fs.statSync(file);
      } catch {
        continue;
      }
      let title;
      if (custom[id] !== undefined) {
        title = custom[id];
      } else {
        // Reading every transcript's first prompt on each refresh made the sidebar stall on
        // projects with many or large conversations; cache it until the file changes.
        const cached = titleCache.get(file);
        if (cached && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
          title = cached.title;
        } else {
          title = firstPrompt(file);
          titleCache.set(file, { mtimeMs: stat.mtimeMs, size: stat.size, title });
        }
      }
      if (!title) continue;
      out.push({ id, title, date: stat.mtimeMs, file, size: stat.size, cwd: null, fromClaude: false });
    }
    return out.sort((a, b) => b.date - a.date);
  }

  async function trash(s, deps = {}) {
    try {
      if (deps.trashItem) await deps.trashItem(s.file);
      else fs.unlinkSync(s.file);
    } catch {
      // ignore
    }
    rename(s.id, '');
  }

  return { namesFile, effortsFile, folderFor, names, rename, efforts, setEffort, firstPrompt, history, tail, excerpt, list, trash };
}

const tailFn = tail;
const excerptFn = excerpt;
module.exports = { slug, createSessionIndex, prefixChars, chars, history: readHistory, tail, excerpt, scanLines };
