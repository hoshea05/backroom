'use strict';
// Backroom window: sidebar, chat, cards, composer, info panel, settings and FAQ.
// A view over the state pushed by the main process (mirrors ContentView.swift & friends).

const api = window.backroom;
const action = api.action;
const icon = window.icon;
const renderMarkdown = window.BackroomMarkdown.renderMarkdown;
const pure = api.pure;
const tools = window.BackroomTools;

const GENERAL_ID = '00000000-0000-0000-0000-000000000001';

const config = api.config;
const EFFORTS = config.efforts;
const EFFORT_HELP = Object.fromEntries(EFFORTS.map((e) => [e.raw, e.help]));
const PERM_MODES = config.permModes;
const EDIT_TOOLS = new Set(config.editTools);

let S = null;
let session = null;
let activeKey = null;
let lastTerminal = null;

const ui = {
  drafts: new Map(),
  attachments: new Map(),
  openGroups: new Set(),
  openRows: new Set(),
  openThinking: new Set(),
  expandedTools: new Set(),
  expandedInputs: new Set(),
  showAllOutputs: new Set(),
  dismissedGuard: new Map(),
  modeMenuOpen: false,
  peakOpen: false,
  settingsOpen: false,
  settingsTab: 'general',
  settingsProviders: [],
  settingsSelected: null,
  settingsAddOpen: false,
  keyStatus: {},
  keySavedText: {},
  importReport: '',
  modal: null,
  alertMessage: null,
  guardWorking: false,
  guardFailed: false,
  question: {},
  dragId: null,
  followBottom: true,
  scrollToBottomPending: false,
  keepScroll: false,
  ignoreScrollUntil: 0,
  inspectorSelKey: null,
  saveDraftTimer: null,
  activeQuestionReqId: null,
  composing: false,
  itemCache: new WeakMap(),
  groupCache: new Map(),
  foldVersion: 0,
  chatBlocks: new Map(),
  inspBlocks: new Map(),
  lastChatKey: null,
  chatLoadingTimer: null,
  toolbarHtml: '',
  lastSidebarHtml: '',
  cardsHtml: '',
  appliedZoom: null,
  queueHtml: '',
  attHtml: '',
  slashHtml: '',
  sessionRenderTimer: null,
};

let composerDraft = '';
let composerAttachments = [];

// ---------- Small helpers ----------

function $(id) {
  return document.getElementById(id);
}

