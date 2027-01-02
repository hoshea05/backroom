'use strict';
// Triage gives work to the right one, speaks up by itself, and keeps the board; dates only count
// when the owner has said them. Mirrors TriageTest.swift.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const blocks = require('../src/blocks');
const { GENERAL_ID, selKey } = require('../src/store');
const { Day, applyChange, setDates, isSaid, timeRange, newItem, boardRows, shortItemId } = require('../src/board');
const { open, waitFor, work, plan, PROJECT } = require('./fixtures/workspace');

const HEARD = ['登录页下周五前要做完，别的不急。', 'Ship the export by March 3rd, please'];

test('board: only dates the owner has said', () => {
  for (const quote of ['下周五前', '“by March 3rd”']) assert.ok(isSaid(quote, HEARD), quote);
  for (const quote of ['这周日前', null, '', '别的不急', 'ship the export']) assert.equal(isSaid(quote, HEARD), false, String(quote));
  assert.deepEqual(['2026-02-30', 'soon', '2026-02-28', '2026-2-8'].map(Day.isValid), [false, false, true, false]);
  assert.equal(Day.between('2026-12-30', '2027-01-02'), 3);
  assert.equal(Day.adding(2, '2026-12-30'), '2027-01-01');
  assert.equal(Day.text(Day.date('2026-12-30')), '2026-12-30');

  const b = { items: [] };
  assert.equal(applyChange(b, { title: '登录页', due: '2027-01-01', said: '下周五前' }, null, HEARD), true);
  assert.equal(b.items[0].due, '2027-01-01');
  // Without their words the item comes, the date does not.
  assert.equal(applyChange(b, { title: '导出', start: '2027-01-03', due: '2027-01-08', said: '两周内' }, null, HEARD), false);
  assert.deepEqual([b.items.length, b.items[1].due, b.items[1].start], [2, undefined, undefined]);
  applyChange(b, { title: '导出', note: 'CSV' }, null, HEARD);
  assert.deepEqual([b.items.length, b.items[1].note], [2, 'CSV'], 'the same title is the same thing');

  setDates(b.items[0], { start: '2027-01-02', due: '2027-01-05', byHand: true });
  applyChange(b, { item: `[${shortItemId(b.items[0])}]`, due: '2027-01-01', said: '下周五前' }, null, HEARD);
  assert.deepEqual([b.items[0].start, b.items[0].due], ['2027-01-02', '2027-01-05'], "the owner's own change stays");
  applyChange(b, { item: '登录页', due: '2027-03-03', said: 'by March 3rd' }, null, HEARD);
  assert.deepEqual([b.items[0].due, b.items[0].byHand], ['2027-03-03', undefined], 'until they say something new');
  setDates(b.items[0], { start: '2027-04-01', due: '2027-03-03', byHand: true });
  assert.deepEqual([b.items[0].start, b.items[0].due], [undefined, '2027-03-03'], 'a start after the end is dropped');

  applyChange(b, { item: '导出', done: true }, null, HEARD);
  assert.ok(b.items[1].doneAt);
  applyChange(b, { item: '导出', remove: true }, null, HEARD);
  applyChange(b, { item: 'x1', done: true }, null, HEARD);
  assert.equal(b.items.length, 1, 'an unknown id adds nothing');
  // A task is there by itself; it cannot be removed and only gets an entry for a date or a note.
  const task = { id: 'T1', title: 'Page' };
  assert.equal(applyChange(b, { item: 'Page', title: 'Page' }, task, HEARD), true);
  assert.equal(b.items.length, 1);
  assert.equal(applyChange(b, { item: 'Page', note: 'x', due: '2027-01-01', said: '月底' }, task, HEARD), false);
  assert.deepEqual([b.items[1].note, b.items[1].due], ['x', undefined], 'the note stays without the date');
  applyChange(b, { item: 'Page', due: '2027-01-01', said: '下周五前' }, task, HEARD);
  applyChange(b, { item: 'Page', remove: true }, task, HEARD);
  assert.equal(b.items[1].task, 'T1');

  const fit = timeRange('fit', b.items, '2027-02-01');
  assert.ok(fit.first < '2027-01-01' && fit.last > '2027-03-03', JSON.stringify(fit));
  assert.deepEqual(timeRange('weeks', [], '2027-01-01'), { first: '2026-12-30', last: '2027-01-14' });
});

