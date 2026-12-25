'use strict';
// The part of AppStore behind a project's board: reading and saving it, what Triage and the owner
// change, and what Triage is told about it. Mirrors BoardActions.swift; the rules are in board.js.

const fs = require('fs');
const path = require('path');
const { readSaved, writeJson } = require('./jsonfile');
const { isOpen, shortId } = require('./taskstore');
const { Day, trimName, shortItemId, newItem, applyChange, setDates } = require('./board');

// The Mac writes moments as seconds since 2001.
const EPOCH_2001 = 978307200000;
const FROM_BOARD = 'Do this from the board now: ';
const TIMES = ['doneAt', 'createdAt'];

function readBoard(file) {
  if (!fs.existsSync(file)) return null;
  const { items } = readSaved(file, {});
  if (!Array.isArray(items)) return null;
  return {
    items: items
      .filter((i) => i && typeof i.id === 'string' && typeof i.title === 'string')
      .map((i) => {
        const item = { ...i };
        for (const k of TIMES) if (typeof i[k] === 'number') item[k] = Math.round(i[k] * 1000 + EPOCH_2001);
        return item;
      }),
  };
}

function writeBoard(file, board) {
  const items = board.items.map((i) => {
    const item = { ...i };
    for (const k of TIMES) if (typeof i[k] === 'number') item[k] = (i[k] - EPOCH_2001) / 1000;
    return item;
  });
  return writeJson(file, { items }, { indent: 2 });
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
    if (!this.boards.has(projectId)) this.boards.set(projectId, readBoard(this.boardFile(projectId)));
  },

  board(projectId) {
    return this.boards.get(projectId) || { items: [] };
  },

  changeBoard(projectId, change) {
    const before = this.boards.get(projectId) || null;
    const board = structuredClone(before || { items: [] });
    change(board);
    if (before && JSON.stringify(before) === JSON.stringify(board)) return;
    this.boards.set(projectId, board);
    writeBoard(this.boardFile(projectId), board);
    this.emitState();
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

  // A task of the project by its short id or title, open ones first.
  anyTask(name, projectId) {
    const key = trimName(name).toLowerCase();
    return [...this.tasksIn(projectId, true), ...this.tasksIn(projectId, false)].find((t) => shortId(t) === key || t.title.toLowerCase() === key) || null;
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
    if (later.length) out.push('On the board for later:', ...later.slice(0, 40).map((i) => `- [${shortItemId(i)}] ${i.title}${dates(i)}`));
    const dated = items.filter((i) => i.due && i.task && this.task(i.task) && isOpen(this.task(i.task)));
    if (dated.length) out.push('Dates of open tasks:', ...dated.map((i) => `- ${i.title}${dates(i)}`));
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

  // Changes the item with this id; for a task without one it is made.
  editItem(projectId, id, change) {
    this.changeBoard(projectId, (board) => {
      let item = board.items.find((i) => i.id === id || i.task === id);
      const t = item ? null : this.task(id);
      if (t) board.items.push((item = newItem({ title: t.title, task: t.id })));
      if (item) change(item);
    });
  },

  // Sets or, without `due`, removes the dates of a row.
  setBoardDates(projectId, id, { start, due }) {
    this.editItem(projectId, id, (item) => setDates(item, { start, due, byHand: true }));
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

  // Hands something from the list to Triage, who makes a task of it.
  startItem(projectId, id) {
    const item = this.board(projectId).items.find((i) => i.id === id);
    if (item) this.openChat(projectId, FROM_BOARD + item.title + (item.note ? '\n' + item.note : ''));
  },
};
