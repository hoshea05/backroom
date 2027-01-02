'use strict';
// The conversation: messages and folded steps. `p` is the pane it is in (pane.js).
// Mirrors ChatTranscript.swift, MessageView.swift, ToolGroup.swift and ChatWindow.swift.

function diffHtml(added, removed) {
  if (!added && !removed) return '';
  return `<span class="diff">${added > 0 ? `<span class="diff-add">+${added}</span>` : ''}${removed > 0 ? `<span class="diff-del">−${removed}</span>` : ''}</span>`;
}

function userImageUrl(img) {
  return `data:${img.mediaType || 'image/png'};base64,${img.data}`;
}

// A pasted log or a long prompt takes over the whole chat if shown in full; fold it to a few
// lines with a Show more / Show less toggle.
const LONG_INPUT_LINES = 12;
const LONG_INPUT_CHARS = 1000;
function isLongInput(text) {
  const s = String(text || '');
  if (s.length > LONG_INPUT_CHARS) return true;
  return s.split('\n').length > LONG_INPUT_LINES;
}

// Unchanged items keep their identity between updates, so their HTML is cached by object.
function renderItem(item) {
  if (!item) return '';
  const open = ui.expandedInputs.has(item.id) || ui.expandedTools.has(item.id) || ui.openThinking.has(item.id);
  const cached = ui.itemCache.get(item);
  if (cached && cached.open === open) return cached.html;
  const html = renderItemHtml(item);
  ui.itemCache.set(item, { open, html });
  return html;
}

function renderItemHtml(item) {
  if (!item) return '';
  if (item.type === 'user') {
    let html = `<div class="user-bubble">`;
    if (item.images && item.images.length) {
      html += `<div class="user-images">${item.images
        .map((img, i) =>
          img && img.data
            ? `<img class="user-img" src="${userImageUrl(img)}" data-user-img="${esc(item.id)}" data-img-index="${i}" title="Double-click to open" />`
            : `<div class="user-img user-img-pending" data-user-img="${esc(item.id)}" data-img-index="${i}" title="Loading image…"></div>`
        )
        .join('')}</div>`;
    }
    if (item.files && item.files.length) {
      html += `<div class="user-files">${item.files
        .map((f) => `<span class="file-chip" title="${esc(f)}">${icon('doc', 12)}<span>${esc(basenameAny(f))}</span></span>`)
        .join('')}</div>`;
    }
    if (item.text) {
      const long = isLongInput(item.text);
      const open = ui.expandedInputs.has(item.id);
      const folded = long && !open;
      html += `<div class="user-text-wrap${folded ? ' folded' : ''}"><div class="user-text">${esc(folded ? item.text.slice(0, 1500) : item.text)}</div>${folded ? '<div class="user-fade"></div>' : ''}</div>`;
      if (long) {
        html += `<button type="button" class="user-toggle" data-input-toggle="${esc(item.id)}" title="${open ? 'Fold this message' : 'Show the whole message'}">${icon(open ? 'chevronDown' : 'chevronRight', 11)}<span>${open ? 'Show less' : 'Show more'}</span></button>`;
      }
    }
    html += `</div>`;
    return html;
  }
  if (item.type === 'assistant') {
    // A plan is shown as a card, not as the data it came in.
    const text = visibleText(item.text);
    if (!text.trim()) return '';
    return `<div class="assistant-block">
      <div class="md">${renderMarkdown(text)}</div>
      <button type="button" class="copy-btn" data-copy-id="${esc(item.id)}" title="Copy this reply" aria-label="Copy">${icon('copy', 12)}</button>
    </div>`;
  }
  if (item.type === 'tool') {
    const open = ui.expandedTools.has(item.id);
    const done = item.result != null;
    const status = !done ? icon('circle', 14) : item.isError ? icon('xCircle', 14) : icon('checkCircle', 14);
    return `<div class="tool-single">
      <button type="button" class="tool-single-line" data-tool-toggle="${esc(item.id)}">
        <span class="tool-status ${!done ? 'muted' : item.isError ? 'red' : 'green'}">${status}</span>
        <span class="bold mono">${esc(item.name)}</span>
        <span class="secondary mono ellipsis">${esc(item.summary || '')}</span>
      </button>
      ${open && done ? `<pre class="tool-single-result mono" data-fold="${esc(item.id)}">${esc(item.result)}</pre>` : ''}
    </div>`;
  }
  if (item.type === 'thinking') {
    const open = ui.openThinking.has(item.id);
    const label = (item.seconds || 0) >= 1 ? `Thought for ${Math.round(item.seconds)}s` : 'Thought';
    return `<div class="thinking-item">
      <button type="button" class="thinking-toggle" data-thinking-id="${esc(item.id)}">${icon(open ? 'chevronDown' : 'chevronRight', 11)}<span>${esc(label)}</span></button>
      ${open ? `<div class="thinking-text" data-fold="${esc(item.id)}">${esc(item.text || '')}</div>` : ''}
    </div>`;
  }
  if (item.type === 'note') {
    return `<div class="note-item">${esc(item.text || '')}</div>`;
  }
  return '';
}

