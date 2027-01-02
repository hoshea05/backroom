'use strict';
// A project's board: the same threads in columns, and everything that is still to do. A card that is
// dragged to another column really moves: the work starts, stops or is merged. The timeline is only
// there when there are dates, and dates come from the owner alone. Mirrors BoardView.swift.

const { Day, SPANS, COLUMNS, MOVES, moveOf, timeRange, boardRows, isLate } = window.BackroomBoard;

const shortDay = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric' });
const dayText = (day) => shortDay.format(Day.date(day));

// "Dec 30", "Dec 28–30", "Dec 28 – Jan 3"
function daysText({ start, due }) {
  if (!start || start === due) return dayText(due);
  return start.slice(0, 7) === due.slice(0, 7) ? `${dayText(start)}–${Number(due.slice(8))}` : `${dayText(start)} – ${dayText(due)}`;
}

function boardRowsNow() {
  const { id } = activeProject();
  return id === GENERAL_ID || !S.board ? [] : boardRows(S.board, S.tasks.filter((t) => t.projectID === id), S.handed);
}
const boardRow = (id) => boardRowsNow().find((r) => r.id === id);

// ---------- Cards ----------

const QUIET_STATES = ['waiting', 'working', 'needsYou', 'done', 'merged'];

// What the column does not say already.
function cardExtras(row) {
  const { task: t, item } = row;
  const out = [];
  if (row.number) out.push(`<span>#${row.number}</span>`);
  if (t && !QUIET_STATES.includes(t.state)) out.push(`<span class="${t.state === 'setupFailed' ? 'red' : 'needs'}">${esc(t.label)}</span>`);
  if (!t && row.column === 'next') out.push('<span>With Triage</span>');
  const parts = t && t.plan ? t.plan.parts.length : 0;
  if (row.column === 'working' && parts > 1) out.push(`<span>Part ${t.plan.current + 1} of ${parts}</span>`);
  if (item && item.due) out.push(`<span class="due${isLate(row) ? ' late' : ''}">${icon('calendar', 11)}${esc(daysText(item))}</span>`);
  if (item && item.note) out.push(`<span title="${esc(item.note)}">${icon('note', 11)}</span>`);
  return out.join('');
}

function cardHtml(row) {
  const extras = cardExtras(row);
  return `<div class="board-card${row.column === 'done' ? ' done' : ''}" role="button" tabindex="0" data-do="cardDetails" data-menu="boardRow" data-id="${esc(row.id)}"><div class="card-title">${esc(row.title)}</div>${extras ? `<div class="card-extras">${extras}</div>` : ''}</div>`;
}

function columnRows(rows, column) {
  const list = rows.filter((r) => r.column === column);
  if (column === 'next') return list.reverse(); // the one that starts first on top
  return column === 'done' ? list.sort((a, b) => doneDate(b) - doneDate(a)) : list;
}

function columnHtml(rows, column) {
  const list = columnRows(rows, column);
  const all = column !== 'done' || ui.showAllClosed.has(activeProject().id);
  const shown = all ? list : list.slice(0, 10);
  const more = list.length > shown.length ? `<button type="button" class="link-btn" data-do="allDone">Show all (${list.length})</button>` : '';
  return shown.map(cardHtml).join('') + more + (list.length ? '' : '<div class="col-empty">Nothing here</div>');
}

// ---------- The board ----------

const BOARD_FRAME = `<div id="board-head"></div><div id="board-problem"></div><div id="board-time"></div><div id="board-note"></div>
  <div id="board-cols">${Object.entries(COLUMNS)
    .map(
      ([id, name]) => `<section class="board-col ${id}" data-column="${id}"><div class="col-head"><span>${name}</span><span class="col-count"></span></div><div class="col-list"></div>${
        id === 'later' ? `<div class="board-add">${icon('plus', 12)}<input type="text" id="board-new" placeholder="Add for later" aria-label="Add something for later" /></div>` : ''
      }</section>`
    )
    .join('')}</div>`;

function boardHeadHtml() {
  const busy = S.chatState === 'working';
  return `<span class="board-hint secondary">Drag cards between lists.<span class="wide"> Click a card for its details.</span></span><span class="spacer"></span>
    ${busy ? `${spin(true)}<span class="secondary small">Triage is at work</span>` : ''}
    <button type="button" class="plain-btn bordered" data-do="openWeek" title="A draft of the project's week on one page">Weekly Report</button>
    <button type="button" class="plain-btn bordered" data-do="refreshBoard" title="Triage compares the list with your conversation, the tasks and the project's files. Costs one message." ${busy ? 'disabled' : ''}>Bring up to date</button>`;
}

