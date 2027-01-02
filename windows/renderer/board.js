'use strict';
// A project's board: everything that is being done and that is still to do, by when it is wanted: Now,
// Soon and Later, with what is done folded below. A card that is dragged really moves: into Now the work
// starts, once the owner has said OK, and out of it it stops. The timeline is only there when there are
// dates, and dates come from the owner alone. Mirrors BoardView.swift.

const { Day, SPANS, PLACES, DAYS_KEPT, MOVES, STARTS, parkedAt, moveOf, timeRange, boardRows, inOrder, newestDone, doneDate, isOld, matches, isLate } = window.BackroomBoard;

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

// How it is doing, where its list does not say it. Orange is only for what waits for the owner.
function cardStatus({ task: t, column }) {
  if (!t) return column === 'next' ? 'With Triage' : '';
  if (['done', 'merged'].includes(t.state)) return '';
  if (t.state === 'waiting') return t.paused ? 'On hold' : 'Starts by itself';
  if (t.state === 'needsYou') return 'Question for you';
  const parts = t.plan ? t.plan.parts.length : 0;
  return t.state === 'working' && parts > 1 ? `Working, part ${Math.min(t.plan.current + 1, parts)} of ${parts}` : t.label;
}

function cardExtras(row) {
  const { item, column } = row;
  const status = cardStatus(row);
  const out = status ? [`<span class="card-status">${esc(status)}</span>`] : [];
  if (item && item.due && column !== 'done') out.push(`<span class="due${isLate(row) ? ' late' : ''}">${icon('calendar', 11)}${esc(daysText(item))}</span>`);
  if (item && item.note) out.push(`<span title="${esc(item.note)}">${icon('note', 11)}</span>`);
  return out.join('');
}

function cardHtml(row) {
  const extras = cardExtras(row);
  const look = { done: ' done', needsYou: ' needs-owner' }[row.column] || '';
  return `<div class="board-card${look}" role="button" tabindex="0" data-do="cardDetails" data-menu="boardRow" data-id="${esc(row.id)}"><div class="card-head"><div class="card-title">${esc(row.title)}</div>${row.number ? `<span class="card-number">#${row.number}</span>` : ''}</div>${extras ? `<div class="card-extras">${extras}</div>` : ''}</div>`;
}

// ---------- The board ----------

const LISTS = { now: 'being done', soon: 'up next', later: 'no hurry' };

const BOARD_FRAME = `<div id="board-head"></div><div id="board-problem"></div><div id="board-time"></div><div id="board-note"></div>
  <div id="board-cols">${Object.entries(LISTS)
    .map(
      ([id, about]) => `<section class="board-col" data-place="${id}"><div class="col-head"><span>${PLACES[id]}</span><span class="col-about">${about}</span><span class="drop-hint"></span></div><div class="col-list"></div>${
        id === 'later' ? `<div class="board-add">${icon('plus', 12)}<input type="text" id="board-new" placeholder="Add for later" aria-label="Add something for later" /></div>` : ''
      }</section>`
    )
    .join('')}</div>
  <section id="board-done" data-place="done"></section>`;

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
    const list = inOrder(rows, col.dataset.place);
    setHtml(col.querySelector('.col-list'), list.map(cardHtml).join('') || '<div class="col-empty">Nothing here</div>');
    setHtml(col.querySelector('.drop-hint'), String(list.length));
  }
  setHtml($('board-done'), doneHtml(inOrder(rows, 'done')));
}

// What was finished in the last days, folded into one line that also takes a drop.
let doneOpen = false;

function doneHtml(done) {
  const cards = done.length ? `<div class="done-cards">${done.map(cardHtml).join('')}</div>` : `<div class="secondary small">Nothing in the last ${DAYS_KEPT} days</div>`;
  return `<div class="done-head"><button type="button" class="section-head" data-do="foldDone" aria-expanded="${doneOpen}" title="Finished in the last ${DAYS_KEPT} days">${icon(doneOpen ? 'chevronDown' : 'chevronRight', 12)}<span class="bold">Done · ${done.length}</span></button><span class="drop-hint"></span><span class="spacer"></span>
    <button type="button" class="link-btn quiet" data-do="openHistory">Older ones are in History</button></div>${doneOpen ? cards : ''}`;
}