function esc(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

const SPIN_MS = 800;
function spin(mini) {
  return `<span class="spinner${mini ? ' mini' : ''}"></span>`;
}

// A spinner that is redrawn joins the others at the same angle instead of restarting from 0°.
function syncSpinners(root) {
  const delay = `-${Math.round(performance.now()) % SPIN_MS}ms`;
  root.querySelectorAll('.spinner').forEach((n) => {
    n.style.animationDelay = delay;
  });
}

function nodeFromHtml(html) {
  const t = document.createElement('template');
  t.innerHTML = html.trim();
  syncSpinners(t.content);
  return t.content.firstElementChild;
}

// Replace only the children after the ones that are still the same, so text selected in the
// finished part of a streaming reply stays selected.
function patchChildren(el, next) {
  let a = el.firstChild;
  let b = next.firstChild;
  while (a && b && a.isEqualNode(b)) {
    a = a.nextSibling;
    b = b.nextSibling;
  }
  while (a) {
    const dead = a;
    a = a.nextSibling;
    dead.remove();
  }
  while (b) {
    const add = b;
    b = b.nextSibling;
    el.appendChild(add);
  }
}

// Make `box` show `entries` ([{ key, html }], one root element each), touching only what
// changed. `blocks` (key -> { html, node }) is what the box holds now; returns the new map.
function patchBlocks(box, entries, blocks, animate) {
  const next = new Map();
  for (const e of entries) {
    let key = e.key;
    while (next.has(key)) key += '+';
    next.set(key, { html: e.html, node: null });
  }
  for (const [key, old] of blocks) if (!next.has(key)) old.node.remove();
  let cursor = box.firstChild;
  for (const [key, cur] of next) {
    const old = blocks.get(key);
    if (old) {
      cur.node = old.node;
      if (old.html !== cur.html) {
        const fresh = nodeFromHtml(cur.html);
        const md = cur.node.querySelector(':scope > .md');
        const freshMd = md && fresh.querySelector(':scope > .md');
        if (freshMd) patchChildren(md, freshMd);
        else cur.node.replaceChildren(...fresh.childNodes);
      }
    } else {
      cur.node = nodeFromHtml(cur.html);
      if (animate) cur.node.classList.add('enter');
    }
    if (cur.node === cursor) cursor = cursor.nextSibling;
    else box.insertBefore(cur.node, cursor);
  }
  return next;
}

function uid() {
  if (crypto.randomUUID) return crypto.randomUUID();
  return 'id-' + Math.random().toString(36).slice(2) + Date.now();
}

const basenameAny = tools.baseName;

function tilde(p) {
  if (!p || !S) return p || '';
  const home = S.home;
  if (p === home) return '~';
  if (p.startsWith(home + '/') || p.startsWith(home + '\\')) return '~' + p.slice(home.length);
  if (p.toLowerCase().startsWith(home.toLowerCase() + '\\')) return '~' + p.slice(home.length);
  return p;
}

function activeProvider() {
  if (!S) return {};
  return S.providers.find((p) => p.id === S.activeProviderId) || S.providers[0] || {};
}

function activeProject() {
  if (!S || !S.selection) return S ? S.projects[0] : null;
  return S.projects.find((p) => p.id === S.selection.projectId) || S.projects[0] || null;
}

const rtf = new Intl.RelativeTimeFormat(undefined, { numeric: 'auto' });
function relativeTime(ms) {
  const diff = Date.now() - ms;
  const future = diff < 0;
  const sec = Math.round(Math.abs(diff) / 1000);
  const sign = future ? 1 : -1;
  if (sec < 45) return 'now';
  if (sec < 3600) return rtf.format(sign * Math.round(sec / 60), 'minute');
  if (sec < 86400) return rtf.format(sign * Math.round(sec / 3600), 'hour');
  if (sec < 86400 * 30) return rtf.format(sign * Math.round(sec / 86400), 'day');
  if (sec < 86400 * 365) return rtf.format(sign * Math.round(sec / (86400 * 30)), 'month');
  return rtf.format(sign * Math.round(sec / (86400 * 365)), 'year');
}

function shortNum(n) {
  n = Number(n) || 0;
  if (n >= 1000000) return (n / 1000000).toFixed(1) + 'M';
  if (n >= 1000) return (n / 1000).toFixed(1) + 'k';
  return n.toFixed(0);
}

function durationStr(sec) {
  sec = Number(sec) || 0;
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return m > 0 ? `${m}m ${s}s` : `${s}s`;
}

function formatBytes(n) {
  if (n >= 1000000) return (n / 1000000).toFixed(1) + ' MB';
  if (n >= 1000) return Math.round(n / 1000) + ' KB';
  return n + ' bytes';
}

function modeInfo(raw) {
  return PERM_MODES.find((m) => m.raw === raw) || PERM_MODES[0];
}

function currentMode() {
  return (session && session.mode) || (S && S.prefs.permMode) || 'backroom-auto';
}

function selKeyOf(sel) {
  if (!sel) return null;
  if (sel.kind === 'newTask') return `new:${sel.projectId}:${sel.token}`;
  if (sel.kind === 'session') return `s:${sel.projectId}:${sel.id}`;
  if (sel.kind === 'claude') return `c:${sel.projectId}:${sel.file}`;
  return null;
}

function selectionEquals(a, b) {
  if (!a || !b) return false;
  if (a.kind !== b.kind || a.projectId !== b.projectId) return false;
  if (a.kind === 'session') return a.id === b.id;
  if (a.kind === 'claude') return a.file === b.file;
  if (a.kind === 'newTask') return true;
  return false;
}

function conversationsFor(projectId) {
  const own = (S.sessionLists && S.sessionLists[projectId]) || [];
  const ownIds = new Set(own.map((s) => s.id));
  const claude = ((S.claudeLists && S.claudeLists[projectId]) || []).filter((s) => !ownIds.has(s.id));
  return [...own, ...claude].sort((a, b) => b.date - a.date);
}

function infoForSelection(sel) {
  if (!sel || !S) return null;
  if (sel.kind === 'session') return ((S.sessionLists && S.sessionLists[sel.projectId]) || []).find((s) => s.id === sel.id) || null;
  if (sel.kind === 'claude') return ((S.claudeLists && S.claudeLists[sel.projectId]) || []).find((s) => s.file === sel.file) || null;
  return null;
}

function apiError(err) {
  showAlert(err && err.message ? err.message : String(err));
}

// ---------- State / session updates ----------

function resetForTerminalSwitch() {
  session = null;
  activeKey = null;
  ui.groupCache.clear();
  ui.openGroups.clear();
  ui.openRows.clear();
  ui.openThinking.clear();
  ui.expandedTools.clear();
  ui.expandedInputs.clear();
  ui.showAllOutputs.clear();
  ui.drafts.clear();
  ui.attachments.clear();
  ui.settingsProviders = [];
  ui.settingsSelected = null;
  ui.lastChatKey = null;
  ui.lastSidebarHtml = '';
  ui.inspectorSelKey = null;
  ui.activeQuestionReqId = null;
  ui.importReport = '';
  ui.question = {};
  ui.dismissedGuard.clear();
  ui.settingsAddOpen = false;
  ui.peakOpen = false;
  ui.modeMenuOpen = false;
  ui.guardWorking = false;
  ui.guardFailed = false;
  composerDraft = '';
  composerAttachments = [];
  if (ui.sessionRenderTimer) {
    clearTimeout(ui.sessionRenderTimer);
    ui.sessionRenderTimer = null;
  }
}

function onStateUpdate(next) {
  if (!next) return;
  // Switching terminals swaps every piece of data, so drop the per-conversation view caches.
  const term = next.terminals ? next.terminals.active : null;
  if (lastTerminal !== null && term !== null && term !== lastTerminal) {
    resetForTerminalSwitch();
    const ta = $('composer');
    if (ta) ta.value = '';
  }
  lastTerminal = term;
  S = next;
  applyPreferences();
  renderToolbar();
  renderSidebar();
  renderChat();
  renderCards();
  renderInspector();
  renderComposerState();
  if (ui.settingsOpen) refreshSettingsDynamic();
}

function onSessionUpdate(payload) {
  const prevKey = activeKey;
  if (payload.itemsFrom !== undefined) {
    // Only the changed tail arrived (src/sessionview.js); without its base, ask for everything.
    if (!session || session.key !== payload.key || payload.itemsFrom > session.items.length) {
      api.resendSession();
      return;
    }
    payload = { key: payload.key, state: { ...payload.state, items: session.items.slice(0, payload.itemsFrom).concat(payload.items) } };
  }
  activeKey = payload.key;
  if (prevKey && activeKey && prevKey !== activeKey) {
    saveDraftFor(prevKey);
    // A new task becoming a saved session keeps its draft and attachments.
    if (prevKey.startsWith('new:') && activeKey.startsWith('s:') && prevKey.split(':')[1] === activeKey.split(':')[1]) {
      if (!ui.drafts.has(activeKey) && ui.drafts.has(prevKey)) ui.drafts.set(activeKey, ui.drafts.get(prevKey));
      if (!ui.attachments.has(activeKey) && ui.attachments.has(prevKey)) {
        ui.attachments.set(activeKey, (ui.attachments.get(prevKey) || []).slice());
      }
    }
  }
  session = payload.state ? { ...payload.state, key: payload.key } : null;
  if (prevKey !== activeKey) {
    loadDraftFor(activeKey);
    ui.followBottom = true;
    ui.scrollToBottomPending = true;
    ui.guardWorking = false;
    ui.guardFailed = false;
    ui.modeMenuOpen = false;
    renderModeMenu();
    ui.activeQuestionReqId = null;
  }
  // The main process paces updates; here only merge the ones that arrive back to back.
  // (A timer, not requestAnimationFrame: that one stops while the window is hidden.)
  if (ui.sessionRenderTimer) return;
  ui.sessionRenderTimer = setTimeout(() => {
    ui.sessionRenderTimer = null;
    applySessionView();
  }, 0);
}

function applySessionView() {
  applyPreferences();
  syncToolbarEffort();
  renderChat();
  renderCards();
  renderInspector();
  renderComposerState();
}

// Keep the toolbar Effort buttons in sync with the active conversation (per-session Effort).
function syncToolbarEffort() {
  if (!S) return;
  const effort = (session && session.effort) || S.prefs.effort;
  const seg = document.querySelector('#toolbar .segmented');
  if (!seg) return;
  seg.title = (EFFORT_HELP[effort] || '') + ' (this conversation only)';
  seg.querySelectorAll('[data-effort]').forEach((btn) => {
    btn.classList.toggle('active', btn.getAttribute('data-effort') === effort);
  });
}

function applyPreferences() {
  if (!S) return;
  const zoom = Number(S.prefs.textZoom) || 1;
  if (zoom === ui.appliedZoom) return;
  ui.appliedZoom = zoom;
  document.documentElement.style.setProperty('--z', String(zoom));
  resizeTextarea();
}

function saveDraftFor(key) {
  if (!key) return;
  ui.drafts.set(key, composerDraft);
  ui.attachments.set(key, composerAttachments.slice());
}

function loadDraftFor(key) {
  if (!key) {
    composerDraft = '';
    composerAttachments = [];
  } else {
    let d = ui.drafts.get(key);
    let a = ui.attachments.get(key);
    if (d === undefined) {
      d = (session && session.draft) || '';
      ui.drafts.set(key, d);
    }
    if (a === undefined) {
      a = [];
      ui.attachments.set(key, a);
    }
    composerDraft = d;
    composerAttachments = a;
  }
  if ($('composer')) {
    $('composer').value = composerDraft;
    resizeTextarea();
  }
}

function setDraft(text, syncMain = true) {
  composerDraft = text;
  const ta = $('composer');
  if (ta && ta.value !== text) ta.value = text;
  if (activeKey) ui.drafts.set(activeKey, text);
  resizeTextarea();
  renderComposerState();
  if (syncMain) {
    if (ui.saveDraftTimer) clearTimeout(ui.saveDraftTimer);
    ui.saveDraftTimer = setTimeout(() => {
      if (activeKey) action('setDraft', { key: activeKey, text: composerDraft }).catch(() => {});
    }, 120);
  }
}

// ---------- Sidebar ----------

function renderSidebar() {
  if (!S) return;
  const scroll = $('sidebar-scroll');
  const expanded = new Set(S.expanded || []);
  let html = '';
  html += `<button class="new-session-btn" data-action="new-general" type="button" title="A new conversation not tied to a project (runs in your home folder). Move it to a project later.">${icon('edit', 13)}<span>New Session</span></button>`;
  for (const p of S.projects) {
    const isGeneral = p.id === GENERAL_ID;
    const open = expanded.has(p.id);
    html += `<div class="project-group">`;
    html += `<div class="project-row" data-project-row="${esc(p.id)}" draggable="${isGeneral ? 'false' : 'true'}" title="${esc(p.path)}" data-drag="${isGeneral ? '' : 'project:' + esc(p.id)}">
      <span class="chev">${icon(open ? 'chevronDown' : 'chevronRight', 12)}</span>
      <span class="project-name">${esc(p.name)}</span>
      <button class="proj-new" data-action="new-task" data-project-id="${esc(p.id)}" type="button" title="New session in ${esc(p.name)}">${icon('plus', 13)}</button>
    </div>`;
    if (open) {
      const sel = S.selection;
      if (sel && sel.kind === 'newTask' && sel.projectId === p.id) {
        html += `<div class="row session-row selected new-session-row" data-project-id="${esc(p.id)}" data-new-task="1"><div class="row-line"><span class="row-title">New session</span></div></div>`;
      }
      for (const s of conversationsFor(p.id)) {
        const isClaude = !!s.fromClaude;
        const selObj = isClaude ? { kind: 'claude', projectId: p.id, file: s.file } : { kind: 'session', projectId: p.id, id: s.id };
        const selected = selectionEquals(sel, selObj);
        const dragId = isClaude ? `session:${p.id}|c|${s.file}` : `session:${p.id}|b|${s.id}`;
        const title = isClaude ? 'From Claude Code. Opens read-only until you continue it.' : '';
        html += `<div class="row session-row ${selected ? 'selected' : ''}" data-session-row="1" data-project-id="${esc(p.id)}" data-from-claude="${isClaude ? '1' : '0'}" data-id="${esc(isClaude ? s.file : s.id)}" draggable="true" data-drag="${esc(dragId)}">
          <div class="row-line"><span class="row-title">${esc(s.title)}</span>${isClaude ? `<span class="claude-badge" title="${esc(title)}">Claude</span>` : ''}${(S.titling || []).includes(s.id) ? spin(true) : ''}</div>
          <div class="row-date">${esc(relativeTime(s.date))}</div>
        </div>`;
      }
    }
    html += `</div>`;
  }
  if (html === ui.lastSidebarHtml) return;
  const top = scroll.scrollTop;
  scroll.innerHTML = html;
  syncSpinners(scroll);
  ui.lastSidebarHtml = html;
  scroll.scrollTop = top;
}

function sidebarSelect(sel) {
  saveDraftFor(activeKey);
  action('select', sel).catch(apiError);
}

function sidebarVisibleSelections() {
  const out = [];
  const expanded = new Set(S.expanded || []);
  for (const p of S.projects) {
    if (!expanded.has(p.id)) continue;
    if (S.selection && S.selection.kind === 'newTask' && S.selection.projectId === p.id) out.push(S.selection);
    for (const s of conversationsFor(p.id)) {
      out.push(s.fromClaude ? { kind: 'claude', projectId: p.id, file: s.file } : { kind: 'session', projectId: p.id, id: s.id });
    }
  }
  return out;
}

function sidebarStep(delta) {
  const all = sidebarVisibleSelections();
  if (!all.length) return;
  const now = all.findIndex((x) => selectionEquals(x, S.selection));
  const next = now >= 0 ? Math.min(Math.max(now + delta, 0), all.length - 1) : delta > 0 ? 0 : all.length - 1;
  sidebarSelect(all[next]);
}

function sidebarDeleteSelected() {
  if (!S || !S.selection) return;
  const info = infoForSelection(S.selection);
  if (!info) return;
  action('deleteSession', { session: info, projectId: S.selection.projectId }).catch(apiError);
}

function wireSidebar() {
  const sb = $('sidebar');
  $('sidebar-bottom').innerHTML = `<button class="add-project-btn" data-action="add-project" type="button">${icon('plus', 13)}<span>Add Project</span></button>`;

  sb.addEventListener('click', (e) => {
    const act = e.target.closest('[data-action]');
    if (act) {
      e.stopPropagation();
      const a = act.getAttribute('data-action');
      if (a === 'new-general') {
        saveDraftFor(activeKey);
        action('newTask', GENERAL_ID).then(() => sb.focus({ preventScroll: true })).catch(apiError);
      } else if (a === 'new-task') {
        saveDraftFor(activeKey);
        action('newTask', act.getAttribute('data-project-id')).then(() => sb.focus({ preventScroll: true })).catch(apiError);
      } else if (a === 'add-project') {
        if (S && S.terminals && S.terminals.active && S.terminals.active !== 'local') openModal({ type: 'remote-path' });
        else action('addProject').then((err) => { if (err) showAlert(err); }).catch(apiError);
      }
      return;
    }
    const row = e.target.closest('.session-row[data-session-row]');
    if (row) {
      const pid = row.getAttribute('data-project-id');
      const isClaude = row.getAttribute('data-from-claude') === '1';
      const id = row.getAttribute('data-id');
      sidebarSelect(isClaude ? { kind: 'claude', projectId: pid, file: id } : { kind: 'session', projectId: pid, id });
      sb.focus({ preventScroll: true });
      return;
    }
    const proj = e.target.closest('.project-row');
    if (proj) {
      action('toggleProject', proj.getAttribute('data-project-row')).catch(apiError);
      sb.focus({ preventScroll: true });
    }
  });

  sb.addEventListener('contextmenu', (e) => {
    const proj = e.target.closest('.project-row');
    if (proj) {
      e.preventDefault();
      const p = S.projects.find((x) => x.id === proj.getAttribute('data-project-row'));
      if (!p) return;
      const items = [
        { label: 'New Session', onClick: () => action('newTask', p.id).catch(apiError) },
        { label: 'Summarize All Titles', onClick: () => action('summarizeAll', p.id).catch(apiError) },
      ];
      if (p.id !== GENERAL_ID) {
        items.push({ label: 'Rename…', onClick: () => openRename({ type: 'project', id: p.id }, p.name) });
        items.push({ label: 'Show in Explorer', onClick: () => action('showInFolder', p.path).catch(apiError) });
        items.push({ separator: true });
        items.push({ label: 'Remove from list', danger: true, onClick: () => action('removeProject', p.id).catch(apiError) });
      }
      showMenu(e.clientX, e.clientY, items);
      return;
    }
    const row = e.target.closest('.session-row[data-session-row]');
    if (row && S) {
      e.preventDefault();
      const pid = row.getAttribute('data-project-id');
      const isClaude = row.getAttribute('data-from-claude') === '1';
      const id = row.getAttribute('data-id');
      const info = infoForSelection(isClaude ? { kind: 'claude', projectId: pid, file: id } : { kind: 'session', projectId: pid, id });
      if (!info) return;
      const dests = S.projects.filter((d) => d.id !== pid);
      const items = [
        {
          label: 'Move to',
          submenu: dests.map((d) => ({
            label: d.name,
            onClick: () => action('moveSession', { session: info, from: pid, to: d.id }).then((err) => { if (err) showAlert(err); }).catch(apiError),
          })),
        },
        { label: 'Rename…', onClick: () => openRename({ type: 'session', session: info, projectId: pid }, info.title) },
        { label: 'Summarize Title', onClick: () => action('summarizeTitle', { session: info, projectId: pid }).catch(apiError) },
        { label: info.fromClaude ? 'Hide' : 'Delete', danger: true, onClick: () => action('deleteSession', { session: info, projectId: pid }).catch(apiError) },
      ];
      showMenu(e.clientX, e.clientY, items);
    }
  });

  sb.addEventListener('dragstart', (e) => {
    const el = e.target.closest('[draggable="true"]');
    if (!el) return;
    const drag = el.getAttribute('data-drag');
    if (!drag) {
      e.preventDefault();
      return;
    }
    ui.dragId = drag;
    e.dataTransfer.effectAllowed = 'move';
    try {
      e.dataTransfer.setData('text/plain', drag);
    } catch {}
  });
  sb.addEventListener('dragend', () => {
    ui.dragId = null;
    sb.querySelectorAll('.drop-target').forEach((n) => n.classList.remove('drop-target'));
  });
  sb.addEventListener('dragover', (e) => {
    const row = e.target.closest('.project-row');
    if (!row || !ui.dragId) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = 'move';
    sb.querySelectorAll('.drop-target').forEach((n) => n.classList.remove('drop-target'));
    row.classList.add('drop-target');
  });
  sb.addEventListener('drop', (e) => {
    const row = e.target.closest('.project-row');
    if (!row) return;
    e.preventDefault();
    const targetId = row.getAttribute('data-project-row');
    let item = ui.dragId;
    if (!item) {
      try {
        item = e.dataTransfer.getData('text/plain');
      } catch {}
    }
    sb.querySelectorAll('.drop-target').forEach((n) => n.classList.remove('drop-target'));
    ui.dragId = null;
    if (item) action('drop', { items: [item], targetId }).catch(apiError);
  });

  sb.addEventListener('keydown', (e) => {
    if (e.target && /INPUT|TEXTAREA|SELECT/.test(e.target.tagName)) return;
    if (e.key === 'ArrowUp') {
      e.preventDefault();
      sidebarStep(-1);
    } else if (e.key === 'ArrowDown') {
      e.preventDefault();
      sidebarStep(1);
    } else if (e.key === 'Delete' || e.key === 'Backspace') {
      const sel = window.getSelection();
      if (sel && String(sel).length) return;
      e.preventDefault();
      sidebarDeleteSelected();
    }
  });
}

// ---------- Context menu ----------

function closeMenu() {
  $('menu-root').innerHTML = '';
}

function showMenu(x, y, items) {
  const root = $('menu-root');
  root.innerHTML = '';
  const menu = document.createElement('div');
  menu.className = 'context-menu';
  for (const it of items) {
    if (it.separator) {
      const sep = document.createElement('div');
      sep.className = 'menu-sep';
      menu.appendChild(sep);
      continue;
    }
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'menu-item' + (it.danger ? ' danger' : '');
    btn.innerHTML = `<span>${esc(it.label)}</span>${it.submenu ? icon('chevronRight', 12) : ''}`;
    if (it.submenu) {
      const sub = document.createElement('div');
      sub.className = 'context-menu submenu';
      if (!it.submenu.length) {
        const d = document.createElement('div');
        d.className = 'menu-empty';
        d.textContent = 'No other projects';
        sub.appendChild(d);
      }
      for (const s of it.submenu) {
        const sb = document.createElement('button');
        sb.type = 'button';
        sb.className = 'menu-item';
        sb.textContent = s.label;
        sb.addEventListener('click', (ev) => {
          ev.stopPropagation();
          closeMenu();
          s.onClick();
        });
        sub.appendChild(sb);
      }
      btn.appendChild(sub);
      btn.addEventListener('click', (ev) => ev.stopPropagation());
    } else {
      btn.addEventListener('click', () => {
        closeMenu();
        if (it.onClick) it.onClick();
      });
    }
    menu.appendChild(btn);
  }
  root.appendChild(menu);
  const rect = menu.getBoundingClientRect();
  const px = Math.max(4, Math.min(x, window.innerWidth - rect.width - 6));
  const py = Math.max(4, Math.min(y, window.innerHeight - rect.height - 6));
  menu.style.left = px + 'px';
  menu.style.top = py + 'px';
}

// ---------- Toolbar ----------

function terminalLabel(t) {
  const base = t.self ? `${t.name} (This PC)` : `${t.name}${t.os ? ' · ' + t.os : ''}`;
  if (!t.self && !t.available) return `${base} — not sharing`;
  return base;
}

function terminalSelectHtml() {
  const terms = S.terminals || {};
  const list = (terms.list && terms.list.length ? terms.list : [{ id: 'local', name: 'This PC', self: true, available: true }]).slice();
  const active = terms.active || 'local';
  // A selected peer that goes offline disappears from the polled list; keep an entry for it
  // so the dropdown still shows the real terminal and "This PC" can be picked again.
  if (!list.some((t) => t.id === active)) {
    list.push({ id: active, name: (terms.remote && terms.remote.name) || active, os: '', self: false, available: false });
  }
  return `<select id="terminal-select" title="Terminal: the machine whose sessions, chat and info panel this window shows. Turn on Settings → Remote access here to let other machines connect.">
    ${list
      .map((t) => {
        const selected = t.id === active;
        const offline = selected && !t.self && terms.remote && terms.remote.status !== 'online';
        const disabled = !t.self && !t.available && !selected;
        return `<option value="${esc(t.id)}" ${selected ? 'selected' : ''}${disabled ? ' disabled' : ''}>${esc(terminalLabel(t))}${offline ? ' — offline' : ''}</option>`;
      })
      .join('')}
  </select>`;
}

async function requestTerminalSwitch(id) {
  if (!S || !S.terminals || id === (S.terminals.active || 'local')) return;
  try {
    const res = await action('switchTerminal', { id });
    if (res && res.needsConfirm) {
      resetTerminalSelect();
      openModal({ type: 'confirm-switch', id: res.id || id, name: res.name || id, running: res.running });
    } else if (!res || !res.switched) {
      resetTerminalSelect();
    }
  } catch (err) {
    resetTerminalSelect();
    apiError(err);
  }
}

// The switch did not happen: show the terminal that is still active.
function resetTerminalSelect() {
  const sel = $('terminal-select');
  if (sel && S) sel.value = (S.terminals && S.terminals.active) || 'local';
}

function renderToolbar() {
  if (!S) return;
  const tb = $('toolbar');
  const p = activeProvider();
  const project = activeProject();
  const html = `
    <div class="tb-title">
      <div class="tb-project">${esc(project ? project.name : '')}</div>
      <div class="tb-path" title="${esc(project ? project.path : '')}">${esc(tilde(project ? project.path : ''))}</div>
    </div>
    <div class="tb-controls">
      <div class="segmented">
        ${EFFORTS.map((e) => `<button type="button" class="seg-btn" data-effort="${e.raw}" title="${esc(e.help)}">${esc(e.label)}</button>`).join('')}
      </div>
      ${terminalSelectHtml()}
      ${p.offPeakHalfPrice ? '<div class="peak-wrap"><button type="button" id="rate-badge" class="rate-badge"></button><div id="peak-popover" class="peak-popover hidden"></div></div>' : ''}
      <button type="button" class="tb-btn" data-tb="faq" title="What each Effort does and which models it uses">${icon('help', 15)}<span>FAQ</span></button>
      <button type="button" class="tb-btn" data-tb="new-session" title="Start a fresh conversation in this project">${icon('edit', 14)}<span>New Session</span></button>
      <button type="button" class="tb-btn ${S.prefs.showInspector ? 'active' : ''}" data-tb="inspector" title="Show or hide the info panel">${icon('info', 15)}<span>Info</span></button>
      <button type="button" class="tb-btn icon-only" data-tb="settings" title="Settings (Ctrl+,)">${icon('gear', 15)}</button>
    </div>`;
  // Rebuilding would close an open terminal list, so only do it when something changed.
  if (ui.toolbarHtml !== html) {
    tb.innerHTML = html;
    ui.toolbarHtml = html;
  }
  syncToolbarEffort();
  updateRateBadge();
  const terms = S.terminals || {};
  const activeTerm = (terms.list || []).find((t) => t.id === (terms.active || 'local'));
  const remoteName = terms.remote && terms.remote.name;
  const termPrefix = activeTerm && !activeTerm.self ? `${activeTerm.name} · ` : remoteName ? `${remoteName} · ` : '';
  document.title = termPrefix + (project ? `${project.name} — Backroom` : 'Backroom');
}

function timeLabel(ms, now) {
  const d = new Date(ms);
  const n = new Date(now);
  const sameDay = d.toDateString() === n.toDateString();
  const pad = (x) => String(x).padStart(2, '0');
  const hm = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  if (sameDay) return hm;
  const wd = d.toLocaleDateString('en-US', { weekday: 'short' });
  return `${wd} ${hm}`;
}

function updateRateBadge() {
  const badge = $('rate-badge');
  if (!badge) return;
  const now = Date.now();
  let peak = false;
  let until = null;
  try {
    peak = pure.pricingMultiplier(now) === 1;
    until = pure.pricingNextChange(now);
  } catch {}
  badge.innerHTML = `<span class="dot ${peak ? 'orange' : 'green'}"></span><span>${peak ? 'Peak' : 'Off-peak ½'}</span>`;
  let title = '';
  let untilText = '';
  if (until) {
    untilText = (peak ? 'Full price until ' : 'Half price until ') + timeLabel(until, now);
    title += untilText + '. ';
  }
  const note = peak
    ? 'DeepSeek peak hours: full price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Big tasks are half price outside these hours.'
    : 'DeepSeek off-peak: half price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Chinese public holidays are off-peak all day (not detected here).';
  title += note;
  badge.title = title;
  const pop = $('peak-popover');
  if (pop) {
    pop.innerHTML = `<div class="peak-title"><span class="dot ${peak ? 'orange' : 'green'}"></span>${peak ? 'Peak — full price' : 'Off-peak — half price'}</div>${
      untilText ? `<div class="peak-until">${esc(untilText)}</div>` : ''
    }<div class="peak-note">${esc(note)}</div>`;
    pop.classList.toggle('hidden', !ui.peakOpen);
  }
}

function wireToolbar() {
  const tb = $('toolbar');
  tb.addEventListener('click', (e) => {
    if (e.target.closest('#rate-badge')) {
      ui.peakOpen = !ui.peakOpen;
      updateRateBadge();
      return;
    }
    const seg = e.target.closest('.seg-btn');
    if (seg) {
      action('setEffort', seg.getAttribute('data-effort')).catch(apiError);
      return;
    }
    const btn = e.target.closest('[data-tb]');
    if (!btn) return;
    const a = btn.getAttribute('data-tb');
    if (a === 'faq') openFAQ();
    else if (a === 'new-session') action('newTask', activeProject().id).catch(apiError);
    else if (a === 'inspector') action('setPref', { key: 'showInspector', value: !S.prefs.showInspector }).catch(apiError);
    else if (a === 'settings') openSettings();
  });
  tb.addEventListener('change', (e) => {
    if (e.target && e.target.id === 'terminal-select') {
      requestTerminalSwitch(e.target.value);
    }
  });
}

// ---------- Chat rendering ----------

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
      html += `<div class="user-text-wrap${folded ? ' folded' : ''}"><div class="user-text">${esc(item.text)}</div>${folded ? '<div class="user-fade"></div>' : ''}</div>`;
      if (long) {
        html += `<button type="button" class="user-toggle" data-input-toggle="${esc(item.id)}" title="${open ? 'Fold this message' : 'Show the whole message'}">${icon(open ? 'chevronDown' : 'chevronRight', 11)}<span>${open ? 'Show less' : 'Show more'}</span></button>`;
      }
    }
    html += `</div>`;
    return html;
  }
  if (item.type === 'assistant') {
    return `<div class="assistant-block">
      <div class="md">${renderMarkdown(item.text || '')}</div>
      <button type="button" class="copy-btn" data-copy-id="${esc(item.id)}">${icon('copy', 12)}<span>Copy</span></button>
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

function renderToolGroup(block, live) {
  const items = block.items;
  const open = ui.openGroups.has(block.id);
  const c = ui.groupCache.get(block.id);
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
  ui.groupCache.set(block.id, { open, live, foldVersion: ui.foldVersion, items, html });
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
      ${current ? spin(true) : ''}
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

const LOADING_HTML = `<div class="loading-row">${spin(false)}<span>Loading conversation…</span></div>`;

function chatEntries(isImported) {
  const items = session.items || [];
  const entries = [];
  if (session.loading) {
    entries.push({ key: 'loading', html: LOADING_HTML });
  } else if (items.length === 0) {
    const project = activeProject();
    const text =
      project && project.id === GENERAL_ID
        ? `New session (General). Runs on ${activeProvider().name} in your home folder; move it to a project anytime.`
        : `New session in ${project ? project.name : ''}. Runs on ${activeProvider().name}; nothing goes to Claude.`;
    entries.push({ key: 'empty', html: `<div class="empty-hint">${esc(text)}</div>` });
  } else {
    const blocks = isImported ? items.map((item) => ({ kind: 'single', item })) : tools.groupBlocks(items);
    blocks.forEach((b, i) => {
      if (b.kind === 'tools') entries.push({ key: b.id, html: renderToolGroup(b, !!session.busy && i === blocks.length - 1) });
      else if (b.item) entries.push({ key: `${b.item.type}-${b.item.id}`, html: renderItem(b.item) });
    });
  }
  if (session.busy && !isImported) {
    entries.push({ key: 'working', html: `<div class="working-row">${spin(false)}<span>Working…</span></div>` });
  }
  return entries.filter((e) => e.html);
}

function showChatLoading() {
  ui.lastChatKey = null;
  ui.chatBlocks = patchBlocks($('chat-inner'), [{ key: 'loading', html: LOADING_HTML }], ui.chatBlocks, false);
}

function renderChat() {
  if (!S) return;
  const isImported = !!(S.selection && S.selection.kind === 'claude');
  const area = $('composer-area');
  if (area.classList.contains('hidden') !== isImported) {
    area.classList.toggle('hidden', isImported);
    resizeTextarea(); // it has no size while hidden
  }
  if (!session || session.key !== S.selectionKey) {
    // The conversation normally follows within a frame; only show the spinner when it doesn't.
    ui.keepScroll = false;
    if (!ui.chatLoadingTimer) ui.chatLoadingTimer = setTimeout(showChatLoading, 120);
    return;
  }
  clearTimeout(ui.chatLoadingTimer);
  ui.chatLoadingTimer = null;
  const sameChat = ui.lastChatKey === session.key;
  if (!sameChat) ui.groupCache.clear();
  // Only what is new in an open conversation fades in, not a history being opened.
  const animate = sameChat && !ui.chatBlocks.has('loading');
  ui.chatBlocks = patchBlocks($('chat-inner'), chatEntries(isImported), ui.chatBlocks, animate);
  ui.lastChatKey = session.key;
  // Follow the newest message only when the owner is at the bottom, and keep the reading spot
  // when a fold is opened or closed.
  const sc = $('chat-scroll');
  const keepSpot = ui.keepScroll;
  ui.keepScroll = false;
  if (!keepSpot && (ui.scrollToBottomPending || ui.followBottom)) {
    sc.scrollTop = sc.scrollHeight;
    ui.scrollToBottomPending = false;
    ui.followBottom = true;
  } else {
    ui.followBottom = sc.scrollHeight - sc.scrollTop - sc.clientHeight < 80;
  }
  updateJumpButton();
}

// Open or close one fold in the chat; its content fades in when it opens.
function toggleFold(set, id, el) {
  const opening = !set.has(id);
  if (opening) set.add(id);
  else set.delete(id);
  ui.foldVersion += 1;
  ui.keepScroll = true;
  const block = el.closest('#chat-inner > *');
  renderChat();
  if (!opening || !block) return;
  const content = [...block.querySelectorAll('[data-fold]')].find((n) => n.getAttribute('data-fold') === id);
  if (content) content.classList.add('opening');
}

function updateJumpButton() {
  const sc = $('chat-scroll');
  const btn = $('jump-btn');
  if (!sc || !btn) return;
  const dist = sc.scrollHeight - sc.scrollTop - sc.clientHeight;
  btn.classList.toggle('away', dist <= 260);
}

function wireChat() {
  const inner = $('chat-inner');
  inner.addEventListener('click', (e) => {
    const link = e.target.closest('.md-link');
    if (link) {
      e.preventDefault();
      action('openExternal', link.getAttribute('data-href')).catch(() => {});
      return;
    }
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
      const item = session && (session.items || []).find((it) => it.type === 'assistant' && it.id === id);
      if (item) {
        api.copyText(item.text || '');
        copy.innerHTML = `${icon('check', 12)}<span>Copied</span>`;
        setTimeout(() => {
          if (copy && copy.isConnected) copy.innerHTML = `${icon('copy', 12)}<span>Copy</span>`;
        }, 1200);
      }
      return;
    }
  });
  inner.addEventListener('dblclick', (e) => {
    const img = e.target.closest('.user-img');
    if (!img || !session) return;
    const item = (session.items || []).find((it) => it.type === 'user' && it.id === img.getAttribute('data-user-img'));
    const idx = Number(img.getAttribute('data-img-index'));
    const data = item && item.images && item.images[idx];
    if (data && data.data) action('openTempImage', { data: data.data, mediaType: data.mediaType }).catch(() => {});
  });

  const sc = $('chat-scroll');
  sc.addEventListener('scroll', () => {
    const dist = sc.scrollHeight - sc.scrollTop - sc.clientHeight;
    // A resize reflows the chat and can fire scroll events of its own; those must not count
    // as the owner scrolling away, or the next update would stop following the newest message.
    if (!ui.ignoreScrollUntil || Date.now() > ui.ignoreScrollUntil) ui.followBottom = dist < 80;
    updateJumpButton();
  });
  $('jump-btn').innerHTML = icon('arrowDown', 15);
  $('jump-btn').addEventListener('click', () => {
    const sc2 = $('chat-scroll');
    ui.ignoreScrollUntil = Date.now() + 600; // the glide down is not the owner scrolling away
    ui.followBottom = true;
    sc2.scrollTo({ top: sc2.scrollHeight, behavior: 'smooth' });
  });
  let resizeTimer = null;
  window.addEventListener('resize', () => {
    const el = $('chat-scroll');
    if (!el) return;
    ui.ignoreScrollUntil = Date.now() + 400;
    resizeTextarea();
    if (ui.followBottom) el.scrollTop = el.scrollHeight;
    updateJumpButton();
    if (resizeTimer) clearTimeout(resizeTimer);
    resizeTimer = setTimeout(() => {
      ui.ignoreScrollUntil = 0;
      if (ui.followBottom) el.scrollTop = el.scrollHeight;
      else ui.followBottom = el.scrollHeight - el.scrollTop - el.clientHeight < 80;
      updateJumpButton();
    }, 150);
  });
}

// ---------- Cards (context guard, approval, question, imported bar) ----------

function renderContextGuard() {
  const used = Math.floor((session.contextUsed || 0) / 1000);
  const sub = ui.guardFailed
    ? 'Could not write the hand-off note. Try again or Compact.'
    : 'Compact it, or continue in a fresh session from a short hand-off note.';
  return `<div class="banner-card guard">
    <div class="banner-icon orange">${icon('gauge', 17)}</div>
    <div class="banner-text">
      <div class="banner-title">Long conversation: ${used}k tokens resent with every step</div>
      <div class="banner-sub ${ui.guardFailed ? 'red' : ''}">${esc(sub)}</div>
    </div>
    <div class="banner-actions">
      <button type="button" class="plain-btn bordered" data-card="guard-compact" ${session.compacting || ui.guardWorking ? 'disabled' : ''}>${session.compacting ? 'Compacting…' : 'Compact'}</button>
      <button type="button" class="plain-btn bordered" data-card="guard-new" title="Opens a new session here with a summary in the input; you review it and press Return" ${session.compacting || ui.guardWorking ? 'disabled' : ''}>${ui.guardWorking ? 'Writing note…' : 'New session'}</button>
      <button type="button" class="icon-btn tiny" data-card="guard-dismiss" title="Hide for now">${icon('x', 13)}</button>
    </div>
  </div>`;
}

function renderApprovalCard(req) {
  const plan = req.toolName === 'ExitPlanMode';
  const count = (session.pending || []).length;
  const editable = EDIT_TOOLS.has(req.toolName) && req.suggestions && req.suggestions.length;
  const body = plan
    ? `<div class="md approval-plan">${renderMarkdown(req.detail || '')}</div>`
    : `<pre class="approval-detail mono">${esc(req.detail || '')}</pre>`;
  return `<div class="approval-card" data-req-id="${esc(req.id)}">
    <div class="approval-head">
      <span class="accent">${icon(plan ? 'clipboard' : 'shield', 16)}</span>
      <span class="bold">${plan ? 'Approve this plan?' : `Allow ${esc(req.toolName)}?`}</span>
      ${count > 1 ? `<span class="secondary">(+${count - 1} more)</span>` : ''}
      ${req.reason ? `<span class="secondary ellipsis">· ${esc(req.reason)}</span>` : ''}
    </div>
    <div class="approval-body ${plan ? 'plan' : ''}">${body}</div>
    <div class="approval-actions">
      <button type="button" class="plain-btn danger-text" data-card="approval-deny">${plan ? 'Keep planning' : 'Deny'}</button>
      <span class="spacer"></span>
      ${editable ? `<button type="button" class="plain-btn" data-card="approval-always">Allow all edits this task</button>` : ''}
      <button type="button" class="primary-btn" data-card="approval-allow">${plan ? 'Approve' : 'Allow'}</button>
    </div>
  </div>`;
}

function questionState(req) {
  if (!ui.question[req.id]) ui.question[req.id] = { picks: {}, others: {} };
  return ui.question[req.id];
}

function renderQuestionCard(req) {
  const qs = pure.parseAskQuestions(req.input);
  const st = questionState(req);
  const count = (session.pending || []).length;
  let body = '';
  if (!qs.length) {
    body = `<pre class="approval-detail mono">${esc(req.detail || '')}</pre>`;
  } else {
    body = `<div class="question-list">`;
    for (const q of qs) {
      const picks = st.picks[q.id] || new Set();
      body += `<div class="question-block" data-qblock="${q.id}">`;
      if (q.header) body += `<div class="q-header">${esc(q.header.toUpperCase())}</div>`;
      body += `<div class="q-text">${esc(q.text)}</div>`;
      if (q.multiSelect) body += `<div class="q-hint">Pick one or more</div>`;
      for (const opt of q.options) {
        const chosen = picks.has(opt.label);
        body += `<button type="button" class="q-option ${chosen ? 'selected' : ''}" data-qid="${q.id}" data-label="${esc(opt.label)}">
          <span class="q-mark ${chosen ? 'on' : ''}">${icon(chosen ? 'checkCircle' : 'circle', 16)}</span>
          <span class="q-opt-body"><span class="q-opt-label">${esc(opt.label)}</span>${opt.detail ? `<span class="q-opt-detail">${esc(opt.detail)}</span>` : ''}</span>
        </button>`;
      }
      body += `<input type="text" class="q-other" data-qother="${q.id}" placeholder="Other answer…" />`;
      body += `</div>`;
    }
    body += `</div>`;
  }
  return `<div class="approval-card question-card" data-req-id="${esc(req.id)}">
    <div class="approval-head">
      <span class="accent">${icon('messageQuestion', 16)}</span>
      <span class="bold">Claude has a question</span>
      ${count > 1 ? `<span class="secondary">(+${count - 1} more)</span>` : ''}
    </div>
    ${body}
    <div class="approval-actions">
      <button type="button" class="plain-btn" data-card="question-skip">Skip</button>
      <span class="spacer"></span>
      <button type="button" class="primary-btn" data-card="question-submit" id="question-submit" disabled>Send answer</button>
    </div>
  </div>`;
}

function questionAnswers(req) {
  const qs = pure.parseAskQuestions(req.input);
  const st = questionState(req);
  const out = {};
  for (const q of qs) {
    const other = String(st.others[q.id] || '').trim();
    if (other) {
      out[q.text] = other;
      continue;
    }
    const picks = st.picks[q.id] || new Set();
    const picked = q.options.map((o) => o.label).filter((l) => picks.has(l));
    if (picked.length) out[q.text] = picked.join(', ');
  }
  return out;
}

function updateQuestionSubmitState() {
  const card = document.querySelector('.question-card');
  if (!card || !session) return;
  const req = (session.pending || [])[0];
  if (!req) return;
  const qs = pure.parseAskQuestions(req.input);
  const st = questionState(req);
  const all =
    qs.length > 0 &&
    qs.every((q) => {
      const other = String(st.others[q.id] || '').trim();
      return !!other || (st.picks[q.id] && st.picks[q.id].size > 0);
    });
  const btn = $('question-submit');
  if (btn) btn.disabled = !all;
}

function cardsHtml() {
  const sel = S.selection;
  if (!session || session.key !== S.selectionKey) return '';
  if (sel && sel.kind === 'claude') {
    const info = infoForSelection(sel);
    const project = activeProject();
    const size =
      info && info.size > 3000000
        ? `Long conversation (${formatBytes(info.size)}). Continuing resends its history; a New Task is cheaper.`
        : `Continuing copies it into ${project ? project.name : ''}; the original stays untouched.`;
    return `<div class="imported-bar">
      <div class="imported-text"><div class="bold">From Claude Code · read-only</div><div class="secondary small">${esc(size)}</div></div>
      <button type="button" class="primary-btn" data-card="continue-claude">Continue with ${esc(activeProvider().name)}</button>
    </div>`;
  }
  let html = '';
  const pending = session.pending || [];
  const dismissedAt = ui.dismissedGuard.get(S.selectionKey) || 0;
  if (S.prefs.autoCompact === 'off' && session.contextUsed > Math.max(300000, dismissedAt + 100000) && !session.busy && !pending.length) {
    html += renderContextGuard();
  }
  if (pending.length) html += pending[0].toolName === 'AskUserQuestion' ? renderQuestionCard(pending[0]) : renderApprovalCard(pending[0]);
  return html;
}

function renderCards() {
  if (!S) return;
  const html = cardsHtml();
  // Rebuilding a card takes the focus away from an answer being typed.
  if (html === ui.cardsHtml) return;
  ui.cardsHtml = html;
  const cards = $('cards');
  const reqIdOf = () => {
    const card = cards.querySelector('.approval-card');
    return card ? card.getAttribute('data-req-id') : null;
  };
  const wasEmpty = !cards.firstElementChild;
  const prevReq = reqIdOf();
  const tops = ['.question-list', '.approval-body'].map((q) => [q, (cards.querySelector(q) || {}).scrollTop || 0]);
  const typing = document.activeElement && document.activeElement.closest('#cards .q-other');
  const caret = typing && [typing.getAttribute('data-qother'), typing.selectionStart, typing.selectionEnd];
  cards.innerHTML = html;
  const req = session && (session.pending || [])[0];
  cards.querySelectorAll('.q-other').forEach((inp) => {
    inp.value = questionState(req).others[inp.getAttribute('data-qother')] || '';
  });
  if (!wasEmpty && prevReq === reqIdOf()) {
    // Same card: keep the scroll position and the caret. A new one starts at the top.
    for (const [q, top] of tops) {
      const el = cards.querySelector(q);
      if (el) el.scrollTop = top;
    }
    const inp = caret && cards.querySelector(`.q-other[data-qother="${caret[0]}"]`);
    if (inp) {
      inp.focus({ preventScroll: true });
      inp.setSelectionRange(caret[1], caret[2]);
    }
  } else if (cards.firstElementChild) {
    cards.firstElementChild.classList.add('enter');
  }
  updateQuestionSubmitState();
}

function wireCards() {
  const cards = $('cards');
  cards.addEventListener('click', (e) => {
    const opt = e.target.closest('.q-option');
    if (opt && session) {
      const req = (session.pending || [])[0];
      if (!req) return;
      const qs = pure.parseAskQuestions(req.input);
      const qid = Number(opt.getAttribute('data-qid'));
      const label = opt.getAttribute('data-label');
      const q = qs.find((x) => x.id === qid);
      if (!q) return;
      const st = questionState(req);
      let set = new Set(st.picks[qid] || []);
      if (q.multiSelect) {
        if (set.has(label)) set.delete(label);
        else set.add(label);
      } else {
        set = set.has(label) ? new Set() : new Set([label]);
      }
      st.picks[qid] = set;
      if (set.size) st.others[qid] = '';
      renderCards();
      return;
    }
    const btn = e.target.closest('[data-card]');
    if (!btn || !session) return;
    const a = btn.getAttribute('data-card');
    if (a === 'guard-compact') {
      action('compact').catch(apiError);
    } else if (a === 'guard-new') {
      ui.guardWorking = true;
      ui.guardFailed = false;
      renderCards();
      action('continueFresh')
        .then((ok) => {
          ui.guardWorking = false;
          ui.guardFailed = !ok;
          renderCards();
        })
        .catch((err) => {
          ui.guardWorking = false;
          ui.guardFailed = true;
          renderCards();
          apiError(err);
        });
    } else if (a === 'guard-dismiss') {
      ui.dismissedGuard.set(S.selectionKey, session.contextUsed || 0);
      renderCards();
    } else if (a === 'approval-allow' || a === 'approval-deny' || a === 'approval-always') {
      const req = (session.pending || [])[0];
      if (!req) return;
      action('answer', { reqId: req.id, allow: a !== 'approval-deny', always: a === 'approval-always' }).catch(apiError);
    } else if (a === 'question-skip') {
      const req = (session.pending || [])[0];
      if (!req) return;
      delete ui.question[req.id];
      action('skipQuestion', { reqId: req.id }).catch(apiError);
    } else if (a === 'question-submit') {
      const req = (session.pending || [])[0];
      if (!req) return;
      const answers = questionAnswers(req);
      delete ui.question[req.id];
      action('answerQuestion', { reqId: req.id, answers }).catch(apiError);
    } else if (a === 'continue-claude') {
      const sel = S.selection;
      const info = infoForSelection(sel);
      if (!info) return;
      action('continueClaude', { info, projectId: sel.projectId })
        .then((err) => { if (err) showAlert(err); })
        .catch(apiError);
    }
  });

  cards.addEventListener('input', (e) => {
    const inp = e.target.closest('.q-other');
    if (!inp || !session) return;
    const req = (session.pending || [])[0];
    if (!req) return;
    const qid = Number(inp.getAttribute('data-qother'));
    const st = questionState(req);
    const v = inp.value;
    st.others[qid] = v;
    if (v.trim()) {
      st.picks[qid] = new Set();
      const block = inp.closest('.question-block');
      if (block) {
        block.querySelectorAll('.q-option').forEach((n) => {
          n.classList.remove('selected');
          const mark = n.querySelector('.q-mark');
          if (mark) {
            mark.classList.remove('on');
            mark.innerHTML = icon('circle', 16);
          }
        });
      }
    }
    ui.cardsHtml = cardsHtml(); // the card already shows this; don't rebuild it mid-typing
    updateQuestionSubmitState();
  });
}

// ---------- Composer ----------

function resizeTextarea() {
  const ta = $('composer');
  if (!ta) return;
  ta.style.height = 'auto';
  const cs = getComputedStyle(ta);
  const line = parseFloat(cs.lineHeight) || 20;
  const maxH = line * 8 + 12;
  const h = Math.min(Math.max(ta.scrollHeight, line + 12), maxH);
  ta.style.height = h + 'px';
  ta.style.overflowY = ta.scrollHeight > maxH ? 'auto' : 'hidden';
}

function slashSuggestionsNow() {
  if (!S) return [];
  try {
    return pure.slashSuggestions(S.prefs.slashCommands || [], composerDraft);
  } catch {
    return [];
  }
}

function renderSlashMenu() {
  const menu = $('slash-menu');
  if (!menu || !S) return;
  const list = slashSuggestionsNow();
  if (!list.length) {
    menu.classList.add('hidden');
    if (ui.slashHtml !== '') {
      menu.innerHTML = '';
      ui.slashHtml = '';
    }
    return;
  }
  const html = list
    .map(
      (cmd, i) =>
        `<button type="button" class="slash-row ${i === 0 ? 'active' : ''}" data-slash="${esc(cmd)}"><span class="slash-cmd mono">/${esc(cmd)}</span><span class="slash-desc">${esc(config.slashDescriptions[cmd] || '')}</span></button>`
    )
    .join('');
  if (ui.slashHtml !== html) {
    menu.innerHTML = html;
    ui.slashHtml = html;
  }
  menu.classList.remove('hidden');
}

function renderAttachments() {
  const box = $('attachments');
  if (!box) return;
  if (!composerAttachments.length) {
    box.classList.add('hidden');
    if (ui.attHtml !== '') {
      box.innerHTML = '';
      ui.attHtml = '';
    }
    return;
  }
  const html = composerAttachments
    .map((a, i) => {
      const inner = a.isImage
        ? `<img class="att-thumb" src="${userImageUrl(a)}" alt="" />`
        : `<div class="att-file">${icon('doc', 28)}<span class="att-name">${esc(a.name)}</span></div>`;
      return `<div class="att-item" title="${esc(a.name)}">${inner}<button type="button" class="att-remove" data-att-remove="${i}" title="Remove">${icon('xCircle', 16)}</button></div>`;
    })
    .join('');
  if (ui.attHtml !== html) {
    box.innerHTML = html;
    ui.attHtml = html;
  }
  box.classList.remove('hidden');
}

function renderQueue() {
  const box = $('queue');
  if (!box) return;
  const q = (session && session.queue) || [];
  if (!q.length) {
    box.classList.add('hidden');
    if (ui.queueHtml !== '') {
      box.innerHTML = '';
      ui.queueHtml = '';
    }
    return;
  }
  box.classList.remove('hidden');
  const busy = !!session.busy;
  let html = '';
  if (busy) {
    html += `<div class="queue-head"><span class="queue-title">Queued · sends after this turn</span></div>`;
  } else {
    html += `<div class="queue-head"><span class="queue-title">${q.length} queued · paused</span><button type="button" class="link-btn" data-queue="resume">Resume</button><button type="button" class="link-btn" data-queue="clear">Clear</button></div>`;
  }
  for (const it of q) {
    const att = (it.attachments || []).length;
    const label = it.text || (att ? 'Attachment' : '');
    html += `<div class="queue-row" title="${esc(label)}">
      <span class="queue-icon">${icon('arrowUp', 12)}</span>
      <span class="queue-text">${esc(label)}</span>
      ${att ? `<span class="queue-att">${att} file${att > 1 ? 's' : ''}</span>` : ''}
      <button type="button" class="queue-x" data-queue="remove" data-queue-remove="${esc(it.id)}" title="Remove from queue">${icon('x', 12)}</button>
    </div>`;
  }
  if (ui.queueHtml !== html) {
    box.innerHTML = html;
    ui.queueHtml = html;
  }
}

function renderComposerState() {
  if (!S) return;
  const ta = $('composer');
  const placeholder = $('placeholder');
  if (placeholder) {
    const show = !ui.composing && composerDraft === '' && (!ta || ta.value === '');
    const d = show ? 'block' : 'none';
    if (placeholder.style.display !== d) placeholder.style.display = d;
  }
  const busy = !!(session && session.busy);
  const sendBtn = $('send-btn');
  if (sendBtn) {
    if (sendBtn.dataset.icon !== 'arrowUp') {
      sendBtn.innerHTML = icon('arrowUp', 22);
      sendBtn.dataset.icon = 'arrowUp';
    }
    sendBtn.title = busy ? 'Queue message (Return)' : 'Send (Return)';
    const empty = composerDraft.trim() === '' && composerAttachments.length === 0;
    sendBtn.classList.toggle('disabled', empty);
    sendBtn.disabled = empty;
  }
  const stopBtn = $('stop-btn');
  if (stopBtn) {
    if (stopBtn.dataset.icon !== 'stop') {
      stopBtn.innerHTML = icon('stop', 24);
      stopBtn.dataset.icon = 'stop';
    }
    stopBtn.classList.toggle('hidden', !busy);
    stopBtn.disabled = !busy;
  }
  const chip = $('mode-chip');
  if (chip) {
    const m = modeInfo(currentMode());
    if (chip.textContent !== m.label) chip.textContent = m.label;
    chip.title = `Permission mode: ${m.help}`;
    chip.className = m.raw === 'bypassPermissions' ? 'bypass' : '';
  }
  const attachBtn = $('attach-btn');
  if (attachBtn && attachBtn.dataset.icon !== 'paperclip') {
    attachBtn.innerHTML = icon('paperclip', 16);
    attachBtn.dataset.icon = 'paperclip';
  }
  renderQueue();
  renderAttachments();
  renderSlashMenu();
}

function renderModeMenu() {
  const menu = $('mode-menu');
  if (!menu || !S) return;
  if (!ui.modeMenuOpen) {
    menu.classList.add('hidden');
    menu.innerHTML = '';
    return;
  }
  const allowBypass = !!S.prefs.allowBypass;
  const modes = PERM_MODES.filter((m) => m.raw !== 'bypassPermissions' || allowBypass);
  const cur = currentMode();
  let html = `<div class="mode-menu-title">Permission mode · this session</div>`;
  for (const m of modes) {
    html += `<button type="button" class="mode-option" data-mode-option="${esc(m.raw)}">
      <span class="mode-opt-text"><span class="mode-opt-label">${esc(m.label)}</span><span class="mode-opt-help">${esc(m.help)}</span></span>
      ${m.raw === cur ? `<span class="accent">${icon('check', 14)}</span>` : ''}
    </button>`;
  }
  if (!allowBypass) {
    html += `<div class="menu-sep"></div><button type="button" class="mode-setting-link" data-open-settings-general="1">Allow bypass permissions in Settings</button>`;
  }
  menu.innerHTML = html;
  menu.classList.remove('hidden');
}

function wireComposer() {
  const ta = $('composer');

  function handleInput() {
    composerDraft = ta.value;
    if (activeKey) ui.drafts.set(activeKey, composerDraft);
    resizeTextarea();
    renderComposerState();
    if (ui.saveDraftTimer) clearTimeout(ui.saveDraftTimer);
    ui.saveDraftTimer = setTimeout(() => {
      if (activeKey) action('setDraft', { key: activeKey, text: composerDraft }).catch(() => {});
    }, 150);
  }

  ta.addEventListener('input', handleInput);
  // Chinese/Japanese IME composition: the placeholder must stay hidden while composed text is
  // on screen, even before the input event carries a committed value.
  ta.addEventListener('compositionstart', () => {
    ui.composing = true;
    renderComposerState();
  });
  ta.addEventListener('compositionupdate', () => {
    ui.composing = true;
    renderComposerState();
  });
  ta.addEventListener('compositionend', () => {
    ui.composing = false;
    handleInput();
  });

  ta.addEventListener('keydown', (e) => {
    if (e.isComposing || e.keyCode === 229) return;
    if (e.key === 'Enter') {
      if (e.shiftKey || e.altKey) {
        e.preventDefault();
        let cont = null;
        try {
          cont = pure.nextListLine(ta.value, ta.selectionStart, ta.selectionEnd);
        } catch {}
        if (cont) {
          const focused = document.activeElement === ta;
          ta.setRangeText(cont.insert, cont.start, cont.end, 'end');
          if (focused) ta.focus();
          handleInput();
        } else {
          ta.setRangeText('\n', ta.selectionStart, ta.selectionEnd, 'end');
          handleInput();
        }
        return;
      }
      e.preventDefault();
      sendMessage();
    } else if (e.key === 'Escape') {
      e.preventDefault();
      if (session && session.busy && (session.pending || []).length === 0) {
        action('interrupt').catch(apiError);
      }
    }
  });

  ta.addEventListener('paste', async (e) => {
    const items = e.clipboardData && e.clipboardData.items ? Array.from(e.clipboardData.items) : [];
    const files = items.filter((it) => it.kind === 'file' && it.type && it.type.startsWith('image/')).map((it) => it.getAsFile()).filter(Boolean);
    if (!files.length) return;
    e.preventDefault();
    for (const f of files) {
      try {
        const buf = new Uint8Array(await f.arrayBuffer());
        const b64 = bytesToBase64(buf);
        const att = await normalizeImageAttachment({ name: 'Pasted image', mediaType: f.type || 'image/png', data: b64 });
        addAttachment(att);
      } catch {}
    }
  });

  $('attach-btn').addEventListener('click', async () => {
    try {
      const list = await action('pickFiles', { projectPath: activeProject() ? activeProject().path : '' });
      for (const a of list || []) {
        if (a.isImage) addAttachment(await normalizeImageAttachment(a));
        else addAttachment(a);
        renderComposerState();
      }
    } catch (err) {
      apiError(err);
    }
  });

  $('attachments').addEventListener('click', (e) => {
    const btn = e.target.closest('[data-att-remove]');
    if (!btn) return;
    const i = Number(btn.getAttribute('data-att-remove'));
    composerAttachments.splice(i, 1);
    if (activeKey) ui.attachments.set(activeKey, composerAttachments.slice());
    renderComposerState();
  });

  $('slash-menu').addEventListener('click', (e) => {
    const btn = e.target.closest('[data-slash]');
    if (!btn) return;
    const cmd = btn.getAttribute('data-slash');
    setDraft('/' + cmd + ' ');
    ta.focus();
  });

  const sendBtn = $('send-btn');
  sendBtn.addEventListener('click', () => {
    sendMessage();
  });
  $('stop-btn').addEventListener('click', () => {
    action('interrupt').catch(apiError);
  });
  $('queue').addEventListener('click', (e) => {
    const el = e.target.closest('[data-queue]');
    if (!el) return;
    const a = el.getAttribute('data-queue');
    if (a === 'remove') action('removeQueued', { id: el.getAttribute('data-queue-remove') }).catch(apiError);
    else if (a === 'resume') action('resumeQueue').catch(apiError);
    else if (a === 'clear') action('clearQueue').catch(apiError);
  });

  $('mode-chip').addEventListener('click', (e) => {
    e.stopPropagation();
    ui.modeMenuOpen = !ui.modeMenuOpen;
    renderModeMenu();
  });
  $('mode-menu').addEventListener('click', (e) => {
    const opt = e.target.closest('[data-mode-option]');
    if (opt) {
      const raw = opt.getAttribute('data-mode-option');
      ui.modeMenuOpen = false;
      renderModeMenu();
      action('setMode', raw).catch(apiError);
      return;
    }
    if (e.target.closest('[data-open-settings-general]')) {
      ui.modeMenuOpen = false;
      renderModeMenu();
      openSettings('general');
    }
  });

  // Drop files / images anywhere on the chat column or composer.
  const chatCol = $('chat-col');
  chatCol.addEventListener('dragover', (e) => {
    if (ui.dragId) return; // sidebar drag
    if (e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files')) {
      e.preventDefault();
      e.dataTransfer.dropEffect = 'copy';
    }
  });
  chatCol.addEventListener('drop', async (e) => {
    if (ui.dragId) return;
    if (!e.dataTransfer || !e.dataTransfer.files || !e.dataTransfer.files.length) return;
    e.preventDefault();
    const files = Array.from(e.dataTransfer.files);
    for (const f of files) {
      if (f.type && f.type.startsWith('image/')) {
        try {
          const buf = new Uint8Array(await f.arrayBuffer());
          const att = await normalizeImageAttachment({ name: f.name || 'Dropped image', mediaType: f.type, data: bytesToBase64(buf) });
          addAttachment(att);
        } catch {}
      } else {
        let p = '';
        try {
          p = api.getPathForFile(f);
        } catch {}
        if (p) {
          addAttachment({ name: basenameAny(p), isImage: false, path: p });
        }
      }
      renderComposerState();
    }
  });
}

function bytesToBase64(bytes) {
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

function addAttachment(att) {
  const a = { id: uid(), ...att };
  composerAttachments.push(a);
  if (activeKey) ui.attachments.set(activeKey, composerAttachments.slice());
  renderComposerState();
}

function normalizeImageAttachment({ name, mediaType, data }) {
  return new Promise((resolve) => {
    const img = new Image();
    img.onload = () => {
      try {
        const maxSide = 2000;
        const w = img.naturalWidth || img.width;
        const h = img.naturalHeight || img.height;
        const scale = Math.min(1, maxSide / Math.max(w, h));
        const sw = Math.max(1, Math.round(w * scale));
        const sh = Math.max(1, Math.round(h * scale));
        const canvas = document.createElement('canvas');
        canvas.width = sw;
        canvas.height = sh;
        const ctx = canvas.getContext('2d');
        ctx.drawImage(img, 0, 0, sw, sh);
        const png = canvas.toDataURL('image/png');
        const pngB64 = png.split(',')[1] || '';
        if (pngB64.length < 4000000) {
          resolve({ name, isImage: true, mediaType: 'image/png', data: pngB64 });
          return;
        }
        const jpg = canvas.toDataURL('image/jpeg', 0.8);
        resolve({ name, isImage: true, mediaType: 'image/jpeg', data: jpg.split(',')[1] || data });
      } catch {
        resolve({ name, isImage: true, mediaType, data });
      }
    };
    img.onerror = () => resolve({ name, isImage: true, mediaType, data });
    img.src = `data:${mediaType};base64,${data}`;
  });
}

async function sendMessage() {
  if (!S || !session || session.key !== S.selectionKey) return;
  const suggestions = slashSuggestionsNow();
  if (suggestions.length) {
    const first = suggestions[0];
    if (composerDraft !== '/' + first && first.toLowerCase().startsWith(composerDraft.slice(1).toLowerCase())) {
      setDraft('/' + first + ' ');
      return;
    }
  }
  const text = composerDraft.trim();
  const project = activeProject();
  if (text === '/clear') {
    setDraft('', false);
    ui.drafts.set(activeKey, '');
    action('newTask', project.id).catch(apiError);
    return;
  }
  if ((!text && composerAttachments.length === 0) || session.loading) return;
  const atts = composerAttachments.map((a) =>
    a.isImage ? { name: a.name, isImage: true, mediaType: a.mediaType, data: a.data } : { name: a.name, isImage: false, path: a.path }
  );
  const prov = activeProvider();
  if (prov.keychainService && !S.activeProviderHasKey) {
    // Let the main process add the "No API key" note; keep the draft and attachments.
    action('send', { text, attachments: atts }).catch(apiError);
    return;
  }
  const sentKey = activeKey;
  const sentDraft = composerDraft;
  const sentAttachments = composerAttachments;
  const wasBusy = !!session.busy;
  clearTimeout(ui.saveDraftTimer);
  composerDraft = '';
  composerAttachments = [];
  if (activeKey) {
    ui.drafts.set(activeKey, '');
    ui.attachments.set(activeKey, []);
  }
  const ta = $('composer');
  if (ta) ta.value = '';
  resizeTextarea();
  renderComposerState();
  ta.focus();
  if (!wasBusy) {
    ui.scrollToBottomPending = true;
    ui.followBottom = true;
  }
  try {
    await action('send', { text, attachments: atts });
  } catch (err) {
    // Not delivered (the other terminal is unreachable, a file is too large): give it back.
    if (activeKey === sentKey && composerDraft === '' && !composerAttachments.length) {
      composerAttachments = sentAttachments;
      ui.attachments.set(sentKey, sentAttachments.slice());
      setDraft(sentDraft);
    }
    apiError(err);
  }
}

// ---------- Inspector ----------

function inspRow(k, v, title) {
  return `<div class="insp-row" ${title ? `title="${esc(title)}"` : ''}><span class="k">${esc(k)}</span><span class="v trunc">${esc(v)}</span></div>`;
}

function inspSection(title, content) {
  return { key: title, html: `<div class="insp-section"><div class="insp-section-title">${esc(title)}</div>${content}</div>` };
}

function procElapsed(startedAt) {
  const ms = Date.now() - Number(startedAt || 0);
  return durationStr(Math.max(0, Math.floor(ms / 1000)));
}

function tickProcesses() {
  document.querySelectorAll('.proc-time').forEach((el) => {
    const start = Number(el.getAttribute('data-start'));
    const text = start ? procElapsed(start) : '';
    if (el.textContent !== text) el.textContent = text;
  });
}

function renderProcesses(s) {
  const procs = (s && s.processes) || [];
  if (!procs.length) return null;
  const rows = procs
    .map((p) => {
      const bg = p.kind === 'background';
      const label = bg ? 'Background' : p.name || 'tool';
      const sum = p.summary || '';
      const title = bg
        ? `Background command${sum ? ': ' + sum : ''}${p.outputPath ? '\nOutput: ' + p.outputPath : ''}`
        : `${label}${sum ? ': ' + sum : ''}`;
      return `<div class="proc-row" title="${esc(title)}">${spin(true)}<span class="proc-name">${esc(label)}</span><span class="proc-sum">${esc(
        sum
      )}</span><span class="proc-time" data-start="${Number(p.startedAt) || 0}"></span><button type="button" class="proc-stop" data-proc-stop="${esc(p.id)}" title="${bg ? 'Stop this background task' : 'Stop the running tool (stops this turn)'}">${icon('stop', 11)}</button></div>`;
    })
    .join('');
  return inspSection('Processes', rows);
}

function renderInspector() {
  const ins = $('inspector');
  if (!ins || !S) return;
  if (!S.prefs.showInspector) {
    ins.classList.add('hidden');
    return;
  }
  ins.classList.remove('hidden');
  const project = activeProject();
  const provider = activeProvider();
  const s = session && session.key === S.selectionKey ? session : null;
  const sections = [];
  sections.push(inspSection(
    'Environment',
    inspRow('Folder', project ? basenameAny(project.path) : '', project ? tilde(project.path) : '') +
      inspRow('Provider', provider.name || '') +
      inspRow('Model', String(provider.mainModel || '').replace(/\[1m\]/g, ''))
  ));

  let usage = '';
  if (String(provider.baseURL || '').includes('api.deepseek.com')) {
    const bal = S.balances ? S.balances[provider.id] : null;
    usage += `<div class="insp-row"><span class="k">Balance</span><span class="v"><span class="v-inline">${
      S.balanceLoading ? spin(true) : ''
    }<span class="mono-num">${esc(bal ? bal.text : '–')}</span><button type="button" class="icon-btn tiny" data-insp="refresh-balance" title="Refresh balance">${icon('refresh', 13)}</button></span></span></div>`;
    if (bal && bal.cny != null) {
      const eta = s ? pure.usageEta(bal.cny, s.costCNY, s.activeSeconds, S.pace) : null;
      const etaTitle =
        eta == null
          ? 'Shows after the first completed task (needs a little spend history).'
          : 'Estimated time until the balance runs out at your recent spend. Display only — no limit is enforced.';
      usage += `<div class="insp-row eta-row" title="${esc(etaTitle)}"><span class="k">Est. runs out in</span><span class="v eta-v"><span class="mono-num">${esc(
        eta ? eta.text : '–'
      )}</span>${eta && eta.detail ? `<span class="eta-detail">${esc(eta.detail)}</span>` : ''}</span></div>`;
    }
  }
  if (s && s.tokensIn + s.tokensCached + s.tokensOut > 0) {
    const total = s.tokensIn + s.tokensCached + s.tokensOut;
    const cacheTotal = s.tokensIn + s.tokensCached;
    const cacheHit = cacheTotal > 0 ? ((s.tokensCached / cacheTotal) * 100).toFixed(0) + '%' : '–';
    usage += `<div class="insp-sub">This session</div>`;
    usage += inspRow('Tokens', shortNum(total));
    usage += inspRow('Cache hit', cacheHit);
    usage += inspRow('Cost (est.)', '¥' + (Number(s.costCNY) || 0).toFixed(2));
    usage += inspRow('Active', durationStr(s.activeSeconds));
  }
  sections.push(inspSection('Usage', usage));

  if (s) {
    const used = Number(s.contextUsed) || 0;
    const limit = Math.max(Number(s.contextWindow) || 1, 1);
    const pct = (used / limit) * 100;
    let autoLimit = 0;
    try {
      autoLimit = pure.autoCompactAutoLimit(s.contextWindow, s.stepsPerTurn, provider.mainPrice);
    } catch {}
    const cur = S.prefs.autoCompact || 'auto';
    const opts = config.autoCompactChoices.map(([v, l]) => {
      const label = v === 'auto' ? `Auto (${Math.floor(autoLimit / 1000)}K)` : l;
      return `<option value="${v}" ${cur === v ? 'selected' : ''}>${esc(label)}</option>`;
    }).join('');
    sections.push(inspSection(
      'Context',
      `<div class="ctx-line"><span class="mono-num">${shortNum(used)} / ${shortNum(limit)}</span><span class="secondary">${Math.round(pct)}%</span></div>
      <div class="ctx-bar"><div class="ctx-fill ${pct > 70 ? 'danger' : ''}" style="width:${Math.min(100, Math.max(0, pct))}%"></div></div>
      <button type="button" class="insp-btn" data-insp="compact" ${s.busy || !s.sessionID ? 'disabled' : ''} title="Summarize the conversation so far to free context (same as /compact)">${icon('compress', 14)}<span>${s.compacting ? 'Compacting…' : 'Compact'}</span></button>
      <div class="insp-row"><span class="k">Auto-compact at</span><select id="autocompact-select" title="After a turn, compact when the context is over this size. Auto weighs the cost of compacting against what it saves on later steps, kept between 250K and 400K.">${opts}</select></div>`
    ));
  } else {
    sections.push(inspSection('Context', ''));
  }

  const procs = renderProcesses(s);
  if (procs) sections.push(procs);

  if (s && s.outputs && s.outputs.length) {
    const all = [...s.outputs].reverse();
    const showAll = ui.showAllOutputs.has(S.selectionKey);
    const list = showAll ? all : all.slice(0, 5);
    let out = list
      .map(
        (f) =>
          `<button type="button" class="output-link" data-insp="open-output" data-path="${esc(f)}" title="${esc(f)}">${icon('docText', 14)}<span>${esc(basenameAny(f))}</span></button>`
      )
      .join('');
    if (s.outputs.length > 5) {
      out += `<button type="button" class="link-btn" data-insp="toggle-outputs">${showAll ? 'Show fewer' : `Show all (${s.outputs.length})`}</button>`;
    }
    sections.push(inspSection('Outputs', out));
  }
  ui.inspBlocks = patchBlocks(ins, sections, ui.inspBlocks, false);
  tickProcesses();
  if (ui.inspectorSelKey !== S.selectionKey) ins.scrollTop = 0;
  ui.inspectorSelKey = S.selectionKey;
}

function wireInspector() {
  const ins = $('inspector');
  ins.addEventListener('click', (e) => {
    const stopEl = e.target.closest('[data-proc-stop]');
    if (stopEl) {
      action('stopProcess', stopEl.getAttribute('data-proc-stop')).catch(apiError);
      return;
    }
    const el = e.target.closest('[data-insp]');
    if (!el) return;
    const a = el.getAttribute('data-insp');
    if (a === 'refresh-balance') action('refreshBalance').catch(apiError);
    else if (a === 'compact') action('compact').catch(apiError);
    else if (a === 'open-output') action('openPath', el.getAttribute('data-path')).catch(apiError);
    else if (a === 'toggle-outputs') {
      if (!S) return;
      const k = S.selectionKey;
      if (ui.showAllOutputs.has(k)) ui.showAllOutputs.delete(k);
      else ui.showAllOutputs.add(k);
      renderInspector();
    }
  });
  ins.addEventListener('change', (e) => {
    if (e.target && e.target.id === 'autocompact-select') {
      action('setPref', { key: 'autoCompact', value: e.target.value }).catch(apiError);
    }
  });
  ins.addEventListener('contextmenu', (e) => {
    const link = e.target.closest('.output-link');
    if (!link) return;
    e.preventDefault();
    const f = link.getAttribute('data-path');
    showMenu(e.clientX, e.clientY, [{ label: 'Show in Explorer', onClick: () => action('showInFolder', f).catch(apiError) }]);
  });
}

// ---------- Modals: alert, rename, key, FAQ, settings ----------

function openModal(modal) {
  const fresh = !$('modal-root').firstElementChild;
  ui.modal = modal;
  renderModal();
  if (fresh) $('modal-root').firstElementChild.classList.add('appear');
}

function closeModal() {
  const m = ui.modal;
  if (m && m.type === 'key' && m.fromSettings && ui.settingsOpen) {
    ui.modal = { type: 'settings' };
    renderSettingsModal();
    return;
  }
  ui.modal = null;
  ui.settingsOpen = false;
  $('modal-root').innerHTML = '';
}

function showAlert(message) {
  openModal({ type: 'alert', message: String(message || '') });
}

function openRename(target, value) {
  openModal({ type: 'rename', target, value: value || '' });
}

function openKeyPrompt(provider) {
  openModal({ type: 'key', providerId: provider.id, providerName: provider.name, fromSettings: ui.settingsOpen });
}

function renderModal() {
  const root = $('modal-root');
  const m = ui.modal;
  if (!m) {
    root.innerHTML = '';
    return;
  }
  if (m.type === 'alert') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-body"><div class="alert-text">${esc(m.message)}</div></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="primary-btn" data-modal="close">OK</button></div>
    </div></div>`;
  } else if (m.type === 'rename') {
    const title = m.target.type === 'project' ? 'Rename Project' : 'Rename';
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-head"><span class="bold">${title}</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body"><input type="text" id="rename-input" class="text-input" placeholder="Name" value="${esc(m.value)}" /></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-modal="rename-save">Save</button></div>
    </div></div>`;
    setTimeout(() => {
      const inp = $('rename-input');
      if (inp) {
        inp.focus();
        inp.select();
      }
    }, 0);
  } else if (m.type === 'key') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-head"><span class="bold">API key for ${esc(m.providerName)}</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body"><div class="secondary small" style="margin-bottom:8px">Paste the key. It is stored encrypted on this PC.</div><input type="password" id="key-input" class="text-input" placeholder="API key" autocomplete="off" /></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-modal="key-save">Save</button></div>
    </div></div>`;
    setTimeout(() => {
      const inp = $('key-input');
      if (inp) inp.focus();
    }, 0);
  } else if (m.type === 'confirm-switch') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-head"><span class="bold">Switch terminal</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body"><div class="alert-text">${m.running} task${m.running === 1 ? ' is' : 's are'} still running on this PC. ${
        m.running === 1 ? 'It keeps' : 'They keep'
      } running in the background while you look at ${esc(m.name)}; switch back anytime to see ${m.running === 1 ? 'it' : 'them'}.</div></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-modal="switch-confirm">Switch</button></div>
    </div></div>`;
    setTimeout(() => {
      const btn = root.querySelector('[data-modal="switch-confirm"]');
      if (btn) btn.focus();
    }, 0);
  } else if (m.type === 'remote-path') {
    const remote = (S && S.terminals && S.terminals.remote) || {};
    const machine = remote.name || 'the other terminal';
    const activeTerm = (S && S.terminals && (S.terminals.list || []).find((t) => t.id === S.terminals.active)) || {};
    const placeholder = /darwin|mac/i.test(activeTerm.os || '') ? '/Users/you/Projects/app' : 'C:\\Users\\you\\Projects\\app';
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-head"><span class="bold">Add Project on ${esc(machine)}</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body"><div class="secondary small" style="margin-bottom:8px">Folder path on ${esc(machine)}</div><input type="text" id="remote-path-input" class="text-input" placeholder="${esc(placeholder)}" /></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-modal="path-add">Add</button></div>
    </div></div>`;
    setTimeout(() => {
      const inp = $('remote-path-input');
      if (inp) inp.focus();
    }, 0);
  } else if (m.type === 'faq') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal faq-modal">
      <div class="modal-head"><span class="bold">Backroom FAQ</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body faq-body md">${renderMarkdown(faqText(activeProvider()))}</div>
    </div></div>`;
  } else if (m.type === 'settings') {
    renderSettingsModal();
  }
}

function faqText(p) {
  const mainClean = String(p.mainModel || '').replace(/\[1m\]/g, '');
  const fast = p.fastModel ? p.fastModel : mainClean;
  return `# Backroom FAQ

