'use strict';
// The left column: the project picker, and below it the project the window shows: Triage, its
// board and page, and its tasks by what they need. Mirrors Sidebar.swift.

const STATE_COLOR = {
  working: 'accent',
  settingUp: 'accent',
  needsYou: 'blue',
  interrupted: 'blue',
  ready: 'blue',
  setupFailed: 'red',
  waiting: 'ring',
  discarded: 'ring',
  merged: 'green',
  done: 'green',
};
const STATE_LABEL = {
  needsYou: 'Needs you',
  working: 'Working',
  ready: 'Ready for you',
  interrupted: 'Interrupted',
  setupFailed: 'Setup failed',
  settingUp: 'Setting up',
  waiting: 'Next',
};
const AT_WORK = ['working', 'settingUp'];

// Blue needs the owner, the accent colour is working, a ring has not started. One that was looked
// at already is less loud.
function dot(state, unread, title) {
  const color = state === 'ready' && !unread ? 'seen' : STATE_COLOR[state] || 'seen';
  return `<span class="state-dot ${color}" title="${esc(title || STATE_LABEL[state] || '')}"></span>`;
}

// "TidalOffer" → TO, "my app" → MA, "roundabout" → R
function initials(name) {
  const capitals = String(name).match(/\p{Lu}/gu) || [];
  if (capitals.length > 1) return capitals.slice(0, 2).join('');
  return String(name)
    .split(/[ \-_]+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((w) => [...w][0].toUpperCase())
    .join('');
}

function projectBadge(p, size) {
  if (p.id === GENERAL_ID) return `<span class="badge general" style="--size:${size}px">${icon('chats', Math.round(size / 2))}</span>`;
  // The same colour every time, different for most projects.
  const hue = Math.round((parseInt(p.id.slice(0, 2), 16) || 0) * (360 / 256));
  return `<span class="badge" style="--size:${size}px;--hue:${hue}">${esc(initials(p.name))}</span>`;
}

function tasksIn(projectId, open) {
  const time = (t) => t.closedAt || t.createdAt;
  return S.tasks.filter((t) => t.projectID === projectId && t.open === open).sort((a, b) => time(b) - time(a));
}

// The groups of open tasks, each in the order it is shown.
function taskGroups(projectId) {
  const open = tasksIn(projectId, true);
  return {
    needsYou: open.filter((t) => ![...AT_WORK, 'waiting'].includes(t.state)),
    working: open.filter((t) => AT_WORK.includes(t.state)),
    // The one that starts first on top.
    next: open.filter((t) => t.state === 'waiting').reverse(),
  };
}

const sessionSelection = (s, projectId) =>
  s.fromClaude ? { kind: 'claude', projectId, file: s.file } : { kind: 'session', projectId, id: s.id };

const isFreshChat = () => S.selection && S.selection.kind === 'newTask' && !S.isTriage;

// ---------- Drawing ----------

const isSelected = (sel) => selKeyOf(sel) === S.selectionKey;
const rowClass = (selected) => `side-row${selected ? ' selected' : ''}`;

function plainRow(doName, iconName, title, { selected = false, help = '', after = '', strong = false } = {}) {
  return `<div class="${rowClass(selected)}" data-do="${doName}" title="${esc(help)}">
    <span class="row-icon${selected && strong ? ' on' : ''}">${icon(iconName, 14)}</span><span class="row-title${strong ? ' strong' : ''}">${esc(title)}</span>${after}</div>`;
}

const sideLabel = (text) => `<div class="side-label">${esc(text)}</div>`;

function taskRowHtml(t) {
  const sel = { kind: 'task', projectId: t.projectID, id: t.id };
  return `<div class="${rowClass(isSelected(sel))}" data-do="openTask" data-menu="task" data-id="${esc(t.id)}" title="${esc(`${t.label}\n${t.request}`)}">
    <span class="row-icon">${dot(t.state, t.unread, t.label)}</span><span class="row-title">${esc(t.title)}</span></div>`;
}

function chatRowHtml(p) {
  const selected = S.isTriage;
  const news = S.triageUnread && dot('ready', true, 'Something new from Triage');
  const after = S.chatState ? dot(S.chatState, true) : news || (S.team && S.team.draft ? dot('needsYou', true, 'Setup to review') : '');
  return plainRow('openChat', 'chat', 'Triage', { selected, help: 'Tell Triage what you want done (Ctrl+N). It hands out the work and keeps you posted.', after, strong: true });
}

function sessionRowHtml(s, projectId) {
  const sel = sessionSelection(s, projectId);
  const drag = `session:${projectId}|${s.fromClaude ? 'c' : 's'}|${s.fromClaude ? s.file : s.id}`;
  return `<div class="${rowClass(isSelected(sel))} two-lines" data-do="openSession" data-menu="session" data-claude="${s.fromClaude ? 1 : ''}" data-id="${esc(s.fromClaude ? s.file : s.id)}" draggable="true" data-drag="${esc(drag)}">
    <div class="row-line">${s.state ? dot(s.state, true) : ''}<span class="row-title">${esc(s.title)}</span>${
      s.fromClaude ? '<span class="claude-badge" title="From Claude Code. Opens read-only until you continue it.">Claude</span>' : ''
    }${S.titling.includes(s.id) ? spin(true) : ''}</div>
    <div class="row-date">${esc(relativeTime(s.date))}</div></div>`;
}

function incognitoRowHtml(i) {
  const selected = S.selection && S.selection.kind === 'incognito' && S.selection.token === i.token;
  return `<div class="${rowClass(selected)}" data-do="openIncognito" data-menu="incognito" data-id="${esc(i.token)}">
    ${i.state ? dot(i.state, true) : ''}<span class="row-icon">${icon('eyeOff', 13)}</span><span class="row-title">${esc(i.title)}</span><span class="spacer"></span>
    <button type="button" class="row-x" data-do="endIncognito" data-id="${esc(i.token)}" title="End this session. Its messages cannot be brought back.">${icon('x', 12)}</button></div>`;
}

function foldRow(list, title, open) {
  return `<div class="side-row fold" data-do="toggleList" data-list="${list}"><span class="chev">${icon(open ? 'chevronDown' : 'chevronRight', 10)}</span><span class="row-title">${esc(title)}</span></div>`;
}

function sidebarHtml(p) {
  const general = p.id === GENERAL_ID;
  let html = '';
  if (general) {
    html += `<button type="button" class="new-session-btn" data-do="newSession" title="A new conversation not tied to a project (runs in your home folder)">${icon('edit', 14)}<span>New Session</span></button>`;
    html += plainRow('newIncognito', 'eyeOff', 'New Incognito Session', { help: 'A session that is not saved (Ctrl+Alt+N). Only in General.' });
  } else {
    html += chatRowHtml(p);
    html += plainRow('openBoard', 'checklist', 'Board', { selected: S.selection && S.selection.kind === 'board', help: 'What is done, under way and still to do' });
    html += plainRow('openHome', 'folder', 'Project', { selected: S.selection && S.selection.kind === 'home' });
    const groups = taskGroups(p.id);
    for (const [title, list] of [['Needs you', groups.needsYou], ['Working', groups.working], ['Next', groups.next]]) {
      if (list.length) html += sideLabel(title) + list.map(taskRowHtml).join('');
    }
  }
  const { open, history } = S.chats;
  const incognito = general ? S.incognito : [];
  const fresh = isFreshChat();
  if (fresh || incognito.length || open.length) html += sideLabel(general ? 'Chats' : 'Separate chats');
  html += incognito.map(incognitoRowHtml).join('');
  if (fresh) html += `<div class="${rowClass(true)}"><span class="row-title">New session</span></div>`;
  html += open.map((s) => sessionRowHtml(s, p.id)).join('');
  html += '<div class="side-gap"></div>';
  const closed = tasksIn(p.id, false);
  if (closed.length) {
    const shown = ui.showDone.has(p.id);
    html += foldRow('showDone', `Done (${closed.length})`, shown);
    if (shown) html += closed.map(taskRowHtml).join('');
  }
  if (history.length) {
    const shown = ui.showHistory.has(p.id);
    html += foldRow('showHistory', `History (${history.length})`, shown);
    if (shown) html += history.map((s) => sessionRowHtml(s, p.id)).join('');
  }
  return html;
}

function renderSidebar() {
  if (!S || ui.dragId) return; // a new row would end the drag
  const p = activeProject();
  const elsewhere = S.projects.some((x) => {
    const s = x.id !== p.id && S.states[x.id];
    return s && (s.unread || !AT_WORK.includes(s.state));
  });
  setHtml(
    $('project-picker'),
    `<button type="button" class="picker-btn" data-do="pickProject" data-menu="project" data-id="${esc(p.id)}" title="${esc(p.path)}\nSwitch project (Ctrl+Shift+P)" aria-label="Project: ${esc(p.name)}">
      ${projectBadge(p, 24)}<span class="picker-name">${esc(p.name)}</span><span class="chev">${icon('chevronDown', 11)}</span><span class="spacer"></span>
      ${elsewhere ? '<span class="state-dot orange" title="Another project has something for you"></span>' : ''}</button>`
  );
  setHtml($('sidebar-scroll'), sidebarHtml(p));
  const provider = activeProvider();
  const balance = S.balances && S.balances[provider.id];
  setHtml($('sidebar-bottom'), `<button type="button" class="balance-line" data-do="openCosts" title="What every turn cost, and the comparison with the bill">${esc(balance ? `Balance ${balance.text}` : provider.name || 'Costs')}</button>`);
  if ($('project-list')) renderProjectList();
}

// ---------- What rows do ----------

function select(sel) {
  saveDraftFor(activeKey);
  act('select', sel);
}

DO.openCosts = () => act('openCosts');

const focusSidebar = () => $('sidebar').focus({ preventScroll: true });

function rowDo(fn) {
  return (data) => {
    fn(data, activeProject().id);
    focusSidebar();
  };
}

Object.assign(DO, {
  openChat: rowDo((_d, projectId) => act('openChat', { projectId })),
  openHome: rowDo((_d, projectId) => select({ kind: 'home', projectId })),
  openTask: rowDo(({ id }) => openTask(id)),
  openSession: rowDo(({ id, claude }, projectId) => select(claude ? { kind: 'claude', projectId, file: id } : { kind: 'session', projectId, id })),
  openIncognito: rowDo(({ id }) => select({ kind: 'incognito', projectId: GENERAL_ID, token: id })),
  endIncognito: ({ id }) => act('endIncognito', id),
  newSession: () => act('startNew', activeProject().id),
  newIncognito: () => act('newIncognito'),
  toggleList: ({ list }) => {
    const id = activeProject().id;
    if (!ui[list].delete(id)) ui[list].add(id);
    renderSidebar();
  },
});

function openTask(id) {
  const t = taskOf(id);
  if (t) select({ kind: 'task', projectId: t.projectID, id });
}

function findSession(id, fromClaude) {
  return [...S.chats.open, ...S.chats.history].find((s) => (fromClaude ? s.file === id : !s.fromClaude && s.id === id)) || null;
}

Object.assign(MENU, {
  project: ({ id }) => {
    const p = S.projects.find((x) => x.id === id);
    const items = [
      { label: id === GENERAL_ID ? 'New Session' : 'New Separate Chat', onClick: () => act('newTask', id).then(closeProjectList) },
      { label: 'Summarize All Titles', onClick: () => act('summarizeAll', id) },
    ];
    if (id === GENERAL_ID) return items;
    return [
      ...items,
      { label: 'Rename…', onClick: () => openRename({ type: 'project', id }, p.name) },
      { label: 'Show in Explorer', onClick: () => act('showInFolder', p.path) },
      { separator: true },
      { label: 'Remove from list', danger: true, onClick: () => act('removeProject', id) },
    ];
  },
  task: ({ id }) => {
    const t = taskOf(id);
    if (!t) return null;
    const items = [{ label: 'Rename…', onClick: () => openRename({ type: 'task', id }, t.title) }];
    if (t.phase === 'active' && !t.missing) items.push({ label: 'Show in Explorer', onClick: () => act('showInFolder', t.worktree) });
    items.push({ separator: true });
    if (t.open) return [...items, { label: 'Discard…', danger: true, onClick: () => askDiscard(id) }];
    if (t.phase === 'discarded') items.push({ label: 'Reopen', onClick: () => actOrSay('reopenTask', id) });
    return [...items, { label: 'Remove from list', danger: true, onClick: () => act('forgetTask', id) }];
  },
  incognito: ({ id }) => [{ label: 'End', danger: true, onClick: () => act('endIncognito', id) }],
  session: ({ id, claude }) => {
    const s = findSession(id, !!claude);
    if (!s) return null;
    const projectId = activeProject().id;
    return [
      {
        label: 'Move to',
        submenu: S.projects
          .filter((p) => p.id !== projectId)
          .map((p) => ({ label: p.name, onClick: () => actOrSay('moveSession', { session: s, from: projectId, to: p.id }) })),
      },
      { label: 'Rename…', onClick: () => openRename({ type: 'session', session: s, projectId }, s.title) },
      { label: 'Summarize Title', onClick: () => act('summarizeTitle', { session: s, projectId }) },
      { label: s.fromClaude ? 'Hide' : 'Delete', danger: true, onClick: () => act('deleteSession', { session: s, projectId }) },
    ];
  },
});

// ---------- Keys ----------

// The rows you can see that open something, top to bottom.
function visibleSelections() {
  const p = activeProject();
  const out = [];
  const task = (t) => ({ kind: 'task', projectId: p.id, id: t.id });
  if (p.id === GENERAL_ID) out.push(...S.incognito.map((i) => ({ kind: 'incognito', projectId: GENERAL_ID, token: i.token })));
  else {
    const g = taskGroups(p.id);
    out.push({ kind: 'chat', projectId: p.id }, { kind: 'board', projectId: p.id }, { kind: 'home', projectId: p.id }, ...[...g.needsYou, ...g.working, ...g.next].map(task));
  }
  if (isFreshChat()) out.push(S.selection);
  out.push(...S.chats.open.map((s) => sessionSelection(s, p.id)));
  if (ui.showDone.has(p.id)) out.push(...tasksIn(p.id, false).map(task));
  if (ui.showHistory.has(p.id)) out.push(...S.chats.history.map((s) => sessionSelection(s, p.id)));
  return out;
}

function sidebarStep(delta) {
  const all = visibleSelections();
  if (!all.length) return;
  const now = all.findIndex((s) => (s.kind === 'chat' ? S.isTriage : isSelected(s)));
  const next = all[now < 0 ? (delta > 0 ? 0 : all.length - 1) : Math.min(Math.max(now + delta, 0), all.length - 1)];
  if (next.kind === 'chat') act('openChat', { projectId: next.projectId });
  else if (!isSelected(next)) select(next);
}

function sidebarDelete() {
  const sel = S.selection;
  if (!sel || S.isTriage) return; // the project's own chat stays
  if (sel.kind === 'task') {
    const t = taskOf(sel.id);
    if (t && t.open) askDiscard(t.id);
  } else if (sel.kind === 'incognito') act('endIncognito', sel.token);
  else if (S.info) act('deleteSession', { session: S.info, projectId: sel.projectId });
}

function wireSidebar() {
  const sb = $('sidebar');
  sb.addEventListener('keydown', (e) => {
    if (e.target.closest('input, textarea, select') || e.ctrlKey || e.altKey) return;
    if (e.key === 'ArrowUp' || e.key === 'ArrowDown') sidebarStep(e.key === 'ArrowUp' ? -1 : 1);
    else if (e.key === 'Delete' || e.key === 'Backspace') sidebarDelete();
    else return;
    e.preventDefault();
  });
  wireDrag(sb);
}

// Dragging a conversation onto the picker opens the list, where it can be dropped on a project;
// dragging a project there moves it.
function wireDrag(root) {
  const target = (e) => ui.dragId && e.target.closest('[data-drop]');
  const clear = () => document.querySelectorAll('.drop-target').forEach((n) => n.classList.remove('drop-target'));
  root.addEventListener('dragstart', (e) => {
    const el = e.target.closest('[data-drag]');
    if (!el) return;
    ui.dragId = el.dataset.drag;
    e.dataTransfer.effectAllowed = 'move';
    e.dataTransfer.setData('text/plain', ui.dragId);
  });
  root.addEventListener('dragend', () => {
    ui.dragId = null;
    clear();
    renderSidebar();
  });
  root.addEventListener('dragover', (e) => {
    if (ui.dragId && e.target.closest('.picker-btn') && !$('project-list')) openProjectList();
    const row = target(e);
    if (!row) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = 'move';
    clear();
    row.classList.add('drop-target');
  });
  root.addEventListener('drop', (e) => {
    const row = target(e);
    if (!row) return;
    e.preventDefault();
    const item = ui.dragId;
    ui.dragId = null;
    clear();
    actOrSay('drop', { items: [item], targetId: row.dataset.drop });
    if (item.startsWith('session:')) closeProjectList();
  });
}

// ---------- The list of projects ----------

let projectList = null; // { query, index }

function foundProjects() {
  const q = projectList.query.trim().toLowerCase();
  return S.projects.filter((p) => !q || p.name.toLowerCase().includes(q));
}

function openProjectList() {
  if (!S || projectList) return;
  projectList = { query: '', index: Math.max(0, S.projects.findIndex((p) => p.id === activeProject().id)) };
  $('popover-root').innerHTML = `<div id="project-list" class="floating">
    <input type="text" id="project-query" class="text-input" placeholder="Find a project" />
    <div id="project-rows"></div>
    <div class="menu-sep"></div>
    <button type="button" class="add-project-btn" data-do="addProject">${icon('plus', 13)}<span>Add a project folder…</span></button></div>`;
  const field = $('project-query');
  field.addEventListener('input', () => {
    projectList.query = field.value;
    projectList.index = 0;
    renderProjectList();
  });
  $('project-list').addEventListener('mousemove', (e) => {
    const row = e.target.closest('[data-index]');
    if (!row || Number(row.dataset.index) === projectList.index) return;
    projectList.index = Number(row.dataset.index);
    renderProjectList();
  });
  wireDrag($('project-list'));
  renderProjectList();
  field.focus();
}

function closeProjectList() {
  projectList = null;
  $('popover-root').innerHTML = '';
}

function projectListKey(e) {
  const found = foundProjects();
  if (e.key === 'ArrowDown') projectList.index = Math.min(projectList.index + 1, Math.max(found.length - 1, 0));
  else if (e.key === 'ArrowUp') projectList.index = Math.max(projectList.index - 1, 0);
  else if (e.key === 'Enter' && found[projectList.index]) DO.openProject({ id: found[projectList.index].id });
  else return;
  e.preventDefault();
  if (projectList) renderProjectList();
}

function renderProjectList() {
  const current = activeProject().id;
  const rows = foundProjects().map((p, i) => {
    const s = S.states[p.id];
    const general = p.id === GENERAL_ID;
    return `<div class="project-row${i === projectList.index ? ' at' : ''}" role="button" data-do="openProject" data-menu="project" data-id="${esc(p.id)}" data-index="${i}" data-drop="${esc(p.id)}"${
      general ? '' : ` draggable="true" data-drag="project:${esc(p.id)}"`
    }>${projectBadge(p, 28)}<span class="project-text"><span class="project-name${p.id === current ? ' bold' : ''}">${esc(p.name)}</span>
      <span class="project-path">${esc(general ? 'Conversations without a project' : tilde(p.path))}</span></span>
      ${s ? dot(s.state, s.unread) : ''}${p.id === current ? `<span class="secondary">${icon('check', 13)}</span>` : ''}</div>`;
  });
  setHtml($('project-rows'), rows.join('') || '<div class="menu-empty">No project with that name</div>');
}

Object.assign(DO, {
  pickProject: () => (projectList ? closeProjectList() : openProjectList()),
  openProject: ({ id }) => {
    closeProjectList();
    saveDraftFor(activeKey);
    act('openProject', id);
  },
  addProject: () => {
    closeProjectList();
    actOrSay('addProject');
  },
});
