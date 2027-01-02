'use strict';
// One piece of work in a project: a request, its own git worktree and branch, and the
// conversations that work on it. Mirrors TaskStore.swift.
//
// A task is a plain object, replaced and never changed in place:
//   id, projectID, title, draftTitle (not yet named by the owner or the title model), request,
//   projectPath, repo, subdir ('' = the project is the repository), baseBranch, baseCommit,
//   branch, worktree, effort, thinking (null = automatic), role (null = the coder),
//   conversations [{ id, role, startedAt }],
//   phase 'setup' | 'active' | 'discarded' (work stays on `branch`) | 'merged' (`mergedCommit`),
//   setupError (why setting up stopped), wasRunning (a turn was started and has not ended; still
//   set after a quit: interrupted), unread, createdAt, closedAt, plan (see taskplan.js),
//   and for tasks the project's chat handed out: fromChat, queued (not started yet), after (ids
//   that have to be closed first), turns, reported (the turn the chat was last told about),
//   sentBack (by the chat, without the owner), lastWords, answered (closed with an answer instead
//   of changes: nothing was thrown away), model ('main' or 'pro' when it is not Auto), proHold
//   (Triage chose Pro, which waits for the owner's yes), pictures (the owner's, that came with the
//   request), commit (the line for the history when it is merged), paused (the owner wants it to
//   wait although it could start).

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { readJson, writeJson } = require('./jsonfile');

const STATE_LABELS = {
  waiting: 'Next',
  proHold: 'Allow Pro?',
  settingUp: 'Setting up',
  setupFailed: 'Setup failed',
  working: 'Working',
  needsYou: 'Needs you',
  interrupted: 'Interrupted',
  ready: 'Ready for you',
  discarded: 'Discarded',
  done: 'Done',
  merged: 'Merged',
};

// How open tasks are grouped in the list of threads, on the board and on the project's page. A
// finished task has no lane.
const LANE_OF = {
  ...{ needsYou: 'needsYou', proHold: 'needsYou', interrupted: 'needsYou', setupFailed: 'needsYou', ready: 'needsYou' },
  ...{ working: 'working', settingUp: 'working', waiting: 'next' },
};

const isOpen = (t) => t.phase === 'setup' || t.phase === 'active';
const workdir = (t) => (t.subdir ? path.join(t.worktree, t.subdir) : t.worktree);
// How the chat names a task.
const shortId = (t) => t.id.toLowerCase().slice(0, 6);

// Lowercase letters, digits and dashes: the only names Claude Code takes for a sub-agent.
function slugName(s) {
  return String(s || '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
}

// 'rules-checker' → 'Rules checker'
function roleLabel(role) {
  const words = String(role || '').replace(/-/g, ' ');
  return words.slice(0, 1).toUpperCase() + words.slice(1);
}

// What the list of threads and the task header show. Derived from the record and the live conversation.
function taskState(t, { working, waiting }) {
  if (t.phase === 'discarded') return t.answered ? 'done' : 'discarded';
  if (t.phase === 'merged') return 'merged';
  if (t.phase === 'setup') return t.proHold ? 'proHold' : t.queued ? 'waiting' : t.setupError ? 'setupFailed' : 'settingUp';
  if (waiting) return 'needsYou';
  if (working) return 'working';
  return t.wasRunning ? 'interrupted' : 'ready';
}

class TaskStore {
  constructor(paths) {
    this.file = path.join(paths.configDir, 'backroom-tasks.json');
    // Outside the projects, so editors and build tools do not pick the copies up.
    this.root = path.join(paths.home, '.backroom', 'worktrees');
  }

  load() {
    if (!fs.existsSync(this.file)) return [];
    const list = readJson(this.file, null);
    if (!Array.isArray(list) || !list.every((t) => t && t.id && t.projectID && t.worktree && t.branch && t.phase)) {
      // The next save would replace a file this version cannot read, and with it every link to a
      // worktree: keep it aside.
      try {
        fs.renameSync(this.file, `${this.file}.unreadable-${Math.floor(Date.now() / 1000)}`);
      } catch {}
      return [];
    }
    // Setting up does not survive a restart; Try again picks it up where it stopped.
    return list.map((t) =>
      t.phase === 'setup' && !t.queued && !t.setupError ? { ...t, setupError: 'Backroom was closed while the task was being set up.' } : t
    );
  }

  save(list) {
    return writeJson(this.file, list, { indent: 2 });
  }

  // Folder for a project's worktrees: readable, and different for two projects of one name.
  folder(project) {
    return path.join(this.root, `${slugName(project.name).slice(0, 40) || 'project'}-${project.id.slice(0, 4).toLowerCase()}`);
  }

  // Short name used for the branch and the folder, e.g. `1223-a7f2`.
  shortName(taken, date = new Date()) {
    for (;;) {
      const two = (n) => String(n).padStart(2, '0');
      const name = `${two(date.getMonth() + 1)}${two(date.getDate())}-${crypto.randomBytes(2).toString('hex')}`;
      if (!taken(name)) return name;
    }
  }
}

// Appended to Claude Code's system prompt when a conversation works on a task instead of in the
// project folder.
function taskPrompt(t) {
  return `TASK WORKTREE (set by the owner in the Backroom app):
- You work on one task in its own git worktree: ${t.worktree}, on branch ${t.branch}, started from ${t.baseBranch}.
  Other agents may be working on other tasks of this repository at the same time.
- The owner's own checkout is ${t.repo}. Do not change anything in it.
- Stay on your branch. You may commit there. Do not merge into ${t.baseBranch}, push, delete or move branches,
  or use git stash or git worktree: the repository is shared, and the owner decides when to merge.
- Files that git ignores (dependencies, build output, local settings) may be missing here; set them up in this folder.
- When your work changes something that can be seen, look at the result before you say it is done: run it or draw the view, save a
  picture in ${os.tmpdir()}, open it with Read, and compare it with what was asked and with the owner's pictures. Do not take over the owner's
  screen, mouse or windows for that. Name the picture's full path in your last message. If you could not look at it, say so first.
- When you finish the task, end your last message with a short summary of what you did; Backroom records it in the project's Progress.`;
}

module.exports = { TaskStore, STATE_LABELS, LANE_OF, isOpen, workdir, shortId, slugName, roleLabel, taskState, taskPrompt };
