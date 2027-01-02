'use strict';
// A project's own page in the panel: how it is set up, what every agent is told, and how far it is.
// Mirrors ProjectPage.swift, DraftCard.swift and ProgressSection.swift.

const { rulesOf, setupDiff } = window.BackroomSetup;

const SETUP_FIELDS = [
  ['summary', 'About', 'What this project is', false],
  ['check', 'Check command', 'Runs after a change, e.g. npm test', true],
  ['setupCommand', 'Setup command', 'Prepares a new task, e.g. npm ci', true],
  ['baseBranch', 'Base branch', 'Where tasks start; the checked-out branch when empty', true],
];
const FIELD_NAME = Object.fromEntries(SETUP_FIELDS.map(([k, name]) => [k, name]));

// What is open and being written on the page of one project.
let page = { projectId: null };
const freshPage = (projectId) => ({ projectId, field: null, text: '', setupOpen: false, notes: null, allRules: false, open: new Set() });
let progressTimer = null;
let progressText = null; // { projectId, text } not saved yet

const editSetup = (change) => act('editSetup', { projectId: activeProject().id, change });

function roleTag(role) {
  const kind = /review|check/.test(role) ? 'purple' : /test/.test(role) ? 'green' : /design|ui/.test(role) ? 'pink' : role === 'coder' ? 'blue' : 'teal';
  return `<span class="role-tag ${kind}">${esc(roleName(role))}</span>`;
}

const pageButton = (name, label, primary, data = '') => `<button type="button" class="${primary ? 'primary-btn' : 'plain-btn bordered'}" data-do="${name}" ${data}>${label}</button>`;
const foldButton = (id, label) => `<button type="button" class="plain-btn fold-btn" data-do="pageFold" data-id="${esc(id)}">${icon(page.open.has(id) ? 'chevronDown' : 'chevronRight', 11)}<span>${label}</span></button>`;

// ---------- A suggested setup ----------

const toolsText = (r) => (r.tools && r.tools.length ? [].concat(r.tools).join(', ') : 'all');

function diffBox(title, tag, body) {
  return `<div class="draft-box"><div class="draft-name">${title}${tag ? `<span class="tag">${tag}</span>` : ''}</div>${body}</div>`;
}

function roleDiffHtml({ role, before }) {
  const same = before && toolsText(before) === toolsText(role);
  const id = 'role-' + role.name;
  return diffBox(
    roleTag(role.name),
    before ? 'Changed' : 'New',
    `<div>${esc(role.description)}</div>${role.tools && role.tools.length ? `<div class="secondary small">Tools: ${esc(toolsText(role))}</div>` : ''}${before && !same ? `<div class="secondary small">Tools before: ${esc(toolsText(before))}</div>` : ''}
     ${before && before.description !== role.description ? `<div class="secondary small">Was: ${esc(before.description)}</div>` : ''}
     ${foldButton(id, 'Prompt')}${page.open.has(id) ? `<div class="secondary small pre">${esc(role.prompt)}</div>${before && before.prompt !== role.prompt ? `<div class="draft-name">Prompt before</div><div class="secondary small pre">${esc(before.prompt)}</div>` : ''}` : ''}`
  );
}

function draftChanges(now, team) {
  const d = setupDiff(now, team);
  if (d.none) return '<div class="secondary">No changes from the setup in use.</div>';
  const fields = d.fields
    .map((f) => diffBox(FIELD_NAME[f.key], 'Changed', `<div class="${f.key === 'summary' ? '' : 'mono'} draft-text">${f.new ? esc(f.new) : 'Not set'}</div>${f.old ? `<div class="secondary small">was ${esc(f.old)}</div>` : ''}`))
    .join('');
  const rules = [...d.added.map((r) => `<div class="rule-added"><span>+</span><span>${esc(r)}</span></div>`), ...d.removed.map((r) => `<div class="rule-removed"><span>−</span><span>${esc(r)}</span></div>`)].join('');
  const same = [...d.same.fields.map((k) => FIELD_NAME[k]), ...(d.same.rules ? [count(d.same.rules, 'rule')] : []), ...d.same.roles.map(roleName)];
  return `<div class="secondary small">Only what differs from the setup in use.</div>${fields}${rules ? diffBox('Every agent knows', 'Changed', rules) : ''}${d.roles.map(roleDiffHtml).join('')}
    ${d.gone.length ? diffBox('Roles removed', '', `<div class="rule-removed"><span>−</span><span>${esc(d.gone.map(roleName).join(', '))}</span></div>`) : ''}
    ${same.length ? foldButton('same', `Unchanged (${same.length})`) + (page.open.has('same') ? `<div class="secondary small">${esc(same.join(', '))}</div>` : '') : ''}`;
}

