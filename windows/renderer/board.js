'use strict';
// A project's board: every task and everything that is still to do. The timeline is only there when
// there are dates, and dates come from the owner alone. Mirrors BoardView.swift.

const { Day, SPANS, COLUMNS, timeRange, boardRows, isLate } = window.BackroomBoard;

const shortDay = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric' });
const dayText = (day) => shortDay.format(Day.date(day));
const daysText = ({ start, due }) => (start && start !== due ? `${dayText(start)} – ${dayText(due)}` : dayText(due));
const saidText = (item) => (item.said ? `You said: “${item.said}”` : 'Set by you');

function rowsOfBoard(projectId) {
  return boardRows(S.board, [...tasksIn(projectId, true), ...tasksIn(projectId, false)]);
}
const boardRow = (id) => rowsOfBoard(activeProject().id).find((r) => r.id === id);

// ---------- Drawing ----------

// One line on what it is, or how far it got.
function rowDetail(row) {
  const { task: t, item } = row;
  if (!t) return item.note || '';
  if (t.state === 'needsYou') return 'It has a question for you.';
  const part = t.plan && t.plan.parts.length > 1 && t.plan.parts[t.plan.current];
  return row.column === 'working' && part ? `Part ${t.plan.current + 1} of ${t.plan.parts.length}: ${part.title}` : taskWords(t);
}

function boardRowHtml(row) {
  const { task: t, item } = row;
  const mark = t ? dot(t.state, true, t.label) : `<span class="board-mark">${icon(row.column === 'done' ? 'check' : 'circle', 10)}</span>`;
  const detail = rowDetail(row);
  const date =
    item && item.due
      ? `<button type="button" class="board-date${isLate(row) ? ' late' : ''}" data-do="editDates" data-id="${esc(row.id)}" title="${esc(saidText(item))}">${esc((item.start && item.start !== item.due ? '' : 'Due ') + daysText(item))}</button>`
      : row.column === 'done'
        ? ''
        : `<button type="button" class="board-date none" data-do="editDates" data-id="${esc(row.id)}" title="Set dates" aria-label="Set dates for ${esc(row.title)}">${icon('calendar', 13)}</button>`;
  const side = t ? `<div class="progress-side"><div>${esc(t.label)}</div><div>${esc(shortDay.format(t.closedAt || t.createdAt))}</div></div>` : '';
  return `<div class="progress-row${t ? '' : ' still'}" ${t ? 'data-do="openTask"' : ''} data-menu="boardRow" data-id="${esc(row.id)}">${mark}
    <div class="progress-text"><div class="ellipsis">${esc(row.title)}</div>${detail ? `<div class="secondary small progress-words">${esc(detail)}</div>` : ''}</div>
    ${t && t.agentRole !== 'coder' ? roleTag(t.agentRole) : ''}${date}${side}</div>`;
}

const boardHeading = (column, count) => `<h2>${COLUMNS[column]}${count ? `<span class="board-count">${count}</span>` : ''}</h2>`;

