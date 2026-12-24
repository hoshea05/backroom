'use strict';
// Small, safe Markdown renderer for chat, plans and the FAQ (headings, tables, code blocks,
// lists, emphasis, links, blockquotes). Remote images are never fetched; a label is shown.

const { highlight } = typeof window === 'undefined' ? require('./highlight') : window.BackroomCode;

function escapeHtml(s) {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

// Where the pictures and pages a text names are, while the manual is rendered.
let folder = null;

function inline(src) {
  const codeSpans = [];
  let text = String(src).replace(/`([^`]+)`/g, (_m, code) => {
    codeSpans.push('<code>' + escapeHtml(code) + '</code>');
    return '\u0000CODE' + (codeSpans.length - 1) + '\u0000';
  });
  text = escapeHtml(text);
  // Images: never fetch; show a photo label instead. The manual brings its own.
  text = text.replace(/!\[([^\]]*)\]\(([^)\s]+)[^)]*\)/g, (_m, alt, url) => {
    if (folder && /^[\w./-]+$/.test(url) && !url.includes('..')) return `<img class="md-image" src="${folder}/${url}" alt="${alt}" />`;
    let name = alt || '';
    if (!name) {
      try {
        const parts = String(url).split('/');
        name = decodeURIComponent(parts[parts.length - 1] || 'image');
      } catch {
        name = 'image';
      }
    }
    return '<span class="md-image-label">[image: ' + escapeHtml(name) + ']</span>';
  });
  // Links.
  text = text.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_m, label, url) => {
    if (/^https?:\/\//i.test(url) || (folder && /^[\w-]+\.md$/.test(url))) {
      return '<a href="#" class="md-link" data-href="' + url.replace(/"/g, '&quot;') + '">' + label + '</a>';
    }
    return label;
  });
  // Bold / italic / strikethrough.
  text = text.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
  text = text.replace(/__([^_]+)__/g, '<strong>$1</strong>');
  text = text.replace(/~~([^~]+)~~/g, '<del>$1</del>');
  text = text.replace(/(^|[^*])\*([^*\n]+)\*(?!\*)/g, '$1<em>$2</em>');
  text = text.replace(/(^|[^_\w])_([^_\n]+)_(?![\w_])/g, '$1<em>$2</em>');
  // Autolinks.
  text = text.replace(/(^|[\s(])(https?:\/\/[^\s<)]+)/g, (_m, pre, url) => {
    return pre + '<a href="#" class="md-link" data-href="' + url.replace(/"/g, '&quot;') + '">' + url + '</a>';
  });
  text = text.replace(/\u0000CODE(\d+)\u0000/g, (_m, i) => codeSpans[Number(i)] || '');
  return text.replace(/\n/g, '<br>');
}

function splitTableRow(line) {
  let s = line.trim();
  if (s.startsWith('|')) s = s.slice(1);
  if (s.endsWith('|')) s = s.slice(0, -1);
  const cells = [];
  let cur = '';
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (ch === '\\' && s[i + 1] === '|') {
      cur += '|';
      i++;
    } else if (ch === '|') {
      cells.push(cur.trim());
      cur = '';
    } else cur += ch;
  }
  cells.push(cur.trim());
  return cells;
}

function isTableSeparator(line) {
  return /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$/.test(line) && line.includes('-');
}

function isSpecialStart(line) {
  return (
    /^\s{0,3}#{1,6}\s+/.test(line) ||
    /^\s*```/.test(line) ||
    /^\s*>/.test(line) ||
    /^\s*([-*_])(\s*\1){2,}\s*$/.test(line) ||
    /^\s*([-*+]|\d+[.)])\s+/.test(line)
  );
}

function renderList(lines) {
  // Build nested lists based on indentation.
  let html = '';
  const stack = []; // {indent, type:'ul'|'ol'}
  let openItem = false;
  function closeItem() {
    if (openItem) {
      html += '</li>';
      openItem = false;
    }
  }
  for (const raw of lines) {
    const m = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/.exec(raw);
    if (!m) {
      if (openItem) html += '<br>' + inline(raw.trim());
      continue;
    }
    const indent = m[1].replace(/\t/g, '    ').length;
    const ordered = /^\d/.test(m[2]);
    let body = m[3];
    while (stack.length && indent < stack[stack.length - 1].indent) {
      closeItem();
      html += stack.pop().type === 'ol' ? '</ol>' : '</ul>';
    }
    const top = stack[stack.length - 1];
    if (!top || indent > top.indent) {
      closeItem();
      const type = ordered ? 'ol' : 'ul';
      stack.push({ indent, type });
      html += ordered ? '<ol>' : '<ul>';
    } else if (indent === top.indent && top.type !== (ordered ? 'ol' : 'ul')) {
      closeItem();
      html += top.type === 'ol' ? '</ol>' : '</ul>';
      stack.pop();
      const type = ordered ? 'ol' : 'ul';
      stack.push({ indent, type });
      html += ordered ? '<ol>' : '<ul>';
    } else {
      closeItem();
    }
    let prefix = '';
    const task = /^\[([ xX])\]\s+(.*)$/.exec(body);
    if (task) {
      prefix = task[1].toLowerCase() === 'x' ? '☑ ' : '☐ ';
      body = task[2];
    }
    html += '<li>' + prefix + inline(body);
    openItem = true;
  }
  closeItem();
  while (stack.length) html += stack.pop().type === 'ol' ? '</ol>' : '</ul>';
  return html;
}

