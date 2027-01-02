'use strict';
// What every part of the window shares: the state pushed by the main process, small helpers,
// and menus. The scripts of this folder are loaded in the order of index.html and share
// one scope.

const api = window.backroom;
const action = api.action;
const icon = window.icon;
const renderMarkdown = window.BackroomMarkdown.renderMarkdown;
const visibleText = window.BackroomBlocks.visibleText;
const pure = api.pure;
const tools = window.BackroomTools;
const config = api.config;

const GENERAL_ID = '00000000-0000-0000-0000-000000000001';
const EFFORTS = config.efforts;
const PERM_MODES = config.permModes;
const EDIT_TOOLS = new Set(config.editTools);

let S = null; // the app's state, see serializeState in src/store.js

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
  // Projects whose folded lists are open.
  showLater: new Set(),
  showDone: new Set(),
  showHistory: new Set(),
  showAllClosed: new Set(),
  settingsOpen: false,
  settingsTab: 'general',
  settingsProviders: [],
  settingsSelected: null,
  settingsAddOpen: false,
  keyStatus: {},
  keySavedText: {},
  importReport: '',
  modal: null,
  question: {},
  dragId: null,
  itemCache: new WeakMap(),
  foldVersion: 0,
  pageBlocks: new Map(),
  appliedZoom: null,
  viewTimer: null,
};

// ---------- Actions ----------

// A click on an element with data-do="name" runs DO.name(data, element, event); an element with
// data-menu="name" opens the list MENU.name(data) returns on a right click.
const DO = {};
const MENU = {};

function act(name, payload) {
  return action(name, payload).catch(apiError);
}

// For actions that answer with what went wrong.
function actOrSay(name, payload) {
  return act(name, payload).then((err) => {
    if (typeof err === 'string' && err) showAlert(err);
  });
}

function wireActions() {
  document.addEventListener('click', (e) => {
    const el = e.target.closest('[data-do]');
    if (!el || el.disabled) return;
    DO[el.dataset.do](el.dataset, el, e);
  });
  document.addEventListener('contextmenu', (e) => {
    const el = e.target.closest('[data-menu]');
    const items = el && MENU[el.dataset.menu](el.dataset);
    if (!items || !items.length) return;
    e.preventDefault();
    showMenu(e.clientX, e.clientY, items);
  });
}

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

// Sets the content only when it is another one, so nothing in it loses focus or hover.
function setHtml(el, html) {
  if (el.shownHtml === html) return false;
  el.shownHtml = html;
  el.innerHTML = html;
  syncSpinners(el);
  return true;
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
        for (const a of fresh.attributes) if (cur.node.getAttribute(a.name) !== a.value) cur.node.setAttribute(a.name, a.value);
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
  const id = S && S.selection ? S.selection.projectId : GENERAL_ID;
  return (S && (S.projects.find((p) => p.id === id) || S.projects[0])) || {};
}

function taskOf(id) {
  return S.tasks.find((t) => t.id === id) || null;
}

