'use strict';
// The projects: tabs across the top, the list of all of them behind ☰, and the picker that searches.
// Mirrors ProjectTabs.swift, AllProjects.swift, ProjectList.swift and ProjectBadge.swift.

const AT_WORK = ['working', 'settingUp'];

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

const placeOf = (p) => (p.id === GENERAL_ID ? 'Conversations without a project' : tilde(p.path));

// Something in it waits for the owner.
function needsOwner(projectId) {
  const s = S.states[projectId];
  return !!s && (s.unread || !AT_WORK.includes(s.state));
}

// ---------- The tabs ----------

let tabDrag = null; // { id, from, slot, x, start, moved, tabs, timer }

function renderTabs() {
  if (!S || tabDrag) return; // new tabs would end the drag
  const now = activeProject().id;
  const tabs = S.projects.map(
    (p, i) => `<div class="tab${p.id === now ? ' active' : ''}" role="button" data-do="openProject" data-menu="project" data-id="${esc(p.id)}" title="${esc(p.name)}\n${esc(placeOf(p))}${i < 9 ? ` · Ctrl+${i + 1}` : ''}">
      ${projectBadge(p, 18)}<span class="tab-name">${esc(p.name)}</span>${needsOwner(p.id) ? '<span class="state-dot blue" title="Needs you"></span>' : ''}</div>`
  );
  setHtml($('all-projects'), icon('menu', 14));
  const drawn = setHtml($('tab-strip'), `${tabs.join('')}<button type="button" class="tab-add" data-do="addProject" title="Add a project folder…" aria-label="Add a project folder">${icon('plus', 13)}</button>`);
  if (!drawn) return;
  const active = $('tab-strip').querySelector('.tab.active');
  if (active) active.scrollIntoView({ block: 'nearest', inline: 'nearest' });
}

// A tab is dragged to another place. General stays the first one.
function startTabDrag(e) {
  const tab = e.target.closest('.tab');
  if (e.button !== 0 || !tab || tab.dataset.id === GENERAL_ID) return;
  const from = S.projects.findIndex((p) => p.id === tab.dataset.id);
  tabDrag = { id: tab.dataset.id, el: tab, from, slot: from, start: e.clientX, x: e.clientX, moved: false };
}

function moveTabDrag(e) {
  const d = tabDrag;
  if (!d) return;
  d.x = e.clientX;
  if (!d.moved) {
    if (Math.abs(d.x - d.start) < 4) return;
    const strip = $('tab-strip');
    const origin = strip.getBoundingClientRect().left - strip.scrollLeft;
    d.nodes = [...strip.querySelectorAll('.tab')];
    d.tabs = d.nodes.map((n) => {
      const r = n.getBoundingClientRect();
      return { left: r.left - origin, width: r.width };
    });
    d.scroll = strip.scrollLeft;
    d.moved = true;
    d.hole = nodeFromHtml('<div class="tab-slot"></div>');
    strip.append(d.hole);
    strip.classList.add('dragging');
    d.el.classList.add('lifted');
    d.timer = setInterval(scrollTabs, 320);
  }
  placeTabs();
}

function placeTabs() {
  const d = tabDrag;
  const own = d.tabs[d.from];
  const shift = d.x - d.start + $('tab-strip').scrollLeft - d.scroll;
  d.slot = Math.max(1, window.BackroomLayout.dropSlot(d.tabs, d.from, own.left + shift + own.width / 2));
  d.el.style.transform = `translateX(${shift}px) scale(1.03)`;
  // The others make room; the hole shows where it lands.
  const order = d.nodes.map((_n, i) => i).filter((i) => i !== d.from);
  order.splice(d.slot, 0, d.from);
  let left = d.tabs[0].left;
  for (const i of order) {
    if (i === d.from) {
      d.hole.style.width = own.width + 'px';
      d.hole.style.left = left + 'px';
    } else d.nodes[i].style.transform = `translateX(${left - d.tabs[i].left}px)`;
    left += d.tabs[i].width + 3;
  }
}

// At an edge the strip goes on.
function scrollTabs() {
  const strip = $('tab-strip');
  const r = strip.getBoundingClientRect();
  const step = tabDrag.x < r.left + 44 ? -1 : tabDrag.x > r.right - 44 ? 1 : 0;
  if (!step) return;
  strip.scrollBy({ left: step * 120 });
  placeTabs();
}

function endTabDrag(cancel) {
  const d = tabDrag;
  if (!d) return;
  clearInterval(d.timer);
  if (!d.moved) {
    tabDrag = null;
    return;
  }
  const finish = () => {
    tabDrag = null;
    $('tab-strip').classList.remove('dragging');
    $('tab-strip').shownHtml = null; // drawn again without what the drag left
    renderTabs();
  };
  if (cancel || d.slot === d.from) {
    finish();
    return;
  }
  // It settles in its place first.
  d.el.classList.add('settling');
  d.el.style.transform = `translateX(${parseFloat(d.hole.style.left) - d.tabs[d.from].left}px)`;
  // The store counts without General, which is always the first tab.
  act('moveProject', { id: d.id, slot: (d.slot > d.from ? d.slot + 1 : d.slot) - 1 });
  setTimeout(finish, 160);
}

// A click that ends a drag does not open the project.
function swallowClick(e) {
  if (!tabDrag || !tabDrag.moved) return;
  e.stopPropagation();
  e.preventDefault();
}

// ---------- All projects ----------

