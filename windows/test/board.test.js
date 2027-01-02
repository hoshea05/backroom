'use strict';
// The board's lists: every card's own number, what dropping a card on a list does, and the cards Triage
// moves.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');

const { numberIn, numberOf, assignNumbers, moveOf, findItem, emptyBoard, boardRows, inOrder, isOld, matches, placeOf, MOVES, STARTS } = require('../src/board');
const { open, waitFor, sh, work, PROJECT } = require('./fixtures/workspace');

test('board: a number is given once and never again', () => {
  assert.deepEqual(['#12', '12', '[#3]', '0', '#', 'a1', '12 a'].map(numberIn), [12, 12, 3, null, null, null, null]);
  const b = { ...emptyBoard(), items: [{ id: 'I1', title: 'Later', createdAt: 20 }, { id: 'I2', title: 'Last', createdAt: 30 }] };
  assignNumbers(b, [{ id: 'T1', createdAt: 10 }]);
  assert.deepEqual([b.numbers, b.nextNumber], [{ t1: 1, i1: 2, i2: 3 }, 4]);
  assert.equal(findItem(b, '#2').title, 'Later');
  // The newest card goes; its number does not come back.
  b.items.pop();
  b.items.push({ id: 'I3', title: 'Newer', createdAt: 5 });
  assignNumbers(b, [{ id: 'T1', createdAt: 10 }]);
  assert.equal(b.numbers.i3, 4);
  // A task that is made of a card takes over its number.
  b.items[0].task = 'T2';
  assignNumbers(b, [{ id: 'T1', createdAt: 10 }, { id: 'T2', createdAt: 40 }]);
  assert.deepEqual([numberOf(b, 'T2', b.items[0]), b.numbers.i1, b.nextNumber], [2, undefined, 5]);
});

test('board: what each list takes', () => {
  const PLACES = ['now', 'soon', 'later', 'done'];
  const rowOf = (state, parked) => boardRows({ ...emptyBoard(), places: parked ? { t: parked } : {} }, [{ id: 'T', title: 't', state }])[0];
  const moves = (...of) => PLACES.map((p) => moveOf(rowOf(...of), p));
  assert.deepEqual(moves('ready'), [null, 'put', 'put', 'close']);
  assert.deepEqual(moves('working'), [null, 'stop', 'stop', null]);
  assert.deepEqual(moves('needsYou'), [null, 'stop', 'stop', null]);
  assert.deepEqual(moves('waiting'), ['start', null, 'put', 'close']);
  assert.deepEqual(moves('merged'), [null, null, null, null]);
  assert.deepEqual(moves('discarded'), ['reopen', 'reopen', 'reopen', null]);
  // Set aside by the owner.
  assert.deepEqual(moves('interrupted', 'later'), ['goOn', 'put', null, 'close']);
  assert.deepEqual(moves('setupFailed', 'soon'), ['tryAgain', null, 'put', 'close']);
  assert.deepEqual(moves('ready', 'soon'), ['bringBack', null, 'put', 'close']);
  assert.deepEqual([rowOf('ready', 'soon').column, rowOf('ready', 'soon').parked], ['later', 'soon']);
  assert.equal(rowOf('working', 'later').place, 'now', 'what is at work is in Now, whatever was said before');

  const item = (fields, handed, places = {}) => boardRows({ items: [{ id: 'I', title: 'x', ...fields }], places }, [], handed)[0];
  const itemMoves = (...of) => PLACES.map((p) => moveOf(item(...of), p));
  assert.deepEqual(itemMoves(), ['handOver', 'put', null, 'done']);
  assert.deepEqual(itemMoves({}, [], { i: 'soon' }), ['handOver', null, 'put', 'done']);
  assert.deepEqual(itemMoves({}, ['I']), [null, null, null, null], 'Triage has it already');
  assert.deepEqual(itemMoves({ doneAt: 1 }), ['handOver', 'put', 'put', null]);
  for (const move of STARTS) assert.ok(MOVES[move], move);
});