## Which model does each Effort use?
Active provider: **${p.name}**

| Effort | What happens | Use it for |
|---|---|---|
| Quick | \`${mainClean}\` just does it, one-line progress notes | questions, explanations, one-line fixes, running a script |
| Standard (default) | a **direction card** if the task is unclear; \`${mainClean}\` writes a 2-line plan, builds and runs tests, then re-reads its own diff once (no reviewer subagent) | everyday changes, small fixes, UI tweaks |
| Thorough | a **direction card** if the task is unclear; \`${mainClean}\` writes a short plan and builds; if the change is over ~20 lines, 1 × \`${fast}\` reviews the diff | everyday changes, small features, multi-file edits |

Thinking depth: low on Quick and Standard, medium on Thorough. Writing "quick" in a
message skips the review steps for that message. Change the models in **Settings → Providers**.

## Permission modes
Click the mode chip next to **Send**. It can change at any
time, even while a task runs.

| Mode | What runs without asking |
|---|---|
| Auto (default) | reading, edits inside the project, and commands the fast model judges low-risk. Pushes, uploads, deletes outside the project, sudo, keys and release scripts are asked. If the check fails, it asks. |
| Plan | read-only; ends with a plan for you to approve |
| Bypass permissions | everything (enable it in Settings first) |

Blocked folders and the deny rules in settings apply in every mode.

## What does it cost?
The number under **Send** is the estimate for the open conversation, from the prices in
Settings → Providers. DeepSeek is half price off-peak (outside Mon–Fri 01–04 and 06–10 UTC).

## Does anything go to Claude or Anthropic?
No. Backroom runs the Claude Code program, but every model request goes to the active
provider. Claude Code's telemetry and auto-update are turned off.

## Where are my rules, skills and memory?
Settings → **Import from Claude Code** links your global \`CLAUDE.md\`, subagents, skills and
memory. Memory is shared: what is remembered here is also seen by Claude Code.

## What are the "Claude" conversations in a project?
Past Claude Code conversations that worked on that project. They open read-only;
**Continue** copies the conversation into Backroom and goes on with the active provider.
The original is never changed. Ones that touched a blocked folder are never shown.

## General vs. a project
**New Session** starts in General (runs in your home folder). Drag a conversation onto a
project, or right-click → Move to, to file it there. **New Task** inside a project starts
there directly.

## Approvals
When the model wants to run a command or change a file, an orange bar appears:
**Allow**, **Deny**, or **Allow all edits this task**.

## Managing the sidebar
- Drag projects to reorder them. Drag a conversation onto a project to move it.
- Select a conversation and press **Delete** (or right-click → Delete). Backroom
  conversations go to the Trash; Claude ones are only hidden.
- **Titles:** a new conversation gets a short AI title after its first answer (fast
  model, well under a cent). Right-click a conversation → **Summarize Title**, or a
  project → **Summarize All Titles** (skips ones you named yourself).
`;
}