function projectRows(list, at, size) {
  const now = activeProject().id;
  return list
    .map((p, i) => {
      const s = S.states[p.id];
      return `<div class="project-row${i === at ? ' at' : ''}" role="button" data-do="openProject" data-menu="project" data-id="${esc(p.id)}" data-index="${i}" data-drop="${esc(p.id)}"${
        p.id === GENERAL_ID ? '' : ` draggable="true" data-drag="project:${esc(p.id)}"`
      }>${projectBadge(p, size)}<span class="project-text"><span class="project-name">${esc(p.name)}</span><span class="project-path">${esc(placeOf(p))}</span></span>
        ${s ? dot(s.state, s.unread) : ''}${p.id === now ? `<span class="accent">${icon('check', 13)}</span>` : ''}</div>`;
    })
    .join('');
}

const ADD_PROJECT = () => `<div class="menu-sep"></div><button type="button" class="add-project-btn" data-do="addProject">${icon('plus', 13)}<span>Add a project folder…</span></button>`;

DO.allProjects = (_d, el) => openPopover('projects', el, { width: 300, draw: () => `<div class="project-rows">${projectRows(S.projects, -1, 22)}</div>${ADD_PROJECT()}` });

// ---------- The picker ----------

let picker = { query: '', index: 0 };

function foundProjects() {
  const q = picker.query.trim().toLowerCase();
  return S.projects.filter((p) => !q || p.name.toLowerCase().includes(q));
}

function openPicker() {
  if (!S) return;
  closePopover();
  picker = { query: '', index: Math.max(0, S.projects.findIndex((p) => p.id === activeProject().id)) };
  openModal({ type: 'projects' });
}

function pickerHtml() {
  return `<div class="modal picker"><input type="text" id="project-query" class="text-input" placeholder="Find a project" /><div id="project-rows" class="project-rows"></div>${ADD_PROJECT()}</div>`;
}

function renderPicker() {
  if ($('project-rows')) setHtml($('project-rows'), projectRows(foundProjects(), picker.index, 28) || '<div class="menu-empty">No project with that name</div>');
}

function pickerKey(e) {
  const found = foundProjects();
  if (e.key === 'ArrowDown') picker.index = Math.min(picker.index + 1, Math.max(found.length - 1, 0));
  else if (e.key === 'ArrowUp') picker.index = Math.max(picker.index - 1, 0);
  else if (e.key === 'Enter' && found[picker.index]) DO.openProject({ id: found[picker.index].id });
  else return;
  e.preventDefault();
  renderPicker();
}

Object.assign(DO, {
  openProject: ({ id }) => {
    closePopover();
    if (ui.modal && ui.modal.type === 'projects') closeModal();
    if (id === GENERAL_ID) act('openGeneral');
    else act('openProject', id);
  },
  addProject: () => {
    closePopover();
    if (ui.modal && ui.modal.type === 'projects') closeModal();
    actOrSay('addProject');
  },
});

MENU.project = ({ id }) => {
  const p = S.projects.find((x) => x.id === id);
  const items = [
    { label: id === GENERAL_ID ? 'New Session' : 'New Separate Chat', onClick: () => act('newTask', id) },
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
};

// ---------- Dropping on a project ----------

// A conversation dragged onto a tab or a row moves there; a project dragged in the list changes places.
function wireDrops() {
  const target = (e) => ui.dragId && e.target.closest('[data-drop], .tab');
  const clear = () => document.querySelectorAll('.drop-target').forEach((n) => n.classList.remove('drop-target'));
  document.addEventListener('dragstart', (e) => {
    const el = e.target.closest && e.target.closest('[data-drag]');
    if (!el) return;
    ui.dragId = el.dataset.drag;
    e.dataTransfer.effectAllowed = 'move';
    e.dataTransfer.setData('text/plain', ui.dragId);
  });
  document.addEventListener('dragend', () => {
    ui.dragId = null;
    clear();
    if (S) renderThreads();
  });
  document.addEventListener('dragover', (e) => {
    const row = target(e);
    if (!row) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = 'move';
    clear();
    row.classList.add('drop-target');
  });
  document.addEventListener('drop', (e) => {
    const row = target(e);
    if (!row) return;
    e.preventDefault();
    const item = ui.dragId;
    ui.dragId = null;
    clear();
    actOrSay('drop', { items: [item], targetId: row.dataset.drop || row.dataset.id });
  });
}

function wireProjects() {
  const strip = $('tab-strip');
  strip.addEventListener('mousedown', startTabDrag);
  strip.addEventListener('click', swallowClick, true);
  window.addEventListener('mousemove', moveTabDrag);
  window.addEventListener('mouseup', () => setTimeout(() => endTabDrag(false)));
  window.addEventListener('blur', () => endTabDrag(true));
  // The wheel moves the tabs sideways.
  strip.addEventListener('wheel', (e) => {
    if (!e.deltaY || strip.scrollWidth <= strip.clientWidth) return;
    strip.scrollLeft += e.deltaY;
    e.preventDefault();
  }, { passive: false });
  const root = $('modal-root');
  root.addEventListener('input', (e) => {
    if (e.target.id !== 'project-query') return;
    picker = { query: e.target.value, index: 0 };
    renderPicker();
  });
  root.addEventListener('keydown', (e) => e.target.id === 'project-query' && pickerKey(e));
  root.addEventListener('mousemove', (e) => {
    const row = e.target.closest('#project-rows [data-index]');
    if (!row || Number(row.dataset.index) === picker.index) return;
    picker.index = Number(row.dataset.index);
    renderPicker();
  });
  wireDrops();
}