test('board: what Triage writes is read, and nothing new is not shown', () => {
  const said =
    '好。\n\n' +
    work({
      tasks: [{ title: 'Check it', request: 'Look.', role: 'reviewer', about: 'abc123' }],
      board: [{ title: 'Later', note: 'One day.' }, { item: 'x1', done: true }, { note: 'nothing' }],
    });
  const read = blocks.parseWork(said);
  assert.equal(read.tasks[0].about, 'abc123');
  assert.deepEqual(read.board.map((c) => [c.item, c.title, c.done]), [[null, 'Later', null], ['x1', null, true]]);
  assert.equal(blocks.visibleText('NOTHING-NEW'), '');
  assert.equal(blocks.visibleText('NOTHING-NEW.'), '');
  assert.ok(blocks.visibleText('There is nothing new here.'));
});

test('Triage gives out the work, speaks up by itself and keeps the board', async (t) => {
  const go = path.join(os.tmpdir(), `backroom-go-${process.pid}`);
  const more = go + '-more';
  t.after(() => [go, more].forEach((f) => fs.rmSync(f, { force: true })));
  const handOut = work({
    tasks: [
      { title: '登录页', request: 'BUILD the login page' },
      { title: '查登录方式', request: 'LOOKUP which sign-in', role: 'researcher' },
      { title: '导出 CSV', request: 'ASK_QUESTION build the export' },
    ],
    board: [
      { title: '登录页', due: '2027-01-01', said: '下周五前' },
      { title: '深色模式', note: '以后再做。', due: '2027-02-01', said: '二月一号前' },
      { title: '帮助页', note: '写给新用户看。' },
    ],
  });
  const c = open(t, {
    replies: [
      { match: 'has ended', say: '都做完了，满意就点 Merge。' },
      { match: 'made progress', say: '登录页的表单已经能用，接下来做出错提示。' },
      { match: 'waits for an answer', say: '导出那件事在等你选分隔符，建议用逗号。' },
      { match: 'no sign of life', say: '登录页那边没有动静了。' },
      { match: '做登录页', say: handOut },
      { match: 'LOOKUP', say: 'Use the system sign-in, see a.txt:1.' },
      { match: 'BUILD', say: 'The form works.', then: { until: more, say: 'The form works. Now the messages.', then: { until: go, write: { 'login.txt': 'x' } } } },
    ],
  });
  const { store } = c;
  store.reportDelay = 300;
  Object.assign(store.followPace, { progress: 400, part: 250, question: 300, quiet: 1e9 });
  const inChat = (words) => c.sent().filter((m) => m.text.includes(words)).length;
  const follow = setInterval(() => store.tasks.forEach((x) => x.phase === 'active' && store.follow(x)), 50);
  t.after(() => clearInterval(follow));

  assert.deepEqual(store.helpers(PROJECT).map((r) => r.name), ['researcher', 'reviewer', 'tester']);
  assert.match(store.agentSetup(PROJECT, 'researcher').prompt, /change no files/);
  assert.deepEqual(store.agentSetup(PROJECT, 'coder'), { prompt: null, agents: null });
  assert.match(store.agentSetup(PROJECT, 'triage').prompt, /- reviewer: /);

  store.openChat(PROJECT, '做登录页，下周五前要做完。先查一下用哪种登录方式，再加个 CSV 导出。深色模式以后再说。');
  await waitFor(() => store.board(PROJECT).items.length === 3, 'the board');
  assert.equal(store.tasks.length, 3);
  assert.equal(inChat('The board is still empty'), 1);
  assert.ok(inChat('Today is ' + Day.today()) >= 1);
  const item = (title) => store.board(PROJECT).items.find((i) => i.title === title);
  assert.deepEqual([item('登录页').task, item('登录页').due], [c.byTitle('登录页').id, '2027-01-01']);
  assert.deepEqual([item('深色模式').due, item('深色模式').said], [undefined, undefined], 'the made-up date is left out');
  assert.equal(c.byTitle('查登录方式').role, 'researcher');

  await waitFor(() => c.state('查登录方式') === 'done', 'the answer to need no click');
  assert.equal(inChat('Its last words:\nUse the system sign-in'), 1);
  // Only words that are new since the last look are progress.
  await waitFor(() => /The form works/.test((store.followed.get(c.byTitle('登录页').id) || {}).words), 'the first words');
  fs.writeFileSync(more, '');
  await waitFor(() => inChat('made progress') === 1, 'progress');
  const chat = store.sessionFor(store.chatSelection(PROJECT));
  await waitFor(() => chat.items.some((i) => i.type === 'assistant' && i.text.includes('接下来做出错提示')), "Triage's words");
  assert.equal(inChat('Left out last time'), 1);
  assert.equal(store.boardRefused.size, 0);
  await waitFor(() => inChat('waits for an answer') === 1 && inChat('Which direction?\n- Alpha: first way') === 1, 'the question');
  // The chat stays in view beside the board, but not behind another project.
  store.select({ kind: 'board', projectId: PROJECT });
  assert.equal(store.chatBeside().projectId, PROJECT);
  store.newTask(GENERAL_ID);
  store.followPace.quiet = 1000;
  await waitFor(() => inChat('no sign of life') === 1, 'silence');
  await waitFor(() => store.triageUnread.has(PROJECT) && !chat.isThinking, 'something new');
  assert.equal(store.projectState(PROJECT).state, 'needsYou');
  const column = Object.fromEntries(
    boardRows(store.board(PROJECT), store.serializeState().tasks).map((r) => [r.title, r.column])
  );
  assert.deepEqual(column, { 登录页: 'working', '导出 CSV': 'needsYou', 深色模式: 'later', 查登录方式: 'done', 帮助页: 'later' });
  await new Promise((r) => setTimeout(r, 400));
  assert.deepEqual([inChat('no sign of life'), inChat('waits for an answer')], [1, 1], 'nothing is told twice');

  store.openChat(PROJECT);
  assert.equal(store.triageUnread.size, 0, 'looking at it is enough');
  const asking = store.liveTaskSession(c.byTitle('导出 CSV'));
  asking.answerQuestion(asking.pending[0], { 'Which direction?': 'Alpha' });
  assert.deepEqual(asking.answersGiven, ['Alpha']);
  fs.writeFileSync(go, '');
  await waitFor(() => inChat('“登录页” has ended') === 1 && inChat('“导出 CSV” has ended') === 1, 'both ends');
  assert.ok(inChat('No other task is at work') >= 1);
  await waitFor(() => !chat.busy && !store.reports.has(PROJECT), 'quiet');

  // By itself it starts only a few.
  store.startedAlone.set(PROJECT, 2);
  store.reportTurns.add(PROJECT);
  chat.turnText = work({ tasks: [{ title: 'Third', request: 'LOOKUP a', role: 'Reviewer', about: '登录页' }, { title: 'Fourth', request: 'LOOKUP b' }] });
  store.takeWork(PROJECT, chat);
  await waitFor(() => c.byTitle('Third'), 'the third');
  const { request } = c.byTitle('Third');
  const login = c.byTitle('登录页');
  assert.ok(request.includes(`git -C "${login.worktree}" diff ${login.baseCommit}`) && request.includes('BUILD the login page'), request);
  assert.equal(c.byTitle('Fourth'), undefined);
  assert.match(chat.items.filter((i) => i.type === 'note').pop().text, /^Not started without you: “Fourth”/);
  await waitFor(() => c.state('Third') === 'done', 'the third to end');

  // The owner's own changes, and what is on disk is what the Mac reads.
  store.setBoardDates(PROJECT, item('帮助页').id, { due: '2027-01-20' });
  store.setBoardDates(PROJECT, c.byTitle('导出 CSV').id, { due: '2027-01-21' });
  store.addToBoard(PROJECT, '  图标 ');
  const saved = JSON.parse(fs.readFileSync(store.boardFile(PROJECT), 'utf8')).items;
  const of = (title) => saved.find((i) => i.title === title);
  assert.equal(of('帮助页').byHand, true);
  assert.equal(of('导出 CSV').task, c.byTitle('导出 CSV').id);
  assert.ok(Math.abs(of('图标').createdAt + 978307200 - Date.now() / 1000) < 60);
  const before = store.board(PROJECT);
  store.boards.delete(PROJECT);
  store.loadBoard(PROJECT);
  assert.deepEqual(JSON.parse(JSON.stringify(store.board(PROJECT))), JSON.parse(JSON.stringify(before)));
  // Its words in the message that starts something from the board are not the owner's.
  const fromBoard = { items: [{ type: 'user', text: 'Do this from the board now: 图标\n3 月前' }], answersGiven: [] };
  store.takeBoard([{ item: '图标', due: '2027-03-01', said: '3 月前' }], PROJECT, fromBoard);
  assert.deepEqual([item('图标').due, store.boardRefused.get(PROJECT)], [undefined, ['图标']]);
  store.setBoardDone(PROJECT, item('图标').id, true);
  assert.ok(item('图标').doneAt);
  store.removeFromBoard(PROJECT, item('图标').id);
  assert.equal(item('图标'), undefined);
});