function openFAQ() {
  openModal({ type: 'faq' });
}

function wireModals() {
  const root = $('modal-root');
  root.addEventListener('click', (e) => {
    if (e.target.classList && e.target.classList.contains('modal-overlay')) {
      closeModal();
      return;
    }
    const link = e.target.closest('.md-link');
    if (link) {
      e.preventDefault();
      action('openExternal', link.getAttribute('data-href')).catch(() => {});
      return;
    }
    const m = ui.modal;
    const btn = e.target.closest('[data-modal]');
    if (btn && m) {
      const a = btn.getAttribute('data-modal');
      if (a === 'close') {
        closeModal();
        return;
      }
      if (a === 'rename-save') {
        const val = ($('rename-input') || {}).value || '';
        if (m.target.type === 'project') action('renameProject', { id: m.target.id, name: val }).catch(apiError);
        else action('renameSession', { session: m.target.session, projectId: m.target.projectId, title: val }).catch(apiError);
        closeModal();
        return;
      }
      if (a === 'key-save') {
        const val = ($('key-input') || {}).value || '';
        const pid = m.providerId;
        action('saveKey', { providerId: pid, key: val })
          .then((res) => {
            ui.keyStatus[pid] = !!(res && res.ok);
            ui.keySavedText[pid] = res && res.ok ? `Saved (${res.length} characters)` : 'Could not save the key';
            if (ui.settingsOpen) {
              ui.modal = { type: 'settings' };
              renderSettingsModal();
            } else {
              closeModal();
            }
          })
          .catch(apiError);
        return;
      }
      if (a === 'switch-confirm') {
        const id = m.id;
        closeModal();
        action('switchTerminal', { id, force: true }).catch(apiError);
        return;
      }
      if (a === 'path-add') {
        const val = (($('remote-path-input') || {}).value || '').trim();
        if (!val) return;
        action('addProjectPath', { path: val })
          .then((err) => {
            if (err) showAlert(err);
            else closeModal();
          })
          .catch(apiError);
        return;
      }
    }
    // Settings interactions
    if (m && m.type === 'settings') {
      const tab = e.target.closest('[data-settings-tab]');
      if (tab) {
        ui.settingsTab = tab.getAttribute('data-settings-tab');
        ui.settingsAddOpen = false;
        renderSettingsModal();
        return;
      }
      if (e.target.closest('#settings-import')) {
        action('importClaudeConfig')
          .then((report) => {
            ui.importReport = (report || []).join('\n');
            renderSettingsModal();
          })
          .catch(apiError);
        return;
      }
      if (e.target.closest('#open-config-folder')) {
        action('openConfigFolder').catch(apiError);
        return;
      }
      if (e.target.closest('#edit-blocked')) {
        action('editBlocked').catch(apiError);
        return;
      }
      const pidBtn = e.target.closest('[data-provider-select]');
      if (pidBtn) {
        ui.settingsSelected = pidBtn.getAttribute('data-provider-select');
        ui.settingsAddOpen = false;
        renderSettingsModal();
        return;
      }
      if (e.target.closest('#provider-add-toggle')) {
        ui.settingsAddOpen = !ui.settingsAddOpen;
        renderSettingsModal();
        return;
      }
      const addBtn = e.target.closest('[data-provider-add]');
      if (addBtn) {
        const kind = addBtn.getAttribute('data-provider-add');
        action('addProvider', kind)
          .then((id) => {
            ui.settingsSelected = id;
            ui.settingsAddOpen = false;
            syncSettingsProviders();
            renderSettingsModal();
          })
          .catch(apiError);
        return;
      }
      if (e.target.closest('#provider-remove')) {
        const id = ui.settingsSelected;
        if (!id || ui.settingsProviders.length <= 1) return;
        action('removeProvider', id)
          .then(() => {
            ui.settingsProviders = ui.settingsProviders.filter((p) => p.id !== id);
            ui.settingsSelected = ui.settingsProviders[0] ? ui.settingsProviders[0].id : null;
            renderSettingsModal();
          })
          .catch(apiError);
        return;
      }
      if (e.target.closest('#provider-use')) {
        const id = ui.settingsSelected;
        if (!id) return;
        action('useProvider', id).catch(apiError);
        return;
      }
      if (e.target.closest('#provider-key-btn')) {
        const p = ui.settingsProviders.find((x) => x.id === ui.settingsSelected);
        if (p) openKeyPrompt(p);
        return;
      }
    }
  });

  root.addEventListener('input', (e) => {
    const m = ui.modal;
    if (!m || m.type !== 'settings') return;
    const t = e.target;
    if (t.hasAttribute('data-prov-field')) updateSettingsProviderFromDom();
  });

  root.addEventListener('change', (e) => {
    const m = ui.modal;
    if (!m || m.type !== 'settings') return;
    const t = e.target;
    if (t.id === 'set-effort') action('setDefaultEffort', t.value).catch(apiError);
    else if (t.id === 'set-zoom') action('setPref', { key: 'textZoom', value: parseFloat(t.value) }).catch(apiError);
    else if (t.id === 'set-bypass') action('setPref', { key: 'allowBypass', value: !!t.checked }).catch(apiError);
    else if (t.id === 'set-allow-remote') action('setLocalHost', { enabled: !!t.checked }).catch(apiError);
    else if (t.hasAttribute('data-prov-field')) {
      updateSettingsProviderFromDom();
    }
  });

  root.addEventListener('keydown', (e) => {
    const m = ui.modal;
    if (!m) return;
    if (e.key === 'Enter') {
      if (m.type === 'rename' && e.target.id === 'rename-input') {
        e.preventDefault();
        const btn = root.querySelector('[data-modal="rename-save"]');
        if (btn) btn.click();
      } else if (m.type === 'key' && e.target.id === 'key-input') {
        e.preventDefault();
        const btn = root.querySelector('[data-modal="key-save"]');
        if (btn) btn.click();
      } else if (m.type === 'remote-path' && e.target.id === 'remote-path-input') {
        e.preventDefault();
        const btn = root.querySelector('[data-modal="path-add"]');
        if (btn) btn.click();
      } else if (m.type === 'confirm-switch' && !(e.target && e.target.closest && e.target.closest('button'))) {
        e.preventDefault();
        const btn = root.querySelector('[data-modal="switch-confirm"]');
        if (btn) btn.click();
      }
    }
  });
}

