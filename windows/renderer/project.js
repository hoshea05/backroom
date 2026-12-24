'use strict';
// What fills the window instead of a conversation: a project's own page (how it is set up, what
// every agent is told, what was done), or what is in the way of a task. Mirrors ProjectPage.swift.

const SETUP_FIELDS = [
  ['summary', 'About', 'What this project is', false],
  ['check', 'Check command', 'Runs after a change, e.g. npm test', true],
  ['setupCommand', 'Setup command', 'Prepares a new task, e.g. npm ci', true],
  ['baseBranch', 'Base branch', 'Where tasks start; the checked-out branch when empty', true],
];

// What is being written on the page: { projectId, field, text, notes (null = as saved), saved }.
let editing = { projectId: null };

function editSetup(change) {
  return act('editSetup', { projectId: activeProject().id, change });
}

function roleTag(role) {
  const kind = /review|check/.test(role) ? 'purple' : /test/.test(role) ? 'green' : /design|ui/.test(role) ? 'pink' : role === 'coder' ? 'blue' : 'teal';
  return `<span class="role-tag ${kind}">${esc(roleName(role))}</span>`;
}

function draftHtml(draft) {
  const team = draft.team;
  const field = (title, text, mono = false) =>
    text ? `<div class="draft-field"><div class="draft-name">${title}</div><div class="draft-text${mono ? ' mono' : ''}">${esc(text)}</div></div>` : '';
  const b = (name, label, primary) => `<button type="button" class="${primary ? 'primary-btn' : 'plain-btn bordered'}" data-do="${name}">${label}</button>`;
  const roles = (team ? team.roles : [])
    .map((r) => `<details class="draft-role"><summary>${roleTag(r.name)}<span class="small">${esc(r.description)}</span></summary><div class="secondary small pre">${esc(r.prompt)}</div></details>`)
    .join('');
  const body = team
    ? field('Project', team.summary) +
      field('Every agent knows', team.notes) +
      field('Check', team.check, true) +
      field('Setup command, run in each new task', team.setupCommand, true) +
      field('New tasks start from', team.baseBranch) +
      roles
    : `<div class="secondary small pre">${esc(draft.error || '')}</div>`;
  const buttons = team ? b('acceptDraft', 'Use this setup', true) + b('openChat', 'Change it in the chat') : b('rewriteDraft', 'Have it written again', true);
  return `<section class="page-card"><div class="bold">${team ? 'Suggested setup' : 'The suggested setup cannot be read'}</div>${body}<div class="page-buttons">${buttons}${b('dropDraft', 'Dismiss')}</div></section>`;
}

function setupHtml(setup) {
  const rows = SETUP_FIELDS.map(([key, name, hint, mono]) => {
    const value = setup[key] || '';
    if (editing.field === key) {
      return `<div class="setup-row"><span class="setup-name">${name}</span><textarea id="setup-text" class="text-input${mono ? ' mono' : ''}" rows="1" placeholder="${esc(hint)}"></textarea>
        <button type="button" class="plain-btn bordered" data-do="saveSetup">Save</button></div>`;
    }
    return `<div class="setup-row"><span class="setup-name">${name}</span><span class="setup-value${value ? (mono ? ' mono' : '') : ' tertiary'}">${esc(value || hint)}</span>
      <button type="button" class="link-btn" data-do="editField" data-field="${key}" aria-label="Edit ${name}">Edit</button></div>`;
  });
  return `<section><h2>Setup</h2>${rows.join('')}</section>`;
}

const NOTES_HTML = `<section><h2>Notes</h2><div class="secondary small">Every agent in this project is told this. You can also say it in the chat.</div>
  <textarea id="notes-text" class="text-input" rows="4"></textarea>
  <div id="notes-buttons" class="page-buttons hidden"><button type="button" class="primary-btn" data-do="saveNotes">Save</button><button type="button" class="plain-btn bordered" data-do="resetNotes">Cancel</button></div></section>`;

function progressHtml(projectId) {
  const open = tasksIn(projectId, true);
  const closed = tasksIn(projectId, false);
  const shown = ui.showAllClosed.has(projectId) ? closed : closed.slice(0, 10);
  const day = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric' });
  const rows = [...open, ...shown].map(
    (t) => `<div class="progress-row" data-do="openTask" data-menu="task" data-id="${esc(t.id)}">${dot(t.state, true, t.label)}
      <div class="progress-text"><div class="ellipsis">${esc(t.title)}</div><div class="secondary small progress-words">${esc(t.lastWords || t.request)}</div></div>
      <div class="progress-side"><div>${esc(t.label)}</div><div>${esc(day.format(t.closedAt || t.createdAt))}</div></div></div>`
  );
  const more = closed.length > shown.length ? `<button type="button" class="link-btn" data-do="toggleClosed">Show all (${closed.length})</button>` : '';
  return `<section><h2>Progress</h2>${rows.join('') || '<div class="secondary">Nothing yet. Say in the chat what you want done.</div>'}${more}</section>`;
}

