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
    let fd;
    try {
      fd = fs.openSync(file, 'r');
    } catch {
      return null;
    }
    try {
      const buf = Buffer.alloc(256 * 1024);
      const n = fs.readSync(fd, buf, 0, buf.length, 0);
      const data = buf.subarray(0, n).toString('utf8');
      for (const line of data.split('\n')) {
        let o;
        try {
          o = JSON.parse(line);
        } catch {
          continue;
        }
        if (!o || o.type !== 'user' || o.isSidechain === true || o.isMeta === true) continue;
        const msg = o.message;
        if (!msg || typeof msg !== 'object') continue;
        let text = '';
        if (typeof msg.content === 'string') text = msg.content;
        else if (Array.isArray(msg.content)) {
          text = msg.content
            .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
            .map((b) => b.text)
            .filter((t) => !t.startsWith('<backroom-hint>'))
            .join(' ');
        }
        text = text.trim();
        if (!text || text.startsWith('<')) continue;
        const one = text.replace(/\n/g, ' ');
        const c = chars(one);
        return c.length > 24 ? c.slice(0, 24).join('') + '…' : one;
      }
    } finally {
      try {
        fs.closeSync(fd);
      } catch {}
    }
    return null;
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
      const title = custom[id] !== undefined ? custom[id] : firstPrompt(file);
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

  return { namesFile, folderFor, names, rename, firstPrompt, history, tail, excerpt, list, trash };
}

const tailFn = tail;
const excerptFn = excerpt;
module.exports = { slug, createSessionIndex, prefixChars, chars, history: readHistory, tail, excerpt };