function settingsProviderField(field) {
  return `data-prov-field="${field}"`;
}

function updateSettingsProviderFromDom() {
  const root = $('modal-root');
  const id = ui.settingsSelected;
  const p = ui.settingsProviders.find((x) => x.id === id);
  if (!p) return;
  const get = (field) => {
    const el = root.querySelector(`[data-prov-field="${field}"]`);
    return el ? el.value : undefined;
  };
  const getChk = (field) => {
    const el = root.querySelector(`[data-prov-field="${field}"]`);
    return el ? el.checked : undefined;
  };
  const fields = ['name', 'baseURL', 'mainModel', 'proModel', 'fastModel', 'mainPrice.input', 'mainPrice.cacheHit', 'mainPrice.output', 'proPrice.input', 'proPrice.cacheHit', 'proPrice.output'];
  for (const f of fields) {
    const v = get(f);
    if (v === undefined) continue;
    if (f.startsWith('mainPrice.') || f.startsWith('proPrice.')) {
      const [grp, key] = f.split('.');
      p[grp] = p[grp] || {};
      p[grp][key] = parseFloat(v) || 0;
    } else p[f] = v;
  }
  const off = getChk('offPeakHalfPrice');
  if (off !== undefined) p.offPeakHalfPrice = !!off;
  // Persist (debounced lightly so typing does not flood IPC).
  if (updateSettingsProviderFromDom.timer) clearTimeout(updateSettingsProviderFromDom.timer);
  updateSettingsProviderFromDom.timer = setTimeout(() => {
    const latest = ui.settingsProviders.find((x) => x.id === id);
    if (latest) action('saveProvider', latest).catch(() => {});
  }, 180);
}

