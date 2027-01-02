'use strict';
// What a task changed, file by file, compared with the branch it goes back to.
// Mirrors GitChanges.swift.

const { ENGLISH } = require('./say');

// Only the first lines of a file are kept.
const LINE_LIMIT = 3000;

// `numstat` is the output of `git diff --numstat -z`, `patch` of `git diff`; both list the files
// in the same order, and only the first one has their exact names.
// Lines are { kind: 'same' | 'added' | 'removed' | 'gap', old, new, text }.
function parseChanges(numstat, patch) {
  const files = [];
  const fields = numstat.split('\0');
  for (let i = 0; i < fields.length && fields[i]; i++) {
    const m = /^([^\t]*)\t([^\t]*)\t([\s\S]*)$/.exec(fields[i]);
    if (!m) break;
    const f = { path: m[3], oldPath: null, status: 'M', added: Number(m[1]) || 0, deleted: Number(m[2]) || 0 };
    Object.assign(f, { binary: m[1] === '-', lines: [], cut: false });
    if (!m[3]) Object.assign(f, { oldPath: fields[i + 1], path: fields[i + 2], status: 'R' });
    if (!m[3]) i += 2;
    files.push(f);
  }
  let f = null;
  let next = 0;
  let oldNo = 0;
  let newNo = 0;
  let inHunk = false;
  for (const raw of patch.split('\n')) {
    const line = raw.endsWith('\r') ? raw.slice(0, -1) : raw;
    if (line.startsWith('diff --git ')) {
      f = files[next++] || null;
      inHunk = false;
      continue;
    }
    if (!f) continue;
    const hunk = /^@@ -(\d+)(?:,\d+)? \+(\d+)/.exec(line);
    if (hunk) {
      oldNo = Number(hunk[1]);
      newNo = Number(hunk[2]);
      if (inHunk) f.lines.push({ kind: 'gap', old: null, new: null, text: '' });
      inHunk = true;
      continue;
    }
    if (!inHunk) {
      if (line.startsWith('new file')) f.status = 'A';
      if (line.startsWith('deleted file')) f.status = 'D';
      continue;
    }
    if (f.lines.length >= LINE_LIMIT) {
      f.cut = true;
      continue;
    }
    const text = line.slice(1);
    if (line[0] === '+') f.lines.push({ kind: 'added', old: null, new: newNo++, text });
    else if (line[0] === '-') f.lines.push({ kind: 'removed', old: oldNo++, new: null, text });
    else if (line[0] === ' ') f.lines.push({ kind: 'same', old: oldNo++, new: newNo++, text });
    // Anything else is "\ No newline at end of file".
  }
  const sum = (key) => files.reduce((n, x) => n + x[key], 0);
  return { files, added: sum('added'), deleted: sum('deleted') };
}

const SIGNS = { same: '  ', added: '+ ', removed: '- ' };

// The changes as text, for Triage: every file with its lines, cut where it gets long.
function excerpt(changes, { perFile = 4000, total = 14000, say = ENGLISH } = {}) {
  let out = '';
  const left = [];
  for (const f of changes.files) {
    if (out.length >= total) {
      left.push(f.path);
      continue;
    }
    const room = Math.min(perFile, total - out.length);
    let body = '';
    let { cut } = f;
    for (const l of f.lines) {
      const line = l.kind === 'gap' ? '  …' : SIGNS[l.kind] + l.text;
      if (body.length + line.length >= room) {
        cut = true;
        break;
      }
      body += line + '\n';
    }
    out += `=== ${f.path} (${f.status}, +${f.added} -${f.deleted})\n${body}${cut ? say('(cut here; read the rest yourself)', '（到这里截断，其余的自己读）') + '\n' : ''}`;
  }
  return out + (left.length ? say('Not shown, read them yourself: ', '没有列出、需要自己读的：') + left.join(', ') : '');
}

// The owner's remarks on single lines, as one message for the agent.
// A remark is { path, line, removed, code, text }; removed = the line is in the old version only.
function commentMessage(comments, say = ENGLISH) {
  return (
    say('Review comments on your changes. Address each one:', '对你改动的批注，每一条都要处理：') +
    '\n\n' +
    comments
      .map(
        (c) =>
          `- ${c.path}:${c.line}${c.removed ? say(' (removed line)', '（已删除的行）') : ''} \`${c.code.trim().slice(0, 120)}\`\n  ` + c.text.replace(/\n/g, '\n  ')
      )
      .join('\n')
  );
}

module.exports = { LINE_LIMIT, parseChanges, excerpt, commentMessage };
