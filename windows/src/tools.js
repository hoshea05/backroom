'use strict';
// Tool metadata, folded step rows, display block grouping. Mirrors ToolGroup.swift and
// DisplayBlock in ContentView.swift. Also loaded by the window (renderer/index.html), so it must
// not use Node modules.

function baseName(p) {
  if (!p) return '';
  const trimmed = String(p).replace(/[\\/]+$/, '');
  const parts = trimmed.split(/[\\/]/);
  return parts[parts.length - 1] || '';
}

function hostOf(url) {
  try {
    return new URL(url).host;
  } catch {
    return '';
  }
}

function lineDiff(oldStr, newStr) {
  const a = oldStr === '' ? [] : String(oldStr).split('\n');
  const b = newStr === '' ? [] : String(newStr).split('\n');
  let p = 0;
  while (p < a.length && p < b.length && a[p] === b[p]) p++;
  let s = 0;
  while (s < a.length - p && s < b.length - p && a[a.length - 1 - s] === b[b.length - 1 - s]) s++;
  return [b.length - p - s, a.length - p - s]; // [added, removed]
}

function makeMeta(name, input, detail) {
  const dict = input && typeof input === 'object' ? input : {};
  const file = dict.file_path || dict.notebook_path || '';
  const short = baseName(file);
  switch (name) {
    case 'Bash': {
      const cmd = typeof dict.command === 'string' ? dict.command : '';
      const first = cmd.split('\n')[0] || cmd;
      return {
        kind: 'run',
        label: typeof dict.description === 'string' ? dict.description : first,
        path: '',
        added: 0,
        removed: 0,
        detail: '$ ' + cmd,
      };
    }
    case 'Read':
    case 'NotebookRead':
      return { kind: 'read', label: short, path: file, added: 0, removed: 0, detail };
    case 'Glob':
    case 'Grep':
    case 'LS': {
      const p = dict.pattern || dict.path || '';
      return { kind: 'search', label: p, path: '', added: 0, removed: 0, detail: p };
    }
    case 'Write': {
      const content = typeof dict.content === 'string' ? dict.content : '';
      const lines = content === '' ? 0 : content.split('\n').length;
      return { kind: 'create', label: short, path: file, added: lines, removed: 0, detail };
    }
    case 'Edit':
    case 'MultiEdit':
    case 'NotebookEdit': {
      let added = 0;
      let removed = 0;
      const edits = Array.isArray(dict.edits) ? dict.edits : [dict];
      for (const e of edits) {
        const d = lineDiff(e && e.old_string ? e.old_string : '', e && (e.new_string != null ? e.new_string : e.new_source) ? (e.new_string != null ? e.new_string : e.new_source) : '');
        added += d[0];
        removed += d[1];
      }
      return { kind: 'edit', label: short, path: file, added, removed, detail };
    }
    case 'WebFetch':
    case 'WebSearch': {
      const q = dict.query || hostOf(dict.url) || '';
      return { kind: 'web', label: q, path: '', added: 0, removed: 0, detail };
    }
    case 'Task':
    case 'Agent':
      return {
        kind: 'agent',
        label: agentLabel(dict),
        path: '',
        added: 0,
        removed: 0,
        detail: typeof dict.prompt === 'string' ? dict.prompt : '',
      };
    default:
      return { kind: 'other', label: name, path: '', added: 0, removed: 0, detail };
  }
}

// "Reviewer: check the diff", so the chat says who did it.
function agentLabel(input) {
  const what = typeof input.description === 'string' ? input.description : 'Subagent';
  const who = typeof input.subagent_type === 'string' ? input.subagent_type.replace(/-/g, ' ') : '';
  return who && who !== 'general purpose' ? `${who[0].toUpperCase()}${who.slice(1)}: ${what}` : what;
}

function thought(seconds) {
  return seconds >= 1 ? `Thought for ${Math.round(seconds)}s` : 'Thought';
}

function metaOf(item) {
  if (item && item.meta) return item.meta;
  return {
    kind: 'other',
    label: String((item && item.name) || '').replace(/^↳ /, ''),
    path: '',
    added: 0,
    removed: 0,
    detail: (item && item.summary) || '',
  };
}