function syncSettingsProviders() {
  if (!S) return;
  ui.settingsProviders = JSON.parse(JSON.stringify(S.providers || []));
  if (!ui.settingsSelected || !ui.settingsProviders.some((p) => p.id === ui.settingsSelected)) {
    ui.settingsSelected = ui.settingsProviders.some((p) => p.id === S.activeProviderId)
      ? S.activeProviderId
      : ui.settingsProviders[0]
      ? ui.settingsProviders[0].id
      : null;
  }
}

function refreshSettingsDynamic() {
  if (!S || !ui.settingsOpen) return;
  const ids = (S.providers || []).map((p) => p.id).join(',');
  const mine = ui.settingsProviders.map((p) => p.id).join(',');
  if (ids !== mine) {
    syncSettingsProviders();
    renderSettingsModal();
    return;
  }
  // Update active indicator in the provider list without disturbing focused inputs.
  const root = $('modal-root');
  root.querySelectorAll('[data-provider-select]').forEach((btn) => {
    const id = btn.getAttribute('data-provider-select');
    const active = id === S.activeProviderId;
    const badge = btn.querySelector('.active-badge');
    const selected = id === ui.settingsSelected;
    btn.classList.toggle('selected', selected);
    if (badge) badge.style.visibility = active ? 'visible' : 'hidden';
  });
  // Sync general-tab selects if changed from menu shortcuts.
  const effortSel = root.querySelector('#set-effort');
  if (effortSel && effortSel.value !== S.prefs.effort) effortSel.value = S.prefs.effort;
  const zoomSel = root.querySelector('#set-zoom');
  if (zoomSel && Math.abs(parseFloat(zoomSel.value) - (Number(S.prefs.textZoom) || 1)) > 0.001) zoomSel.value = String(S.prefs.textZoom);
  const remoteStatus = root.querySelector('#remote-access-status');
  if (remoteStatus) remoteStatus.textContent = remoteHostStatusText();
  const remoteBox = root.querySelector('#set-allow-remote');
  if (remoteBox && remoteBox.checked !== remoteHostEnabled()) remoteBox.checked = remoteHostEnabled();
}