function renderStepRow(row) {
  const open = ui.openRows.has(row.id);
  const detail = String(row.detail || '').trim();
  return `<div class="step-row">
    <button type="button" class="step-line" data-row="${esc(row.id)}" ${detail ? '' : 'disabled'}>
      ${row.running ? spin(true) : ''}
      <span class="step-text ${row.failed ? 'failed' : ''}">${esc(row.text)}</span>
      ${row.steps > 0 ? `<span class="step-steps">· ${row.steps} step${row.steps === 1 ? '' : 's'}</span>` : ''}
      ${diffHtml(row.added, row.removed)}
      ${detail ? `<span class="chev tiny">${icon(open ? 'chevronDown' : 'chevronRight', 10)}</span>` : ''}
    </button>
    ${open && detail ? `<pre class="step-detail ${row.kind === null ? 'plain' : 'mono'}" data-fold="${esc(row.id)}">${esc(detail)}</pre>` : ''}
  </div>`;
}

function renderToolGroup(p, block, live) {
  const items = block.items;
  const open = ui.openGroups.has(block.id);
  const c = p.groupCache.get(block.id);
  if (
    c &&
    c.open === open &&
    c.live === live &&
    c.foldVersion === ui.foldVersion &&
    c.items.length === items.length &&
    c.items.every((it, i) => it === items[i])
  ) {
    return c.html;
  }
  const html = renderToolGroupHtml(block, items, live, open);
  p.groupCache.set(block.id, { open, live, foldVersion: ui.foldVersion, items, html });
  return html;
}

function renderToolGroupHtml(block, items, live, open) {
  const rows = tools.stepRows(items, S ? S.home : '');
  const current = live ? tools.liveLine(items) : null;
  const headline = current || tools.headline(items);
  const added = rows.reduce((a, r) => a + (r.added || 0), 0);
  const removed = rows.reduce((a, r) => a + (r.removed || 0), 0);
  const failed = rows.some((r) => r.failed);
  let html = `<div class="tool-group">
    <button type="button" class="tool-headline" data-group="${esc(block.id)}">
      ${current && !(open && rows.some((r) => r.running)) ? spin(true) : ''}
      <span class="tool-headline-text">${esc(headline)}</span>
      ${diffHtml(added, removed)}
      ${failed ? `<span class="icon-red">${icon('alert', 14)}</span>` : ''}
      <span class="chev small">${icon(open ? 'chevronDown' : 'chevronRight', 11)}</span>
    </button>`;
  if (open && rows.length) {
    html += `<div class="tool-card" data-fold="${esc(block.id)}">`;
    rows.forEach((r, i) => {
      if (i > 0) html += `<div class="tool-divider"></div>`;
      html += renderStepRow(r);
    });
    html += `</div>`;
  }
  html += `</div>`;
  return html;
}