// The task whose page or conversation is shown.
function shownTask() {
  return S && S.selection && S.selection.kind === 'task' ? taskOf(S.selection.id) : null;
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

// A conversation that works beside the project's chat; the same rule as isThread in src/store.js.
function isThread(sel) {
  if (!sel || sel.projectId === GENERAL_ID) return false;
  return sel.kind === 'task' || (['session', 'claude', 'newTask'].includes(sel.kind) && !S.isTriage);
}

const inGeneral = () => activeProject().id === GENERAL_ID;

function selKeyOf(sel) {
  if (!sel) return null;
  const parts = { newTask: ['new', sel.token], session: ['s', sel.id], claude: ['c', sel.file], task: ['t', sel.id], home: ['h', ''], board: ['b', ''], incognito: ['i', sel.token] }[sel.kind];
  return parts ? `${parts[0]}:${sel.projectId || GENERAL_ID}:${parts[1]}` : null;
}

function count(n, one, many = one + 's') {
  return `${n} ${n === 1 ? one : many}`;
}

function apiError(err) {
  showAlert(err && err.message ? err.message : String(err));
}

// ---------- Preferences ----------

function applyPreferences() {
  if (!S) return;
  const zoom = Number(S.prefs.textZoom) || 1;
  if (zoom === ui.appliedZoom) return;
  ui.appliedZoom = zoom;
  document.documentElement.style.setProperty('--z', String(zoom));
  for (const p of allPanes()) resizeTextarea(p);
}

// ---------- Popovers ----------

// One at a time, beside what opened it: { name, anchor, draw, closed, above }.
let popover = null;

// `draw` gives its content, again on every change. False when it was open and this closed it.
function openPopover(name, anchor, { width, draw, closed = null, above = false }) {
  const same = popover && popover.name === name;
  closePopover();
  if (same) return false;
  popover = { name, anchor: anchor.getBoundingClientRect(), draw, closed, above };
  $('popover-root').innerHTML = `<div id="popover" class="floating ${name}" style="width:${width}px"></div>`;
  drawPopover();
  placePopover();
  return true;
}

function drawPopover() {
  return setHtml($('popover'), popover.draw());
}

function placePopover() {
  const a = popover.anchor;
  const box = $('popover');
  const left = a.left + box.offsetWidth > window.innerWidth - 8 ? a.right - box.offsetWidth : a.left;
  box.style.left = Math.max(8, left) + 'px';
  if (popover.above) box.style.bottom = window.innerHeight - a.top + 6 + 'px';
  else {
    const below = window.innerHeight - a.bottom - 14;
    // Above it when there is no room below.
    if (box.offsetHeight > below && a.top > below) box.style.top = Math.max(8, a.top - box.offsetHeight - 6) + 'px';
    else box.style.top = a.bottom + 6 + 'px';
  }
}

function closePopover() {
  if (!popover) return;
  const { closed } = popover;
  popover = null;
  $('popover-root').innerHTML = '';
  if (closed) closed();
}

// ---------- Menus ----------

function closeMenu() {
  $('menu-root').innerHTML = '';
}

// Items: { label, onClick, danger, disabled, checked, help, submenu } or { separator: true }.
function menuNode(items, cls) {
  const menu = document.createElement('div');
  menu.className = cls;
  if (!items.length) menu.innerHTML = '<div class="menu-empty">No other projects</div>';
  const marks = items.some((it) => it.checked !== undefined);
  for (const it of items) {
    if (it.separator) {
      menu.insertAdjacentHTML('beforeend', '<div class="menu-sep"></div>');
      continue;
    }
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'menu-item' + (it.danger ? ' danger' : '');
    btn.disabled = !!it.disabled;
    if (it.help) btn.title = it.help;
    const mark = marks ? `<span class="menu-mark">${it.checked ? icon('check', 12) : ''}</span>` : '';
    const right = it.submenu ? `<span class="menu-value">${esc(it.value || '')}</span>${icon('chevronRight', 12)}` : it.key ? `<span class="menu-value">${esc(it.key)}</span>` : '';
    btn.innerHTML = `${mark}<span class="menu-label">${esc(it.label)}</span>${right}`;
    if (it.submenu && !it.disabled) btn.appendChild(menuNode(it.submenu, 'context-menu submenu'));
    btn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      if (it.submenu) return;
      closeMenu();
      if (it.onClick) it.onClick();
    });
    menu.appendChild(btn);
  }
  return menu;
}

function showMenu(x, y, items) {
  const root = $('menu-root');
  const menu = menuNode(items, 'context-menu');
  root.replaceChildren(menu);
  const rect = menu.getBoundingClientRect();
  const px = Math.max(4, Math.min(x, window.innerWidth - rect.width - 6));
  menu.style.left = px + 'px';
  menu.style.top = Math.max(4, Math.min(y, window.innerHeight - rect.height - 6)) + 'px';
  if (px + rect.width + 260 > window.innerWidth) menu.classList.add('leftward');
}