function boardEntries(projectId) {
  const rows = rowsOfBoard(projectId);
  const of = (column) => rows.filter((r) => r.column === column);
  const busy = S.chatState === 'working';
  const entries = [
    {
      key: 'board-title',
      html: `<div class="board-title"><div><h1>Board</h1><div class="secondary small">Triage keeps this list from the work and from what you say.</div></div><span class="spacer"></span>
        ${busy ? `${spin(true)}<span class="secondary small">Triage is at work</span>` : ''}
        <button type="button" class="plain-btn bordered" data-do="refreshBoard" title="Triage compares the list with your conversation, the tasks and the project's files. Costs one message." ${busy ? 'disabled' : ''}>Bring up to date</button>
        <button type="button" class="plain-btn bordered" data-do="openWeek" title="A draft of this week on one page, from the tasks and git">Weekly Report</button></div>`,
    },
  ];
  if (rows.some((r) => r.item && r.item.due)) entries.push({ key: 'timeline', html: timelineHtml(rows) });
  if (!rows.length) entries.push({ key: 'board-empty', html: '<div class="secondary">Nothing here yet. Tell Triage what you want done, or add something for later.</div>' });
  for (const column of ['needsYou', 'working', 'next']) {
    const list = of(column);
    // The one that starts first on top.
    if (column === 'next') list.reverse();
    if (list.length) entries.push({ key: 'board-' + column, html: `<section>${boardHeading(column, list.length)}${list.map(boardRowHtml).join('')}</section>` });
  }
  const later = of('later');
  entries.push({ key: 'board-later', html: `<section>${boardHeading('later', later.length)}${later.map(boardRowHtml).join('')}</section>` });
  // By itself, so that a change to the list leaves alone what is being typed.
  entries.push({ key: 'board-add', html: `<div class="board-add"><span class="board-mark">${icon('plus', 11)}</span><input type="text" id="board-new" placeholder="Add something for later" aria-label="Add something for later" /></div>` });
  const time = (r) => (r.task ? r.task.closedAt || r.task.createdAt : r.item.doneAt);
  const done = of('done').sort((a, b) => time(b) - time(a));
  if (done.length) {
    const shown = ui.showAllClosed.has(projectId) ? done : done.slice(0, 10);
    const more = done.length > shown.length ? `<button type="button" class="link-btn" data-do="toggleClosed">Show all (${done.length})</button>` : '';
    entries.push({ key: 'board-done', html: `<section>${boardHeading('done', done.length)}${shown.map(boardRowHtml).join('')}${more}</section>` });
  }
  return entries;
}

DO.openWeek = () => act('openWeek');

// ---------- The timeline ----------

const BAR_COLOR = { needsYou: 'accent', working: 'accent', next: 'quiet', later: 'quiet', done: 'green' };

// Bars and deadlines on a scale the owner picks.
function timelineHtml(rows) {
  const span = SPANS[S.prefs.timelineSpan] ? S.prefs.timelineSpan : 'fit';
  const dated = rows.filter((r) => r.item && r.item.due).sort((a, b) => a.item.due.localeCompare(b.item.due) || a.title.localeCompare(b.title));
  const { first, last } = timeRange(span, dated.map((r) => r.item));
  const days = Day.between(first, last) + 1;
  const place = (day) => Math.min(Math.max((Day.between(first, day) / days) * 100, 0), 100);
  const shown = dated.filter(({ item }) => item.due >= first && (item.start || item.due) <= last);

  const step = [1, 2, 3, 7, 14, 30, 60, 90, 180, 365].find((n) => days / n <= 6) || days;
  let scale = '';
  for (let n = 0; n < days; n += step) {
    const x = (n / days) * 100;
    if (x < 94) scale += `<span style="left:${x.toFixed(2)}%">${esc(dayText(Day.adding(n, first)))}</span>`;
  }
  const bars = shown.map((row) => {
    const { item } = row;
    const from = place(item.start || item.due);
    const width = place(Day.adding(1, item.due)) - from;
    const when = daysText(item);
    return `<div class="time-row" role="button" tabindex="0" data-do="editDates" data-menu="boardRow" data-id="${esc(row.id)}" title="${esc(`${when}\n${saidText(item)}`)}" aria-label="${esc(`${row.title}, ${when}`)}">
      <span class="time-name">${esc(row.title)}</span><span class="time-track"><span class="time-bar ${isLate(row) ? 'late' : BAR_COLOR[row.column]}" style="left:min(${from.toFixed(2)}%, 100% - 6px);width:${width.toFixed(2)}%"></span></span></div>`;
  });
  const options = Object.entries(SPANS).map(([key, label]) => `<option value="${key}"${key === span ? ' selected' : ''}>${label}</option>`);
  const hidden = dated.length - shown.length;
  return `<section class="timeline"><div class="timeline-head"><h2>Timeline</h2><span class="spacer"></span><select id="timeline-span" aria-label="Days shown">${options.join('')}</select></div>
    <div class="time-rows"><div class="time-over"><div class="time-scale">${scale}</div><span class="time-today" style="left:${place(Day.today()).toFixed(2)}%" title="Today"></span></div>${bars.join('')}</div>
    ${hidden ? `<div class="secondary small">${hidden} outside these days</div>` : ''}</section>`;
}