test('board: the order in a list, and what is old', () => {
  const day = 86400000;
  const now = Date.now();
  const tasks = ['working', 'ready', 'needsYou'].map((state) => ({ id: state, title: state, state }));
  const items = [
    { id: 'a', title: 'No date' },
    { id: 'b', title: 'In March', due: '2027-03-01' },
    { id: 'c', title: 'In February', due: '2027-02-01', note: 'For the fair' },
    { id: 'd', title: 'Just done', doneAt: now - day },
    { id: 'e', title: 'Now done', doneAt: now },
    { id: 'f', title: 'Long done', doneAt: now - 4 * day },
  ];
  const rows = boardRows({ items, numbers: { c: 12 } }, tasks);
  const titles = (place) => inOrder(rows, place).map((r) => r.title);
  assert.deepEqual(titles('now'), ['needsYou', 'ready', 'working']);
  assert.deepEqual(titles('later'), ['In February', 'In March', 'No date']);
  assert.deepEqual(titles('done'), ['Now done', 'Just done']);
  assert.deepEqual(rows.filter((r) => isOld(r)).map((r) => r.title), ['Long done']);
  const dated = rows.find((r) => r.title === 'In February');
  assert.deepEqual(['', 'febr', 'FAIR', '#12', '#1', 'x'].map((text) => matches(dated, text)), [true, true, true, true, false, false]);
});

test('board: cards are moved, noted and handed to Triage', async (t) => {
  const c = open(t, {
    replies: [
      { match: 'has ended', say: 'It is done.' },
      { match: 'Do this from the board now: Icons', say: work({ tasks: [{ title: 'Icons', request: 'DRAW icons' }] }) },
      { match: 'DRAW', say: 'Drawn.', write: { 'icon.txt': 'x' } },
      { match: 'LOOK', say: 'Nothing to change.' },
      { match: 'two', say: work({ tasks: [{ title: 'Look', request: 'LOOK at it' }] }) },
    ],
  });
  const { store } = c;
  store.addToBoard(PROJECT, 'Icons');
  store.addToBoard(PROJECT, 'Help page');
  const item = (title) => store.board(PROJECT).items.find((i) => i.title === title);
  store.setBoardNote(PROJECT, item('Help page').id, ' For new people. ');
  assert.equal(item('Help page').note, 'For new people.');
  store.setBoardNote(PROJECT, item('Help page').id, '');
  assert.equal(item('Help page').note, undefined);
  assert.equal(store.moveOnBoard(PROJECT, item('Help page').id, 'done'), 'done');
  assert.ok(item('Help page').doneAt);
  assert.equal(store.moveOnBoard(PROJECT, item('Help page').id, 'later'), 'put');
  assert.equal(item('Help page').doneAt, undefined);

  const number = numberOf(store.board(PROJECT), null, item('Icons'));
  store.setBoardNote(PROJECT, item('Icons').id, 'Square ones');
  assert.equal(store.moveOnBoard(PROJECT, item('Icons').id, 'now', 'Only the two big ones'), 'handOver');
  assert.deepEqual(store.handedCards(PROJECT), [item('Icons').id]);
  await waitFor(() => c.state('Icons') === 'ready', 'the task made of the card');
  const task = c.byTitle('Icons');
  const handed = c.sent().find((m) => m.text.includes('Do this from the board now: Icons')).text;
  assert.ok(handed.includes('Icons\nOnly the two big ones') && !handed.includes('Square ones'), 'the words stand in for the note');
  assert.deepEqual([item('Icons').task, numberOf(store.board(PROJECT), task.id)], [task.id, number]);
  assert.deepEqual(store.handedCards(PROJECT), []);
  assert.equal(store.anyTask('#' + number, PROJECT).id, task.id);
  // A note on a task is kept beside it and shows on the same card.
  store.setBoardNote(PROJECT, task.id, 'Round ones');
  assert.deepEqual([item('Icons').note, store.boardRows(PROJECT).filter((r) => r.title === 'Icons').length], ['Round ones', 1]);

  assert.equal(store.moveOnBoard(PROJECT, task.id, 'done'), 'close');
  assert.equal(await store.finishFromBoard(task.id), 'merge', 'there is something to merge, so the window asks');
  assert.equal(c.state('Icons'), 'ready');
  const merged = await store.mergeTask(task.id, 'Draw icons');
  assert.ok(merged.merged, JSON.stringify(merged));
  assert.equal(c.state('Icons'), 'merged');
  assert.equal(sh(c.dir, 'branch', '--list', 'backroom/*'), '', 'its branch is gone');
  assert.ok(fs.existsSync(c.dir + '/icon.txt'));

  store.openChat(PROJECT, 'two');
  await waitFor(() => c.state('Look') === 'ready' || c.state('Look') === 'done', 'the second');
  if (c.state('Look') === 'ready') assert.equal(await store.finishFromBoard(c.byTitle('Look').id), null);
  await waitFor(() => c.state('Look') === 'done', 'closed without a merge');
});