// ---------- Which part is laid out ----------

// Only the newest messages, and earlier ones a page at a time: laying out a long history takes
// time on every update. Rows count by their height, one for each 35 points or so.
const PAGE = 100;
// `firstBlock` is the key of the first one shown; it stays while a reply streams.

const weights = new WeakMap();
function weightOf(item) {
  if (item.type !== 'assistant' && item.type !== 'user') return 1;
  if (weights.has(item)) return weights.get(item);
  const text = item.text || '';
  const rows = 2 + Math.floor(((text.length / 110 + text.split('\n').length - 1) * 6) / 10);
  const w = item.type === 'assistant' ? rows : Math.min(8, rows) + (item.images && item.images.length ? 5 : 0);
  weights.set(item, w);
  return w;
}

const blockKey = (b) => (b.kind === 'tools' ? b.id : `${b.item.type}-${b.item.id}`);
const blockWeight = (b) => (b.kind === 'tools' ? 1 : weightOf(b.item));

function pageStart(blocks, end) {
  let i = end - 1;
  let sum = blockWeight(blocks[i]);
  while (i > 0) {
    sum += blockWeight(blocks[i - 1]);
    if (sum > PAGE) break;
    i -= 1;
  }
  return i;
}

// `following`: the reader is at the newest message, so what has piled up above can go.
function windowStart(p, blocks, following) {
  if (!blocks.length) {
    p.firstBlock = null;
    return 0;
  }
  let sum = 0;
  for (let i = blocks.length - 1; i >= 0; i--) {
    sum += blockWeight(blocks[i]);
    if (following && sum > PAGE * 2 && i < blocks.length - 1) break;
    if (blockKey(blocks[i]) === p.firstBlock) return i;
  }
  const i = pageStart(blocks, blocks.length);
  p.firstBlock = blockKey(blocks[i]);
  return i;
}

function chatBlocksOf(p, items) {
  // A conversation from Claude Code is shown as it is, step by step.
  return p.kind === 'claude' ? items.map((item) => ({ kind: 'single', item })) : tools.groupBlocks(items);
}

function showEarlier(p) {
  const s = p.shown;
  if (!s || s.loading) return;
  const blocks = chatBlocksOf(p, s.items);
  const start = windowStart(p, blocks, false);
  if (start === 0) return;
  p.firstBlock = blockKey(blocks[pageStart(blocks, start)]);
  const sc = p.els.scroll;
  const below = sc.scrollHeight - sc.scrollTop;
  p.keepScroll = true;
  renderChat(p);
  sc.scrollTop = sc.scrollHeight - below; // the message being read stays where it is
}

DO.showEarlier = (_data, el) => showEarlier(paneOf(el));

// ---------- Drawing ----------

const LOADING_HTML = `<div class="loading-row">${spin(false)}<span>Loading conversation…</span></div>`;

function introduction(p) {
  const project = activeProject();
  const provider = activeProvider().name;
  if (p.isTriage) return `I am Triage. Tell me what you want done in ${project.name}. I split it up, decide who does it, and tell you by myself how it goes, when I need you, and when it is finished.`;
  if (p.kind === 'incognito') {
    return `New incognito session. Runs on ${provider} in your home folder. The conversation is not saved, and Claude's memory is off.`;
  }
  if (project.id === GENERAL_ID) return `New session (General). Runs on ${provider} in your home folder; move it to a project anytime.`;
  return `New session in ${project.name}. Runs on ${provider}; nothing goes to Claude.`;
}

// The threads a message of the project's chat is about.
function aboutHtml(p, item) {
  const ids = (p.isTriage && p.session.about && p.session.about[item.id]) || [];
  const about = ids.map((id) => S.tasks.find((t) => t.projectID === activeProject().id && t.id.slice(0, id.length).toLowerCase() === id)).filter(Boolean);
  return about.map((t) => `<button type="button" class="about-thread" data-do="openTask" data-id="${esc(t.id)}" title="Open this thread">↳ ${esc(t.title)}</button>`).join('');
}