function problemHtml() {
  const { unreadable, unsaved } = S.boardProblem || {};
  if (!unreadable && !unsaved) return '';
  const title = unreadable && unsaved ? 'Something is wrong with the board file' : unreadable ? 'The board file could not be read' : 'The board could not be saved';
  const texts = [];
  if (unreadable) texts.push(unreadable.moved ? `It was kept aside as ${tilde(unreadable.moved)}. The board started empty.` : `It could not be read or moved aside. It is still at ${tilde(unreadable.path)}.`);
  if (unsaved) texts.push('Your latest changes could not be saved. They stay on screen until Backroom quits; check that the disk has room and the folder can be written.');
  return `<div class="board-problem">${icon('alert', 15)}<div><div class="bold">${title}</div>${texts.map((t) => `<div>${esc(t)}</div>`).join('')}</div></div>`;
}

function renderBoard() {
  const box = $('board');
  const shown = panelContent() === 'board' && !inGeneral();
  box.classList.toggle('hidden', !shown);
  if (!shown || cardDrag) return;
  if (!box.firstChild) box.innerHTML = BOARD_FRAME;
  const rows = boardRowsNow();
  setHtml($('board-head'), boardHeadHtml());
  setHtml($('board-problem'), problemHtml());
  setHtml($('board-time'), timelineHtml(rows));
  setHtml($('board-note'), rows.length ? '' : '<div class="board-empty">Nothing here yet. Tell Triage what you want done, or add something for later.</div>');
  for (const col of box.querySelectorAll('.board-col')) {
    const { column } = col.dataset;
    setHtml(col.querySelector('.col-list'), columnHtml(rows, column));
    setHtml(col.querySelector('.col-count'), String(rows.filter((r) => r.column === column).length));
  }
}

// ---------- The timeline ----------

const BAR_COLOR = { needsYou: 'accent', working: 'accent', next: 'quiet', later: 'quiet', done: 'green' };

// Bars and deadlines on a scale the owner picks.
function timelineHtml(rows) {
  const dated = rows.filter((r) => r.item && r.item.due).sort((a, b) => a.item.due.localeCompare(b.item.due) || a.title.localeCompare(b.title));
  if (!rows.length) return '';
  if (!dated.length) return '<div class="timeline-head"><h2>Timeline</h2><span class="secondary small">— set dates on cards</span></div>';
  const open = S.prefs.timelineOpen !== false;
  const span = SPANS[S.prefs.timelineSpan] ? S.prefs.timelineSpan : 'fit';
  const starts = dated.map((r) => r.item.start || r.item.due).sort();
  const reach = `${dayText(starts[0])} – ${dayText(dated[dated.length - 1].item.due)}`;
  const head = `<button type="button" class="section-head" data-do="foldTimeline" title="${open ? 'Collapse timeline' : 'Show timeline'}">${icon(open ? 'chevronDown' : 'chevronRight', 12)}<h2>Timeline</h2><span class="secondary small">${dated.length} dated${open ? '' : ` · ${reach}`}</span></button>`;
  if (!open) return `<div class="timeline-head">${head}</div>`;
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
    return `<div class="time-row" role="button" tabindex="0" data-do="editDates" data-menu="boardRow" data-id="${esc(row.id)}" title="${esc(`${when}${item.said ? `\nYou said: “${item.said}”` : ''}`)}" aria-label="${esc(`${row.title}, ${when}`)}">
      <span class="time-name">${esc(row.title)}</span><span class="time-track"><span class="time-bar ${isLate(row) ? 'late' : BAR_COLOR[row.column]}" style="left:min(${from.toFixed(2)}%, 100% - 6px);width:${width.toFixed(2)}%"></span></span></div>`;
  });
  const options = Object.entries(SPANS).map(([key, label]) => `<option value="${key}"${key === span ? ' selected' : ''}>${label}</option>`);
  const hidden = dated.length - shown.length;
  return `<div class="timeline-head">${head}<span class="spacer"></span><label class="secondary small">Show <select id="timeline-span" aria-label="Days shown">${options.join('')}</select></label></div>
    <div class="time-box"><div class="time-rows"><div class="time-over"><div class="time-scale">${scale}</div><span class="time-today" style="left:${place(Day.today()).toFixed(2)}%" title="Today"></span></div>${bars.join('') || '<div class="secondary small time-none">No dates inside these days.</div>'}</div></div>
    ${hidden ? `<div class="secondary small">${hidden} outside these days</div>` : ''}`;
}

