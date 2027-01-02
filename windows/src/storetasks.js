'use strict';
// The part of AppStore that runs tasks: their copy of the code, the conversation that works in
// it, the work in parts, changes, merging and closing. Mirrors TaskActions.swift and
// PlanActions.swift.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const git = require('./worktree');
const plans = require('./taskplan');
const { commentMessage } = require('./changes');
const { Job } = require('./proc');
const { WorkLimit, asEffort } = require('./models');
const { canUsePro, proCostRange, mainName, proName } = require('./modelchoice');
const { STATE_LABELS, isOpen, workdir, taskState, roleLabel } = require('./taskstore');
const { lastWords } = require('./storefollow');
const pictures = require('./taskpictures');
const { ClaudeSession } = require('./session');
const { placeOf } = require('./board');
const { sayFor, sayOf } = require('./say');

// A check may take this long.
const CHECK_MS = 10 * 60 * 1000;

const taskSel = (t) => ({ kind: 'task', projectId: t.projectID, id: t.id });

// The first real line of a text, without Markdown marks. Code blocks are skipped.
function oneLine(text, limit = 140) {
  let fenced = false;
  for (const raw of String(text || '').split(/\r?\n/)) {
    if (/^(```|~~~)/.test(raw.replace(/^[\s>]+/, ''))) {
      fenced = !fenced;
      continue;
    }
    const line = fenced ? '' : raw.replace(/^[\s#*>•`_-]+/, '').replace(/\*\*|__|[*`]/g, '').trim();
    if (line) return line.length > limit ? line.slice(0, limit).trim() + '…' : line;
  }
  return '';
}

module.exports = {
  task(id) {
    return this.tasks.find((t) => t.id === id) || null;
  },

  // Tasks of a project, newest first.
  tasksIn(projectId, open) {
    const time = (t) => t.closedAt || t.createdAt;
    return this.tasks.filter((t) => t.projectID === projectId && isOpen(t) === open).sort((a, b) => time(b) - time(a));
  },

  updateTask(id, change) {
    const t = this.task(id);
    if (!t) return;
    const next = { ...t, ...(typeof change === 'function' ? change(t) : change) };
    this.tasks = this.tasks.map((x) => (x === t ? next : x));
    this.taskStore.save(this.tasks);
    this.refreshTaskState(id);
    this.emitState();
  },

  // MARK: State

  liveTaskSession(t) {
    return this.sessions.get(this.selKey(taskSel(t))) || null;
  },

  stateOf(t) {
    const s = this.liveTaskSession(t);
    return taskState(t, { working: (s && s.isThinking) || this.partJobs.has(t.id), waiting: !!s && s.pending.length > 0 });
  },

  // Conversations change many times a second; the window only hears about a new state.
  refreshTaskState(id) {
    const t = this.task(id);
    const now = t ? this.stateOf(t) : undefined;
    const before = this.taskStates.get(id);
    if (before === now) return;
    if (now) this.taskStates.set(id, now);
    else this.taskStates.delete(id);
    // Work began again, from wherever: the card is in Now and stays there when it ends. One being stopped
    // was at work before.
    const atWork = ['working', 'settingUp'];
    if (atWork.includes(now) && !atWork.includes(before) && placeOf(this.board(t.projectID), id)) this.placeCard(t.projectID, id, null);
    this.taskMoved(id);
    this.emitState();
  },

  isShown(sel) {
    return !!this.selection && this.selKey(this.selection) === this.selKey(sel);
  },

  planWaits(t) {
    return t.plan ? plans.waitsFor(t.plan) : null;
  },

  // The latest thing the agent said, as one plain line; '' when there is none yet.
  progressLine(t) {
    const live = this.liveTaskSession(t);
    const entry = this.progressOf(t.projectID).entries.find((e) => e.taskID === t.id);
    for (const text of [live && lastWords(live), entry && entry.what, t.lastWords]) {
      const line = oneLine(text);
      if (line) return line;
    }
    const part = t.plan && t.plan.parts.length > 1 && plans.partOf(t.plan);
    return part ? `Part ${t.plan.current + 1} of ${t.plan.parts.length}: ${oneLine(part.title)}` : '';
  },

  // How far a task at work is: its part, when it has several, and the latest it said.
  rowLine(t) {
    const line = this.progressLine(t);
    const { plan } = t;
    if (!plan || plan.parts.length < 2 || !plans.partOf(plan) || line.startsWith('Part ')) return line;
    return `Part ${plan.current + 1} of ${plan.parts.length}${line ? ' · ' + line : ''}`;
  },

  // The line under a thread's title in the list: what it asks of the owner first, else how far it is.
  threadLine(t, state) {
    const line = () => this.progressLine(t);
    switch (state) {
      case 'waiting': {
        const before = this.blockers(t).map((b) => `“${b.title}”`);
        if (t.paused) return 'On hold, as you asked. Start it here, or tell Triage to go on.';
        if (before.length) return `Starts after ${before.join(' and ')} is merged.`;
        return this.ownerIsAway(t.projectID) ? 'Waits for you: nobody was here for a while.' : 'Starts when another thread has ended.';
      }
      case 'settingUp':
        return 'Preparing its own copy of the code.';
      case 'working': {
        const role = this.activeRole(t);
        const now = this.rowLine(t);
        if (role !== (t.role || 'coder')) return `${roleLabel(role)} is looking at it${now ? ' · ' + now : '.'}`;
        return now || 'Just started.';
      }
      case 'merged':
        return `Merged into ${t.baseBranch}`;
      case 'done':
        return 'No files changed';
      case 'discarded':
        return 'Discarded';
      case 'ready': {
        // The buttons under it say how much changed.
        const changes = this.taskChanges.get(t.id);
        return this.planWaits(t) || line() || (changes && !changes.files.length ? 'No files changed.' : 'Its work is ready for you.');
      }
      case 'needsYou':
        return 'It has a question for you.';
      case 'proHold': {
        const p = this.activeProvider;
        const cost = proCostRange(p) ? `about ${proCostRange(p)} the cost of` : 'much dearer than';
        return `Triage chose the Pro model (${proName(p)}), ${cost} ${mainName(p)}. Start it on Main, or allow Pro.`;
      }
      case 'interrupted':
        return 'It was stopped in the middle of its work.';
      case 'setupFailed':
        return String(t.setupError || '').trim() || 'Setting it up failed.';
      default:
        return line();
    }
  },

  // Whether the task is on the Pro model now or is pinned to it, which costs more.
  onPro(t) {
    const p = this.activeProvider;
    if (!canUsePro(p)) return false;
    const s = this.liveTaskSession(t);
    return t.model === 'pro' || (!!s && s.shownTier(p) === 'pro');
  },

  // What the window shows of a task.
  taskView(t) {
    const state = this.stateOf(t);
    const changes = this.taskChanges.get(t.id);
    const { id, projectID, title, request, phase, branch, baseBranch, worktree, unread, plan, setupError, createdAt, closedAt, lastWords } = t;
    return {
      ...{ id, projectID, title, request, phase, branch, baseBranch, worktree, unread, plan, setupError, createdAt, closedAt, lastWords },
      open: isOpen(t),
      // When something last happened in it.
      at: closedAt || (this.liveTaskSession(t) || {}).lastEvent || createdAt,
      state,
      label: STATE_LABELS[state],
      fromChat: !!t.fromChat,
      answered: !!t.answered,
      waitsFor: this.blockers(t).map((b) => b.title),
      planWaits: this.planWaits(t),
      line: this.threadLine(t, state),
      pending: state === 'needsYou' ? (this.liveTaskSession(t) || {}).pending || [] : [],
      model: t.model || 'auto',
      pro: this.onPro(t),
      paused: !!t.paused,
      commit: t.commit || '',
      role: this.activeRole(t),
      agentRole: t.role || 'coder',
      mergedCommit: t.mergedCommit || '',
      busy: this.taskBusy.has(id),
      checking: this.partJobs.has(id),
      missing: phase === 'active' && !git.isWorktree(worktree),
      hasFolder: phase === 'setup' && git.isWorktree(worktree),
      setupLog: this.taskSetupLog.get(id) || '',
      changes: changes ? { files: changes.files.length, added: changes.added, deleted: changes.deleted } : null,
      comments: this.taskComments.get(id) || [],
    };
  },

  // MARK: Creating

  // Records a task from the project's chat; it waits for its turn. Returns why it could not.
  createTask(project, repo, { title, request, role, effort, thinking, base, after, taken, model = 'auto', proHold = false, commit = null, images = [] }) {
    const noKey = this.missingKey();
    if (noKey) return noKey;
    const folder = this.taskStore.folder(project);
    const used = new Set([...this.tasks.map((t) => t.branch), ...taken]);
    const name = this.taskStore.shortName((n) => used.has('backroom/' + n) || fs.existsSync(path.join(folder, n)));
    const worktree = path.join(folder, name);
    if (this.paths.isBlocked(project.path) || this.paths.isBlocked(worktree)) return 'That folder is blocked.';
    const t = {
      id: crypto.randomUUID().toUpperCase(),
      projectID: project.id,
      title,
      request,
      projectPath: project.path,
      repo: repo.top,
      subdir: repo.subdir,
      baseBranch: base,
      baseCommit: '',
      branch: 'backroom/' + name,
      worktree,
      effort,
      thinking,
      role: role === 'coder' ? null : role,
      conversations: [],
      phase: 'setup',
      setupError: null,
      wasRunning: false,
      unread: false,
      // Never the same twice: tasks start in the order they were handed out.
      createdAt: Math.max(Date.now(), ...this.tasks.map((x) => x.createdAt + 1)),
      closedAt: null,
      plan: null,
      fromChat: true,
      queued: true,
      after,
      turns: 0,
      proHold,
    };
    if (model !== 'auto') t.model = model;
    if (commit) t.commit = commit;
    const saved = pictures.savePictures(images, t, this.pictureFolder(project.id));
    if (saved.length) Object.assign(t, { pictures: saved, request: request + pictures.mention(saved, sayFor(request)) });
    this.tasks = [...this.tasks, t];
    this.taskStore.save(this.tasks);
    this.ensureTaskNumber(t);
    this.refreshTaskState(t.id);
    return null;
  },

  // Makes the worktree and runs the setup command, then sends the request. Safe to run again:
  // what is already there is kept.
  setUpTask(id, { skipCommand = false } = {}) {
    const t = this.task(id);
    if (!t || t.phase !== 'setup' || t.queued || this.taskSetups.has(id)) return;
    this.taskSetupLog.delete(id);
    const job = new Job();
    this.taskSetups.set(id, job);
    this.updateTask(id, { setupError: null });
    const project = this.project(t.projectID) || {};
    const files = project.copyFiles || git.COPY_FILES;
    const command = skipCommand ? '' : String(project.setupCommand || '').trim();
    job.done = (async () => {
      const commit = await git.add(t.worktree, { branch: t.branch, base: t.baseBranch, repo: t.repo });
      const dir = workdir(t);
      if (!fs.existsSync(dir)) throw new Error(`The folder ${t.subdir} is not committed on ${t.baseBranch}.`);
      const skipped = await git.copyLocalFiles(files, t.projectPath, dir);
      if (command) {
        const code = await job.run(command, dir, (text) => {
          this.taskSetupLog.set(id, text);
          this.emitState();
        });
        if (code !== 0) throw new Error(`The setup command failed (exit ${code}): ${command}`);
      }
      return { commit, skipped };
    })()
      .then((done) => () => this.setupDone(id, done))
      .catch((err) => () => this.updateTask(id, (x) => ({ setupError: err.message, unread: !this.isShown(taskSel(x)) })))
      .then((finish) => {
        this.taskSetups.delete(id);
        const now = this.task(id);
        // Stopped, and told to go on before it had ended.
        if (job.stopped && now && now.queued) this.startWaiting(now.projectID);
        if (!job.stopped && !this.destroyed && now && now.phase === 'setup') finish();
      });
  },

  setupDone(id, { commit, skipped }) {
    this.taskSetupLog.delete(id);
    this.updateTask(id, { baseCommit: commit, phase: 'active' });
    const s = this.taskSession(id);
    if (!s) return;
    if (skipped.length) s.note('Not copied because git does not ignore them: ' + skipped.join(', '));
    const t = this.task(id);
    // Where they cannot be seen, their paths are still in the request.
    const images = this.canSee(t.model, this.activeProvider) ? pictures.loadPictures(t.pictures, this.readPicture) : [];
    if (!s.send(t.request, images, s.effort, this.activeProvider)) s.draft = t.request;
  },

  // The app is quitting: setup commands and checks must not go on without it.
  stopJobs() {
    for (const job of [...this.taskSetups.values(), ...this.partJobs.values()]) job.stop();
  },

  // MARK: Conversation

  // The task's conversation, working in its worktree. null when the task is closed.
  taskSession(id) {
    const t = this.task(id);
    if (!t || !isOpen(t)) return null;
    const live = this.liveTaskSession(t);
    if (live) return live;
    // The same project, seen from the worktree: every check on `path` then means the worktree.
    const dir = workdir(t);
    const project = { ...(this.project(t.projectID) || { id: t.projectID, name: t.title }), path: dir };
    const last = t.conversations[t.conversations.length - 1];
    const file = last && (this.sessionIndex.transcript(last.id, dir) || path.join(this.sessionIndex.folderFor(dir), last.id + '.jsonl'));
    const s = new ClaudeSession({ ...this.sessionOptions(project), resume: last ? { id: last.id, file } : null, background: true });
    s.task = t;
    s.role = t.role || 'coder';
    this.wire(s);
    s.effort = asEffort(last && this.sessionIndex.efforts()[last.id]) || asEffort(t.effort) || this.effort;
    s.modelChoice = t.model || 'auto';
    // Chosen for a task that has no conversation yet.
    if (!last) s.restoreThinking(t.thinking || null);
    s.agentSetup = () => this.agentSetup(t.projectID, s.role);
    s.workLimit = () => this.partLimit(id);
    s.editGate = (f) => {
      const { plan } = this.task(id) || {};
      return s.effort === 'steps' && plan ? plans.objection(plan, f) : null;
    };
    s.onIdle = () => this.settlePart(id);
    s.onSessionID = (sid) => {
      this.sessionIndex.setEffort(sid, s.effort);
      this.sessionIndex.setThinking(sid, s.fixedThinking);
      this.sessionIndex.setModelChoice(sid, s.modelChoice);
      if (this.task(id).conversations.some((c) => c.id === sid)) return;
      this.updateTask(id, (x) => ({ conversations: [...x.conversations, { id: sid, role: s.role, startedAt: Date.now() }] }));
    };
    s.onTurnStart = () => {
      this.partTurnStarted(id);
      this.updateTask(id, (x) => ({ wasRunning: true, unread: false, turns: (x.turns || 0) + 1 }));
    };
    s.onTurnEnd = ({ completed, selfStarted, answer }) => {
      this.updateTask(id, (x) => ({ wasRunning: false, unread: !this.isShown(taskSel(x)) }));
      // Only its own last words of a turn that ended well, not those of a background turn.
      if (completed && !selfStarted && answer) this.recordProgress(this.task(id), answer);
      this.refreshBalance();
      // After the session is done with the turn: a waiting message may start the next one.
      this.later(() => this.settlePart(id));
    };
    this.attachSide(s, this.sideKeyOf.task(id));
    this.attach(s, taskSel(t));
    return s;
  },

  // Continue after a quit or a crash in the middle of a turn. `words`: what the owner adds.
  continueTask(id, words = '') {
    const s = this.taskSession(id);
    if (!s || s.busy || s.loading) return;
    // Nothing reached Claude Code yet: the request itself is still open.
    const { request } = this.task(id);
    const text = s.sessionID
      ? sayFor(request)(
          'You were interrupted in the middle of your work. Check the state of your worktree, then continue where you stopped.',
          '你做到一半被打断了。先看一下 worktree 现在的状态，再从停下的地方接着做。'
        )
      : request;
    s.send(words ? `${text}\n\n${sayFor(words)('The owner adds: ', '用户补充：')}${words}` : text, [], s.effort, this.activeProvider);
  },

  renameTask(id, title) {
    if (!String(title || '').trim()) return;
    this.updateTask(id, { title: title.trim() });
    if (this.task(id)) this.renameProgress(this.task(id));
  },

  // The task's model: a conversation at rest picks it up when it starts again, a turn that runs
  // keeps its model.
  setTaskModel(id, choice) {
    const t = this.task(id);
    if (!t || !isOpen(t) || (t.model || 'auto') === choice) return;
    this.updateTask(id, { model: choice === 'auto' ? undefined : choice });
    const s = this.liveTaskSession(t);
    if (s) s.setModelChoice(choice, this.activeProvider);
  },

  // The owner answered Triage's wish to run a task on Pro. One that waits for another task starts when
  // that is merged.
  answerProHold(id, usePro) {
    const t = this.task(id);
    if (!t || !t.proHold) return;
    this.updateTask(id, { proHold: false, ...(usePro ? {} : { model: 'main' }) });
    this.ownerIsHere(t.projectID);
    const now = this.task(id);
    if (now && now.queued && !this.blockers(now).length) this.startNow(id);
  },

  // Stops a task at work, and keeps one that waits from starting by itself. False when it rests already.
  pauseTask(id) {
    const t = this.task(id);
    const setup = this.taskSetups.get(id);
    if (t.queued) this.updateTask(id, { paused: true });
    else if (setup) {
      // Its copy of the code is still being made: that ends, and is made again when it may go on.
      setup.stop();
      this.updateTask(id, { queued: true, paused: true });
    } else if (['working', 'needsYou'].includes(this.stateOf(t))) this.stopTask(id);
    else return false;
    return true;
  },

  // Stops what the task's agent or Backroom's own check is doing. What it did so far stays.
  stopTask(id) {
    const t = this.task(id);
    const s = t && this.liveTaskSession(t);
    if (s && s.isThinking) {
      // Only helpers in the background are left: there is no turn to interrupt.
      if (s.busy) s.interrupt();
      else s.stop();
    }
    const job = this.partJobs.get(id);
    if (job) job.stop();
  },

  // MARK: Closing and reopening

  // Runs `work` while the task counts as busy; nothing else may touch its folder meanwhile.
  async whileBusy(id, work) {
    this.taskBusy.add(id);
    this.emitState();
    try {
      return await work();
    } finally {
      this.taskBusy.delete(id);
      this.emitState();
    }
  },

  forgetWork(t) {
    this.sessions.delete(this.selKey(taskSel(t)));
    this.taskSetupLog.delete(t.id);
    this.taskChanges.delete(t.id);
    this.taskComments.delete(t.id);
    if (this.isShown(taskSel(t))) this.emitActiveSession();
  },

  // Stops the task, commits what is left to its branch and removes the worktree. `answered`: it had
  // nothing to change, so it counts as done.
  async discardTask(id, { answered = false, byOwner = true } = {}) {
    const t = this.task(id);
    if (!t || !isOpen(t) || this.taskBusy.has(id)) return;
    await this.whileBusy(id, async () => {
      for (const jobs of [this.taskSetups, this.partJobs]) {
        const job = jobs.get(id);
        if (!job) continue;
        job.stop();
        await job.done;
        jobs.delete(id);
      }
      const s = this.liveTaskSession(t);
      if (s) await s.stopAndWait();
      try {
        const branch = await git.close(t.worktree, { branch: t.branch, message: 'Unfinished work: ' + t.title, repo: t.repo });
        this.forgetWork(t);
        const closed = { closedAt: Date.now(), wasRunning: false, unread: false, queued: false, paused: false, proHold: false };
        this.updateTask(id, { phase: 'discarded', answered, branch, ...closed });
        if (byOwner) this.ownerIsHere(t.projectID);
        else this.startWaiting(t.projectID);
      } catch (err) {
        if (t.phase === 'setup') this.updateTask(id, (x) => ({ setupError: x.setupError || 'Setting up was stopped.' }));
        if (byOwner) this.notice(`The task was stopped but not discarded, and its folder is still there.\n\n${err.message}`);
      }
    });
  },

  // Brings back the worktree of a discarded task, or of one whose folder was deleted.
  async reopenTask(id) {
    const t = this.task(id);
    if (!t || (t.phase !== 'active' && t.phase !== 'discarded') || this.taskBusy.has(id)) return;
    const files = (this.project(t.projectID) || {}).copyFiles || git.COPY_FILES;
    await this.whileBusy(id, async () => {
      try {
        if (!(await git.branchExists(t.branch, t.repo))) throw new Error(`The branch ${t.branch} no longer exists.`);
        const commit = await git.add(t.worktree, { branch: t.branch, base: t.baseBranch, repo: t.repo });
        await git.copyLocalFiles(files, t.projectPath, workdir(t));
        // Discarded before it was set up: there is no commit yet that it started from.
        this.updateTask(id, { phase: 'active', closedAt: null, answered: false, baseCommit: t.baseCommit || commit });
        this.emitActiveSession();
        this.loadChanges(id);
      } catch (err) {
        this.notice(err.message);
      }
    });
  },

  // Takes a closed task off the list. Its transcript stays, and the branch of one that was not merged.
  forgetTask(id) {
    const t = this.task(id);
    if (!t || isOpen(t) || this.taskBusy.has(id)) return;
    // What it did stays in the project's progress, under the title it has now.
    this.renameProgress(t);
    this.removeSides([this.sideKeyOf.task(id)]);
    this.tasks = this.tasks.filter((x) => x.id !== id);
    this.taskStates.delete(id);
    this.taskStore.save(this.tasks);
    if (this.isShown(taskSel(t))) this.openChat(t.projectID);
    else this.emitState();
  },

  // MARK: Changes and merging

  // Reads what the task changed. null when git could not read it, e.g. while the agent writes; what
  // was known stays.
  async loadChanges(id) {
    const t = this.task(id);
    if (!t || t.phase !== 'active' || !git.isWorktree(t.worktree)) return null;
    const now = await git.changes(t.worktree, { baseBranch: t.baseBranch, baseCommit: t.baseCommit }).catch(() => null);
    const still = this.task(id);
    if (!now || !still || !isOpen(still)) return null;
    const before = this.taskChanges.get(id);
    this.taskChanges.set(id, now);
    const sum = (c) => c && [c.files.length, c.added, c.deleted].join();
    if (sum(before) !== sum(now)) this.emitState();
    return now;
  },

  setComments(id, comments) {
    if (comments.length) this.taskComments.set(id, comments);
    else this.taskComments.delete(id);
    this.emitState();
  },

  // Hands the remarks on the changes to the agent. False when they could not be sent.
  sendComments(id) {
    const list = this.taskComments.get(id);
    const s = list && this.taskSession(id);
    if (!s || s.loading || !s.send(commentMessage(list, sayFor(list.map((c) => c.text))), [], s.effort, this.activeProvider)) return false;
    this.setComments(id, []);
    return true;
  },

  // Puts the task's work on its base branch as one commit, closes the task and removes its folder and
  // branch. A branch that may hold more stays, and the owner is told. Resolves with { merged },
  // { nothing }, { conflicts } or, when git cannot do it and both sides were left alone, { error }.
  async mergeTask(id, message) {
    const t = this.task(id);
    if (!t || t.phase !== 'active' || this.taskBusy.has(id)) return { error: 'The task is not open.' };
    if (this.stateOf(t) === 'working') return { error: 'The agent is still working.' };
    return this.whileBusy(id, async () => {
      const s = this.liveTaskSession(t);
      if (s) await s.stopAndWait();
      let outcome;
      try {
        outcome = await git.merge(t.worktree, { base: t.baseBranch, message, repo: t.repo });
      } catch (err) {
        return { error: err.message };
      }
      if (!outcome.merged) return outcome;
      this.forgetWork(t);
      pictures.removePictures(t.pictures);
      this.updateTask(id, { phase: 'merged', mergedCommit: outcome.merged, closedAt: Date.now(), wasRunning: false, unread: false });
      this.ownerIsHere(t.projectID);
      try {
        await this.dropBranches(t, await git.close(t.worktree, { branch: t.branch, message, repo: t.repo }));
      } catch (err) {
        this.notice(`The task is merged, but its folder could not be removed: ${t.worktree}\n\n${err.message}`);
      }
      return outcome;
    });
  },

  // After a merge: the task's own branch goes, and the one `close` made for work that was on no branch.
  // Any other branch the agent switched to is not the task's to delete.
  async dropBranches(t, kept) {
    const own = new Set([t.branch, ...(kept.startsWith(t.branch + '-saved-') ? [kept] : [])]);
    const problems = [];
    for (const branch of own) {
      if (this.tasks.some((x) => isOpen(x) && x.baseBranch === branch) || !(await git.branchExists(branch, t.repo))) continue;
      await git.deleteBranch(branch, t.baseBranch, t.repo).catch((err) => problems.push(`${branch}: ${err.message}`));
    }
    if (problems.length) this.notice('The task is merged, but its branch was kept.\n\n' + problems.join('\n\n'));
  },

  // One click: merges under the task's title. A conflict goes back to the agent, which combines both
  // sides.
  async mergeNow(id) {
    const t = this.task(id);
    if (!t) return;
    const { error, nothing, conflicts } = await this.mergeTask(id, t.commit || t.title);
    if (error) this.notice(error);
    if (nothing) this.notice(`${t.baseBranch} already has everything “${t.title}” changed. You can discard it.`);
    if (conflicts) this.resolveConflicts(id, conflicts);
  },

  // Lets the agent combine both sides on the task's own branch; the owner merges again afterwards.
  resolveConflicts(id, files) {
    const t = this.task(id);
    const s = this.taskSession(id);
    if (!s) return;
    const say = sayFor(t.request);
    const text = [
      say(`Merging this task into ${t.baseBranch} conflicts in:`, `把这个任务合并进 ${t.baseBranch} 时，这些文件有冲突：`),
      ...files.map((f) => '- ' + f),
      '',
      say(
        `Merge ${t.baseBranch} into your branch, resolve the conflicts so that both sides keep working, check the result and commit.`,
        `把 ${t.baseBranch} 合并到你的分支，解决冲突，让两边的改动都能用，检查结果，然后提交。`
      ),
    ].join('\n');
    s.sendWhenLoaded(text, this.activeProvider);
  },

  // MARK: Work in parts

  aloneLimit() {
    return this.prefs.get('aloneMinutes') * 60;
  },

  // Going on without the owner is fine: nobody waits to be heard, and it has not been long.
  mayGoOn(s) {
    return s.effort === 'natural' && !s.queue.length && !s.pending.length && s.aloneSeconds < this.aloneLimit();
  },

  chatLimit() {
    const [minutes, lines, quietMinutes, agents] = ['partMinutes', 'partLines', 'aloneMinutes', 'partAgents'].map((k) => this.prefs.get(k));
    return new WorkLimit({ minutes, lines, quietMinutes, agents });
  },

  // With a stop after every part, only a small change is fine without a plan.
  partLimit(id) {
    const limit = this.chatLimit();
    const t = this.task(id);
    const s = t && this.liveTaskSession(t);
    if (!s || s.effort !== 'steps' || (t.plan && t.plan.state !== 'proposed')) return limit;
    limit.lines = Math.min(40, limit.lines);
    limit.wrapUp =
      'This is more than a small change. Stop changing files now, leave the code in a working state, and end your turn with a plan block for what is still to do.';
    return limit;
  },

  // Work without a plan that got long: Claude checks itself and goes on, or the owner has a look.
  checkpoint(s) {
    if (s.isThinking || s.effort !== 'natural' || !s.takeLimit()) return;
    const cfg = this.mayGoOn(s) && s.sendConfig();
    if (cfg) s.send(plans.checkpointMessage(null, sayOf(s.items, this.systemSay)), [], s.effort, cfg.provider, { stretch: 'next' });
    else if (!s.queue.length) s.appendNote(`It worked ${this.prefs.get('aloneMinutes')} minutes on its own and waits for you.`);
  },

  setPlan(id, change) {
    this.updateTask(id, (t) => ({ plan: { ...t.plan, ...change } }));
  },

  // A turn starts: what the owner writes after a part belongs to that part.
  partTurnStarted(id) {
    const job = this.partJobs.get(id);
    // The owner did not wait for the check.
    if (job) job.stop();
    this.partJobs.delete(id);
    const { plan } = this.task(id);
    if (plan && plan.state === 'review') this.setPlan(id, { state: 'working' });
  },

  // The agent has stopped: take its plan, or look at what the part did. Safe to call again.
  settlePart(id) {
    const t = this.task(id);
    const s = t && this.liveTaskSession(t);
    if (!s || t.phase !== 'active' || this.partJobs.has(id) || this.taskBusy.has(id) || s.isThinking) return;
    const parts = s.takePlan();
    if (parts) {
      this.updateTask(id, { plan: t.plan ? plans.propose(t.plan, parts) : plans.newPlan(parts) });
      if (this.mayGoOn(s) && ['finished', 'wrappedUp'].includes(s.turnOutcome.kind)) this.startPart(id, { stretch: 'next' });
    } else if (t.plan && t.plan.state === 'working') this.reviewPart(id);
    else if (!t.plan) this.checkpoint(s);
  },

  // Git work or a check between two parts. An error is shown and nothing else happens.
  partJob(id, work, then) {
    const job = new Job();
    this.partJobs.set(id, job);
    this.refreshTaskState(id);
    this.emitState();
    job.done = Promise.resolve()
      .then(() => work(job))
      .then(
        (value) => () => then(value),
        (err) => () => then(null, err)
      )
      .then((finish) => {
        // Someone went on in the meantime: a message, or the task was closed.
        if (this.partJobs.get(id) !== job) return;
        this.partJobs.delete(id);
        if (!this.destroyed) finish();
        this.refreshTaskState(id);
        this.emitState();
      });
  },

  // Compares the files with the state before the part and runs the project's check.
  reviewPart(id) {
    const t = this.task(id);
    const { plan } = t;
    const part = plans.partOf(plan);
    const s = this.taskSession(id);
    if (!part || !plan.before || !s) return;
    const outcome = s.turnOutcome;
    const command = this.setup(t.projectID).check.trim();
    const runs = command && ['finished', 'wrappedUp', 'limit'].includes(outcome.kind);
    const look = async (job) => {
      const tree = await git.snapshot(t.worktree);
      // Only talked about: the last check still counts.
      if (plan.result && plan.result.tree === tree) return plan.result;
      const c = await git.changesBetween(t.worktree, plan.before, tree);
      const outside = c.files.map((f) => f.path).filter((f) => !plans.covers(part, f));
      const r = { tree, files: c.files.length, added: c.added, deleted: c.deleted, outside, check: null, stopped: null };
      if (runs && r.files) {
        r.check = await this.runCheck(command, workdir(t), job);
        // The check may leave files behind; they are not the agent's next change.
        r.tree = await git.snapshot(t.worktree);
      }
      return r;
    };
    this.partJob(id, look, (result, err) => this.finishReview(id, outcome, result, err));
  },

  async runCheck(command, dir, job) {
    let output = '';
    const late = setTimeout(() => job.stop(), CHECK_MS);
    const code = await job.run(command, dir, (text) => (output = text));
    clearTimeout(late);
    const end = job.stopped ? '\nStopped before it was finished (a check may take 10 minutes).' : code === 0 ? '' : `\n(exit ${code})`;
    return { command, ok: code === 0 && !job.stopped, output: output.slice(-4000) + end };
  },

  finishReview(id, outcome, found, err) {
    const t = this.task(id);
    const s = t && this.liveTaskSession(t);
    if (!s || t.phase !== 'active' || !t.plan || t.plan.state !== 'working' || s.isThinking || this.taskBusy.has(id)) return;
    if (err) {
      this.notice(`The changes of this part cannot be read.\n\n${err.message}`);
      this.setPlan(id, { state: 'review', result: null });
      return;
    }
    const before = t.plan;
    const changed = !before.result || before.result.tree !== found.tree;
    // An answer to Backroom counts too, even if no file had to change.
    const looked = changed || before.asked;
    const r = { ...found };
    if (outcome.kind === 'stopped') r.stopped = 'you stopped it';
    else if (outcome.kind === 'failed') r.stopped = 'the last request failed';
    else if (outcome.kind === 'limit') r.stopped = outcome.reason;
    else if (outcome.kind === 'wrappedUp') r.stopped = 'it got close to the limit';
    else if (looked) r.stopped = null;
    const plan = { ...before, asked: false, result: r, state: 'review' };
    // What the agent said about the work stays with the part.
    const summary = looked && lastWords(s).slice(0, 1200);
    if (summary) plan.parts = plan.parts.map((p, i) => (i === plan.current ? { ...p, summary } : p));
    if (looked && r.check) plan.failures = r.check.ok ? 0 : plan.failures + 1;

    const onTrack = looked && plan.failures < 2 && this.mayGoOn(s);
    const cfg = s.sendConfig();
    // Backroom answers instead of the owner, and the part goes on.
    const reply = (text, stretch, change = {}, depth = null) => {
      if (!cfg) return false;
      this.updateTask(id, { plan: { ...plan, ...change, state: 'working', asked: true } });
      return s.send(text, [], s.effort, cfg.provider, { stretch, depth });
    };

    const say = sayFor(t.request);
    // Too long for one go: Claude looks at its own work before it goes on.
    const cutOff = r.stopped && !['stopped', 'failed'].includes(outcome.kind);
    if (onTrack && changed && cutOff && reply(plans.checkpointMessage(r.check, say), 'next')) return;
    // One try to repair it, with more thought, if there is time left.
    const time = this.partLimit(id).used(s.stretchSeconds, s.stretchLines) < 0.8;
    if (looked && !r.stopped && r.check && !r.check.ok && plan.failures === 1 && time) {
      if (reply(plans.fixMessage(r.check, say), 'same', {}, 'max')) return;
    }
    const fine = !r.stopped && (!r.check || r.check.ok);
    if (onTrack && fine && r.outside.length && !plan.explained) {
      plan.explained = true;
      if (reply(plans.outsideMessage(r.outside, say), 'same')) return;
    }
    if (looked && fine && s.effort === 'natural' && !plans.isLast(plan) && !onTrack && !s.queue.length) {
      r.stopped = `it worked ${this.prefs.get('aloneMinutes')} minutes on its own`;
    }
    this.updateTask(id, { plan, unread: !this.isShown(taskSel(t)) });
    if (onTrack && fine && !plans.isLast(plan)) this.startPart(id, { stretch: 'next' });
  },

  // Starts the proposed part, or the one after the part that was just looked at.
  startPart(id, { stretch = 'owner' } = {}) {
    const t = this.task(id);
    const { plan } = t || {};
    if (!plan || t.phase !== 'active' || plan.state === 'working' || this.partJobs.has(id) || this.taskBusy.has(id)) return;
    const s = this.taskSession(id);
    if (!s || s.isThinking || s.loading) return;
    const index = plan.state === 'review' ? plan.current + 1 : plan.current;
    if (!plan.parts[index]) return;
    const noKey = this.missingKey();
    if (noKey) {
      this.notice(noKey);
      return;
    }
    const provider = this.activeProvider;
    this.partJob(id, () => git.snapshot(t.worktree), (tree, err) => {
      if (err) this.notice(err.message);
      if (err || (this.task(id) || {}).plan !== plan || s.isThinking) return;
      this.updateTask(id, { plan: plans.begin(plan, index, tree) });
      const text = plans.partMessage(plan, index, { agents: this.prefs.get('partAgents'), undone: plan.undone }, sayFor(t.request));
      if (!s.send(text, [], s.effort, provider, { stretch, depth: plan.parts[index].effort })) this.updateTask(id, { plan });
    });
  },

  // The part ended early: go on with it, with a new limit.
  resumePart(id) {
    const { plan, request } = this.task(id) || {};
    if (!plan || plan.state !== 'review' || this.partJobs.has(id)) return;
    const s = this.taskSession(id);
    if (!s || s.isThinking || s.loading) return;
    const n = plan.current + 1;
    const text = sayFor(request)(`Go on with part ${n} where you stopped. Finish this part only, then stop.`, `从停下的地方接着做第 ${n} 部分。只做完这一部分，然后停下。`);
    s.send(text, [], s.effort, this.activeProvider, { depth: plans.partOf(plan).effort });
  },

  // Puts the files back as they were before the part. The undone work stays in the branch's history.
  undoPart(id) {
    const t = this.task(id);
    const { plan } = t || {};
    if (!plan || t.phase !== 'active' || plan.state !== 'review' || !plan.before || this.partJobs.has(id) || this.taskBusy.has(id)) return;
    const s = this.liveTaskSession(t);
    if (s && s.isThinking) return;
    this.partJob(id, () => git.restore(t.worktree, plan.before, plans.partOf(plan).title), (_, err) => {
      if (err) {
        this.notice(err.message);
        return;
      }
      this.setPlan(id, { state: 'proposed', result: null, undone: true });
      this.loadChanges(id);
    });
  },
};
