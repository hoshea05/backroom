'use strict';
// Puts the window together: takes the state and the conversation from the main process, draws
// what changed, and starts everything.

// ---------- What the main process sends ----------

function renderAll() {
  if (!S) return;
  applyPreferences();
  watchChanges();
  renderToolbar();
  renderSidebar();
  document.title = `${activeProject().name} — Backroom`;
  const page = renderPage();
  const chat = $('chat-col');
  if (chat.classList.contains('hidden') !== page) {
    chat.classList.toggle('hidden', page);
    if (!page) {
      ui.scrollToBottomPending = true;
      resizeTextarea(); // it has no size while hidden
    }
  }
  if (!page) renderConversation();
  renderInspector();
}

function renderConversation() {
  const area = $('composer-area');
  const hidden = S.selection.kind === 'claude' || ui.showChanges;
  if (area.classList.contains('hidden') !== hidden) {
    area.classList.toggle('hidden', hidden);
    resizeTextarea();
  }
  renderChatHead();
  renderChanges();
  if (!ui.showChanges) renderChat();
  renderCards();
  renderComposerState();
}

function onStateUpdate(next) {
  if (!next) return;
  if (S && S.selectionKey !== next.selectionKey) {
    const t = next.selection && next.selection.kind === 'task' ? next.selection.id : null;
    ui.showChanges = !!t && ui.openChanges === t;
    ui.openChanges = null;
    // A new conversation that was saved is still the same one.
    if (!isSameConversation(S.selectionKey, next.selectionKey)) {
      ui.side = false;
      // The window's menu still works over a dialog: a question about a task goes with its page.
      if (ui.modal && ['merge', 'discard'].includes(ui.modal.type) && !ui.modal.working) closeModal();
    }
  }
  S = next;
  renderAll();
  if (ui.settingsOpen) refreshSettingsDynamic();
}

// A new conversation gets its real key with the first answer.
function isSameConversation(before, after) {
  if (!before || !after) return false;
  const a = before.split(':');
  const b = after.split(':');
  return a[0] === 'new' && b[0] === 's' && a[1] === b[1];
}

function onSessionUpdate(payload) {
  if (payload.itemsFrom !== undefined) {
    // Only the changed tail arrived (src/sessionview.js); without its base, ask for everything.
    if (!session || session.key !== payload.key || payload.itemsFrom > session.items.length) {
      api.resendSession();
      return;
    }
    payload = { key: payload.key, state: { ...payload.state, items: session.items.slice(0, payload.itemsFrom).concat(payload.items) } };
  }
  const before = activeKey;
  activeKey = payload.key;
  if (before && activeKey && before !== activeKey) {
    saveDraftFor(before);
    if (isSameConversation(before, activeKey)) {
      if (!ui.drafts.has(activeKey)) ui.drafts.set(activeKey, ui.drafts.get(before));
      if (!ui.attachments.has(activeKey)) ui.attachments.set(activeKey, ui.attachments.get(before).slice());
    }
  }
  session = payload.state ? { ...payload.state, key: payload.key } : null;
  if (before !== activeKey) {
    loadDraftFor(activeKey);
    ui.followBottom = true;
    ui.scrollToBottomPending = true;
    ui.guardWorking = false;
    ui.guardFailed = false;
    // The input of a new conversation is ready; browsing with the keys stays in the sidebar.
    if (session && !session.sessionID && document.activeElement === document.body) $('composer').focus();
  }
  // The main process paces updates; here only merge the ones that arrive back to back.
  // (A timer, not requestAnimationFrame: that one stops while the window is hidden.)
  if (ui.sessionRenderTimer) return;
  ui.sessionRenderTimer = setTimeout(() => {
    ui.sessionRenderTimer = null;
    if (!S || $('chat-col').classList.contains('hidden')) return;
    renderConversation();
    renderInspector();
  }, 0);
}

// ---------- The bar on top ----------

function renderToolbar() {
  const p = activeProject();
  const title = S.selection && S.selection.kind === 'claude' && S.info ? S.info.title : p.name;
  setHtml(
    $('toolbar'),
    `<div class="tb-title" title="${esc(p.path || '')}"><div class="tb-project">${esc(title)}</div><div class="tb-path">${esc(tilde(p.path))}</div></div>
     <button type="button" class="tb-btn icon-only" data-do="more" title="Effort, permissions, details and more" aria-label="More">${icon('more', 18)}</button>`
  );
}

const THINKING = [[null, 'Auto'], ['low', 'Low'], ['high', 'High'], ['max', 'Max']];

