'use strict';
// The part of AppStore behind a project's board: reading and saving it, what Triage and the owner
// change, and what Triage is told about it. Mirrors BoardActions.swift and BoardMove.swift; the rules
// are in board.js.

const path = require('path');
const { readJson, readChecked, writeJson } = require('./jsonfile');
const { isOpen, shortId } = require('./taskstore');
const git = require('./worktree');
const { Day, PLACES, trimName, shortIdIn, shortItemId, newItem, emptyBoard, numberIn, numberOf, assignNumbers } = require('./board');
const { placeOf, setPlace, boardRows, moveOf, findItem, applyChange, obstacle, setDates } = require('./board');
const { isInternal } = require('./sessions');
const { ENGLISH, isChinese, sayFor, sayOf } = require('./say');

// The Mac writes moments as seconds since 2001.
const EPOCH_2001 = 978307200000;
const FROM_BOARD = ['Do this from the board now: ', '现在做看板上的这件事：'];
const boardStart = (text) => FROM_BOARD.find((start) => text.startsWith(start)) || '';
const TIMES = ['doneAt', 'createdAt'];

// { board, unreadable }: no board and nothing unreadable = there is no file yet.
function readBoard(file) {
  const { data, unreadable = null } = readChecked(file, (d) => Array.isArray(d.items));
  if (!data) return { board: null, unreadable };
  const items = data.items
    .filter((i) => i && typeof i.id === 'string' && typeof i.title === 'string')
    .map((i) => {
      const item = { ...i };
      for (const k of TIMES) if (typeof i[k] === 'number') item[k] = Math.round(i[k] * 1000 + EPOCH_2001);
      return item;
    });
  const numbers = Object.fromEntries(Object.entries(data.numbers || {}).filter(([, n]) => Number.isInteger(n) && n > 0));
  const places = Object.fromEntries(Object.entries(data.places || {}).filter(([, place]) => place === 'soon' || place === 'later'));
  return { board: { items, nextNumber: Number(data.nextNumber) || 1, numbers, places }, unreadable };
}

function writeBoard(file, board) {
  const items = board.items.map((i) => {
    const item = { ...i };
    for (const k of TIMES) if (typeof i[k] === 'number') item[k] = (i[k] - EPOCH_2001) / 1000;
    return item;
  });
  return writeJson(file, { ...board, items }, { indent: 2 });
}

// What the owner picked in an old conversation: Claude Code writes `"question"="answer"`.
function oldAnswers(item) {
  if (item.type !== 'tool' || item.name !== 'AskUserQuestion' || item.isError || typeof item.result !== 'string') return [];
  return item.result.split('"="').slice(1).map((piece) => piece.split('"')[0]);
}