function wholeDraft(team) {
  const field = (title, text, mono) => (text ? `<div class="draft-field"><div class="draft-name">${title}</div><div class="draft-text${mono ? ' mono' : ''}">${esc(text)}</div></div>` : '');
  const rules = rulesOf(team.notes);
  return (
    SETUP_FIELDS.map(([k, name, , mono]) => field(name, team[k], mono)).join('') +
    (rules.length ? `<div class="draft-field"><div class="draft-name">Every agent knows</div>${rulesHtml(rules)}</div>` : '') +
    team.roles.map((role) => roleDiffHtml({ role, before: null })).join('')
  );
}

function draftHtml({ team, error }) {
  const now = { ...S.team.setup, roles: S.team.setup.roles || [] };
  const body = !team ? `<div class="secondary small pre">${esc(error || '')}</div>` : window.BackroomSetup.isEmpty(now) ? wholeDraft(team) : draftChanges(now, team);
  const buttons = team ? pageButton('acceptDraft', 'Use this setup', true) + pageButton('openChat', 'Change it with Triage') : pageButton('rewriteDraft', 'Have it written again', true);
  return `<section class="page-card"><div class="bold">${team ? 'Suggested setup' : 'The suggested setup cannot be read'}</div>${body}<div class="page-buttons">${buttons}${pageButton('dropDraft', 'Dismiss')}</div></section>`;
}

// ---------- The setup in use ----------

function codeLine(key, value) {
  const open = page.open.has('code-' + key);
  // One line: the end of a long command says as much as its beginning.
  const shown = open || value.length < 60 ? value : `${value.slice(0, 34)}…${value.slice(-22)}`;
  return `<span class="code-line${open ? ' open' : ''}"><button type="button" class="mono" data-do="pageFold" data-id="code-${key}" title="${open ? 'Fold the command' : 'Click to show the whole command'}">${esc(shown)}</button>
    <button type="button" class="row-x on" data-do="copySetup" data-field="${key}" title="Copy">${icon('copy', 12)}</button></span>`;
}

function setupRow([key, name, hint, mono], setup) {
  const value = setup[key] || '';
  if (page.field === key) {
    return `<div class="setup-row"><span class="setup-name">${name}</span><textarea id="setup-text" class="text-input${mono ? ' mono' : ''}" rows="1" placeholder="${esc(hint)}"></textarea>${pageButton('saveSetup', 'Save')}</div>`;
  }
  const shown = !value ? `<span class="secondary">${esc(hint)}</span>` : mono ? codeLine(key, value) : `<span>${esc(value)}</span>`;
  return `<div class="setup-row"><span class="setup-name">${name}</span><span class="setup-value">${shown}</span><button type="button" class="link-btn" data-do="editField" data-field="${key}" aria-label="Edit ${name}">Edit</button></div>`;
}

function setupHtml(setup) {
  const open = page.setupOpen || !!page.field;
  return `<section><button type="button" class="section-head" data-do="toggleSetup" title="${page.field ? 'Finish editing to fold the setup' : ''}" ${page.field ? 'disabled' : ''}><h2>Setup</h2>${icon(open ? 'chevronDown' : 'chevronRight', 12)}${open ? '' : `<span class="secondary ellipsis">${esc(setup.summary || '')}</span>`}</button>
    ${open ? SETUP_FIELDS.map((f) => setupRow(f, setup)).join('') : ''}</section>`;
}

const rulesHtml = (rules) => `<ul class="rules">${rules.map((r) => `<li>${esc(r)}</li>`).join('')}</ul>`;

