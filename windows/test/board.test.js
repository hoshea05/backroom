'use strict';
// The board as columns: every card's own number, and what dropping a card on a column does.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');

const { numberIn, numberOf, assignNumbers, moveOf, findItem, emptyBoard, boardRows } = require('../src/board');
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

test('board: what each column takes', () => {
  const task = (state, more) => ({ id: 'T', title: 't', state, ...more });
  const row = (t) => boardRows(emptyBoard(), [t])[0];
  const moves = (t) => ['needsYou', 'working', 'next', 'later', 'done'].map((c) => moveOf(row(t), c));
  assert.deepEqual(moves(task('ready')), [null, 'tellMore', null, null, 'close']);
  assert.deepEqual(moves(task('ready', { plan: {}, planWaits: true })), [null, 'nextPart', null, null, 'close']);
  assert.deepEqual(moves(task('ready', { plan: { result: { stopped: 'late' } }, planWaits: true })), [null, 'tellMore', null, null, 'close']);
  assert.deepEqual(moves(task('working')), [null, null, 'stop', null, null]);
  assert.deepEqual(moves(task('waiting')), [null, 'start', null, null, 'close']);
  assert.deepEqual(moves(task('interrupted')), [null, 'goOn', null, null, 'close']);
  assert.deepEqual(moves(task('merged')), [null, null, null, null, null]);
  assert.deepEqual(moves(task('discarded')), [null, null, 'reopen', null, null]);

  const later = { items: [{ id: 'I', title: 'x' }] };
  const item = (board, handed) => boardRows(board, [], handed)[0];
  assert.deepEqual(['working', 'next', 'done'].map((c) => moveOf(item(later), c)), ['handOver', 'handOver', 'done']);
  assert.equal(moveOf(item(later, ['I']), 'done'), null, 'Triage has it already');
  assert.deepEqual(['later', 'next'].map((c) => moveOf(item({ items: [{ id: 'I', title: 'x', doneAt: 1 }] }), c)), ['later', 'handOver']);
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
  assert.equal(store.moveOnBoard(PROJECT, item('Help page').id, 'later'), 'later');
  assert.equal(item('Help page').doneAt, undefined);

  const number = numberOf(store.board(PROJECT), null, item('Icons'));
  assert.equal(store.moveOnBoard(PROJECT, item('Icons').id, 'next'), 'handOver');
  assert.deepEqual(store.handedCards(PROJECT), [item('Icons').id]);
  await waitFor(() => c.state('Icons') === 'ready', 'the task made of the card');
  const task = c.byTitle('Icons');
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