// ---------- Details of a card ----------

let details = null; // { id, note } while its popover is open

function detailsHtml() {
  const row = boardRow(details.id);
  if (!row) return '';
  const { task: t, item } = row;
  const state = t ? t.label : row.column === 'done' ? 'Done' : row.column === 'next' ? 'With Triage' : 'Later';
  const part = t && t.plan && t.plan.parts.length > 1 && t.plan.parts[t.plan.current];
  const note = (item && item.note) || '';
  const dates = item && item.due ? `<div class="${isLate(row) ? 'red' : 'secondary'} small">${esc(item.start && item.start !== item.due ? daysText(item) : `Due ${dayText(item.due)}`)}</div>` : '';
  const move = (label, column) => `<button type="button" class="plain-btn bordered" data-do="moveCard" data-id="${esc(row.id)}" data-column="${column}">${label}</button>`;
  const set = button('editDates', row.id, 'Set dates…');
  const actions = t
    ? button('openTask', row.id, 'Open thread', { primary: true }) + set
    : (row.column === 'done' ? move('Move to Later', 'later') : row.column === 'later' ? move('Move to Done', 'done') : '') + set + (row.column === 'next' ? '' : `<button type="button" class="plain-btn danger-text" data-do="removeCard" data-id="${esc(row.id)}">Remove</button>`);
  return `<div class="bold details-title">${esc(row.title)}</div>
    <div class="plan-line small">${row.number ? `<span class="tag">#${row.number}</span>` : ''}${t ? roleTag(t.agentRole) : ''}<span class="secondary">${esc(state)}</span></div>${dates}
    ${part ? `<div class="secondary small">Part ${t.plan.current + 1} of ${t.plan.parts.length}: ${esc(part.title)}</div><div class="bar"><span style="width:${((t.plan.current + 1) / t.plan.parts.length) * 100}%"></span></div>` : ''}
    ${t && t.line ? `<div class="details-line">${esc(t.line)}</div>` : ''}
    <div class="draft-name">Note</div><textarea id="card-note" class="text-input">${esc(note)}</textarea>
    <div class="plan-line small"><button type="button" class="plain-btn bordered" data-do="saveNote" title="Save and close (Ctrl+Enter)">Save</button><span class="secondary">Saved when you close this</span></div>
    <div class="page-buttons">${actions}</div>`;
}

function saveNote() {
  const row = boardRow(details.id);
  const { note, id } = details;
  details = null;
  if (row && note !== null && note.trim() !== ((row.item && row.item.note) || '')) act('setBoardNote', { projectId: activeProject().id, id, text: note.trim() });
}

// ---------- When something starts and has to be done ----------

const DAY_CHIPS = () => [['Today', Day.today()], ['Tomorrow', Day.adding(1, Day.today())], ['+1 week', Day.adding(7, Day.today())]];
let dates = null; // { id, due, start }

function datesHtml() {
  const row = boardRow(dates.id);
  if (!row) return '';
  const item = row.item || {};
  return `<div class="bold details-title">${esc(row.title)}</div>${item.said ? `<div class="secondary small">You said: “${esc(item.said)}”</div>` : ''}
    <label class="date-line"><span>Done by</span><input type="date" id="date-due" class="text-input" value="${esc(dates.due)}" /></label>
    <div class="day-chips">${DAY_CHIPS().map(([name, day]) => `<button type="button" class="day-chip${day === dates.due ? ' on' : ''}" data-do="pickDay" data-day="${day}">${name}</button>`).join('')}</div>
    <label class="date-line"><input type="checkbox" id="date-has-start" ${dates.start ? 'checked' : ''} /><span>Starts on a day of its own</span></label>
    ${dates.start ? `<label class="date-line"><span>Starts</span><input type="date" id="date-start" class="text-input" value="${esc(dates.start)}" /></label>` : ''}
    <div class="page-buttons"><button type="button" class="primary-btn" data-do="saveDates">Save</button>${item.due ? '<button type="button" class="plain-btn bordered" data-do="removeDates">Remove dates</button>' : ''}</div>
    <div class="secondary small">Return saves · Esc cancels</div>`;
}

const sendDates = (id, start, due) => act('setBoardDates', { projectId: activeProject().id, id, start, due });
const cardOf = (id) => document.querySelector(`#board [data-id="${CSS.escape(id)}"]`);

function openDates(id, anchor) {
  const row = boardRow(id);
  if (!row || !anchor) return;
  const item = row.item || {};
  closePopover();
  dates = { id, due: item.due || Day.today(), start: item.start || '' };
  openPopover('dates', anchor, { width: 300, draw: datesHtml });
  $('date-due').focus();
}

// ---------- Moving a card ----------

async function moveCard(id, column) {
  const move = await act('moveOnBoard', { projectId: activeProject().id, id, column });
  const row = boardRow(id);
  if (move === 'tellMore') openModal({ type: 'tell', id, title: row ? row.title : '' });
  if (move !== 'close') return;
  const left = await act('finishFromBoard', id);
  if (left === 'merge') openMerge(id);
  else if (left === 'ask') askDiscard(id);
}

function tellHtml(m) {
  return `<div class="modal small-modal wide"><div class="modal-body"><div class="modal-title">What should “${esc(m.title)}” do next?</div><textarea id="tell-text" class="text-input" rows="3" placeholder="For example: also cover the empty list"></textarea></div>
    <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-do="tellNow">Send</button></div></div>`;
}

let cardDrag = null; // { row, card, ghost, x, y, dx, dy, over, timer }

function startCardDrag(e) {
  const card = e.target.closest('.board-card');
  if (e.button !== 0 || !card) return;
  const r = card.getBoundingClientRect();
  cardDrag = { card, row: boardRow(card.dataset.id), x: e.clientX, y: e.clientY, startX: e.clientX, startY: e.clientY, dx: e.clientX - r.left, dy: e.clientY - r.top, ghost: null, over: null };
}

function moveCardDrag(e) {
  const d = cardDrag;
  if (!d) return;
  Object.assign(d, { x: e.clientX, y: e.clientY });
  if (!d.ghost) {
    if (Math.hypot(d.x - d.startX, d.y - d.startY) < 3) return;
    closePopover();
    d.ghost = d.card.cloneNode(true);
    d.ghost.classList.add('lifted');
    d.ghost.style.width = d.card.offsetWidth + 'px';
    document.body.append(d.ghost);
    d.card.classList.add('held');
    for (const col of document.querySelectorAll('.board-col')) {
      col.classList.toggle('shut', col.dataset.column !== d.row.column && !moveOf(d.row, col.dataset.column));
      const empty = col.querySelector('.col-empty');
      if (empty && moveOf(d.row, col.dataset.column)) empty.textContent = 'Drop here';
    }
    d.timer = setInterval(scrollColumns, 280);
  }
  d.ghost.style.left = d.x - d.dx + 'px';
  d.ghost.style.top = d.y - d.dy + 'px';
  const at = document.elementFromPoint(d.x, d.y);
  const col = at && at.closest('.board-col');
  const over = col && moveOf(d.row, col.dataset.column) ? col : null;
  if (over === d.over) return;
  if (d.over) leaveColumn(d.over);
  d.over = over;
  if (!over) return;
  over.classList.add('over');
  const pill = over.querySelector('.col-count');
  d.count = pill.textContent;
  pill.textContent = MOVES[moveOf(d.row, over.dataset.column)];
}

function leaveColumn(col) {
  col.classList.remove('over');
  col.querySelector('.col-count').textContent = cardDrag.count;
}

// At an edge the board goes on.
function scrollColumns() {
  const box = $('board-cols');
  const r = box.getBoundingClientRect();
  const step = cardDrag.x < r.left + 44 ? -1 : cardDrag.x > r.right - 44 ? 1 : 0;
  if (step) box.scrollBy({ left: step * 170, behavior: 'smooth' });
}

function endCardDrag(cancel) {
  const d = cardDrag;
  if (!d) return;
  if (!d.ghost) {
    cardDrag = null;
    return;
  }
  clearInterval(d.timer);
  const to = !cancel && d.over ? d.over.dataset.column : null;
  if (d.over) leaveColumn(d.over);
  d.ghost.remove();
  d.card.classList.remove('held');
  for (const col of document.querySelectorAll('.board-col')) {
    col.classList.remove('shut');
    const empty = col.querySelector('.col-empty');
    if (empty) empty.textContent = 'Nothing here';
  }
  cardDrag = null;
  if (to) moveCard(d.row.id, to);
  renderBoard();
}

// ---------- What can be done ----------

Object.assign(DO, {
  openWeek: () => act('openWeek'),
  openBoard: () => select({ kind: 'board', projectId: activeProject().id }),
  refreshBoard: () => act('refreshBoard', activeProject().id),
  foldTimeline: () => act('setPref', { key: 'timelineOpen', value: S.prefs.timelineOpen === false }),
  allDone: () => {
    ui.showAllClosed.add(activeProject().id);
    renderBoard();
  },
  cardDetails: ({ id }, el) => {
    closePopover();
    details = { id, note: null };
    openPopover('details', el, { width: 380, draw: detailsHtml, closed: saveNote });
  },
  saveNote: () => closePopover(),
  moveCard: ({ id, column }) => {
    closePopover();
    moveCard(id, column);
  },
  removeCard: ({ id }) => {
    details.note = null;
    closePopover();
    act('removeFromBoard', { projectId: activeProject().id, id });
  },
  editDates: ({ id }, el) => openDates(id, cardOf(id) || el),
  pickDay: ({ day }) => {
    dates.due = day;
    drawPopover();
  },
  saveDates: () => {
    const { id, due } = dates;
    if (!due) return;
    // A start after the end becomes one day.
    sendDates(id, dates.start > due ? due : dates.start || null, due);
    closePopover();
  },
  removeDates: () => {
    sendDates(dates.id, null, null);
    closePopover();
  },
  tellNow: () => {
    const text = $('tell-text').value.trim();
    if (!text) return;
    act('tellTask', { id: ui.modal.id, text });
    closeModal();
  },
});

MENU.boardRow = ({ id }) => {
  const row = boardRow(id);
  if (!row) return null;
  const items = row.task ? [{ label: 'Open', onClick: () => openTask(id) }] : [];
  for (const [column, name] of Object.entries(COLUMNS)) {
    const move = moveOf(row, column);
    if (move) items.push({ label: `Move to ${name} (${MOVES[move]})`, onClick: () => moveCard(id, column) });
  }
  if (items.length) items.push({ separator: true });
  items.push({ label: 'Set dates…', onClick: () => openDates(id, cardOf(id)) });
  if (row.item && row.item.due) items.push({ label: 'Remove dates', onClick: () => sendDates(id, null, null) });
  if (!row.task && row.column !== 'next') items.push({ label: 'Remove', danger: true, onClick: () => act('removeFromBoard', { projectId: activeProject().id, id }) });
  return items;
};

function wireBoard() {
  const box = $('board');
  box.addEventListener('mousedown', startCardDrag);
  box.addEventListener('click', (e) => {
    if (!cardDrag || !cardDrag.ghost) return;
    e.stopPropagation();
    e.preventDefault();
  }, true);
  window.addEventListener('mousemove', moveCardDrag);
  // After the click that the same release makes.
  window.addEventListener('mouseup', () => setTimeout(() => endCardDrag(false)));
  window.addEventListener('blur', () => endCardDrag(true));
  box.addEventListener('change', (e) => e.target.id === 'timeline-span' && act('setPref', { key: 'timelineSpan', value: e.target.value }));
  box.addEventListener('keydown', (e) => {
    if (e.isComposing) return;
    if (e.target.id === 'board-new' && e.key === 'Enter') {
      if (e.target.value.trim()) act('addToBoard', { projectId: activeProject().id, title: e.target.value });
      e.target.value = '';
    } else if (e.target.matches('.time-row, .board-card') && (e.key === 'Enter' || e.key === ' ')) e.target.click();
    else return;
    e.preventDefault();
  });
  const pop = $('popover-root');
  pop.addEventListener('input', (e) => {
    if (e.target.id === 'card-note') details.note = e.target.value;
  });
  pop.addEventListener('change', (e) => {
    if (!dates) return;
    if (e.target.id === 'date-due') dates.due = e.target.value;
    else if (e.target.id === 'date-start') dates.start = e.target.value;
    else if (e.target.id === 'date-has-start') dates.start = e.target.checked ? dates.due || Day.today() : '';
    else return;
    drawPopover();
  });
  pop.addEventListener('keydown', (e) => {
    if (e.isComposing || e.key !== 'Enter') return;
    if (e.target.id === 'card-note' && e.ctrlKey) closePopover();
    else if (popover && popover.name === 'dates' && e.target.tagName !== 'BUTTON') {
      e.target.dispatchEvent(new Event('change', { bubbles: true }));
      DO.saveDates();
    } else return;
    e.preventDefault();
  });
}
