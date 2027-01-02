'use strict';
// The part of AppStore that keeps side chats: one thread per conversation (by Claude Code's id) and
// one per task, in `~/.claude-ds/backroom-side-chats.json`. Only answered questions are kept.
// Mirrors SideChatStore in SideChat.swift.

const path = require('path');
const { readSaved, writeJson } = require('./jsonfile');

const sideKeyOf = { conversation: (id) => 'session:' + id, task: (id) => 'task:' + id };

const answered = (entries) => (Array.isArray(entries) ? entries : []).filter((q) => q && q.question && q.answer).map(({ id, question, answer }) => ({ id, question, answer, error: null }));

module.exports = {
  sideKeyOf,

  loadSides() {
    this.sideFile = path.join(this.paths.configDir, 'backroom-side-chats.json');
    const saved = Object.entries(readSaved(this.sideFile, {})).map(([key, entries]) => [key, answered(entries)]);
    this.sideChats = new Map(saved.filter(([, entries]) => entries.length));
  },

  saveSides() {
    const plain = [...this.sideChats].map(([key, entries]) => [key, entries.map(({ id, question, answer }) => ({ id, question, answer }))]);
    writeJson(this.sideFile, Object.fromEntries(plain.sort(([a], [b]) => (a < b ? -1 : 1))), { indent: 2 });
  },

  // Loads the thread kept for `key` into the conversation and saves its answers back to it.
  attachSide(s, key) {
    s.sideKey = key;
    s.side = [...(this.sideChats.get(key) || [])];
    s.saveSide = (entries) => this.storeSide(key, entries);
  },

  storeSide(key, entries) {
    const done = answered(entries);
    if (JSON.stringify(this.sideChats.get(key) || []) === JSON.stringify(done)) return;
    if (done.length) this.sideChats.set(key, done);
    else this.sideChats.delete(key);
    this.saveSides();
  },

  // Those conversations or tasks are gone: their threads go too.
  removeSides(keys) {
    for (const s of this.sessions.values()) if (keys.includes(s.sideKey)) s.side = [];
    if (keys.filter((key) => this.sideChats.delete(key)).length) this.saveSides();
  },
};