function rolesHtml(roles) {
  const rows = roles.map(
    (r) =>
      `<div class="role-row">${roleTag(r.name)}<span class="secondary small">${esc(r.description)}</span><span class="spacer"></span>${r.own ? '' : `<button type="button" class="link-btn" data-do="removeRole" data-name="${esc(r.name)}">Remove</button>`}</div>`
  );
  const open = ui.openRows.has('roles');
  return `<section><button type="button" class="plain-btn fold-btn" data-do="toggleRoles">${icon(open ? 'chevronDown' : 'chevronRight', 11)}<span>Specialists the chat can call in (${roles.length})</span></button>${open ? rows.join('') : ''}</section>`;
}

function projectEntries(p) {
  const { draft, setup, roles } = S.team;
  const entries = [{ key: 'title', html: `<h1>${esc(p.name)}</h1>` }];
  if (draft) entries.push({ key: 'draft', html: draftHtml(draft) });
  entries.push({ key: 'setup', html: setupHtml(setup) }, { key: 'notes', html: NOTES_HTML }, { key: 'progress', html: progressHtml(p.id) });
  if (roles.length) entries.push({ key: 'roles', html: rolesHtml(roles) });
  return entries;
}

// The notes can change while the page is open; what is being typed stays.
function syncNotes(setup) {
  const field = $('notes-text');
  if (!field) return;
  const saved = setup.notes || '';
  if (editing.saved === undefined || field.value === editing.saved) field.value = saved;
  editing.saved = saved;
  notesChanged();
}

function notesChanged() {
  const field = $('notes-text');
  $('notes-buttons').classList.toggle('hidden', field.value === editing.saved);
  field.style.height = 'auto';
  field.style.height = Math.min(Math.max(field.scrollHeight + 2, 90), 260) + 'px';
}

// The page for what is selected; false when a conversation is shown.
function renderPage() {
  const page = $('page');
  const sel = S.selection;
  const t = shownTask();
  const p = activeProject();
  let entries = null;
  if (!sel) entries = [{ key: 'none', html: messageHtml({ title: 'Start a task', detail: 'Pick a project or General on the left.' }) }];
  else if (t && taskMessage(t)) entries = [{ key: 'message-' + t.id, html: messageHtml(taskMessage(t)) }];
  else if (sel.kind === 'home' && S.team) entries = projectEntries(p);
  if (!entries || sel.kind !== 'home' || editing.projectId !== p.id) editing = { projectId: p.id };
  page.classList.toggle('hidden', !entries);
  if (ui.pageKey !== S.selectionKey) {
    page.scrollTop = 0;
    $('page-inner').replaceChildren();
    ui.pageBlocks = new Map();
    ui.pageKey = S.selectionKey;
  }
  ui.pageBlocks = patchBlocks($('page-inner'), entries || [], ui.pageBlocks, false);
  if (!entries) return false;
  for (const log of page.querySelectorAll('.page-log')) log.scrollTop = log.scrollHeight;
  if (sel && sel.kind === 'home') {
    syncNotes(S.team.setup);
    const field = $('setup-text');
    if (field && field.value !== editing.text) field.value = editing.text;
  }
  return true;
}

function saveSetupField() {
  const { field, text } = editing;
  editing.field = null;
  editSetup({ [field]: text.trim() });
  renderPage();
}

Object.assign(DO, {
  editField: ({ field }) => {
    Object.assign(editing, { field, text: S.team.setup[field] || '' });
    renderPage();
    $('setup-text').focus();
  },
  saveSetup: saveSetupField,
  saveNotes: () => {
    const notes = $('notes-text').value;
    editing.saved = notes;
    notesChanged();
    editSetup({ notes: notes.trim() });
  },
  resetNotes: () => {
    $('notes-text').value = editing.saved;
    notesChanged();
  },
  acceptDraft: () => act('acceptDraft', activeProject().id),
  dropDraft: () => act('dropDraft', activeProject().id),
  rewriteDraft: () =>
    act('openChat', {
      projectId: activeProject().id,
      message: `Backroom could not read the setup you wrote. Write the whole file again. The error: ${S.team.draft.error || ''}`,
    }),
  removeRole: ({ name }) => act('removeRole', { projectId: activeProject().id, name }),
  toggleRoles: () => {
    if (!ui.openRows.delete('roles')) ui.openRows.add('roles');
    renderPage();
  },
  toggleClosed: () => {
    ui.showAllClosed.add(activeProject().id);
    renderPage();
  },
});

function wirePage() {
  const page = $('page');
  page.addEventListener('input', (e) => {
    if (e.target.id === 'notes-text') notesChanged();
    if (e.target.id === 'setup-text') editing.text = e.target.value;
  });
  page.addEventListener('keydown', (e) => {
    if (e.target.id !== 'setup-text' || e.isComposing) return;
    if (e.key === 'Enter' && !e.shiftKey) saveSetupField();
    else if (e.key === 'Escape') {
      editing.field = null;
      renderPage();
    } else return;
    e.preventDefault();
    e.stopPropagation();
  });
}
