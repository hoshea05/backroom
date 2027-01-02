'use strict';
// Triage speaks up by itself: progress, trouble and results, without being asked. Backroom looks at
// the tasks, which costs nothing, and tells Triage when the owner should hear of one. Mirrors
// FollowUp.swift.

const { visibleText } = require('./blocks');
const { parseAskQuestions } = require('./models');
const { partOf } = require('./taskplan');
const { shortId } = require('./taskstore');

// How long Triage waits before it speaks up, in milliseconds (tests use less).
const FOLLOW_PACE = {
  tick: 20 * 1000, // how often Backroom looks at the tasks
  progress: 10 * 60 * 1000, // a task that goes on without anything special is worth a word this often
  part: 3 * 60 * 1000, // sooner after a finished part, but not one right after the other
  question: 60 * 1000, // for the owner to answer a question they see anyway
  quiet: 10 * 60 * 1000, // no sign of life from a task that should be working
};

// A question or a permission in words.
function wording(ask) {
  if (ask.toolName !== 'AskUserQuestion') {
    return `It wants to use ${ask.toolName}: ${ask.detail.slice(0, 400)}${ask.reason ? '\nWhy Backroom asks: ' + ask.reason : ''}`;
  }
  return parseAskQuestions(ask.input)
    .map((q) => [q.text, ...q.options.map((o) => `- ${o.label}${o.detail ? ': ' + o.detail : ''}`)].join('\n'))
    .join('\n');
}

// The last thing an agent said, without the data in it; '' when it has said nothing.
function lastWords(s) {
  for (let i = s.items.length - 1; i >= 0; i -= 1) {
    const text = s.items[i].type === 'assistant' ? visibleText(s.items[i].text) : '';
    if (text) return text;
  }
  return '';
}

const followActions = {
  // The owner came back to a project, or Backroom was started: what ended or stopped meanwhile?
  catchUp(projectId) {
    for (const t of this.tasksIn(projectId, true)) this.taskMoved(t.id);
  },

  watchTasks() {
    let last = Date.now();
    this.followTimer = setInterval(() => {
      const now = Date.now();
      // A PC that was asleep says nothing about the tasks.
      if (now - last > this.followPace.tick * 3) for (const s of this.sessions.values()) s.lastEvent = now;
      last = now;
      for (const t of this.tasks) if (t.fromChat && t.phase === 'active') this.follow(t);
    }, this.followPace.tick);
  },

  // Looks at one task and tells Triage when the owner should hear of it. `followed` holds what they
  // have heard: { told (when), words, part, question (that waits), askedAt, toldQuestion, toldQuiet }.
  follow(t, now = Date.now()) {
    const s = this.liveTaskSession(t);
    if (!s) return;
    const state = this.stateOf(t);
    const f = this.followed.get(t.id);
    const part = t.plan ? t.plan.current : 0;
    if (state === 'needsYou' && f) this.followQuestion(t, s, f, now);
    else if (state === 'working' && f) this.followWork(t, s, f, part, now);
    else if (state === 'needsYou' || state === 'working') this.followed.set(t.id, { told: now, words: lastWords(s), part });
    else this.followed.delete(t.id);
  },

  followQuestion(t, s, f, now) {
    const [ask] = s.pending;
    if (f.question !== ask.id) Object.assign(f, { question: ask.id, askedAt: now, toldQuestion: false });
    if (f.toldQuestion || now - f.askedAt < this.followPace.question) return;
    Object.assign(f, { toldQuestion: true, told: now });
    this.tell(t, 'stuck', 'waits for an answer of the owner, who sees the question below the chat:\n' + wording(ask));
  },

  followWork(t, s, f, part, now) {
    const pace = this.followPace;
    const silent = now - Math.max(s.lastEvent, s.turnStart || 0);
    f.question = null;
    if (silent < pace.quiet) f.toldQuiet = false;
    // The project's check says nothing until it has ended.
    if (silent >= pace.quiet && !this.partJobs.has(t.id)) {
      if (f.toldQuiet) return;
      Object.assign(f, { toldQuiet: true, told: now });
      const runs = s.processes().map((p) => `${p.name} ${p.summary}`).join('; ').slice(0, 300);
      const minutes = Math.floor(silent / 60000);
      this.tell(t, 'stuck', `has shown no sign of life for ${minutes} minutes.${runs ? ` Running since then: ${runs}` : ''} The owner can stop it on the task's own page.`);
      return;
    }
    const words = lastWords(s);
    const since = now - f.told;
    const news = (part > f.part && since >= pace.part) || (since >= pace.progress && words !== f.words);
    // Nobody would read it now; the end is told in any case.
    if (!news || this.ownerIsAway(t.projectID)) return;
    Object.assign(f, { told: now, words, part });
    if (words) this.updateTask(t.id, { lastWords: words.slice(0, 1500) });
    let text = 'is at work and has made progress.';
    const { plan } = t;
    if (plan && plan.parts.length > 1 && partOf(plan)) text += ` It is at part ${plan.current + 1} of ${plan.parts.length}: ${partOf(plan).title}.`;
    if (words) text += '\nIts last words:\n' + words.slice(-1200);
    this.tell(t, 'progress', text);
  },

  tell(t, kind, text) {
    // The owner is looking at the task itself.
    if (this.isShown({ kind: 'task', projectId: t.projectID, id: t.id })) return;
    this.addReport(t.projectID, { id: t.id, kind, text: `Task [${shortId(t)}] “${t.title}” ${text}`, state: this.stateOf(t) });
  },

  // A report is { id (of the task), kind 'progress' | 'stuck' | 'ended', text, pictures, state }. Only
  // the latest news about a task waits for Triage to be free.
  addReport(projectId, report) {
    const list = (this.reports.get(projectId) || []).filter((r) => r.id !== report.id || (r.kind === 'ended' && report.kind !== 'ended'));
    this.reports.set(projectId, [...list, report]);
    this.sendReports(projectId);
  },

  // Triage has said something the owner did not ask for.
  spokeUp(projectId, text) {
    if (!visibleText(text)) return;
    // Its chat is on screen on every page of the project, unless a thread has the whole window.
    if (this.page === projectId && !this.threadFull) return;
    this.triageUnread.add(projectId);
    this.emitState();
  },
};

module.exports = { followActions, FOLLOW_PACE, lastWords };