// The language, a Copy button and the code in colours.
function codeBlock(code, lang) {
  return (
    `<div class="code-card${lang ? '' : ' plain'}"><div class="code-head"><span>${escapeHtml(lang)}</span><button type="button" class="code-copy" title="Copy code">Copy</button></div>` +
    `<pre class="md-code"><code>${highlight(code, lang)}</code></pre></div>`
  );
}

function renderBlocks(src) {
  const lines = String(src).replace(/\r\n?/g, '\n').split('\n');
  let html = '';
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) {
      i++;
      continue;
    }
    // Fenced code block.
    const fence = /^\s*```(\S*)/.exec(line);
    if (fence) {
      const lang = fence[1] || '';
      i++;
      const code = [];
      while (i < lines.length && !/^\s*```/.test(lines[i])) {
        code.push(lines[i]);
        i++;
      }
      if (i < lines.length) i++;
      html += codeBlock(code.join('\n'), lang);
      continue;
    }
    // Heading.
    const heading = /^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$/.exec(line);
    if (heading) {
      const level = Math.min(heading[1].length, 4);
      html += `<h${level}>${inline(heading[2])}</h${level}>`;
      i++;
      continue;
    }
    // Horizontal rule.
    if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
      html += '<hr>';
      i++;
      continue;
    }
    // Table.
    if (line.includes('|') && i + 1 < lines.length && isTableSeparator(lines[i + 1])) {
      const header = splitTableRow(line);
      i += 2;
      const rows = [];
      while (i < lines.length && lines[i].trim() && lines[i].includes('|')) {
        rows.push(splitTableRow(lines[i]));
        i++;
      }
      html += '<table class="md-table"><thead><tr>' + header.map((c) => '<th>' + inline(c) + '</th>').join('') + '</tr></thead><tbody>';
      for (const r of rows) {
        html += '<tr>' + r.map((c) => '<td>' + inline(c) + '</td>').join('') + '</tr>';
      }
      html += '</tbody></table>';
      continue;
    }
    // Blockquote.
    if (/^\s*>/.test(line)) {
      const quoted = [];
      while (i < lines.length && /^\s*>/.test(lines[i])) {
        quoted.push(lines[i].replace(/^\s*>\s?/, ''));
        i++;
      }
      html += '<blockquote>' + renderBlocks(quoted.join('\n')) + '</blockquote>';
      continue;
    }
    // List.
    if (/^\s*([-*+]|\d+[.)])\s+/.test(line)) {
      const listLines = [];
      while (i < lines.length) {
        const l = lines[i];
        if (/^\s*([-*+]|\d+[.)])\s+/.test(l) || (/^\s{2,}\S/.test(l) && listLines.length)) {
          listLines.push(l);
          i++;
        } else break;
      }
      html += renderList(listLines);
      continue;
    }
    // Paragraph: collect until a blank line or a special block starts.
    const para = [];
    while (i < lines.length && lines[i].trim() && (para.length === 0 || !isSpecialStart(lines[i]))) {
      if (para.length && lines[i].includes('|') && i + 1 < lines.length && isTableSeparator(lines[i + 1])) break;
      para.push(lines[i]);
      i++;
    }
    if (para.length) html += '<p>' + inline(para.join('\n')) + '</p>';
    else i++;
  }
  return html;
}

// `from`: a folder of ours that relative links and pictures in the text belong to.
function renderMarkdownImpl(src, from = null) {
  folder = from;
  try {
    return renderBlocks(src || '');
  } finally {
    folder = null;
  }
}

if (typeof window !== 'undefined') window.BackroomMarkdown = { renderMarkdown: renderMarkdownImpl };
if (typeof module !== 'undefined' && module.exports) module.exports = { renderMarkdown: renderMarkdownImpl };