function notesHtml(setup) {
  const rules = rulesOf(setup.notes);
  let body;
  if (page.notes !== null) {
    body = `<textarea id="notes-text" class="text-input" rows="6"></textarea><div class="page-buttons">${pageButton('saveNotes', 'Save', true, `id="notes-save" ${page.notes === (setup.notes || '') ? 'disabled' : ''}`)}${pageButton('resetNotes', 'Cancel')}</div>`;
  } else if (!rules.length) body = '<div class="secondary">No notes yet.</div>';
  else {
    body = rulesHtml(page.allRules ? rules : rules.slice(0, 3));
    if (rules.length > 3) body += `<button type="button" class="link-btn" data-do="allRules">${page.allRules ? 'Show fewer' : `Show all (${rules.length})`}</button>`;
  }
  return `<section><div class="section-head"><h2>Every agent knows</h2><span class="spacer"></span>${page.notes === null ? '<button type="button" class="link-btn" data-do="editNotes">Edit</button>' : ''}</div>
    <div class="secondary small">Every agent in this project is told this. You can also say it to Triage.</div>${body}</section>`;
}

// ---------- Progress ----------

// What was done, newest first: the closed threads, and what is known of earlier ones.
function finishedHtml(p) {
  const closed = tasksIn(p.id, false);
  const said = new Map(S.progress.entries.map((e) => [e.taskID, e]));
  const rows = [
    ...closed.map((t) => ({ date: t.closedAt || 0, id: t.id, title: t.title, role: t.agentRole, state: t.state, label: t.label, what: (said.get(t.id) || {}).what || t.lastWords })),
    ...S.progress.entries.filter((e) => !taskOf(e.taskID)).map((e) => ({ date: e.date, title: e.title, role: e.role, state: 'done', label: 'Done', what: e.what })),
  ].sort((a, b) => b.date - a.date);
  if (!rows.length) return '';
  const all = page.open.has('finished');
  const html = (all ? rows : rows.slice(0, 8)).map(
    (r) => `<div class="progress-row"${r.id ? ` role="button" data-do="openTask" data-id="${esc(r.id)}" title="Open this thread"` : ''}>${dot(r.state, true, r.label)}<div class="thread-text"><div class="plan-line"><span class="thread-title">${esc(r.title)}</span>${roleTag(r.role || 'coder')}<span class="spacer"></span><span class="secondary small">${esc(r.label)}</span></div>
      ${r.what ? `<div class="progress-what">${esc(r.what)}</div>` : ''}</div></div>`
  );
  if (rows.length > 8 && !all) html.push(`<button type="button" class="link-btn" data-do="pageFold" data-id="finished">Show all (${rows.length})</button>`);
  return `<div class="draft-name">Finished</div>${html.join('')}`;
}

function laneHtml(name, tasks) {
  if (!tasks.length) return '';
  return `<div class="draft-name">${name} · ${tasks.length}</div>${tasks
    .map((t) => `<div class="progress-row" role="button" data-do="openTask" data-id="${esc(t.id)}" title="Open this thread">${dot(t.state, true, t.label)}<div class="thread-text"><div class="plan-line"><span class="thread-title">${esc(t.title)}</span>${roleTag(t.role)}<span class="spacer"></span><span class="secondary small">${esc(t.label)}</span></div>${t.line ? `<div class="progress-what">${esc(t.line)}</div>` : ''}</div></div>`)
    .join('')}`;
}

function progressHtml(p) {
  const g = taskGroups(p.id);
  const lanes = laneHtml('Needs you', g.needsYou) + laneHtml('Working', g.working) + laneHtml('Next', g.next) + finishedHtml(p);
  return `<section id="progress">${lanes ? `<div class="page-card plain">${lanes}</div>` : '<div class="page-card plain secondary">Open and finished tasks and what each did show up here.</div>'}</section>`;
}

const PROGRESS_NOTES = `<section><h2>Progress</h2><div class="page-card plain"><div class="draft-name">Notes</div><textarea id="progress-text" class="text-input" rows="3" placeholder="What you are working on, what is next…"></textarea></div></section>`;

function rolesHtml(roles) {
  const rows = roles.map(
    (r) => `<div class="role-row">${roleTag(r.name)}<span class="secondary small">${esc(r.description)}</span><span class="spacer"></span>${r.own ? '' : `<button type="button" class="link-btn" data-do="removeRole" data-name="${esc(r.name)}">Remove</button>`}</div>`
  );
  return `<section>${foldButton('roles', `Who Triage can give work to, besides the coder (${roles.length})`)}${page.open.has('roles') ? rows.join('') : ''}</section>`;
}

// ---------- The page ----------