// ---------- The timeline ----------

const BAR_COLOR = { needsYou: 'accent', working: 'accent', next: 'quiet', later: 'quiet', done: 'green' };

// Bars and deadlines on a scale the owner picks.
function timelineHtml(rows) {
  const dated = rows.filter((r) => r.item && r.item.due).sort((a, b) => a.item.due.localeCompare(b.item.due) || a.title.localeCompare(b.title));
  if (!dated.length) return '';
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
  const state = t ? t.label : PLACES[row.place];
  const part = t && t.plan && t.plan.parts.length > 1 && t.plan.parts[t.plan.current];
  const note = (item && item.note) || '';
  const dates = item && item.due ? `<div class="${isLate(row) ? 'red' : 'secondary'} small">${esc(item.start && item.start !== item.due ? daysText(item) : `Due ${dayText(item.due)}`)}</div>` : '';
  const move = (place) => `<button type="button" class="plain-btn bordered" data-do="moveCard" data-id="${esc(row.id)}" data-place="${place}">Move to ${PLACES[place]}</button>`;
  const set = row.column === 'done' ? '' : button('editDates', row.id, 'Set dates…');
  const actions = t
    ? button('openTask', row.id, 'Open thread', { primary: true }) + set
    : (row.column === 'done' ? move('later') : row.column === 'later' ? move('done') : '') + set + (row.column === 'next' ? '' : `<button type="button" class="plain-btn danger-text" data-do="removeCard" data-id="${esc(row.id)}">Remove</button>`);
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
    <div class="secondary small">Enter saves · Esc cancels</div>`;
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

async function moveCard(id, place) {
  const row = boardRow(id);
  if (!row) return;
  if (place === 'now' && STARTS.includes(moveOf(row, place))) {
    openStart(row);
    return;
  }
  if ((await act('moveOnBoard', { projectId: activeProject().id, id, place })) !== 'close') return;
  const left = await act('finishFromBoard', id);
  if (left === 'merge') openMerge(id);
  else if (left === 'ask') askDiscard(id);
}

// Asks before a card that goes into Now starts work. What is in the field goes along; it begins with
// the card's note.
const START_ABOUT = { handOver: 'Triage reads this and decides who does it.', goOn: 'It goes on where it stopped.', tryAgain: 'It is set up again and then starts.' };
let starting = null; // the id of the card

function openStart(row) {
  const move = moveOf(row, 'now');
  const note = (row.item && row.item.note) || '';
  // A note the agent has been given already is not sent twice.
  const words = row.task && row.task.request.includes(note) ? '' : note;
  const draw = () => `<div class="bold details-title">${esc(row.title)}</div><div class="secondary small">${START_ABOUT[move] || 'An agent starts on it now.'}</div>
    <textarea id="start-words" class="text-input" rows="3" placeholder="Anything to add? (optional)" aria-label="Anything to add">${esc(words)}</textarea>
    <div class="page-buttons"><span class="secondary small">Shift+Enter: new line</span><span class="spacer"></span><button type="button" class="plain-btn bordered" data-do="closePopover">Cancel</button><button type="button" class="primary-btn" data-do="startCard">${MOVES[move]}</button></div>`;
  closePopover();
  starting = row.id;
  openPopover('start', document.querySelector('.board-col[data-place="now"] .col-head'), { width: 340, draw, closed: () => (starting = null) });
  const field = $('start-words');
  field.focus();
  field.setSelectionRange(words.length, words.length);
}

// ---------- Dragging ----------

let cardDrag = null; // { row, card, ghost, x, y, dx, dy, over }
const places = () => document.querySelectorAll('#board [data-place]');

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
    for (const el of places()) {
      const { place } = el.dataset;
      const move = moveOf(d.row, place);
      el.classList.toggle('shut', place !== d.row.place && !move);
      const empty = el.querySelector('.col-empty');
      if (empty && move) empty.textContent = 'Drop here';
      if (place === 'done' && move) el.querySelector('.drop-hint').textContent = 'Drop here to finish it';
    }
  }
  d.ghost.style.left = d.x - d.dx + 'px';
  d.ghost.style.top = d.y - d.dy + 'px';
  const at = document.elementFromPoint(d.x, d.y);
  const target = at && at.closest('#board [data-place]');
  const over = target && moveOf(d.row, target.dataset.place) ? target : null;
  if (over === d.over) return;
  if (d.over) leavePlace(d.over);
  d.over = over;
  if (!over) return;
  over.classList.add('over');
  const hint = over.querySelector('.drop-hint');
  d.hint = hint.textContent;
  hint.textContent = MOVES[moveOf(d.row, over.dataset.place)];
}

function leavePlace(el) {
  el.classList.remove('over');
  el.querySelector('.drop-hint').textContent = cardDrag.hint;
}

function endCardDrag(cancel) {
  const d = cardDrag;
  if (!d) return;
  if (!d.ghost) {
    cardDrag = null;
    return;
  }
  const to = !cancel && d.over ? d.over.dataset.place : null;
  if (d.over) leavePlace(d.over);
  d.ghost.remove();
  d.card.classList.remove('held');
  for (const el of places()) {
    el.classList.remove('shut');
    const empty = el.querySelector('.col-empty');
    if (empty) empty.textContent = 'Nothing here';
    if (el.dataset.place === 'done') el.querySelector('.drop-hint').textContent = '';
  }
  cardDrag = null;
  renderBoard();
  if (to) moveCard(d.row.id, to);
}

// ---------- What can be done ----------

Object.assign(DO, {
  openWeek: () => act('openWeek'),
  openBoard: () => select({ kind: 'board', projectId: activeProject().id }),
  refreshBoard: () => act('refreshBoard', activeProject().id),
  foldTimeline: () => act('setPref', { key: 'timelineOpen', value: S.prefs.timelineOpen === false }),
  foldDone: () => {
    doneOpen = !doneOpen;
    renderBoard();
  },
  openHistory: () => {
    ui.showHistory.add(activeProject().id);
    DO.showThreads();
  },
  cardDetails: ({ id }, el) => {
    closePopover();
    details = { id, note: null };
    openPopover('details', el, { width: 380, draw: detailsHtml, closed: saveNote });
  },
  saveNote: () => closePopover(),
  closePopover: () => closePopover(),
  moveCard: ({ id, place }) => {
    closePopover();
    moveCard(id, place);
  },
  startCard: () => {
    const id = starting;
    const words = $('start-words').value;
    closePopover();
    if (id) act('moveOnBoard', { projectId: activeProject().id, id, place: 'now', words });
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
});

MENU.boardRow = ({ id }) => {
  const row = boardRow(id);
  if (!row) return null;
  const items = row.task ? [{ label: 'Open', onClick: () => openTask(id) }] : [];
  for (const [place, name] of Object.entries(PLACES)) {
    const move = moveOf(row, place);
    if (move) items.push({ label: `Move to ${name}${move === 'put' ? '' : ` (${MOVES[move]})`}`, onClick: () => moveCard(id, place) });
  }
  const dates = [];
  if (row.column !== 'done') dates.push({ label: 'Set dates…', onClick: () => openDates(id, cardOf(id)) });
  if (row.item && row.item.due) dates.push({ label: 'Remove dates', onClick: () => sendDates(id, null, null) });
  if (items.length && dates.length) items.push({ separator: true });
  items.push(...dates);
  if (!row.task && row.column !== 'next') items.push({ separator: true }, { label: 'Remove', danger: true, onClick: () => act('removeFromBoard', { projectId: activeProject().id, id }) });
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
    else if (e.target.id === 'start-words' && !e.shiftKey && !e.altKey) DO.startCard();
    else if (popover && popover.name === 'dates' && e.target.tagName !== 'BUTTON') {
      e.target.dispatchEvent(new Event('change', { bubbles: true }));
      DO.saveDates();
    } else return;
    e.preventDefault();
  });
}