// Everything that is not needed every day.
function moreItems() {
  const always = [
    { label: 'Weekly Report', help: "A draft of the project's week on one page", onClick: () => act('openWeek') },
    { label: 'Costs and Bill', help: 'What every turn cost, and the comparison with the bill', onClick: () => act('openCosts') },
    { label: 'Manual', key: 'F1', onClick: () => act('openManual') },
  ];
  const s = shownSession();
  if (!s || S.selection.kind === 'claude' || $('chat-col').classList.contains('hidden')) return always;
  const stops = EFFORTS.find((e) => e.raw === s.effort) || EFFORTS[0];
  const modes = PERM_MODES.filter((m) => m.raw !== 'bypassPermissions' || S.prefs.allowBypass);
  const details = S.prefs.showDetails && !ui.side;
  const items = [
    {
      label: 'Effort',
      value: THINKING.find((t) => t[0] === (s.fixedThinking || null))[1],
      help: 'How deep it thinks. Auto decides for each message and part.',
      submenu: THINKING.map(([raw, label]) => ({ label, checked: raw === (s.fixedThinking || null), onClick: () => act('setThinking', raw) })),
    },
    {
      label: 'Stops',
      value: stops.label,
      help: stops.help,
      disabled: s.stopsFixed,
      submenu: EFFORTS.map((e) => ({ label: e.label, checked: e === stops, help: e.help, onClick: () => act('setEffort', e.raw) })),
    },
    {
      label: 'Permissions',
      value: modeInfo(s.mode).label,
      help: modeInfo(s.mode).help,
      submenu: modes.map((m) => ({ label: m.label, checked: m.raw === s.mode, help: m.help, onClick: () => act('setMode', m.raw) })),
    },
    { separator: true },
    { label: 'Side Chat', key: 'Ctrl+;', help: 'Ask something on the side, without adding to this conversation', onClick: () => openSide(!ui.side) },
    { label: details ? 'Hide Details' : 'Show Details', help: 'What runs, what it costs, and how full the conversation is', onClick: () => toggleDetails(!details) },
  ];
  // Triage is the one to talk to; the project's menu still has this.
  if (S.selection.kind !== 'incognito' && !S.isTriage) {
    items.push({ label: 'New Separate Chat', help: 'A conversation of its own that works in the project folder itself', onClick: () => act('newTask', activeProject().id) });
  }
  return [...items, { separator: true }, ...always];
}

function toggleDetails(show) {
  ui.side = false;
  act('setPref', { key: 'showDetails', value: show });
}

DO.more = (_data, el) => {
  const r = el.getBoundingClientRect();
  showMenu(r.right - 220, r.bottom + 4, moreItems());
};

// ---------- Commands and keys ----------

function handleCommand(cmd) {
  if (cmd && cmd.name === 'notice') showAlert(cmd.text);
  else if (cmd === 'open-settings') openSettings('general');
  else if (cmd === 'open-faq') openFAQ();
  else if (cmd === 'switch-project') DO.pickProject();
  else if (cmd === 'add-project') DO.addProject();
  else if (cmd === 'changes') showChanges(!ui.showChanges);
  else if (cmd === 'side-chat' && shownSession() && S.selection.kind !== 'claude') openSide(!ui.side);
  else if (cmd === 'details') toggleDetails(!S.prefs.showDetails || ui.side);
}

function wireGlobal() {
  let menuWasOpen = false;
  document.addEventListener(
    'mousedown',
    (e) => {
      menuWasOpen = !!$('menu-root').firstChild;
      if (!e.target.closest('#menu-root')) closeMenu();
      if (e.target.closest('#popover-root, #menu-root')) return;
      if (!e.target.closest('.picker-btn')) closeProjectList();
      closeProcess();
    },
    true
  );
  const { more } = DO;
  DO.more = (...args) => (menuWasOpen ? undefined : more(...args)); // a second click closes the menu
  document.addEventListener('click', (e) => {
    const link = e.target.closest('.md-link');
    if (link) {
      e.preventDefault();
      act('openExternal', link.dataset.href);
    }
    const copy = e.target.closest('.code-copy');
    if (copy) {
      api.copyText(copy.closest('.code-card').querySelector('code').textContent);
      copy.textContent = 'Copied';
      setTimeout(() => (copy.textContent = 'Copy'), 1200);
    }
  });
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      if ($('menu-root').firstChild) closeMenu();
      else if (projectList) closeProjectList();
      else if (shownProcess) closeProcess();
      else if (ui.modal && !ui.modal.working) closeModal();
      return;
    }
    if (e.target.id === 'project-query') projectListKey(e);
    if (e.ctrlKey && !e.altKey && !e.shiftKey && /^[1-9]$/.test(e.key) && S) {
      const p = S.projects[Number(e.key) - 1];
      if (p) DO.openProject({ id: p.id });
    }
    if (e.ctrlKey && e.key === 'Enter' && ui.showChanges && shownTask() && shownTask().comments.length) DO.sendComments();
  });
  // Keep the elapsed times ticking even when no session update arrives, and the rate up to date.
  setInterval(tickProcesses, 1000);
  setInterval(() => S && renderInspector(), 60000);
  setInterval(() => S && !document.hidden && act('refreshBalance'), 180000);
  // A dropped file must not replace the window.
  const isFile = (e) => e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files');
  document.body.addEventListener('dragover', (e) => isFile(e) && e.preventDefault());
  document.body.addEventListener('drop', (e) => isFile(e) && !e.target.closest('#chat-col') && e.preventDefault());
}

// ---------- Start ----------

window.addEventListener('error', (e) => api.reportError(`error: ${e.message} @${e.filename}:${e.lineno}:${e.colno}`));
window.addEventListener('unhandledrejection', (e) => api.reportError(`unhandledrejection: ${(e.reason && e.reason.stack) || e.reason}`));

wireActions();
wireSidebar();
wireChat();
wireChanges();
wireCards();
wireComposer();
wirePage();
wireBoard();
wireInspector();
wireModals();
wireGlobal();

api.onState(onStateUpdate);
api.onSession(onSessionUpdate);
api.onCommand(handleCommand);
act('ready');