// ---------- When something starts and has to be done ----------

function datesHtml(m) {
  const { item } = m;
  return `<div class="modal small-modal dates-modal">
    <div class="modal-head"><span class="bold ellipsis">${esc(m.title)}</span><button type="button" class="icon-btn tiny" data-modal="close" aria-label="Close">${icon('x', 15)}</button></div>
    <div class="modal-body">${item.said ? `<div class="secondary small">You said: “${esc(item.said)}”</div>` : ''}
      <label class="date-line"><span>Done by</span><input type="date" id="date-due" class="text-input" value="${esc(item.due || Day.today())}" /></label>
      <label class="date-line"><input type="checkbox" id="date-has-start" ${item.start ? 'checked' : ''} /><span>Starts on a day of its own</span></label>
      <label class="date-line${item.start ? '' : ' hidden'}" id="date-start-line"><span>Starts</span><input type="date" id="date-start" class="text-input" value="${esc(item.start || Day.today())}" /></label></div>
    <div class="modal-footer">${item.due ? '<button type="button" class="plain-btn bordered" data-do="removeDates">Remove dates</button>' : ''}<span class="spacer"></span>
      <button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-do="saveDates">Save</button></div></div>`;
}

const saveDates = (id, start, due) => act('setBoardDates', { projectId: activeProject().id, id, start, due });

Object.assign(DO, {
  openBoard: rowDo((_d, projectId) => select({ kind: 'board', projectId })),
  refreshBoard: () => act('refreshBoard', activeProject().id),
  editDates: ({ id }) => {
    const row = boardRow(id);
    if (row) openModal({ type: 'dates', id, title: row.title, item: row.item || {} });
  },
  saveDates: () => {
    const due = $('date-due').value;
    const start = $('date-has-start').checked ? $('date-start').value : '';
    if (!due) return;
    // A start after the end becomes one day.
    saveDates(ui.modal.id, start > due ? due : start || null, due);
    closeModal();
  },
  removeDates: () => {
    saveDates(ui.modal.id, null, null);
    closeModal();
  },
});

MENU.boardRow = ({ id }) => {
  const row = boardRow(id);
  if (!row) return null;
  const projectId = activeProject().id;
  const { item } = row;
  const items = [];
  if (row.task) items.push({ label: 'Open', onClick: () => openTask(id) });
  else if (row.column === 'done') items.push({ label: 'Not done yet', onClick: () => act('setBoardDone', { projectId, id, done: false }) });
  else {
    items.push({ label: 'Have Triage do it now', onClick: () => act('startItem', { projectId, id }) });
    items.push({ label: 'Mark as done', onClick: () => act('setBoardDone', { projectId, id, done: true }) });
  }
  if (row.column !== 'done') items.push({ label: 'Set dates…', onClick: () => DO.editDates({ id }) });
  if (item && item.due) items.push({ label: 'Remove dates', onClick: () => saveDates(id, null, null) });
  if (!row.task) items.push({ separator: true }, { label: 'Remove', danger: true, onClick: () => act('removeFromBoard', { projectId, id }) });
  return items;
};

function wireBoard() {
  $('page').addEventListener('change', (e) => {
    if (e.target.id === 'timeline-span') act('setPref', { key: 'timelineSpan', value: e.target.value });
  });
  $('page').addEventListener('keydown', (e) => {
    if (e.isComposing) return;
    if (e.target.id === 'board-new' && e.key === 'Enter') {
      act('addToBoard', { projectId: activeProject().id, title: e.target.value });
      e.target.value = '';
    } else if (e.target.matches('.time-row') && (e.key === 'Enter' || e.key === ' ')) DO.editDates(e.target.dataset);
    else return;
    e.preventDefault();
  });
  $('modal-root').addEventListener('change', (e) => {
    if (e.target.id === 'date-has-start') $('date-start-line').classList.toggle('hidden', !e.target.checked);
  });
}
