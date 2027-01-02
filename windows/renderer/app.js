'use strict';
// Puts the window together: takes the state from the main process, gives the chat and the panel their
// places, draws what changed, and starts everything.

const { split, clampPanel, SIZES } = window.BackroomLayout;

// ---------- The places ----------

let handleDrag = null; // { x, width } while the panel is made wider or narrower

const hasSide = (p) => p.wanted && sideOpen(p);

function layout() {
  if (!S) return;
  const width = $('split').clientWidth;
  const content = panelContent();
  const wanted = handleDrag ? handleDrag.width : Number(S.prefs.panelWidth) || 0;
  const side = hasSide(panes.panel) || hasSide(panes.main);
  const at = split({ width, content, folded: !S.panel, full: S.threadFull, wanted, side });
  $('chat-side').style.width = at.chat + 'px';
  $('panel').style.width = at.panel + 'px';
  $('chat-side').classList.toggle('hidden', !at.chat);
  $('panel').classList.toggle('hidden', !at.panel);
  $('handle').classList.toggle('hidden', !at.chat || !at.panel);
  $('handle').classList.toggle('drag', at.drag);
  $('handle').title = at.drag ? 'Drag to make the panel wider or narrower' : '';
  panes.main.root.classList.toggle('hidden', !at.chat || !panes.main.wanted);
  panes.panel.root.classList.toggle('hidden', !at.panel || content !== 'thread');
  $('panel-list').classList.toggle('hidden', content === 'thread');
}

function wireHandle() {
  const handle = $('handle');
  handle.addEventListener('mousedown', (e) => {
    if (e.button !== 0 || !handle.classList.contains('drag')) return;
    e.preventDefault();
    const extra = hasSide(panes.panel) ? SIZES.sideChat + 1 : 0;
    handleDrag = { x: e.clientX, from: $('panel').clientWidth - extra, width: $('panel').clientWidth - extra };
    handle.classList.add('dragging');
    document.body.classList.add('resizing');
  });
  window.addEventListener('mousemove', (e) => {
    if (!handleDrag) return;
    const extra = hasSide(panes.panel) || hasSide(panes.main) ? SIZES.sideChat + 1 : 0;
    handleDrag.width = clampPanel(handleDrag.from + handleDrag.x - e.clientX, $('split').clientWidth, extra);
    layout();
  });
  const end = () => {
    if (!handleDrag) return;
    const { width } = handleDrag;
    S.prefs.panelWidth = width; // until the state comes back
    handleDrag = null;
    handle.classList.remove('dragging');
    document.body.classList.remove('resizing');
    act('setPref', { key: 'panelWidth', value: Math.round(width) });
  };
  window.addEventListener('mouseup', end);
  window.addEventListener('blur', end);
  new ResizeObserver(layout).observe($('split'));
}

// ---------- What the main process sends ----------

function renderAll() {
  if (!S) return;
  applyPreferences();
  watchChanges();
  document.title = `${activeProject().name} — Backroom`;
  renderTitleBar();
  renderTabs();
  layout();
  renderThreads();
  renderBoard();
  renderPage();
  renderPanes();
  if (ui.modal && ui.modal.type === 'projects') renderPicker();
  if (popover && popover.name === 'projects') drawPopover();
}

function onStateUpdate(next) {
  if (!next) return;
  if (S && S.selectionKey !== next.selectionKey) {
    const t = next.selection && next.selection.kind === 'task' ? next.selection.id : null;
    panes.panel.showChanges = !!t && ui.openChanges === t;
    ui.openChanges = null;
    // The window's menu still works over a dialog: a question about a task goes with its page.
    const asks = ui.modal && ['merge', 'discard'].includes(ui.modal.type) && !ui.modal.working;
    if (asks && !isSameConversation(S.selectionKey, next.selectionKey)) closeModal();
    if (popover && popover.name !== 'usage') closePopover();
  } else if (S && ui.openChanges && next.selection && next.selection.id === ui.openChanges) {
    panes.panel.showChanges = true;
    ui.openChanges = null;
  }
  S = next;
  renderAll();
  if (ui.settingsOpen) refreshSettingsDynamic();
}

// ---------- Commands and keys ----------

function handleCommand(cmd) {
  if (cmd && cmd.name === 'notice') showAlert(cmd.text);
  else if (cmd === 'open-settings') openSettings('general');
  else if (cmd === 'open-faq') openFAQ();
  else if (cmd === 'switch-project') openPicker();
  else if (cmd === 'add-project') DO.addProject();
  else if (cmd === 'changes') showChanges(!panes.panel.showChanges);
  else if (cmd === 'side-chat') act('toggleSideChat');
}

function wireGlobal() {
  let menuWasOpen = false;
  document.addEventListener(
    'mousedown',
    (e) => {
      menuWasOpen = !!$('menu-root').firstChild;
      if (!e.target.closest('#menu-root')) closeMenu();
      if (e.target.closest('#popover-root, #menu-root')) return;
      // A second click on what opened it closes it, by itself.
      const opener = e.target.closest('[data-do]');
      if (popover && !(opener && ['allProjects', 'usage', 'running'].includes(opener.dataset.do))) closePopover();
    },
    true
  );
  for (const name of ['more', 'threadMore']) {
    const open = DO[name];
    DO[name] = (...args) => (menuWasOpen ? undefined : open(...args)); // a second click closes the menu
  }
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
      if (tabDrag || cardDrag) {
        endTabDrag(true);
        endCardDrag(true);
      } else if ($('menu-root').firstChild) closeMenu();
      else if (popover) closePopover();
      else if (ui.modal && !ui.modal.working) closeModal();
      return;
    }
    if (e.ctrlKey && e.key === 'Enter' && panes.panel.showChanges && shownTask() && shownTask().comments.length) DO.sendComments();
  });
  window.addEventListener('resize', closePopover);
  // Keep the elapsed times ticking even when no update arrives.
  setInterval(tickProcesses, 1000);
  // A dropped file must not replace the window.
  const isFile = (e) => e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files');
  document.body.addEventListener('dragover', (e) => isFile(e) && e.preventDefault());
  document.body.addEventListener('drop', (e) => isFile(e) && !e.target.closest('.chat-col') && e.preventDefault());
}

// ---------- Start ----------

window.addEventListener('error', (e) => api.reportError(`error: ${e.message} @${e.filename}:${e.lineno}:${e.colno}`));
window.addEventListener('unhandledrejection', (e) => api.reportError(`unhandledrejection: ${(e.reason && e.reason.stack) || e.reason}`));

panes.main = new Pane('main', $('chat-side'));
panes.panel = new Pane('thread', $('panel'));
for (const p of allPanes()) {
  wireChat(p);
  wireCards(p);
  wireComposer(p);
  wireSide(p);
}
wireActions();
wireProjects();
wireThreads();
wireChanges();
wirePage();
wireBoard();
wireModals();
wireHandle();
wireGlobal();

api.onState(onStateUpdate);
api.onSession((x) => onView('session', x));
api.onChat((x) => onView('chat', x));
api.onCommand(handleCommand);
act('ready');
