'use strict';
// Past conversations from Claude Code's transcript files
// (~/.claude-ds/projects/<slug>/<session id>.jsonl). Mirrors SessionIndex.swift.

const fs = require('fs');
const path = require('path');
const { readJson, writeJson } = require('./jsonfile');
const { asThinking } = require('./models');
const { asModelChoice } = require('./modelchoice');

function chars(s) {
  return [...String(s || '')];
}

function prefixChars(s, n) {
  const c = chars(s);
  return c.length > n ? c.slice(0, n).join('') : String(s || '');
}

// Claude Code's folder name for a project path: everything but a-z, A-Z and 0-9 becomes '-', Chinese too.
function slug(p) {
  return String(p).replace(/[^A-Za-z0-9]/g, '-');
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
    // A message Claude read in the middle of a turn is stored as an attachment.
    const a = o.type === 'attachment' ? o.attachment : null;
    if (a && a.type === 'queued_command' && a.commandMode === 'prompt' && a.prompt) {
      out.push({ type: 'user', message: { role: 'user', content: a.prompt } });
      continue;
    }
    if (o.type === 'user' || o.type === 'assistant') out.push(o);
  }
  return out;
}

// Not every "user" message was written by the owner: Claude Code and Backroom put notices of
// their own there. They start with a known tag; anything else in angle brackets is the owner's.
const INTERNAL = [
  '<backroom-',
  '<task-notification',
  '<command-',
  '<local-command',
  '<system-reminder',
  '<bash-',
  '<user-prompt-submit-hook',
  '<ide_',
  '<user-memory',
  '[Request interrupted by user',
  // What Backroom tells an agent between two stretches (see taskplan.js).
  'Checkpoint from Backroom, not from the owner.',
  'You also changed files that are not in the plan for this part:',
  '这是 Backroom 的检查点，不是用户说的。',
  '你还改了这一部分计划之外的文件：',
];
const isInternal = (text) =>
  INTERNAL.some((tag) => text.startsWith(tag)) ||
  (text.startsWith('The check failed: ') && text.endsWith('say so and change nothing.')) ||
  (text.startsWith('检查没有通过：') && text.endsWith('就说明这一点，什么都不要改。'));

function excerptText(o) {
  const msg = o.message;
  if (!msg || typeof msg !== 'object') return '';
  let text = '';
  if (typeof msg.content === 'string') text = msg.content;
  else if (Array.isArray(msg.content)) {
    text = msg.content
      .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
      .map((b) => b.text)
      .filter((t) => !isInternal(t))
      .join(' ');
  }
  text = text.trim();
  if (!text || isInternal(text)) return '';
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
      .filter((t) => !isInternal(t))
      .join(' ');
    hasImage = msg.content.some((b) => b && b.type === 'image');
  }
  text = text.trim();
  if (!text || isInternal(text)) return hasImage ? 'Image' : null;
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
  const thinkingFile = path.join(paths.configDir, 'backroom-session-thinking.json');
  const modelFile = path.join(paths.configDir, 'backroom-session-model.json');
  const titleCache = new Map();

  function folderFor(projectPath) {
    return path.join(paths.configDir, 'projects', slug(projectPath));
  }

  // The transcript of a conversation that ran in `workdir`. Claude Code names its folders itself,
  // so when the expected one does not have it, the others are searched. null = there is none.
  function transcript(id, workdir) {
    const expected = path.join(folderFor(workdir), id + '.jsonl');
    if (fs.existsSync(expected)) return expected;
    const root = path.join(paths.configDir, 'projects');
    try {
      return fs.readdirSync(root).map((d) => path.join(root, d, id + '.jsonl')).find((f) => fs.existsSync(f)) || null;
    } catch {
      return null;
    }
  }

  function names() {
    return readJson(namesFile, {});
  }

  function rename(id, to) {
    const d = { ...names() };
    if (!to || !String(to).trim()) delete d[id];
    else d[id] = String(to);
    writeJson(namesFile, d);
  }

  function efforts() {
    const d = readJson(effortsFile, {});
    return Array.isArray(d) ? {} : d;
  }

  // Remembers the Effort level chosen in one conversation (shared file name with the Mac line).
  function setEffort(id, raw) {
    if (!id) return;
    const d = { ...efforts() };
    if (d[id] === raw) return;
    d[id] = String(raw);
    writeJson(effortsFile, d);
  }

  // Thinking depth the owner picked for a conversation; null = automatic.
  function thinking(id) {
    return asThinking(readJson(thinkingFile, {})[id]);
  }

  function setThinking(id, value) {
    const d = readJson(thinkingFile, {});
    if (!id || (d[id] || null) === (value || null)) return;
    if (value) d[id] = value;
    else delete d[id];
    writeJson(thinkingFile, d);
  }

  // The model the owner chose for a conversation; null = Auto, which is not written down.
  function modelChoice(id) {
    return asModelChoice(readJson(modelFile, {})[id]);
  }

  function setModelChoice(id, choice) {
    const d = readJson(modelFile, {});
    const value = choice === 'auto' ? undefined : choice || undefined;
    if (!id || d[id] === value) return;
    if (value) d[id] = value;
    else delete d[id];
    writeJson(modelFile, d);
  }

  function firstPrompt(file) {
    return scanLines(file, titleFromLine) || null;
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
        // projects with many or large conversations; cache it. A
        // file only grows, so the first message stays what it is.
        const cached = titleCache.get(file);
        if (cached && ((cached.title && stat.size >= cached.size) || (cached.mtimeMs === stat.mtimeMs && cached.size === stat.size))) {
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

  return { namesFile, effortsFile, folderFor, transcript, thinking, setThinking, modelChoice, setModelChoice, names, rename, efforts, setEffort, firstPrompt, history: readHistory, tail, excerpt, list, trash };
}

module.exports = { slug, createSessionIndex, isInternal, prefixChars, chars, history: readHistory, tail, excerpt, scanLines };