test('a project role of the same name wins, and news about a task that moved on is dropped', async (t) => {
  const c = open(t, { replies: [{ match: 'Hello', say: 'Hi.' }] });
  const { store } = c;
  store.saveSetup(PROJECT, { ...store.setup(PROJECT), summary: 'A shop.', roles: [{ name: 'tester', description: 'mine', prompt: 'MY WAY', tools: null }] });
  assert.deepEqual(store.helpers(PROJECT).map((r) => [r.name, r.description === 'mine']), [['tester', true], ['researcher', false], ['reviewer', false]]);
  assert.match(store.agentSetup(PROJECT, 'tester').prompt, /MY WAY/);
  const reviewer = store.agentSetup(PROJECT, 'reviewer');
  assert.match(reviewer.prompt, /A shop\.[\s\S]*project's Reviewer: Look for real mistakes/);
  assert.deepEqual(Object.keys(JSON.parse(reviewer.agents)), ['tester'], 'the built-in ones are no sub-agents');

  store.addReport(PROJECT, { id: 'gone', kind: 'progress', text: 'OLD NEWS', state: 'working' });
  assert.equal(store.reports.has(PROJECT), false);
  assert.equal(store.reportTurns.size, 0);
  // An end is never replaced by news from before it.
  store.missingKey = () => 'no key';
  for (const kind of ['progress', 'stuck', 'ended', 'progress']) store.addReport(PROJECT, { id: 'T', kind, text: kind });
  assert.deepEqual(store.reports.get(PROJECT).map((r) => r.kind), ['ended', 'progress']);
  assert.equal(c.sent().length, 0);
});

test('a task that was cut off is told when Triage is opened, and the plan is part of the progress', async (t) => {
  const c = open(t, {
    replies: [
      { match: 'Start it', say: work({ tasks: [{ title: 'Big', request: 'LARGE thing' }] }) },
      { match: 'LARGE', say: plan([{ title: 'First' }, { title: 'Second' }]) },
      { match: 'Part 1 of 2', say: 'One.', wait: true },
    ],
  });
  const { store } = c;
  store.sendActive('Start it', []);
  await waitFor(() => c.state('Big') === 'working' && c.byTitle('Big').plan && c.byTitle('Big').plan.state === 'working', 'part one');
  const task = () => c.byTitle('Big');
  await waitFor(() => store.liveTaskSession(task()).items.some((i) => i.text === 'One.'), 'its words');
  store.followed.set(task().id, { told: Date.now() - 11 * 60 * 1000, words: '', part: 0 });
  store.follow(task());
  await waitFor(() => c.sent().some((m) => m.text.includes('It is at part 1 of 2: First.')), 'the part');
  // While the owner looks at the task itself, Triage keeps quiet.
  store.select({ kind: 'task', projectId: PROJECT, id: task().id });
  store.tell(task(), 'progress', 'LOOKING');
  assert.equal(store.reports.has(PROJECT), false);

  // Backroom was closed in the middle of it.
  store.sessions.get(selKey({ kind: 'task', projectId: PROJECT, id: task().id })).stop();
  store.sessions.delete(selKey({ kind: 'task', projectId: PROJECT, id: task().id }));
  store.updateTask(task().id, { wasRunning: true });
  assert.equal(c.state('Big'), 'interrupted');
  store.openChat(PROJECT);
  await waitFor(() => c.sent().some((m) => /has ended: Interrupted\.[\s\S]*with Continue on its card/.test(m.text)), 'the report');
});
