'use strict';
// A project's board: what it knows besides the tasks themselves, which is things for later and
// dates. Kept in `~/.backroom/projects/<id>/board.json`, the same file as on the Mac. Also used by
// the window. Mirrors Board.swift.
//
// A board is { items, nextNumber, numbers, places }: `numbers` has every card's own number (#12) by the
// id of its task or item in lower case, and `nextNumber` only ever grows, so none is used twice. `places`
// has where the owner put a card that is not being worked on ('soon' or 'later'), by the same ids; without
// one an item is in Later and a task where its state puts it. An item:
//   id, title, note, task (id of the task that does it; none = nobody has started it),
//   start, due (days as "2026-12-31", so they mean the same in every time zone; no `due`, no place
//   in the timeline), said (the owner's own words the dates come from), byHand (the owner set or
//   removed the dates), doneAt, createdAt (milliseconds; in the file seconds since 2001).

(() => {
  const trimName = (name) => String(name || '').replace(/^[[\] \n]+|[[\] \n]+$/g, '');
  const same = (a, b) => a.toLowerCase() === b.toLowerCase();
  // A short id in any way a model writes it: "a1b2c3", "#a1b2c3" or "#12 [a1b2c3]".
  function shortIdIn(name) {
    const s = String(name || '');
    return trimName(s.slice(s.lastIndexOf('[') + 1).replace(/^#/, '')).toLowerCase();
  }
  const shortItemId = (item) => item.id.toLowerCase().slice(0, 6);
  const uuid = () => globalThis.crypto.randomUUID().toUpperCase();

  const newItem = (fields) => ({ id: uuid(), createdAt: Date.now(), ...fields });
  const itemOf = (board, taskId) => board.items.find((i) => i.task === taskId) || null;
  const emptyBoard = () => ({ items: [], nextNumber: 1, numbers: {}, places: {} });

  // MARK: Numbers

  const numberKey = (id) => String(id).toLowerCase();

  // The number a card's name carries, as "#12" or "12"; null when it is not a number.
  function numberIn(name) {
    const m = /^#?([0-9]{1,9})$/.exec(trimName(name));
    return m && Number(m[1]) > 0 ? Number(m[1]) : null;
  }

  // A task's number is kept on the task, also when its item is made later.
  const numberOf = (board, taskId, item) => {
    const numbers = board.numbers || {};
    return (taskId && numbers[numberKey(taskId)]) || (item && numbers[numberKey(item.id)]) || null;
  };

  // Gives every card of `board`, in place, a number of its own: the tasks ({ id, createdAt }) and what
  // is for later, in the order they were made. An item that had a number before its task existed
  // hands it to the task.
  function assignNumbers(board, tasks) {
    const numbers = { ...board.numbers };
    const known = new Set(tasks.map((t) => t.id));
    for (const item of board.items) {
      if (!item.task || !known.has(item.task)) continue;
      const own = numbers[numberKey(item.id)];
      if (own) numbers[numberKey(item.task)] = own;
      delete numbers[numberKey(item.id)];
    }
    let next = Math.max(1, board.nextNumber || 1, ...Object.values(numbers).map((n) => n + 1));
    const cards = [
      ...tasks.map((t) => ({ key: numberKey(t.id), at: t.createdAt || 0, item: 0 })),
      ...board.items.filter((i) => !i.task).map((i) => ({ key: numberKey(i.id), at: i.createdAt || 0, item: 1 })),
    ].sort((a, b) => a.at - b.at || a.item - b.item || (a.key < b.key ? -1 : 1));
    for (const c of cards) if (!numbers[c.key]) numbers[c.key] = next++;
    Object.assign(board, { numbers, nextNumber: next });
  }

  function findItem(board, name) {
    const key = trimName(name).toLowerCase();
    if (!key) return null;
    const n = numberIn(key);
    const numbered = n && board.items.find((i) => numberOf(board, i.task, i) === n);
    if (numbered) return numbered;
    const id = shortIdIn(key);
    return board.items.find((i) => shortItemId(i) === id || i.id.toLowerCase() === id) || board.items.filter((i) => same(i.title, key)).pop() || null;
  }

  // Applies one change by Triage to `board`, in place:
  //   { item (number, id or title; none = a new one), title, note, start, due, said, done, remove, move }
  // `move`, the list it goes to, is not done here (see moveCard in storeboard.js).
  // `task`: the task it names, if it names one. `heard`: what the owner has said.
  // Returns false when dates were left out because the owner has not said them.
  function applyChange(board, c, task, heard) {
    let item = (c.item && findItem(board, c.item)) || (task && itemOf(board, task.id)) || null;
    if (c.remove) {
      // A task is on the board as long as it exists.
      if (item && !item.task) board.items.splice(board.items.indexOf(item), 1);
      return true;
    }
    const wantsDates = !!(c.start || c.due);
    const due = c.due || c.start;
    const dated = wantsDates && Day.isValid(due) && isSaid(c.said, heard);
    if (!item) {
      // An id nobody knows is no new item.
      const title = (task && task.title) || c.title;
      if (!title || (c.item && !task)) return true;
      // A task is on the board already; it gets an entry for a date the owner said, or for a note. A
      // date they have not said is dropped, but the note that came with it still counts.
      if (task && !dated && typeof c.note !== 'string') return !wantsDates;
      item = task ? null : findItem(board, title);
      if (!item) {
        item = newItem(task ? { title, task: task.id } : { title });
        board.items.push(item);
      }
    }
    if (c.title && !item.task) item.title = c.title;
    if (typeof c.note === 'string') item.note = c.note || undefined;
    if (typeof c.done === 'boolean' && !item.task) item.doneAt = c.done ? item.doneAt || Date.now() : undefined;
    if (!wantsDates) return true;
    if (!dated) return false;
    // What the owner changed by hand stays, unless they have said something new since.
    if (item.byHand && plain(item.said) === plain(c.said)) return true;
    setDates(item, { start: c.start, due, said: c.said });
    return true;
  }

  // Why a change by Triage cannot be made, in words for the owner and Triage; null when it can.
  function obstacle(board, c, isTask) {
    const name = c.item || c.title;
    const item = findItem(board, name);
    if (item && !item.task) return null;
    if (isTask) {
      return typeof c.done === 'boolean' || c.remove ? `“${name}” was not closed: it is a task, and only the owner merges or discards it.` : null;
    }
    // A title alone makes a new card; what is named has to be on the board.
    return c.item ? `Nothing was changed: there is no card “${name}” on the board.` : null;
  }

  // Without a valid `due` there are no dates at all.
  function setDates(item, { start, due, said, byHand = false }) {
    item.due = Day.isValid(due) ? due : undefined;
    // A start after the end is a mistake.
    item.start = item.due && Day.isValid(start) && start <= item.due ? start : undefined;
    if (!byHand) item.said = item.due ? said : undefined;
    item.byHand = byHand || undefined;
  }

  // MARK: Only dates the owner has talked about

  // Triage has to quote the owner for every date. A quote counts when the owner really wrote it
  // and it is about time; a model that makes up a date has nothing to quote.
  function isSaid(quote, heard) {
    const words = plain(quote);
    return [...words].length >= 2 && isAboutTime(quote) && heard.some((h) => plain(h).includes(words));
  }

  const plain = (s) => String(s || '').toLowerCase().replace(/[^\p{L}\p{M}\p{N}]/gu, '');

  const TIME_PARTS =
    /[\p{N}〇一二三四五六七八九十百千万萬亿億两兩]|今天|明天|后天|後天|天内|天後|天后|天前|几天|今日|明日|日前|周|週|星期|礼拜|禮拜|月|今年|明年|年底|年前|年内|今晚|明晚|节前|节后/u;
  const TIME_WORDS = new Set(
    ('today tonight tomorrow week weeks weekend month months year day days end monday tuesday wednesday thursday friday saturday sunday ' +
      'january february march april may june july august september october november december christmas').split(' ')
  );

  function isAboutTime(quote) {
    const s = String(quote || '').toLowerCase();
    return TIME_PARTS.test(s) || s.split(/[^\p{L}]+/u).some((w) => TIME_WORDS.has(w));
  }

  // MARK: Days

  // Days as text, e.g. "2026-12-31": they sort like dates.
  const Day = {
    text: (d) => [String(d.getFullYear()).padStart(4, '0'), d.getMonth() + 1, d.getDate()].map((n) => String(n).padStart(2, '0')).join('-'),
    today: () => Day.text(new Date()),
    // Days since 1970; NaN for what is not a day. Counting in UTC, no clock changes in between.
    number(s) {
      const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(s || ''));
      const ms = m ? Date.UTC(m[1], m[2] - 1, m[3]) : NaN;
      return m && new Date(ms).toISOString().slice(0, 10) === s ? ms / 86400000 : NaN;
    },
    isValid: (s) => !Number.isNaN(Day.number(s)),
    between: (a, b) => Day.number(b) - Day.number(a) || 0,
    adding: (days, s) => (Day.isValid(s) ? new Date((Day.number(s) + days) * 86400000).toISOString().slice(0, 10) : s),
    // The day as a local date, for showing it.
    date: (s) => new Date(...s.split('-').map((n, i) => (i === 1 ? n - 1 : Number(n)))),
  };

  // MARK: The timeline

  const SPANS = { fit: 'Everything', weeks: '2 weeks', month: '1 month', quarter: '3 months' };
  // How far the fixed ones reach before and after today.
  const REACH = { weeks: [-2, 13], month: [-4, 30], quarter: [-10, 91] };

  // First and last day shown.
  function timeRange(span, items, today = Day.today()) {
    if (REACH[span]) return { first: Day.adding(REACH[span][0], today), last: Day.adding(REACH[span][1], today) };
    const days = [...items.flatMap((i) => [i.start, i.due]).filter(Boolean), today].sort();
    const first = days[0];
    const last = days[days.length - 1];
    const room = Math.max(1, Math.floor(Day.between(first, last) / 12));
    return { first: Day.adding(-room, first), last: Day.adding(room, last) };
  }

  // MARK: Rows

  const COLUMN_OF = { working: 'working', settingUp: 'working', waiting: 'next', merged: 'done', discarded: 'done', done: 'done' };
  // The board's lists: what is being done, what comes after it, what can wait. Done is the strip below.
  const PLACES = { now: 'Now', soon: 'Soon', later: 'Later', done: 'Done' };

  // Where the owner put a card, or null.
  const placeOf = (board, id) => (board.places || {})[numberKey(id)] || null;

  function setPlace(board, id, place) {
    const places = { ...board.places };
    if (place) places[numberKey(id)] = place;
    else delete places[numberKey(id)];
    board.places = places;
  }

  // Where the owner put an open task that is not at work. One at work is in Now whatever was said before.
  const parkedAt = (board, taskId, state) => (['working', 'settingUp', 'merged', 'discarded', 'done'].includes(state) ? null : placeOf(board, taskId));

  function placeOfRow({ column, task, parked }) {
    if (column === 'done') return 'done';
    if (column === 'needsYou' || column === 'working') return 'now';
    // A queued task waits for its turn; a thing given to Triage is being looked at.
    if (column === 'next') return task ? 'soon' : 'now';
    return parked || 'later';
  }

  // Everything on the board: a task ({ id, title, state, ... }), or something nobody has started.
  // `handed`: ids of items that Triage was given and has not answered yet. A row's `column` is its group
  // in the list of threads (needsYou, working, next, later, done), `place` its list on the board, and
  // `parked` is 'soon' or 'later' when the owner put it there.
  function boardRows(board, tasks, handed = []) {
    const row = (fields) => ({ ...fields, place: placeOfRow(fields) });
    const rows = tasks.map((task) => {
      const item = itemOf(board, task.id);
      const parked = parkedAt(board, task.id, task.state);
      const column = parked ? 'later' : COLUMN_OF[task.state] || 'needsYou';
      return row({ id: task.id, title: task.title, task, item, column, number: numberOf(board, task.id, item), parked });
    });
    for (const item of board.items) {
      // With a task it is in the list already; when that was taken off, what is left is history.
      if (item.task) continue;
      const column = item.doneAt ? 'done' : handed.includes(item.id) ? 'next' : 'later';
      rows.push(row({ id: item.id, title: item.title, task: null, item, column, number: numberOf(board, null, item), parked: placeOf(board, item.id) }));
    }
    return rows;
  }

  // Done things leave the lists by themselves after a few days; History keeps them.
  const DAYS_KEPT = 3;
  const doneDate = (row) => (row.task ? row.task.closedAt : row.item.doneAt) || 0;
  const isOld = (row, now = Date.now()) => row.column === 'done' && doneDate(row) < now - DAYS_KEPT * 86400000;
  const newestDone = (a, b) => doneDate(b) - doneDate(a);

  // For the search in History: words of the title or the note, or "#12".
  function matches(row, text) {
    const words = String(text || '').trim().toLowerCase();
    return !words || `#${row.number}` === words || [row.title, (row.item || {}).note].some((t) => String(t || '').toLowerCase().includes(words));
  }

  // A list's cards as it shows them. Now: what waits for the owner first, a question before finished
  // work. The others: dates first. Done: the newest first, without the old ones.
  function inOrder(rows, place) {
    const list = rows.filter((r) => r.place === place && !isOld(r));
    if (place === 'done') return list.sort(newestDone);
    if (place === 'now') {
      const rank = (r) => (r.column === 'needsYou' ? (r.task.state === 'ready' ? 1 : 0) : r.column === 'working' ? 2 : 3);
      return list.sort((a, b) => rank(a) - rank(b));
    }
    const due = (r) => (r.item && r.item.due) || '';
    const dated = list.filter(due).sort((a, b) => (due(a) < due(b) ? -1 : due(a) > due(b) ? 1 : a.title.localeCompare(b.title)));
    return [...dated, ...list.filter((r) => !due(r))];
  }

  // MARK: Moving a card

  // What dropping a card on a list does. The one table for dragging, the menu and Triage: a card never
  // shows a place that is not true. The words show in the list while a card is over it.
  const MOVES = {
    put: 'Move here', // it only waits somewhere else
    stop: 'Stop', // what it did so far stays
    done: 'Mark done',
    handOver: 'Give to Triage',
    start: 'Start now',
    goOn: 'Continue',
    tryAgain: 'Try again',
    bringBack: 'Back to Now',
    close: 'Finish', // merge it, or close it when there is nothing to merge
    reopen: 'Reopen',
  };
  // An agent or Triage begins with it: the board asks first, and the owner can add something.
  const STARTS = ['handOver', 'start', 'goOn', 'tryAgain'];
  const TO_NOW = { waiting: 'start', interrupted: 'goOn', setupFailed: 'tryAgain' };

  // null when the list does not take the card.
  function moveOf(row, place) {
    if (row.place === place) return null;
    if (!row.task) {
      // Handed to Triage already.
      if (row.column === 'next') return null;
      return { now: 'handOver', done: 'done' }[place] || 'put';
    }
    const { state } = row.task;
    // Merged work is in the project; there is nothing to go back to.
    if (state === 'merged' || state === 'done') return null;
    if (state === 'discarded') return 'reopen';
    if (place === 'now') return TO_NOW[state] || 'bringBack';
    const busy = ['working', 'settingUp', 'needsYou'].includes(state);
    // A running task is stopped first, and a question answered.
    if (place === 'done') return busy ? null : 'close';
    return busy ? 'stop' : 'put';
  }

  const isLate = (row) => row.column !== 'done' && !!row.item && !!row.item.due && row.item.due < Day.today();

  const api = {
    ...{ Day, SPANS, PLACES, DAYS_KEPT, MOVES, STARTS, trimName, shortIdIn, shortItemId, newItem, itemOf, emptyBoard, numberIn, numberOf, assignNumbers },
    ...{ placeOf, setPlace, parkedAt, moveOf, findItem, applyChange, obstacle, setDates, isSaid, timeRange, boardRows, inOrder, newestDone, doneDate, isOld, matches, isLate },
  };
  if (typeof window !== 'undefined') window.BackroomBoard = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();