function providerEditorHtml(p) {
  const hasKey = ui.keyStatus[p.id];
  const keyService = p.keychainService || '';
  const keyText = hasKey ? 'Key saved' : 'No key yet';
  const btnText = hasKey ? 'Replace Key…' : 'Add Key…';
  const priceRow = (label, grp) => `
    <div class="price-row"><div class="price-label">${label}</div>
      <input type="number" step="any" ${settingsProviderField(grp + '.input')} value="${esc((p[grp] || {}).input ?? '')}" placeholder="Input" class="price-input" />
      <input type="number" step="any" ${settingsProviderField(grp + '.cacheHit')} value="${esc((p[grp] || {}).cacheHit ?? '')}" placeholder="Cached" class="price-input" />
      <input type="number" step="any" ${settingsProviderField(grp + '.output')} value="${esc((p[grp] || {}).output ?? '')}" placeholder="Output" class="price-input" />
    </div>`;
  return `
    <div class="prov-editor">
      <div class="form-section">
        <label class="form-row"><span class="form-label">Name</span><input type="text" class="text-input" ${settingsProviderField('name')} value="${esc(p.name || '')}" /></label>
        <label class="form-row"><span class="form-label">Base URL</span><input type="text" class="text-input" ${settingsProviderField('baseURL')} value="${esc(p.baseURL || '')}" title="Anthropic-compatible endpoint. DeepSeek: https://api.deepseek.com/anthropic · Ollama: http://localhost:11434" /></label>
      </div>
      <div class="form-section">
        <div class="form-section-title">Models</div>
        <label class="form-row"><span class="form-label">Main</span><input type="text" class="text-input" ${settingsProviderField('mainModel')} value="${esc(p.mainModel || '')}" /></label>
        <label class="form-row"><span class="form-label">Pro (optional)</span><input type="text" class="text-input" ${settingsProviderField('proModel')} value="${esc(p.proModel || '')}" /></label>
        <label class="form-row"><span class="form-label">Fast (subagents)</span><input type="text" class="text-input" ${settingsProviderField('fastModel')} value="${esc(p.fastModel || '')}" /></label>
      </div>
      <div class="form-section">
        <div class="form-section-title">API key</div>
        <label class="check-row"><input type="checkbox" id="prov-needs-key" ${keyService ? 'checked' : ''} /><span>Needs an API key</span></label>
        ${
          keyService
            ? `<div class="form-row"><span class="form-label">Key name</span><span class="secondary mono">${esc(keyService)}</span></div>
               <div class="key-row"><span class="secondary">${esc(keyText)}</span><span class="spacer"></span><button type="button" class="plain-btn bordered" id="provider-key-btn">${btnText}</button></div>
               ${ui.keySavedText[p.id] ? `<div class="caption">${esc(ui.keySavedText[p.id])}</div>` : ''}`
            : ''
        }
      </div>
      <div class="form-section">
        <div class="form-section-title">Prices per 1M tokens (for the cost estimate)</div>
        <div class="price-head"><div class="price-label"></div><span>Input</span><span>Cached</span><span>Output</span></div>
        ${priceRow('Main', 'mainPrice')}
        ${priceRow('Pro', 'proPrice')}
        <label class="check-row"><input type="checkbox" ${settingsProviderField('offPeakHalfPrice')} ${p.offPeakHalfPrice ? 'checked' : ''} /><span>Half price off-peak (DeepSeek hours)</span></label>
      </div>
      <div class="form-actions"><span class="spacer"></span><button type="button" class="primary-btn" id="provider-use" ${p.id === S.activeProviderId ? 'disabled' : ''}>Use this provider</button></div>
    </div>`;
}