test('board: a place is kept in the file, and lost when the work begins', async (t) => {
  const c = open(t, {
    replies: [
      { match: 'has ended', say: 'It is done.' },
      { match: 'go', say: work({ tasks: [{ title: 'First', request: 'DRAW it' }, { title: 'Second', request: 'PAINT it', after: ['First'] }] }) },
      { match: 'DRAW', say: 'Drawn.', write: { 'icon.txt': 'x' } },
      { match: 'PAINT', say: 'Painted.', write: { 'paint.txt': 'x' } },
    ],
  });
  const { store } = c;
  store.openChat(PROJECT, 'go');
  await waitFor(() => c.state('First') === 'ready', 'the first');
  const [first, second] = [c.byTitle('First').id, c.byTitle('Second').id];
  const place = (id) => store.boardRows(PROJECT).find((r) => r.id === id).place;
  assert.deepEqual([place(first), place(second)], ['now', 'soon']);
  assert.equal(store.moveOnBoard(PROJECT, first, 'later'), 'put');
  assert.equal(store.moveOnBoard(PROJECT, second, 'later'), 'put');
  assert.deepEqual([place(first), place(second), c.byTitle('Second').paused], ['later', 'later', true]);
  const saved = JSON.parse(fs.readFileSync(store.boardFile(PROJECT), 'utf8'));
  assert.deepEqual(saved.places, { [first.toLowerCase()]: 'later', [second.toLowerCase()]: 'later' });

  assert.equal(store.moveOnBoard(PROJECT, first, 'now'), 'bringBack');
  assert.equal(place(first), 'now');
  // Started by the owner, with something to add: that belongs to what it is asked.
  assert.equal(store.moveOnBoard(PROJECT, second, 'now', '用红色'), 'start');
  await waitFor(() => c.state('Second') === 'ready', 'the second');
  assert.match(c.byTitle('Second').request, /^PAINT it[\s\S]*\n\n后来补充：用红色$/);
  assert.equal(placeOf(store.board(PROJECT), second), null);

  // A file from before has no places.
  delete saved.places;
  fs.writeFileSync(store.boardFile(PROJECT), JSON.stringify(saved));
  store.boards.delete(PROJECT);
  store.loadBoard(PROJECT);
  assert.deepEqual([store.board(PROJECT).places, place(second), store.boardProblems.size], [{}, 'now', 0]);
});