function chatEntries(p) {
  const { session } = p;
  if (session.loading) return [{ key: 'loading', html: LOADING_HTML }];
  const entries = [];
  const blocks = chatBlocksOf(p, session.items || []);
  if (!blocks.length) entries.push({ key: 'empty', html: `<div class="empty-hint"><div class="empty-title">${esc(p.kind === 'incognito' ? 'Incognito' : activeProject().name)}</div><div>${esc(introduction(p))}</div></div>` });
  const start = windowStart(p, blocks, p.followBottom && !p.keepScroll);
  if (start > 0) entries.push({ key: 'earlier', html: '<button type="button" class="link-btn earlier" data-do="showEarlier">Show earlier messages</button>' });
  for (let i = start; i < blocks.length; i++) {
    const b = blocks[i];
    const html = b.kind === 'tools' ? renderToolGroup(p, b, !!session.busy && i === blocks.length - 1) : renderItem(b.item);
    const about = b.kind === 'tools' || !html ? '' : aboutHtml(p, b.item);
    if (about) entries.push({ key: 'about-' + b.item.id, html: `<div class="about-threads">${about}</div>` });
    if (html) entries.push({ key: blockKey(b), html });
  }
  // The line of a running step has a spinner of its own.
  const last = blocks[blocks.length - 1];
  if (session.busy && !(last && last.kind === 'tools' && tools.liveLine(last.items))) {
    entries.push({ key: 'working', html: `<div class="working-row">${spin(false)}<span>Working…</span></div>` });
  }
  return entries;
}

function showChatLoading(p) {
  p.lastChatKey = null;
  p.chatBlocks = patchBlocks(p.els.inner, [{ key: 'loading', html: LOADING_HTML }], p.chatBlocks, false);
}

function renderChat(p) {
  const session = p.shown;
  if (!session) {
    // The conversation normally follows within a frame; only show the spinner when it doesn't.
    p.keepScroll = false;
    if (!p.loadingTimer) p.loadingTimer = setTimeout(() => showChatLoading(p), 120);
    return;
  }
  clearTimeout(p.loadingTimer);
  p.loadingTimer = null;
  const sameChat = p.lastChatKey === session.key;
  if (!sameChat) {
    p.groupCache.clear();
    p.firstBlock = null;
  }
  // Only what is new in an open conversation fades in, not a history being opened.
  const animate = sameChat && !p.chatBlocks.has('loading');
  p.chatBlocks = patchBlocks(p.els.inner, chatEntries(p), p.chatBlocks, animate);
  p.lastChatKey = session.key;
  // Follow the newest message only when the owner is at the bottom, and keep the reading spot
  // when a fold is opened or closed.
  const sc = p.els.scroll;
  const keepSpot = p.keepScroll;
  p.keepScroll = false;
  if (!keepSpot && (p.scrollToBottomPending || p.followBottom)) {
    sc.scrollTop = sc.scrollHeight;
    p.scrollToBottomPending = false;
    p.followBottom = true;
  } else {
    p.followBottom = sc.scrollHeight - sc.scrollTop - sc.clientHeight < 80;
  }
  updateJumpButton(p);
}

// Open or close one fold in the chat; its content fades in when it opens.
function toggleFold(set, id, el) {
  const p = paneOf(el);
  const opening = !set.has(id);
  if (opening) set.add(id);
  else set.delete(id);
  ui.foldVersion += 1;
  p.keepScroll = true;
  const block = el.closest('.chat-inner > *');
  renderChat(p);
  if (!opening || !block) return;
  const content = [...block.querySelectorAll('[data-fold]')].find((n) => n.getAttribute('data-fold') === id);
  if (content) content.classList.add('opening');
}