function remoteHostInfo() {
  return (S && S.terminals && S.terminals.localHost) || { enabled: false, running: false, address: '', port: 47810, error: '' };
}

function remoteHostEnabled() {
  return !!remoteHostInfo().enabled;
}

function remoteHostStatusText() {
  const lh = remoteHostInfo();
  if (!lh.enabled) return 'Off. This PC can still control other machines.';
  if (lh.running) return `Listening on ${lh.address}:${lh.port} (Tailscale only).`;
  return `Not listening: ${lh.error || 'Tailscale is not connected'}.`;
}

function renderSettingsModal() {
  const root = $('modal-root');
  if (!S) return;
  const tab = ui.settingsTab;
  let body = '';
  if (tab === 'general') {
    const effortOpts = EFFORTS.map((e) => `<option value="${e.raw}" ${S.prefs.effort === e.raw ? 'selected' : ''}>${esc(e.label)}</option>`).join('');
    const zoomOpts = config.textZoomSteps.map((z) => `<option value="${z}" ${Math.abs(z - (Number(S.prefs.textZoom) || 1)) < 0.001 ? 'selected' : ''}>${Math.round(z * 100)}%</option>`).join('');
    body = `<div class="settings-general">
      <div class="form-row"><span class="form-label">Effort</span><select id="set-effort">${effortOpts}</select></div>
      <div class="caption">${esc(EFFORT_HELP[S.prefs.effort])} Default for new conversations; each conversation remembers its own.</div>
      <div class="form-row"><span class="form-label">Text size</span><select id="set-zoom" title="Same as View → Zoom In (Ctrl+=), Zoom Out (Ctrl+-) and Actual Size (Ctrl+0)">${zoomOpts}</select></div>
      <label class="check-row"><input type="checkbox" id="set-bypass" ${S.prefs.allowBypass ? 'checked' : ''} /><span>Allow bypass permissions</span></label>
      <div class="caption">Adds “Bypass permissions” to the mode menu: everything runs without asking. Blocked folders and deny rules still apply.</div>
      <div class="kv-row"><span class="secondary">Config folder</span><span class="mono">${esc(tilde(S.configDir))}</span></div>
      <div class="kv-row"><span class="secondary">Blocked folders</span><span>${S.blockedCount} in blocked-paths.txt</span></div>
      <div class="form-section-title" style="margin-top:12px">Remote access (Tailscale)</div>
      <label class="check-row"><input type="checkbox" id="set-allow-remote" ${remoteHostEnabled() ? 'checked' : ''} /><span>Let other machines on Tailscale control this Backroom</span></label>
      <div class="caption" id="remote-access-status">${esc(remoteHostStatusText())}</div>
      <div class="caption">Daily spend history is shared with the other Backrooms on Tailscale — it is sent to a terminal you control, and offered to other machines while this toggle is on — so the balance ETA is one combined estimate.</div>
      <div class="form-section-title" style="margin-top:12px">Claude Code</div>
      <div><button type="button" class="plain-btn bordered" id="settings-import" title="Links ~/.claude instructions, subagents, skills and memory. ~/.claude is not changed.">Import from Claude Code</button></div>
      ${ui.importReport ? `<pre class="import-report">${esc(ui.importReport)}</pre>` : ''}
      <div class="form-actions"><button type="button" class="plain-btn bordered" id="open-config-folder">Open config folder</button><button type="button" class="plain-btn bordered" id="edit-blocked">Edit blocked folders</button></div>
    </div>`;
  } else {
    if (!ui.settingsProviders.length) syncSettingsProviders();
    const selected = ui.settingsProviders.find((p) => p.id === ui.settingsSelected) || ui.settingsProviders[0];
    const list = ui.settingsProviders
      .map((p) => {
        const active = p.id === S.activeProviderId;
        return `<button type="button" class="prov-item ${p.id === ui.settingsSelected ? 'selected' : ''}" data-provider-select="${esc(p.id)}">
          <span class="ellipsis">${esc(p.name)}</span><span class="active-badge" style="visibility:${active ? 'visible' : 'hidden'}">Active</span>
        </button>`;
      })
      .join('');
    body = `<div class="providers-pane">
      <div class="providers-list">
        <div class="prov-items">${list}</div>
        <div class="prov-footer">
          <button type="button" class="icon-btn" id="provider-add-toggle" title="Add provider">${icon('plus', 15)}</button>
          <button type="button" class="icon-btn" id="provider-remove" title="Remove selected provider" ${ui.settingsProviders.length <= 1 ? 'disabled' : ''}>${icon('minus', 15)}</button>
          <span class="spacer"></span>
        </div>
        ${
          ui.settingsAddOpen
            ? `<div class="add-menu">
                <button type="button" class="menu-item" data-provider-add="deepseek">DeepSeek</button>
                <button type="button" class="menu-item" data-provider-add="ollama">Ollama (local)</button>
                <button type="button" class="menu-item" data-provider-add="custom">Custom (Anthropic-compatible)</button>
              </div>`
            : ''
        }
      </div>
      <div class="providers-editor">${selected ? providerEditorHtml(selected) : '<div class="secondary" style="padding:16px">Select a provider</div>'}</div>
    </div>`;
  }
  root.innerHTML = `<div class="modal-overlay"><div class="modal settings-modal">
    <div class="modal-head settings-head">
      <div class="settings-tabs">
        <button type="button" class="settings-tab ${tab === 'general' ? 'selected' : ''}" data-settings-tab="general">General</button>
        <button type="button" class="settings-tab ${tab === 'providers' ? 'selected' : ''}" data-settings-tab="providers">Providers</button>
      </div>
      <button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button>
    </div>
    <div class="modal-body settings-body">${body}</div>
  </div></div>`;
  if (tab === 'providers') wireProviderEditor();
}

function wireProviderEditor() {
  const root = $('modal-root');
  const needs = root.querySelector('#prov-needs-key');
  if (needs) {
    needs.addEventListener('change', () => {
      const p = ui.settingsProviders.find((x) => x.id === ui.settingsSelected);
      if (!p) return;
      if (needs.checked) p.keychainService = p.keychainService || 'backroom-' + String(p.id).slice(0, 8).toLowerCase();
      else p.keychainService = '';
      action('saveProvider', p).then(() => renderSettingsModal()).catch(apiError);
    });
  }
  const pid = ui.settingsSelected;
  if (pid && ui.keyStatus[pid] === undefined) {
    action('hasKey', pid)
      .then((has) => {
        ui.keyStatus[pid] = !!has;
        if (ui.modal && ui.modal.type === 'settings' && ui.settingsTab === 'providers' && ui.settingsSelected === pid) {
          // Update the key status text in place to avoid disturbing focus.
          const row = root.querySelector('.key-row');
          if (row) {
            const span = row.querySelector('span');
            if (span) span.textContent = has ? 'Key saved' : 'No key yet';
            const b = row.querySelector('#provider-key-btn');
            if (b) b.textContent = has ? 'Replace Key…' : 'Add Key…';
          }
        }
      })
      .catch(() => {});
  }
}

function openSettings(tab = 'general') {
  if (!S) return;
  ui.settingsOpen = true;
  ui.settingsTab = tab;
  ui.settingsAddOpen = false;
  syncSettingsProviders();
  openModal({ type: 'settings' });
}

// ---------- Global events & boot ----------

function wireGlobal() {
  document.addEventListener('click', (e) => {
    closeMenu();
    if (ui.modeMenuOpen && !e.target.closest('.mode-wrap')) {
      ui.modeMenuOpen = false;
      renderModeMenu();
    }
    if (ui.peakOpen && !e.target.closest('.peak-wrap')) {
      ui.peakOpen = false;
      updateRateBadge();
    }
  });
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      if ($('menu-root').innerHTML) {
        closeMenu();
        return;
      }
      if (ui.modal) {
        closeModal();
        return;
      }
      if (ui.modeMenuOpen) {
        ui.modeMenuOpen = false;
        renderModeMenu();
      }
      if (ui.peakOpen) {
        ui.peakOpen = false;
        updateRateBadge();
      }
    }
    if (e.key === 'F1') {
      e.preventDefault();
      openFAQ();
    }
  });
  document.body.classList.remove('dark');
  setInterval(updateRateBadge, 60000);
  // Keep the Processes elapsed times ticking even when no session update arrives.
  setInterval(tickProcesses, 1000);
}

function handleCommand(cmd) {
  if (cmd === 'open-settings') openSettings('general');
  else if (cmd === 'open-faq') openFAQ();
}

document.body.addEventListener('dragover', (e) => {
  // Prevent the window from navigating to a dropped file anywhere.
  if (e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files')) e.preventDefault();
});
document.body.addEventListener('drop', (e) => {
  if (e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files') && !e.target.closest('#chat-col')) {
    e.preventDefault();
  }
});

wireSidebar();
wireToolbar();
wireChat();
wireCards();
wireComposer();
wireInspector();
wireModals();
wireGlobal();

api.onState(onStateUpdate);
api.onSession(onSessionUpdate);
api.onCommand(handleCommand);
window.addEventListener('error', (e) => {
  try {
    api.reportError('error: ' + (e.message || '') + ' @' + (e.filename || '') + ':' + (e.lineno || 0) + ':' + (e.colno || 0));
  } catch {}
});
window.addEventListener('unhandledrejection', (e) => {
  try {
    const r = e.reason;
    api.reportError('unhandledrejection: ' + (r && r.stack ? r.stack : String(r)));
  } catch {}
});
action('ready').catch((err) => {
  console.error(err);
});