function changeLine(m, home) {
  let s = String(m.path || '');
  if (home) s = s.split(home).join('~');
  if (m.added > 0) s += '  +' + m.added;
  if (m.removed > 0) s += '  −' + m.removed;
  return s;
}

function quietText(k, labels) {
  if (k === 'create') return labels.length === 1 ? 'Created ' + labels[0] : `Created ${labels.length} files`;
  if (k === 'edit') return labels.length === 1 ? 'Edited ' + labels[0] : `Edited ${labels.length} files`;
  if (k === 'read') {
    return labels.length === 1 ? 'Read ' + baseName(labels[0]) : `Read ${labels.length} files`;
  }
  return labels.length === 1 ? 'Searched ' + labels[0] : `Searched ${labels.length} patterns`;
}

function emptyRow(extra) {
  return {
    id: '',
    kind: null,
    text: '',
    labels: [],
    added: 0,
    removed: 0,
    running: false,
    failed: false,
    seconds: 0,
    steps: 0,
    fileLines: [],
    detail: '',
    ...extra,
  };
}

function stepRows(items, home) {
  const rows = [];
  const hasTools = items.some((it) => it && it.type === 'tool');
  for (const item of items) {
    if (!item) continue;
    if (item.type === 'thinking') {
      if (hasTools) continue;
      const last = rows[rows.length - 1];
      if (
        last &&
        last.kind === null &&
        last.seconds >= 0 &&
        !last.failed &&
        last.text.startsWith('Thought')
      ) {
        last.seconds += item.seconds || 0;
        last.detail += '\n\n' + (item.text || '');
        last.text = thought(last.seconds);
      } else {
        rows.push(
          emptyRow({
            id: 'k-' + item.id,
            kind: null,
            text: thought(item.seconds || 0),
            seconds: item.seconds || 0,
            detail: item.text || '',
          })
        );
      }
    } else if (item.type === 'note') {
      if (String(item.text || '').startsWith('Denied:')) {
        rows.push(emptyRow({ id: item.id, kind: null, text: item.text, failed: true, seconds: -1 }));
      }
    } else if (item.type === 'tool') {
      const m = metaOf(item);
      const name = item.name || '';
      if (name.startsWith('↳ ')) {
        let idx = -1;
        for (let i = rows.length - 1; i >= 0; i--) {
          if (rows[i].kind === 'agent') {
            idx = i;
            break;
          }
        }
        if (idx >= 0) {
          rows[idx].steps++;
          if (item.result == null) rows[idx].running = true;
          continue;
        }
      }
      const outText = item.result != null ? '\n\n' + item.result : '';
      const last = rows[rows.length - 1];
      if (
        last &&
        last.kind &&
        last.kind === m.kind &&
        ['read', 'search', 'create', 'edit'].includes(m.kind)
      ) {
        const label = m.kind === 'read' ? m.path : m.label;
        if (!last.labels.includes(label)) last.labels.push(label);
        last.running = last.running || item.result == null;
        last.failed = last.failed || !!item.isError;
        last.added += m.added || 0;
        last.removed += m.removed || 0;
        last.text = quietText(m.kind, last.labels);
        if (m.kind === 'create' || m.kind === 'edit') {
          last.fileLines.push(changeLine(m, home));
          last.detail = last.fileLines.join('\n');
        } else {
          last.detail = last.labels.join('\n');
        }
        continue;
      }
      const r = emptyRow({
        id: 't-' + item.id,
        kind: m.kind,
        labels: [m.kind === 'read' ? m.path : m.label],
        added: m.added || 0,
        removed: m.removed || 0,
        running: item.result == null,
        failed: !!item.isError,
      });
      switch (m.kind) {
        case 'run':
          r.text = m.label;
          r.detail = (m.detail || '') + outText;
          break;
        case 'read':
          r.text = quietText('read', r.labels);
          r.detail = r.labels.join('\n');
          break;
        case 'search':
          r.text = quietText('search', r.labels);
          r.detail = r.labels.join('\n') + outText;
          break;
        case 'create':
        case 'edit':
          r.text = quietText(m.kind, r.labels);
          r.fileLines = [changeLine(m, home)];
          r.detail = m.detail || '';
          break;
        case 'web':
          r.text = 'Searched the web: ' + m.label;
          r.detail = (m.detail || '') + outText;
          break;
        case 'agent':
          r.text = 'Agent: ' + m.label;
          r.detail = (m.detail || '') + outText;
          break;
        default:
          r.text = m.label + (item.summary ? '  ' + item.summary : '');
          r.detail = (item.summary || '') + outText;
          break;
      }
      rows.push(r);
    }
  }
  return rows;
}

