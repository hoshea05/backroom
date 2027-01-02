'use strict';
// The part of AppStore behind a project's board: reading and saving it, what Triage and the owner
// change, and what Triage is told about it. Mirrors BoardActions.swift and BoardMove.swift; the rules
// are in board.js.

const path = require('path');
const { readJson, readChecked, writeJson } = require('./jsonfile');
const { isOpen, shortId } = require('./taskstore');
const git = require('./worktree');
const { Day, trimName, shortItemId, newItem, emptyBoard, numberIn, numberOf, assignNumbers, boardRows, moveOf, applyChange, setDates } = require('./board');

// The Mac writes moments as seconds since 2001.
const EPOCH_2001 = 978307200000;
const FROM_BOARD = 'Do this from the board now: ';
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
  return { board: { items, nextNumber: Number(data.nextNumber) || 1, numbers }, unreadable };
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
  takeBoard(changes, projectId, s) {
    // What follows FROM_BOARD is the board's, not the owner's.
    const written = s.items.filter((i) => i.type === 'user' && !i.text.startsWith(FROM_BOARD)).map((i) => i.text);
    const heard = [...written, ...s.answersGiven, ...s.items.flatMap(oldAnswers)];
    const refused = [];
    this.changeBoard(projectId, (board) => {
      for (const c of changes) {
        const task = [c.item, c.title].filter(Boolean).map((name) => this.anyTask(name, projectId)).find(Boolean) || null;
        if (!applyChange(board, c, task, heard)) refused.push(c.title || c.item);
      }
    });
    if (refused.length) this.boardRefused.set(projectId, refused);
  },

  // A task of the project by its card's number (#12), its short id or its title, open ones first.
  anyTask(name, projectId) {
    const key = trimName(name).toLowerCase();
    const all = this.boardTasks(projectId);
    return this.numberedTask(name, all) || all.find((t) => shortId(t) === key || t.title.toLowerCase() === key) || null;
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
      board.items.find(waits).task = t.id;
    });
  },

  // What Triage has to know about the board with every message.
  boardContext(projectId) {
    const out = [`Today is ${Day.today()}, ${new Date().toLocaleDateString('en-US', { weekday: 'long' })}.`];
    if (!this.boards.get(projectId)) {
      out.push(
        "The board is still empty. In this turn, add what this conversation and the project's own files (README, TODO, roadmap) say is still to do, if anything."
      );
      return out;
    }
    const { items } = this.board(projectId);
    const dates = (i) => (i.due ? ` (${i.start ? i.start + ' to ' : 'due '}${i.due}${i.byHand ? ', set by the owner' : ''})` : '');
    const later = items.filter((i) => !i.task && !i.doneAt);
    if (later.length) out.push('On the board for later:', ...later.slice(0, 40).map((i) => `- ${this.cardLabel(projectId, null, i)}[${shortItemId(i)}] ${i.title}${dates(i)}`));
    const dated = items.filter((i) => i.due && i.task && this.task(i.task) && isOpen(this.task(i.task)));
    if (dated.length) out.push('Dates of open tasks:', ...dated.map((i) => `- ${this.cardLabel(projectId, i.task, i)}${i.title}${dates(i)}`));
    const refused = this.boardRefused.get(projectId);
    if (refused) {
      this.boardRefused.delete(projectId);
      out.push(`Left out last time, because "said" was not in the owner's words: the dates of ${refused.join(', ')}.`);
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
      `<backroom-board>
The owner asks you to bring the board up to date. Compare it with this conversation, the open and closed tasks, \`git log --oneline -30\`
and what the project's own files (README, TODO, roadmap) list as still to do. Add what is missing, mark as done what is done, and remove what is
not wanted any more or listed twice. No new tasks. Then tell the owner in at most 3 lines what changed.
</backroom-board>`,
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
    });
  },

  // MARK: Moving a card

  // Does what a drop on `column` means and returns it (see MOVES). 'close' and 'tellMore' still need
  // the owner: the window goes on with those.
  moveOnBoard(projectId, id, column) {
    // The card may have moved by itself while it was held.
    const row = this.boardRows(projectId).find((r) => r.id === id);
    const move = row && moveOf(row, column);
    if (!move) return null;
    const act = {
      later: () => this.setBoardDone(projectId, id, false),
      done: () => this.setBoardDone(projectId, id, true),
      handOver: () => this.handOver(projectId, row.item),
      start: () => {
        this.ownerIsHere(projectId);
        this.startNow(id);
      },
      goOn: () => this.continueTask(id),
      tryAgain: () => this.setUpTask(id),
      nextPart: () => this.startPart(id),
      stop: () => this.stopTask(id),
      reopen: () => this.reopenTask(id),
    }[move];
    if (act) act();
    return move;
  },

  // What the owner wants a finished task to do next, typed on the board.
  tellTask(id, text) {
    const s = String(text || '').trim() && this.taskSession(id);
    if (!s) return;
    const cfg = s.sendConfig();
    if (cfg) s.sendWhenLoaded(text.trim(), cfg.provider);
    else this.notice(this.missingKey());
  },

  // Gives something on the list to Triage, who makes a task of it, while the owner stays where they
  // are. The card waits in Next until Triage has answered.
  handOver(projectId, item) {
    const s = this.sessionFor(this.chatSelection(projectId));
    if (!s || !item) return;
    const noKey = this.missingKey();
    if (noKey) {
      this.notice(noKey);
      return;
    }
    if (item.doneAt) this.setBoardDone(projectId, item.id, false);
    this.ownerIsHere(projectId);
    const message = (FROM_BOARD + item.title + (item.note ? '\n' + item.note : '')).trim();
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

  // The owner removed a waiting message: its card goes back to Later.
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