module.exports = {
  boardFile(projectId) {
    return path.join(path.dirname(this.teamStore.file(projectId)), 'board.json');
  },

  // Read once; null until something was put on it.
  loadBoard(projectId) {
    if (this.boards.has(projectId)) return;
    const { board, unreadable } = readBoard(this.boardFile(projectId));
    if (board) assignNumbers(board, this.boardTasks(projectId));
    this.boards.set(projectId, board);
    if (unreadable) this.boardProblem(projectId, { unreadable });
  },

  board(projectId) {
    return this.boards.get(projectId) || emptyBoard();
  },

  boardTasks(projectId) {
    return [...this.tasksIn(projectId, true), ...this.tasksIn(projectId, false)];
  },

  // What went wrong with the board's file, shown on the board: { unreadable: { path, moved }, unsaved }.
  // The two are apart: a later save can work while the file from before still cannot be read.
  boardProblem(projectId, change) {
    const now = { ...this.boardProblems.get(projectId), ...change };
    if (now.unreadable || now.unsaved) this.boardProblems.set(projectId, now);
    else this.boardProblems.delete(projectId);
  },

  // Everything on the board, grouped the way it is shown.
  boardRows(projectId) {
    const tasks = this.boardTasks(projectId).map((t) => this.taskView(t));
    return boardRows(this.board(projectId), tasks, this.handedCards(projectId));
  },

  handedCards(projectId) {
    return [...(this.boardHanded.get(projectId) || new Map()).keys()];
  },

  changeBoard(projectId, change) {
    const before = this.boards.get(projectId) || null;
    const board = structuredClone(before || emptyBoard());
    change(board);
    assignNumbers(board, this.boardTasks(projectId));
    if (before && JSON.stringify(before) === JSON.stringify(board)) return;
    this.boards.set(projectId, board);
    this.boardProblem(projectId, { unsaved: !writeBoard(this.boardFile(projectId), board) });
    this.emitState();
  },

  // Gives a new task its number now, so Triage can name it in the same turn.
  ensureTaskNumber(t) {
    if (!numberOf(this.board(t.projectID), t.id)) this.changeBoard(t.projectID, () => {});
  },

  // Up to 0.5.3 the Mac had a chat of its own for the board. Its conversations are still on disk; they
  // stay out of the history.
  loadBoardChat(projectId) {
    const { current, old } = readJson(path.join(path.dirname(this.boardFile(projectId)), 'board-chat.json'), {});
    this.boardChats.set(projectId, new Set([...(Array.isArray(old) ? old : []), current].filter(Boolean)));
  },

  // What Triage wants changed, after its new tasks exist.
  takeBoard(changes, projectId, s, { alone = false } = {}) {
    // What follows FROM_BOARD is the board's, not the owner's.
    const written = s.items.filter((i) => i.type === 'user' && !boardStart(i.text)).map((i) => i.text);
    const heard = [...written, ...s.answersGiven, ...s.items.flatMap(oldAnswers)];
    const refused = [];
    const failed = [];
    const moved = [];
    const open = new Set(this.board(projectId).items.filter((i) => !i.doneAt).map((i) => i.id));
    this.changeBoard(projectId, (board) => {
      for (const c of changes) {
        const task = [c.item, c.title].filter(Boolean).map((name) => this.anyTask(name, projectId)).find(Boolean) || null;
        const why = obstacle(board, c, !!task);
        if (why) failed.push(why);
        if (!applyChange(board, c, task, heard)) refused.push(c.title || c.item);
      }
    });
    if (refused.length) this.boardRefused.set(projectId, refused);
    for (const i of this.board(projectId).items) if (i.doneAt && open.has(i.id)) moved.push(`“${i.title}” → Done`);
    for (const c of changes.filter((x) => x.move)) {
      const why = this.moveCard(c, projectId, alone);
      if (why) failed.push(why);
      else moved.push(`“${(this.cardRow(c, projectId) || {}).title || c.item || c.title}” → ${PLACES[c.move.toLowerCase()]}`);
    }
    // Said by Backroom, so it is only ever what really happened.
    if (moved.length) s.appendNote('On the board: ' + moved.join(', '));
    for (const why of failed) this.trouble(why, projectId, s);
  },

  // The card a change by Triage is about.
  cardRow(c, projectId) {
    const rows = this.boardRows(projectId);
    for (const name of [c.item, c.title].filter(Boolean)) {
      const item = findItem(this.board(projectId), name);
      const task = this.anyTask(name, projectId);
      const row = (item && rows.find((r) => r.item && r.item.id === item.id)) || (task && rows.find((r) => r.id === task.id));
      if (row) return row;
    }
    return null;
  },

  // Moves a card for Triage. Returns why it could not, in words for the owner and Triage.
  moveCard(c, projectId, alone) {
    const place = c.move.toLowerCase();
    if (!Object.hasOwn(PLACES, place)) return `Not moved: there is no list “${c.move}”. The lists are now, soon, later and done.`;
    const row = this.cardRow(c, projectId);
    if (!row) return `Not moved: there is no card “${c.item || c.title}” on the board.`;
    if (alone) return `“${row.title}” was not moved: cards are moved only when the owner asks.`;
    if (row.place === place) return null;
    if (!row.task && place === 'now') return `“${row.title}” was not started: it needs a task with the same title.`;
    if (row.task && place === 'done') return `“${row.title}” was not closed: it is a task, and only the owner merges or discards it.`;
    return this.moveOnBoard(projectId, row.id, place) ? null : `“${row.title}” cannot be moved to ${PLACES[place]}.`;
  },

  // Cards the owner gave to Triage that it neither started nor changed. It may have said that it closed
  // one: only the board counts, so the owner and Triage are both told.
  tellUntouched(cards, before, projectId, s) {
    const now = this.board(projectId);
    for (const id of cards) {
      const item = now.items.find((i) => i.id === id);
      const same = item && JSON.stringify(item) === JSON.stringify(before.items.find((i) => i.id === id)) && placeOf(now, id) === placeOf(before, id);
      if (!same || item.task || item.doneAt) continue;
      this.trouble(`${this.cardLabel(projectId, null, item)}“${item.title}” is still on the board as it was: nothing was started, moved or closed.`, projectId, s);
    }
  },

  // A message as the agent of a task gets it: what the board wrote, in the language of the owner.
  boardWords(text, say) {
    const start = boardStart(text);
    return start ? say(...FROM_BOARD) + text.slice(start.length) : text;
  },

  // What Backroom adds to messages in this project is in the owner's language. `message` is one that is
  // just being sent.
  say(projectId, message = '') {
    const s = this.sessionFor(this.chatSelection(projectId));
    const items = s ? s.items : [];
    const wrote = items.some((i) => i.type === 'user' && i.text);
    if (message && !isInternal(message) && (!wrote || isChinese(message))) return sayFor(message);
    const titles = [...this.tasksIn(projectId, true), ...this.board(projectId).items].map((x) => x.title);
    return wrote || !titles.length ? sayOf(items, this.systemSay) : sayFor(titles);
  },

  // A task of the project by its card's number (#12), its short id or its title, open ones first.
  anyTask(name, projectId) {
    const key = trimName(name).toLowerCase();
    const id = shortIdIn(name);
    const all = this.boardTasks(projectId);
    return this.numberedTask(name, all) || all.find((t) => shortId(t) === id || t.title.toLowerCase() === key) || null;
  },

  numberedTask(name, tasks) {
    const n = numberIn(name);
    return (n && tasks.find((t) => numberOf(this.board(t.projectID), t.id) === n)) || null;
  },

  // "#12 ", or nothing while it has no number.
  cardLabel(projectId, taskId, item = null) {
    const n = numberOf(this.board(projectId), taskId, item);
    return n ? `#${n} ` : '';
  },

  // A task that was on the list for later takes its place there, dates included.
  linkBoard(t) {
    const waits = (i) => !i.task && !i.doneAt && i.title.toLowerCase() === t.title.toLowerCase();
    if (!this.board(t.projectID).items.some(waits)) return;
    this.changeBoard(t.projectID, (board) => {
      const item = board.items.find(waits);
      setPlace(board, item.id, null);
      item.task = t.id;
    });
  },

  // What Triage has to know about the board with every message.
  boardContext(projectId, say = ENGLISH) {
    const day = new Date().toLocaleDateString(say('en-US', 'zh-CN'), { weekday: 'long' });
    const out = [say(`Today is ${Day.today()}, ${day}.`, `今天是 ${Day.today()}，${day}。`)];
    if (!this.boards.get(projectId)) {
      out.push(
        say(
          "The board is still empty. In this turn, add what this conversation and the project's own files (README, TODO, roadmap) say is still to do, if anything.",
          '看板还是空的。这一轮里，把这段对话和项目自己的文件（README、TODO、roadmap）里写着还没做的事加上去，没有就不加。'
        )
      );
      return out;
    }
    const board = this.board(projectId);
    const { items } = board;
    const dates = ({ start, due, byHand }) => {
      if (!due) return '';
      return say(
        ` (${start ? start + ' to ' : 'due '}${due}${byHand ? ', set by the owner' : ''})`,
        `（${start ? `${start} 到 ${due}` : `${due} 前做完`}${byHand ? '，用户自己定的' : ''}）`
      );
    };
    const waiting = items.filter((i) => !i.task && !i.doneAt);
    const isSoon = (i) => placeOf(board, i.id) === 'soon';
    const cards = (title, list) => {
      if (list.length) out.push(title, ...list.slice(0, 40).map((i) => `- ${this.cardLabel(projectId, null, i)}[${shortItemId(i)}] ${i.title}${dates(i)}`));
    };
    cards(say('On the board for soon:', '看板上 Soon 里的：'), waiting.filter(isSoon));
    cards(say('On the board for later:', '看板上 Later 里的：'), waiting.filter((i) => !isSoon(i)));
    const dated = items.filter((i) => i.due && i.task && this.task(i.task) && isOpen(this.task(i.task)));
    if (dated.length) out.push(say('Dates of open tasks:', '开着的任务的日期：'), ...dated.map((i) => `- ${this.cardLabel(projectId, i.task, i)}${i.title}${dates(i)}`));
    const refused = this.boardRefused.get(projectId);
    if (refused) {
      this.boardRefused.delete(projectId);
      out.push(
        say(
          `Left out last time, because "said" was not in the owner's words: the dates of ${refused.join(', ')}.`,
          `上次没有记下这些事的日期，因为 "said" 里的话用户没有说过：${refused.join('、')}。`
        )
      );
    }
    return out;
  },

  // MARK: What the owner does

  // Has Triage go through the conversation and the project once more.
  refreshBoard(projectId) {
    const s = this.sessionFor(this.chatSelection(projectId));
    if (!s || s.isThinking) return;
    const noKey = this.missingKey();
    if (noKey) {
      this.notice(noKey);
      return;
    }
    this.ownerIsHere(projectId);
    s.appendNote('The board is being brought up to date.');
    s.sendWhenLoaded(
      this.say(projectId)(
        `<backroom-board>
The owner asks you to bring the board up to date. Compare it with this conversation, the open and closed tasks, \`git log --oneline -30\`
and what the project's own files (README, TODO, roadmap) list as still to do. Add what is missing, mark as done what is done, and remove what is
not wanted any more or listed twice. No new tasks. Then tell the owner in at most 3 lines what changed.
</backroom-board>`,
        `<backroom-board>
用户请你把看板更新到最新。对照这段对话、开着的和关掉的任务、\`git log --oneline -30\`，还有项目自己的文件（README、TODO、roadmap）里写着还没做的事。
补上漏的，做完的标成做完，不再需要的和重复的删掉。不要开新任务。然后用最多 3 行告诉用户改了什么。
</backroom-board>`
      ),
      this.activeProvider
    );
  },

  addToBoard(projectId, title) {
    const text = String(title || '').trim();
    if (text) this.changeBoard(projectId, (board) => board.items.push(newItem({ title: text })));
  },

  // Changes the item with this id; for a task without one it is made when there is something to keep.
  editItem(projectId, id, change, keeps = true) {
    this.changeBoard(projectId, (board) => {
      let item = board.items.find((i) => i.id === id || i.task === id);
      const t = item || !keeps ? null : this.task(id);
      if (t) board.items.push((item = newItem({ title: t.title, task: t.id })));
      if (item) change(item);
    });
  },

  // Sets or, without `due`, removes the dates of a row.
  setBoardDates(projectId, id, { start, due }) {
    this.editItem(projectId, id, (item) => setDates(item, { start, due, byHand: true }), !!(start || due));
  },

  // The owner's note on a card; an empty one removes it. A task's note is kept with the item linked to
  // it, so the card is not shown twice.
  setBoardNote(projectId, id, text) {
    const note = String(text || '').trim();
    this.editItem(projectId, id, (item) => {
      item.note = note || undefined;
    }, !!note);
  },

  setBoardDone(projectId, id, done) {
    this.editItem(projectId, id, (item) => {
      if (!item.task) item.doneAt = done ? Date.now() : undefined;
    });
  },

  removeFromBoard(projectId, id) {
    this.changeBoard(projectId, (board) => {
      board.items = board.items.filter((i) => i.id !== id);
      setPlace(board, id, null);
    });
  },

  // MARK: Moving a card

  // Does what a drop on `place` means and returns it (see MOVES). 'close' still needs the owner: the
  // window goes on with that. `words` go along with a move that starts work; for a thing on the list
  // they stand in for its note.
  moveOnBoard(projectId, id, place, words = null) {
    // The card may have moved by itself while it was held.
    const row = this.boardRows(projectId).find((r) => r.id === id);
    const move = row && moveOf(row, place);
    if (!move) return null;
    const more = String(words || '').trim();
    if (move === 'put' || move === 'stop') {
      if (row.task) this.pauseTask(id);
      else this.setBoardDone(projectId, id, false);
      // Later is where a thing on the list is anyway.
      this.placeCard(projectId, id, !row.task && place === 'later' ? null : place);
    } else if (move === 'done') this.setBoardDone(projectId, id, true);
    // It keeps its place: that is where it goes back to when Triage makes no task of it.
    else if (move === 'handOver') this.handOver(projectId, row.item, words);
    else if (move === 'reopen') {
      this.placeCard(projectId, id, place === 'now' ? null : place);
      this.reopenTask(id);
    } else if (move !== 'close') {
      this.placeCard(projectId, id, null);
      // It has not begun: what was added belongs to what it is asked.
      if (more && this.task(id).phase === 'setup') {
        this.updateTask(id, (t) => ({ request: `${t.request}\n\n${sayFor(more)('Added later: ', '后来补充：')}${more}` }));
      }
      this.ownerIsHere(projectId);
      if (move === 'start') this.startNow(id);
      else if (move === 'goOn') this.continueTask(id, more);
      else if (move === 'tryAgain') this.setUpTask(id);
    }
    return move;
  },

  placeCard(projectId, id, place) {
    this.changeBoard(projectId, (board) => setPlace(board, id, place));
  },

  // Gives something on the list to Triage, who makes a task of it, while the owner stays where they
  // are. The card waits in Now until Triage has answered.
  handOver(projectId, item, words = null) {
    const s = this.sessionFor(this.chatSelection(projectId));
    if (!s || !item) return;
    const noKey = this.missingKey();
    if (noKey) {
      this.notice(noKey);
      return;
    }
    if (item.doneAt) this.setBoardDone(projectId, item.id, false);
    this.ownerIsHere(projectId);
    const about = words ?? item.note;
    const message = (this.say(projectId)(...FROM_BOARD) + item.title + (about ? '\n' + about : '')).trim();
    if (!this.boardHanded.has(projectId)) this.boardHanded.set(projectId, new Map());
    this.boardHanded.get(projectId).set(item.id, message);
    s.sendWhenLoaded(message, this.activeProvider);
    // It could not be sent.
    if (!s.loading && !s.isThinking && !s.queue.length) this.takeBack(projectId, [item.id]);
    this.emitState();
  },

  startItem(projectId, id) {
    this.handOver(projectId, this.board(projectId).items.find((i) => i.id === id));
  },

  // The cards Triage was given and has read by now. One whose message still waits behind other work is
  // not among them.
  readCards(projectId, s) {
    return [...(this.boardHanded.get(projectId) || [])].filter(([, message]) => !s.queue.some((q) => q.text === message)).map(([id]) => id);
  },

  takeBack(projectId, cards) {
    const handed = this.boardHanded.get(projectId);
    if (handed && cards.filter((id) => handed.delete(id)).length) this.emitState();
  },

  // The owner removed a waiting message: its card goes back.
  takeBackMessage(projectId, text) {
    const handed = [...(this.boardHanded.get(projectId) || [])];
    this.takeBack(projectId, handed.filter(([, message]) => message === text).map(([id]) => id));
  },

  // A card dropped on Done: 'merge' = the window shows the merge; 'ask' = closing would leave work
  // behind, so the owner is asked; null = it is done, or could not be.
  async finishFromBoard(id) {
    const fresh = await this.loadChanges(id);
    const t = this.task(id);
    if (!t || !isOpen(t)) return null;
    if (this.stateOf(t) !== 'ready' || this.planWaits(t) || !git.isWorktree(t.worktree)) return 'ask';
    // An old answer could be "no files", and the task would close with its work not merged.
    if (!fresh) {
      this.notice(`“${t.title}” was left as it is: git could not read its changes. Try again in a moment.`);
      return null;
    }
    if (fresh.files.length) return 'merge';
    await this.discardTask(id, { answered: true });
    return null;
  },
};