function headline(items) {
  const created = [];
  const edited = [];
  let read = 0;
  let searched = 0;
  let ran = 0;
  let web = 0;
  let agents = 0;
  let other = 0;
  let thinking = 0;
  for (const item of items) {
    if (!item) continue;
    if (item.type === 'thinking') {
      thinking += item.seconds || 0;
    } else if (item.type === 'tool') {
      if (String(item.name || '').startsWith('↳ ')) continue;
      const m = metaOf(item);
      switch (m.kind) {
        case 'create':
          if (!created.includes(m.label)) created.push(m.label);
          break;
        case 'edit':
          if (!edited.includes(m.label)) edited.push(m.label);
          break;
        case 'read':
          read++;
          break;
        case 'search':
          searched++;
          break;
        case 'run':
          ran++;
          break;
        case 'web':
          web++;
          break;
        case 'agent':
          agents++;
          break;
        default:
          other++;
      }
    }
  }
  const files = (f) => (f.length === 1 ? f[0] : `${f.length} files`);
  const parts = [];
  const sameFiles = created.length === edited.length && created.every((f, i) => f === edited[i]);
  if (created.length > 0 && sameFiles) parts.push('created and edited ' + files(created));
  else {
    if (created.length > 0) parts.push('created ' + files(created));
    if (edited.length > 0) parts.push('edited ' + files(edited));
  }
  if (read > 0) parts.push(read === 1 ? 'read a file' : `read ${read} files`);
  if (searched > 0) parts.push(searched === 1 ? 'searched the code' : `searched ${searched} times`);
  if (ran > 0) parts.push(ran === 1 ? 'ran a command' : `ran ${ran} commands`);
  if (web > 0) parts.push(web === 1 ? 'searched the web' : `searched the web ${web} times`);
  if (agents > 0) parts.push(agents === 1 ? 'ran an agent' : `ran ${agents} agents`);
  if (other > 0) parts.push(other === 1 ? 'used a tool' : `used ${other} tools`);
  if (parts.length === 0) return thought(thinking);
  const s = parts.join(', ');
  return s[0].toUpperCase() + s.slice(1);
}

function liveLine(items) {
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i];
    if (
      item &&
      item.type === 'tool' &&
      item.result == null &&
      !String(item.name || '').startsWith('↳ ')
    ) {
      const m = metaOf(item);
      switch (m.kind) {
        case 'run':
          return m.label;
        case 'read':
          return 'Reading ' + m.label;
        case 'search':
          return 'Searching ' + m.label;
        case 'create':
          return 'Writing ' + m.label;
        case 'edit':
          return 'Editing ' + m.label;
        case 'web':
          return 'Searching the web';
        case 'agent':
          return 'Agent: ' + m.label;
        default:
          return m.label;
      }
    }
  }
  const last = items[items.length - 1];
  if (last && last.type === 'thinking') return 'Thinking…';
  return null;
}

function isFoldable(item) {
  if (!item) return false;
  if (item.type === 'tool' || item.type === 'thinking') return true;
  if (item.type === 'note') {
    const t = String(item.text || '');
    return t.startsWith('Allowed:') || t.startsWith('Auto-allowed') || t.startsWith('Denied:');
  }
  return false;
}

function groupBlocks(items) {
  const out = [];
  let run = [];
  function flush() {
    if (run.length) {
      out.push({ kind: 'tools', id: 'g-' + run[0].id, items: run });
      run = [];
    }
  }
  for (const item of items) {
    if (isFoldable(item)) run.push(item);
    else {
      flush();
      out.push({ kind: 'single', item });
    }
  }
  flush();
  return out;
}

const toolsApi = {
  makeMeta,
  lineDiff,
  stepRows,
  headline,
  liveLine,
  thought,
  metaOf,
  isFoldable,
  groupBlocks,
  baseName,
  quietText,
  changeLine,
};

if (typeof window !== 'undefined') window.BackroomTools = toolsApi;
if (typeof module !== 'undefined' && module.exports) module.exports = toolsApi;
