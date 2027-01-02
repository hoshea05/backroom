'use strict';
// The part of AppStore behind a project's Progress: the owner's notes, and what each task did, in the
// agent's words. Kept in `~/.backroom/projects/<id>/progress.json`, the same file as on the Mac.
// Mirrors ProjectProgress.swift.
//
// { notes, entries: [{ id, taskID, title, role, what, date (milliseconds; in the file seconds since 2001) }] }

const crypto = require('crypto');
const path = require('path');
const { readChecked, writeJson } = require('./jsonfile');

const EPOCH_2001 = 978307200000;
const LONGEST = 1200;

function readProgress(file) {
  const { data } = readChecked(file, (d) => !Array.isArray(d));
  const entries = Array.isArray(data && data.entries) ? data.entries : [];
  return {
    notes: data && typeof data.notes === 'string' ? data.notes : '',
    entries: entries
      .filter((e) => e && typeof e.taskID === 'string' && typeof e.what === 'string')
      .map((e) => ({ ...e, date: Math.round((Number(e.date) || 0) * 1000 + EPOCH_2001) })),
  };
}

module.exports = {
  progressFile(projectId) {
    return path.join(path.dirname(this.teamStore.file(projectId)), 'progress.json');
  },

  loadProgress(projectId) {
    this.progress.set(projectId, readProgress(this.progressFile(projectId)));
  },

  progressOf(projectId) {
    return this.progress.get(projectId) || { notes: '', entries: [] };
  },

  changeProgress(projectId, change) {
    if (!this.projects.some((p) => p.id === projectId)) return;
    if (!this.progress.has(projectId)) this.loadProgress(projectId);
    const before = this.progressOf(projectId);
    const now = structuredClone(before);
    change(now);
    if (JSON.stringify(before) === JSON.stringify(now)) return;
    this.progress.set(projectId, now);
    writeJson(this.progressFile(projectId), { ...now, entries: now.entries.map((e) => ({ ...e, date: (e.date - EPOCH_2001) / 1000 })) }, { indent: 2 });
    this.emitState();
  },

  saveProgressNotes(projectId, notes) {
    this.changeProgress(projectId, (p) => {
      p.notes = String(notes || '');
    });
  },

  // What the agent said when a turn of the task ended well. Each task has one entry, the latest.
  recordProgress(t, what) {
    const text = String(what || '').trim().slice(0, LONGEST);
    if (!text) return;
    this.changeProgress(t.projectID, (p) => {
      let entry = p.entries.find((e) => e.taskID === t.id);
      if (!entry) p.entries.push((entry = { id: crypto.randomUUID().toUpperCase(), taskID: t.id }));
      Object.assign(entry, { title: t.title, role: t.role || 'coder', what: text, date: Date.now() });
    });
  },

  // Keeps the entry's title in step when the task is renamed, and for when it is taken off the list.
  renameProgress(t) {
    this.changeProgress(t.projectID, (p) => {
      const entry = p.entries.find((e) => e.taskID === t.id);
      if (entry) entry.title = t.title;
    });
  },
};