function updateJumpButton(p) {
  const sc = p.els.scroll;
  const dist = sc.scrollHeight - sc.scrollTop - sc.clientHeight;
  p.els.jump.classList.toggle('away', dist <= 260);
}

function wireChat(p) {
  const { inner } = p.els;
  inner.addEventListener('click', (e) => {
    const group = e.target.closest('.tool-headline');
    if (group) {
      toggleFold(ui.openGroups, group.getAttribute('data-group'), group);
      return;
    }
    const row = e.target.closest('.step-line');
    if (row) {
      if (!row.disabled) toggleFold(ui.openRows, row.getAttribute('data-row'), row);
      return;
    }
    const think = e.target.closest('.thinking-toggle');
    if (think) {
      toggleFold(ui.openThinking, think.getAttribute('data-thinking-id'), think);
      return;
    }
    const inputTgl = e.target.closest('.user-toggle');
    if (inputTgl) {
      toggleFold(ui.expandedInputs, inputTgl.getAttribute('data-input-toggle'), inputTgl);
      return;
    }
    const tgl = e.target.closest('.tool-single-line');
    if (tgl) {
      toggleFold(ui.expandedTools, tgl.getAttribute('data-tool-toggle'), tgl);
      return;
    }
    const copy = e.target.closest('.copy-btn');
    if (copy) {
      const id = copy.getAttribute('data-copy-id');
      const item = p.session && (p.session.items || []).find((it) => it.type === 'assistant' && it.id === id);
      if (item) {
        api.copyText(visibleText(item.text));
        copy.innerHTML = icon('check', 12);
        setTimeout(() => {
          if (copy && copy.isConnected) copy.innerHTML = icon('copy', 12);
        }, 1200);
      }
      return;
    }
  });
  inner.addEventListener('dblclick', (e) => {
    const img = e.target.closest('.user-img');
    if (!img || !p.session) return;
    const item = (p.session.items || []).find((it) => it.type === 'user' && it.id === img.getAttribute('data-user-img'));
    const idx = Number(img.getAttribute('data-img-index'));
    const data = item && item.images && item.images[idx];
    if (data && data.data) action('openTempImage', { data: data.data, mediaType: data.mediaType, key: p.key }).catch(() => {});
  });

  const sc = p.els.scroll;
  sc.addEventListener('scroll', () => {
    const dist = sc.scrollHeight - sc.scrollTop - sc.clientHeight;
    // A resize reflows the chat and can fire scroll events of its own; those must not count
    // as the owner scrolling away, or the next update would stop following the newest message.
    if (!p.ignoreScrollUntil || Date.now() > p.ignoreScrollUntil) p.followBottom = dist < 80;
    if (sc.scrollTop < 40 && !p.followBottom) showEarlier(p);
    updateJumpButton(p);
  });
  p.els.jump.innerHTML = icon('arrowDown', 15);
  p.els.jump.addEventListener('click', () => {
    p.ignoreScrollUntil = Date.now() + 600; // the glide down is not the owner scrolling away
    p.followBottom = true;
    p.firstBlock = null;
    renderChat(p);
    sc.scrollTo({ top: sc.scrollHeight, behavior: 'smooth' });
  });
  // The window or the panel beside it was made wider or narrower.
  let resizeTimer = null;
  new ResizeObserver(() => {
    p.ignoreScrollUntil = Date.now() + 400;
    resizeTextarea(p);
    if (p.followBottom) sc.scrollTop = sc.scrollHeight;
    updateJumpButton(p);
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(() => {
      p.ignoreScrollUntil = 0;
      if (p.followBottom) sc.scrollTop = sc.scrollHeight;
      else p.followBottom = sc.scrollHeight - sc.scrollTop - sc.clientHeight < 80;
      updateJumpButton(p);
    }, 150);
  }).observe(sc);
}

function roleName(role) {
  const words = String(role || '').replace(/-/g, ' ');
  return words.slice(0, 1).toUpperCase() + words.slice(1);
}
