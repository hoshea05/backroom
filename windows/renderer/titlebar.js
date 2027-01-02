'use strict';
// The window's own title bar: the menus, what is left of the balance, the … menu and the button that
// folds the panel. Mirrors TitleBar.swift, ChatMenu.swift and BalanceLine.swift.

const MENU_NAMES = ['File', 'Project', 'View', 'Help'];
const THINKING = [[null, 'Auto'], ['low', 'Low'], ['high', 'High'], ['max', 'Max']];

// The pane the … menu is about: the thread in view, else the project's chat.
const menuPane = () => (panes.panel.wanted ? panes.panel : panes.main);

function renderTitleBar() {
  setHtml($('menus'), MENU_NAMES.map((n) => `<button type="button" class="tb-menu" data-do="windowMenu" data-label="${n}">${n}</button>`).join(''));
  // General is a list of conversations: it is always there.
  const general = inGeneral();
  const waiting = general ? 0 : taskGroups(activeProject().id).needsYou.length;
  const needs = waiting ? `. ${waiting === 1 ? '1 needs' : `${waiting} need`} you.` : '';
  const news = !S.panel && waiting ? `${dot('needsYou', true)}<span class="tb-count">${waiting}</span>` : '';
  setHtml(
    $('window-tools'),
    `${balanceHtml()}<button type="button" class="tb-btn" data-do="more" title="Effort, permissions, files and more" aria-label="More">${icon('more', 17)}</button>${
      general
        ? ''
        : `<button type="button" class="tb-btn" data-do="togglePanel" title="${esc(`${S.panel ? 'Hide' : 'Show'} the threads (Ctrl+Alt+0)${needs}`)}" aria-label="${S.panel ? 'Hide' : 'Show'} the threads">${news}${icon('panel', 16)}</button>`
    }`
  );
}

function balanceHtml() {
  const provider = activeProvider();
  const balance = S.balances[provider.id];
  const left = S.outlook && S.outlook.short ? `<span class="${S.outlook.low ? 'needs' : ''}">${esc(S.outlook.short)}</span>` : '';
  return `<button type="button" class="balance-line" data-do="usage" title="What is left, and what costs the most"><span>${esc(balance ? balance.text : provider.name || 'Costs')}</span>${left}${icon('chevronDown', 10)}</button>`;
}

// ---------- The … menu ----------

function stopsItem(p, s) {
  const stops = EFFORTS.find((e) => e.raw === s.effort) || EFFORTS[0];
  return {
    label: 'Stops',
    value: stops.label,
    help: stops.help,
    disabled: s.stopsFixed,
    submenu: EFFORTS.map((e) => ({ label: e.label, checked: e === stops, help: e.help, onClick: () => p.act('setEffort', { raw: e.raw }) })),
  };
}

// Auto, Main or Pro; only where there is a Pro model to choose.
function modelItem(now, help, choose, disabled = false) {
  const choice = config.modelChoices.find((c) => c.id === now) || config.modelChoices[0];
  return {
    label: 'Model',
    value: choice.label,
    help: help || choice.help,
    disabled,
    submenu: config.modelChoices.map((c) => ({ label: c.label, checked: c === choice, help: c.help, onClick: () => choose(c.id) })),
  };
}

function filesItem(s) {
  const files = [...(s.outputs || [])].slice(-20).reverse();
  return {
    label: 'Files It Changed',
    disabled: !files.length,
    submenu: files.map((f) => ({ label: basenameAny(f), help: tilde(f), onClick: () => act('openPath', f) })),
  };
}

// Everything that is not needed every day.
function moreItems() {
  const always = [
    { label: 'Weekly Report', help: "A draft of the project's week on one page", onClick: () => act('openWeek') },
    { label: 'Costs and Bill', help: 'What every turn cost, and the comparison with the bill', onClick: () => act('openCosts') },
    { label: 'Manual', key: 'F1', onClick: () => act('openManual') },
  ];
  const p = menuPane();
  const s = p.visible && p.kind !== 'claude' ? p.shown : null;
  if (!s) return always;
  const modes = PERM_MODES.filter((m) => m.raw !== 'bypassPermissions' || S.prefs.allowBypass);
  const thinking = s.fixedThinking || null;
  const items = [
    {
      label: 'Effort',
      value: THINKING.find((t) => t[0] === thinking)[1],
      help: 'How deep it thinks. Auto decides for each message and part.',
      submenu: THINKING.map(([raw, label]) => ({ label, checked: raw === thinking, onClick: () => p.act('setThinking', { raw }) })),
    },
    stopsItem(p, s),
  ];
  if (pure.canUsePro(activeProvider())) items.push(modelItem(s.modelChoice, '', (choice) => p.act('setModelChoice', { choice }), s.stopsFixed));
  items.push(
    {
      label: 'Permissions',
      value: modeInfo(s.mode).label,
      help: modeInfo(s.mode).help,
      submenu: modes.map((m) => ({ label: m.label, checked: m.raw === s.mode, help: m.help, onClick: () => p.act('setMode', { raw: m.raw }) })),
    },
    { separator: true }
  );
  if (p.selected && S.hasSideChat) {
    items.push({ label: S.sideChatOpen ? 'Close Side Chat' : 'Side Chat', key: 'Ctrl+;', help: 'Ask something on the side, without adding to this conversation', onClick: () => act('toggleSideChat') });
  }
  items.push(filesItem(s));
  // Triage is the one to talk to; the project's menu still has this.
  if (p.kind !== 'incognito' && !p.isTriage) {
    items.push({ label: 'New Separate Chat', help: 'A conversation of its own that works in the project folder itself', onClick: () => act('newTask', activeProject().id) });
  }
  return [...items, { separator: true }, ...always];
}

Object.assign(DO, {
  more: (_data, el) => {
    const r = el.getBoundingClientRect();
    showMenu(r.right - 220, r.bottom + 4, moreItems());
  },
  togglePanel: () => act('togglePanel'),
  windowMenu: ({ label }, el) => {
    const r = el.getBoundingClientRect();
    el.classList.add('open');
    act('popupMenu', { label, x: r.left, y: r.bottom }).then(() => el.classList.remove('open'));
  },
});