test('board: Triage moves cards when it is asked to, and only what moved is said', async (t) => {
  const c = open(t, { replies: [{ match: 'go', say: work({ tasks: [{ title: 'Page', request: 'DRAW it' }] }) }, { match: 'DRAW', say: 'Drawn.', write: { 'icon.txt': 'x' } }, { match: 'now: Icons', say: 'I closed it.' }] });
  const { store } = c;
  store.openChat(PROJECT, 'go');
  await waitFor(() => c.state('Page') === 'ready', 'the task');
  const chat = store.sessionFor(store.chatSelection(PROJECT));
  await waitFor(() => !chat.busy, 'quiet');
  store.addToBoard(PROJECT, 'Icons');
  store.addToBoard(PROJECT, 'Help page');
  const item = (title) => store.board(PROJECT).items.find((i) => i.title === title);
  const place = (title) => store.boardRows(PROJECT).find((r) => r.title === title).place;
  const notes = () => chat.items.filter((i) => i.type === 'note').map((i) => i.text);
  const take = (changes, more) => store.takeBoard(changes, PROJECT, chat, more);

  const short = '#' + item('Help page').id.slice(0, 6).toLowerCase();
  take([{ item: '#' + numberOf(store.board(PROJECT), null, item('Icons')), move: 'soon' }, { item: short, move: 'Done' }, { item: 'Page', move: 'later' }]);
  assert.deepEqual([place('Icons'), place('Help page'), place('Page')], ['soon', 'done', 'later']);
  const said = notes().pop();
  for (const words of ['“Icons” → Soon', '“Help page” → Done', '“Page” → Later']) assert.ok(said.startsWith('On the board: ') && said.includes(words), said);

  // What cannot be done is said, and nothing changes.
  const before = JSON.stringify(store.board(PROJECT));
  for (const [change, words] of [
    [{ item: '#99', move: 'soon' }, /no card “#99”/],
    [{ item: 'Icons', move: 'today' }, /no list “today”/],
    [{ item: 'Icons', move: 'now' }, /was not started/],
    [{ item: 'Page', move: 'done' }, /only the owner merges or discards it/],
    [{ item: 'Page', done: true }, /only the owner merges or discards it/],
  ]) {
    const count = notes().length;
    take([change]);
    assert.match(notes().slice(count).join('\n'), words);
    assert.ok(!notes().slice(count).some((n) => n.startsWith('On the board:')), words);
  }
  take([{ item: 'Icons', move: 'later' }], { alone: true });
  assert.match(notes().pop(), /only when the owner asks/);
  assert.equal(JSON.stringify(store.board(PROJECT)), before);

  // It was given a card and only says that it did something.
  store.moveOnBoard(PROJECT, item('Icons').id, 'now');
  await waitFor(() => notes().some((n) => n.includes('is still on the board as it was')), 'the truth');
  await waitFor(() => !store.handedCards(PROJECT).length, 'the card back');
  assert.equal(place('Icons'), 'soon', 'it goes back to where it was');
});

test('board: a task at work is stopped by moving it out of Now, and goes on with what is added', async (t) => {
  const c = open(t, {
    replies: [
      { match: 'go', say: work({ tasks: [{ title: 'Page', request: 'DRAW it' }] }) },
      { match: 'The owner adds: in red', say: 'Done in red.', write: { 'icon.txt': 'x' } },
      { match: 'DRAW', say: 'I begin.', wait: true },
    ],
  });
  const { store } = c;
  store.openChat(PROJECT, 'go');
  await waitFor(() => c.byTitle('Page') && (store.liveTaskSession(c.byTitle('Page')) || { items: [] }).items.some((i) => i.text === 'I begin.'), 'its first words');
  const { id } = c.byTitle('Page');
  const row = () => store.boardRows(PROJECT).find((r) => r.id === id);
  assert.deepEqual([row().place, row().column], ['now', 'working']);
  assert.equal(store.moveOnBoard(PROJECT, id, 'done'), null, 'it is stopped first');
  assert.equal(store.moveOnBoard(PROJECT, id, 'later'), 'stop');
  await waitFor(() => c.state('Page') !== 'working', 'the stop');
  assert.deepEqual([row().place, row().column], ['later', 'later']);
  store.updateTask(id, { wasRunning: true });
  await waitFor(() => c.state('Page') === 'interrupted', 'as after a stop in the middle');
  assert.equal(store.moveOnBoard(PROJECT, id, 'now', 'in red'), 'goOn');
  await waitFor(() => c.state('Page') === 'ready', 'the rest');
  assert.deepEqual([row().place, placeOf(store.board(PROJECT), id)], ['now', null]);
});