function projectEntries(p) {
  const { draft, setup, roles } = S.team;
  const entries = [{ key: 'title', html: `<h1>${esc(p.name)}</h1>` }];
  if (draft) entries.push({ key: 'draft', html: draftHtml(draft) });
  entries.push({ key: 'setup', html: setupHtml(setup) }, { key: 'notes', html: notesHtml(setup) }, { key: 'progress-notes', html: PROGRESS_NOTES }, { key: 'progress', html: progressHtml(p) });
  if (roles.length) entries.push({ key: 'roles', html: rolesHtml(roles) });
  return entries;
}

function saveProgressNow() {
  clearTimeout(progressTimer);
  if (!progressText) return;
  act('saveProgressNotes', { projectId: progressText.projectId, notes: progressText.text });
  progressText = null;
}

// What is being typed stays when the rest of the page changes.
function syncField(id, text) {
  const field = $(id);
  if (!field) return;
  if (field.value !== text) field.value = text;
  fitField(field);
}

function fitField(field) {
  field.style.height = 'auto';
  field.style.height = Math.min(field.scrollHeight + 2, 300) + 'px';
}

function renderPage() {
  const p = activeProject();
  const shown = S.selection && S.selection.kind === 'home' && !!S.team;
  $('page').classList.toggle('hidden', !shown);
  if (!shown || page.projectId !== p.id) {
    saveProgressNow();
    if (page.projectId) page = freshPage(shown ? p.id : null);
  }
  if (!shown) return;
  if (!page.projectId) {
    page = freshPage(p.id);
    $('page').scrollTop = 0;
  }
  ui.pageBlocks = patchBlocks($('page-inner'), projectEntries(p), ui.pageBlocks, false);
  syncField('setup-text', page.text);
  syncField('notes-text', page.notes || '');
  syncField('progress-text', progressText ? progressText.text : S.progress.notes);
}

function saveSetupField() {
  const { field, text } = page;
  page.field = null;
  editSetup({ [field]: text.trim() });
  renderPage();
}

Object.assign(DO, {
  pageFold: ({ id }) => {
    if (!page.open.delete(id)) page.open.add(id);
    renderPage();
  },
  toggleSetup: () => {
    page.setupOpen = !page.setupOpen;
    renderPage();
  },
  copySetup: ({ field }, el) => {
    api.copyText(S.team.setup[field]);
    el.innerHTML = icon('check', 12);
    setTimeout(() => (el.innerHTML = icon('copy', 12)), 1500);
  },
  editField: ({ field }) => {
    Object.assign(page, { field, text: S.team.setup[field] || '' });
    renderPage();
    $('setup-text').focus();
  },
  saveSetup: saveSetupField,
  allRules: () => {
    page.allRules = !page.allRules;
    renderPage();
  },
  editNotes: () => {
    page.notes = S.team.setup.notes || '';
    renderPage();
    $('notes-text').focus();
  },
  saveNotes: () => {
    const notes = page.notes.trim();
    page.notes = null;
    editSetup({ notes });
    renderPage();
  },
  resetNotes: () => {
    page.notes = null;
    renderPage();
  },
  acceptDraft: () => act('acceptDraft', activeProject().id),
  dropDraft: () => act('dropDraft', activeProject().id),
  rewriteDraft: () =>
    act('openChat', {
      projectId: activeProject().id,
      message: `Backroom could not read the setup you wrote. Write the whole file again. The error: ${S.team.draft.error || ''}`,
    }),
  removeRole: ({ name }) => act('removeRole', { projectId: activeProject().id, name }),
});

function wirePage() {
  const box = $('page');
  box.addEventListener('input', (e) => {
    const { id, value } = e.target;
    fitField(e.target);
    if (id === 'setup-text') page.text = value;
    else if (id === 'notes-text') {
      page.notes = value;
      $('notes-save').disabled = value === (S.team.setup.notes || '');
    } else if (id === 'progress-text') {
      progressText = { projectId: page.projectId, text: value };
      clearTimeout(progressTimer);
      progressTimer = setTimeout(saveProgressNow, 600);
    }
  });
  box.addEventListener('focusout', (e) => e.target.id === 'progress-text' && saveProgressNow());
  box.addEventListener('keydown', (e) => {
    if (e.target.id !== 'setup-text' || e.isComposing) return;
    if (e.key === 'Enter' && !e.shiftKey) saveSetupField();
    else if (e.key === 'Escape') {
      page.field = null;
      renderPage();
    } else return;
    e.preventDefault();
    e.stopPropagation();
  });
}
