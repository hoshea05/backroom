'use strict';
// The part of AppStore behind a project: Triage, the project's chat, which hands out work and hears
// how it ended, the project's setup, and what is going on in it. Mirrors DispatchActions.swift and
// TeamActions.swift. The chat is called "triage" in saved files, as in earlier versions.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const git = require('./worktree');
const { STATE_LABELS, isOpen, shortId, slugName } = require('./taskstore');
const { waitsFor } = require('./taskplan');
const { lastWords } = require('./storefollow');
const { BUILT_IN, ANSWERING, emptyTeam, isIntroduced, agentsJSON, teamPrompt, ownAgents } = require('./team');
const { coordinatorPrompt, reportMessage } = require('./coordinator');
const { AGAIN, isBroken } = require('./blocks');
const { USUAL } = require('./models');
const { canUsePro } = require('./modelchoice');
const { excerpt } = require('./changes');
const pictures = require('./taskpictures');

// Tasks from the chat that work at the same time in one project; the next ones wait.
const AT_ONCE = 2;
// How often the chat may send a task back before the owner has said something.
const MAX_SENT_BACK = 2;
// New tasks from one answer; a longer list is a model that lost its way.
const MAX_NEW = 8;
// How many tasks it may start by itself (a review, a missing step) before the owner has said something.
const MAX_ALONE = 3;
// How often it is asked to write a block again that cannot be read.
const MAX_AGAIN = 2;
const LOST = 'This work was not started: Triage wrote it in a form Backroom cannot read. Ask for it once more.';
// States in which a task does not go on by itself.
const RESTING = ['ready', 'interrupted', 'setupFailed'];
const URGENT = ['needsYou', 'proHold', 'interrupted', 'setupFailed', 'working', 'settingUp', 'waiting'];

// The tasks in an order in which each comes after the ones it waits for. The model may name a task
// that it lists later. Two that wait for each other keep their place.
function inOrder(items) {
  const rest = [...items];
  const out = [];
  const same = (a, b) => a.toLowerCase() === b.toLowerCase();
  while (rest.length) {
    const free = rest.findIndex((item) => !item.after.some((name) => rest.some((x) => x.title !== item.title && same(x.title, name))));
    out.push(...rest.splice(Math.max(0, free), 1));
  }
  return out;
}

module.exports = {
  // MARK: The chat

  isTriage(sel) {
    if (!sel) return false;
    if (sel.kind === 'newTask') return this.chatTokens.has(sel.token);
    return sel.kind === 'session' && (this.project(sel.projectId) || {}).triageSession === sel.id;
  },

  // The project's chat; a new, empty one when the project has none yet.
  chatSelection(projectId) {
    const { triageSession: id } = this.project(projectId) || {};
    const saved = { kind: 'session', projectId, id };
    if (id && (this.sessions.has(this.selKey(saved)) || (this.sessionLists[projectId] || []).some((s) => s.id === id))) return saved;
    let token = [...this.chatTokens].find(([, p]) => p === projectId);
    token = token ? token[0] : crypto.randomUUID();
    this.chatTokens.set(token, projectId);
    return { kind: 'newTask', projectId, token };
  },

  // Turns to the project's chat. `message` is sent there when given.
  openChat(projectId, message = null) {
    if (!this.projects.some((p) => p.id === projectId)) return;
    const sel = this.chatSelection(projectId);
    this.select(sel);
    this.ownerIsHere(projectId);
    this.catchUp(projectId);
    if (!message) return;
    const noKey = this.missingKey();
    const s = this.sessionFor(sel);
    if (noKey) this.notice(noKey);
    else s.sendWhenLoaded(message, this.activeProvider);
  },

  // The owner did something in this project: waiting tasks may start.
  ownerIsHere(projectId) {
    this.ownerSeen.set(projectId, Date.now());
    this.startedAlone.delete(projectId);
    this.startWaiting(projectId);
  },

  ownerIsAway(projectId) {
    return Date.now() - (this.ownerSeen.get(projectId) || 0) > this.aloneLimit() * 1000;
  },

  // What the chat has to know with every message.
  chatContext(projectId) {
    const line = (t) => {
      let out = `- ${this.cardLabel(projectId, t.id)}[${shortId(t)}] ${t.title}: ${STATE_LABELS[this.stateOf(t)]}`;
      const c = this.taskChanges.get(t.id);
      if (c && c.files.length) {
        const names = c.files.slice(0, 8).map((f) => path.posix.basename(f.path)).join(', ');
        out += `, ${c.files.length} files changed, not merged yet (${names}${c.files.length > 8 ? ', …' : ''})`;
      }
      if (t.queued && t.paused) out += ', held by the owner';
      const first = this.blockers(t).map((b) => `“${b.title}”`);
      if (t.queued && first.length) out += `, waits until ${first.join(' and ')} is merged`;
      if (t.proHold) out += ", waits for the owner's OK to use Pro";
      return out;
    };
    const open = this.tasksIn(projectId, true).map(line);
    const closed = this.tasksIn(projectId, false).slice(0, 5).map(line);
    const trouble = this.handTrouble.get(projectId) || [];
    this.handTrouble.delete(projectId);
    const rules = this.newestNotes(projectId, 1200);
    return [
      ...(rules.length ? ['Rules and facts of this project that always hold:', ...rules] : []),
      ...(this.baseNews.get(projectId) ? [this.baseNews.get(projectId)] : []),
      ...(trouble.length ? ['This went wrong with what you handed out last:', ...trouble.map((x) => '- ' + x)] : []),
      'Open tasks now:' + (open.length ? '' : ' none'),
      ...open,
      ...(closed.length ? ['Closed last:', ...closed] : []),
      ...this.boardContext(projectId),
      ...(this.teamDrafts[projectId] ? ['The setup you proposed waits for the owner.'] : []),
    ].join('\n');
  },

  // The newest notes once more with every message: in a long conversation the ones at its start are
  // far away.
  newestNotes(projectId, room) {
    const out = [];
    for (const line of this.setup(projectId).notes.split('\n').filter(Boolean).reverse()) {
      room -= line.length;
      if (room < 0) break;
      out.unshift(line);
    }
    return out;
  },

  // Looks up where new work starts and whether another branch is newer.
  async loadBaseNews(projectId) {
    const p = this.project(projectId);
    const news = await git.baseNews(p.path, p.baseBranch).catch(() => null);
    if (!this.destroyed) this.baseNews.set(projectId, news);
  },

  // MARK: Handing out

  // The chat has ended a turn: start what it handed out.
  takeWork(projectId, s) {
    // What it did not make a task of goes back to Later. Not a card whose message it has yet to read.
    const read = this.readCards(projectId, s);
    const creating = this.handOut(projectId, s);
    if (creating) creating.then(() => this.takeBack(projectId, read));
    else this.takeBack(projectId, read);
  },

  // A promise while tasks are being made.
  handOut(projectId, s) {
    const alone = this.reportTurns.delete(projectId);
    if (alone) this.spokeUp(projectId, s.turnText);
    // Stopped or failed: the owner did not want it to go on.
    if (!['finished', 'wrappedUp'].includes(s.turnOutcome.kind)) return null;
    // Asked once to fill it; an empty board is an answer too.
    if (!this.boards.get(projectId)) this.changeBoard(projectId, () => {});
    const broken = isBroken(s.turnText);
    const work = s.takeWork();
    // All of it comes again, also what could be read: else that would be handed out twice.
    if (broken) {
      this.askAgain(projectId, alone, s);
      return null;
    }
    if (this.askedAgain.delete(projectId) && !work) this.trouble(LOST, projectId, s);
    if (!work) return null;
    for (const note of work.forget) this.dropNote(projectId, note);
    for (const note of work.notes) this.addNote(projectId, note);
    const said = alone ? { words: [], now: [], before: [] } : this.ownerSaid(s);
    // Before anything new may start in its place. Only the owner stops a task.
    if (!alone) for (const name of work.stop) this.hold(name, projectId, s);
    else if (work.stop.length) this.noteTrouble(projectId, 'Nothing was stopped: you can stop a task only when the owner has asked for it.');
    for (const m of work.messages) this.passOn(m, projectId, { alone, images: said.now }, s);
    const tasks = alone ? this.allowedAlone(work.tasks, projectId, s) : work.tasks;
    return (
      (tasks.length ? this.createTasks(tasks, projectId, said, s) : Promise.resolve())
        .catch((err) => this.trouble('The work could not be started: ' + err.message, projectId, s))
        // Afterwards: it may set the date of a task that is new.
        .then(() => work.board.length && !this.destroyed && this.takeBoard(work.board, projectId, s))
    );
  },

  noteTrouble(projectId, text) {
    this.handTrouble.set(projectId, [...(this.handTrouble.get(projectId) || []), text]);
  },

  // The owner sees it in the chat, and Triage hears it with the next message.
  trouble(text, projectId, s) {
    s.appendNote(text);
    this.noteTrouble(projectId, text);
  },

  // A block that cannot be read: nobody would do the work, and Triage would think somebody does.
  askAgain(projectId, alone, s) {
    const times = this.askedAgain.get(projectId) || 0;
    const cfg = times < MAX_AGAIN && s.sendConfig();
    if (!cfg) {
      this.askedAgain.delete(projectId);
      this.trouble(LOST, projectId, s);
      return;
    }
    this.askedAgain.set(projectId, times + 1);
    s.appendNote('The work could not be read, so nothing has started yet. Triage is writing it again.');
    // Later: this runs at the very end of its turn.
    this.later(() => {
      if (alone && !s.isThinking) this.reportTurns.add(projectId);
      s.sendWhenLoaded(AGAIN, cfg.provider, 'same');
    });
  },

  // What the owner wrote last, word for word, for the agent who does not see the chat: { words, now:
  // pictures of the newest message, before: of the ones before it }.
  ownerSaid(s) {
    const last = s.items.filter((i) => i.type === 'user').slice(-3);
    const images = (list) => list.flatMap((i) => (i.images || []).map((p) => ({ name: 'Picture', isImage: true, ...p })));
    return {
      words: last.map((i) => (i.text.length > 1500 ? i.text.slice(0, 1500) + ' …' : i.text)).filter(Boolean),
      now: images(last.slice(-1)),
      before: images(last.slice(0, -1)),
    };
  },

  // The owner wants a task to stop: one at work is stopped, one that waits does not start by itself.
  hold(name, projectId, s) {
    const t = this.openTask(name, projectId);
    if (!t) {
      this.trouble(`Not stopped: there is no open task “${name}”.`, projectId, s);
      return;
    }
    const setup = this.taskSetups.get(t.id);
    if (t.queued) this.updateTask(t.id, { paused: true });
    else if (setup) {
      // Its copy of the code is still being made: that ends, and is made again when it may go on.
      setup.stop();
      this.updateTask(t.id, { queued: true, paused: true });
    } else if (['working', 'needsYou'].includes(this.stateOf(t))) this.stopTask(t.id);
    else {
      this.trouble(`“${t.title}” is not at work, so there was nothing to stop.`, projectId, s);
      return;
    }
    s.appendNote(`Stopped: “${t.title}”. What it did so far stays.`);
  },

  // A task that Triage wants on Pro waits for the owner's yes, unless they turned that off.
  holdsForPro(model) {
    return model === 'pro' && !!this.prefs.get('askBeforePro') && canUsePro(this.activeProvider);
  },

  // Without the owner it starts only a few, so that it cannot go on for ever.
  allowedAlone(tasks, projectId, s) {
    const before = this.startedAlone.get(projectId) || 0;
    const room = Math.max(0, MAX_ALONE - before);
    if (tasks.length > room) {
      const left = tasks.slice(room).map((t) => `“${t.title}”`);
      s.appendNote(`Not started without you: ${left.join(', ')}. Say “go on” if you want that.`);
    }
    const now = tasks.slice(0, room);
    if (now.length) this.startedAlone.set(projectId, before + now.length);
    return now;
  },

  async createTasks(items, projectId, said, s) {
    const project = this.project(projectId);
    const repo = await git.inspect(project.path);
    const base = [project.baseBranch, repo.current].find((b) => b && repo.branches.includes(b)) || repo.branches[0];
    if (!base) throw new Error('this repository has no local branch to start from.');
    if (items.length > MAX_NEW) {
      this.trouble(`Only the first ${MAX_NEW} of ${items.length} tasks were started. Ask for the others when these are done.`, projectId, s);
    }
    for (const item of inOrder(items.slice(0, MAX_NEW))) {
      const role = this.helpers(projectId).find((r) => r.name === slugName(item.role));
      // Only what comes before it can hold it up, so two tasks cannot wait for each other.
      const after = item.after.map((name) => this.openTask(name, projectId)).filter(Boolean).map((t) => t.id);
      const { effort, fixedThinking: thinking } = s;
      const words = said.words.length
        ? "\n\nThe owner's last messages in the chat, word for word. They may also be about other things; your part is what is asked above.\n" +
          said.words.map((w) => '> ' + w.replace(/\n/g, '\n> ')).join('\n\n')
        : '';
      const request = item.request + this.aboutTask(item.about, projectId) + words;
      const images = [...said.now, ...said.before.slice().reverse()].slice(0, pictures.MOST);
      const task = { ...item, request, role: role ? role.name : 'coder', effort, thinking, base, after, taken: repo.branches, images };
      task.proHold = this.holdsForPro(item.model);
      const error = this.createTask(project, repo, task);
      if (error) throw new Error(error);
      this.linkBoard(this.tasks[this.tasks.length - 1]);
    }
    this.startWaiting(projectId);
  },

  // Where to find the work of the open task `name`, for the one that looks at it.
  aboutTask(name, projectId) {
    const t = name && this.openTask(name, projectId);
    if (!t || t.phase !== 'active') return '';
    const at = `git -C "${t.worktree}"`;
    return `

The work to look at is “${t.title}”, not merged yet. It is in another folder, where you change nothing: ${t.worktree}
See it with: ${at} diff ${t.baseCommit}
Files that are new and not committed: ${at} status --short
It was asked: ${t.request}`;
  },

  // An open task by its card's number (#12), its short id or its title; the newest when two have the
  // same.
  openTask(name, projectId) {
    const key = String(name).replace(/^[[\] #]+|[[\] #]+$/g, '').toLowerCase();
    const open = this.tasksIn(projectId, true);
    return this.numberedTask(name, open) || open.find((t) => shortId(t) === key || t.id.toLowerCase() === key) || open.find((t) => t.title.toLowerCase() === key) || null;
  },

  passOn(m, projectId, { alone, images }, s) {
    const t = this.openTask(m.task, projectId);
    // Not at work yet: it starts with the addition.
    if (t && t.phase === 'setup') {
      const saved = pictures.savePictures(images, t, this.pictureFolder(projectId));
      const request = `${t.request}\n\nAdded later: ${m.text}${pictures.mention(saved)}`;
      this.updateTask(t.id, { request, pictures: [...(t.pictures || []), ...saved], paused: false });
      this.startWaiting(projectId);
      return;
    }
    const work = t && this.taskSession(t.id);
    const cfg = work && work.sendConfig();
    if (!cfg) {
      this.trouble(`Not passed on: there is no open task “${m.task}”.`, projectId, s);
      return;
    }
    const sentBack = t.sentBack || 0;
    if (alone && sentBack >= MAX_SENT_BACK) {
      s.appendNote(`“${t.title}” was sent back ${MAX_SENT_BACK} times already. It waits for you.`);
      return;
    }
    this.updateTask(t.id, { sentBack: alone ? sentBack + 1 : 0 });
    const from = alone ? "From the project's chat, after a look at your work: " : "From the owner, through the project's chat: ";
    work.sendWhenLoaded(from + m.text, cfg.provider, alone ? 'next' : 'owner', this.canSee(t.model, cfg.provider) ? images : []);
  },

  // The Pro model and most models on this PC see no pictures.
  canSee(model, provider) {
    return model !== 'pro' && pictures.seesPictures(provider);
  },

  // Beside the project's setup, because a task may start much later.
  pictureFolder(projectId) {
    return path.join(path.dirname(this.teamStore.file(projectId)), 'pictures');
  },

  // MARK: Waiting tasks

  // Open tasks that have to be closed before this one starts.
  blockers(t) {
    return (t.after || []).map((id) => this.task(id)).filter((b) => b && isOpen(b));
  },

  // Starts waiting tasks, oldest first, while there is room and the owner has been here lately.
  startWaiting(projectId) {
    if (this.destroyed || this.ownerIsAway(projectId)) return;
    const open = this.tasksIn(projectId, true).reverse();
    let room = AT_ONCE - open.filter((t) => t.fromChat && ['working', 'settingUp'].includes(this.stateOf(t))).length;
    for (const t of open) {
      if (!t.queued || t.paused || t.proHold || this.taskSetups.has(t.id) || room <= 0 || this.blockers(t).length) continue;
      room -= 1;
      this.startNow(t.id);
    }
  },

  startNow(id) {
    const t = this.task(id);
    if (!t || !t.queued || this.taskSetups.has(id)) return;
    this.updateTask(id, { queued: false, paused: false });
    this.setUpTask(id);
  },

  // MARK: Reports

  // A task's state changed: there may be room for the next one, and the chat has to hear of an end.
  taskMoved(id) {
    const t = this.task(id);
    if (!t) return;
    // Later: this can run in the middle of a change to the list of tasks.
    this.later(() => this.startWaiting(t.projectID));
    if (!t.fromChat || !RESTING.includes(this.stateOf(t))) return;
    // It may go on by itself, with the next part or a check.
    this.later(() => this.report(id), this.reportDelay);
  },

  // The task, its state and its turn when it has ended and the chat has not heard of it.
  endedTask(id) {
    const t = this.task(id);
    if (!t || this.partJobs.has(id) || this.taskBusy.has(id)) return null;
    const state = this.stateOf(t);
    const turn = state === 'setupFailed' ? -1 : t.turns || 0;
    return RESTING.includes(state) && t.reported !== turn ? { t, state, turn } : null;
  },

  async report(id) {
    if (!this.endedTask(id)) return;
    await this.loadChanges(id);
    const ended = this.endedTask(id);
    if (!ended || this.destroyed) return;
    const { t, state, turn } = ended;
    const live = this.liveTaskSession(t);
    // Stopped by hand: the chat must not send it back to work.
    if (state === 'ready' && live && live.turnOutcome.kind === 'stopped') {
      this.updateTask(id, { reported: turn });
      return;
    }
    const words = (live && lastWords(live)) || t.lastWords || '';
    this.updateTask(id, { reported: turn, ...(words ? { lastWords: words.slice(0, 1500) } : {}) });
    // The owner is looking at the task itself.
    if (this.isShown({ kind: 'task', projectId: t.projectID, id })) return;
    const changes = this.taskChanges.get(id);
    const changed = !!changes && changes.files.length > 0;
    const answers = ANSWERING.has(t.role);
    const failed = state === 'ready' && live && live.turnOutcome.kind === 'failed';
    const text = [`Task [${shortId(t)}] “${t.title}” has ended: ${STATE_LABELS[state]}.`, 'It was asked: ' + t.request];
    if (t.role) text.push('Who did it: ' + t.role);
    if (state === 'interrupted') text.push('It was stopped in the middle of its work. The owner can let it go on with Continue on its card.');
    if (failed) {
      const why = live.items.filter((i) => i.type === 'note').pop();
      text.push(`Its last turn failed, so the work is probably not finished. ${why ? why.text : ''}`);
    }
    const waits = t.plan && waitsFor(t.plan);
    if (waits) text.push(`It is not finished. ${waits} The owner decides that on the task's own page; do not send it on.`);
    if (t.setupError) text.push('Its copy of the code could not be prepared: ' + t.setupError);
    if (changed) {
      const at = `git -C "${t.worktree}"`;
      text.push(
        `${changes.files.length} files changed, +${changes.added} -${changes.deleted}. See them with: ${at} diff ${t.baseCommit}` +
          ` (new files that are not committed: ${at} status --short)`
      );
      text.push('The changes:\n' + excerpt(changes));
    } else if (state === 'ready') text.push('It changed no files.');
    const result = t.plan && t.plan.result;
    if (result && result.check) text.push(`Backroom ran ${result.check.command}: ${result.check.ok ? 'passed' : 'failed'}`);
    if (words) text.push('Its last words:\n' + words.slice(answers ? -6000 : -1500));
    const images = pictures.namedPictures(words, t, (f) => this.paths.isBlocked(f));
    if (images.length) text.push('The pictures with this message are in this order: ' + images.join(', '));
    const others = this.tasksIn(t.projectID, true).filter((x) => x.id !== id && x.fromChat);
    if (!others.some((x) => ['working', 'settingUp', 'needsYou', 'proHold', 'waiting'].includes(this.stateOf(x)))) {
      text.push('No other task is at work or waiting to start.');
    }
    this.addReport(t.projectID, { id, kind: 'ended', text: text.join('\n'), pictures: images });
    // Its answer is all there is, and Triage passes that on.
    if (answers && changes && !changed && state === 'ready' && !waits && live && live.turnOutcome.kind === 'finished') {
      await this.discardTask(id, { answered: true, byOwner: false });
    }
  },

  // Tells the chat what has ended, as soon as it is free. Called again when it ends a turn.
  sendReports(projectId) {
    const list = this.reports.get(projectId);
    if (!list || !this.project(projectId)) return;
    const s = this.sessionFor(this.chatSelection(projectId));
    if (!s || s.isThinking || s.pending.length || s.queue.length || this.missingKey()) return;
    if (s.loading) {
      this.later(() => this.sendReports(projectId), 500);
      return;
    }
    this.reports.delete(projectId);
    // News about a task at work is stale once its state has changed.
    const news = list.filter((r) => !r.state || (this.task(r.id) && r.state === this.stateOf(this.task(r.id))));
    if (!news.length) return;
    this.reportTurns.add(projectId);
    const files = this.canSee(s.modelChoice, this.activeProvider) ? news.flatMap((r) => r.pictures || []) : [];
    const images = pictures.loadPictures(files, this.readPicture);
    const how = { stretch: 'next', depth: USUAL };
    if (!s.send(reportMessage(news), images, s.effort, this.activeProvider, how)) this.reportTurns.delete(projectId);
  },

  // MARK: Setup and notes

  // Reads the setup from disk; called at launch and whenever the project's chat ends a turn.
  loadTeam(projectId) {
    const p = this.projects.find((x) => x.id === projectId);
    if (!p) return;
    this.loadBoard(projectId);
    this.loadBoardChat(projectId);
    this.loadBaseNews(projectId);
    this.loadProgress(projectId);
    this.teams[projectId] = (this.teamStore.read(this.teamStore.file(projectId)) || {}).team || null;
    // { team } or { error: why it cannot be used }
    this.teamDrafts[projectId] = this.teamStore.read(this.teamStore.draftFile(projectId));
    this.ownAgents[projectId] = ownAgents(p.path);
    this.emitState();
  },

  // The setup as it is in use, also when only the project's own settings hold it.
  setup(projectId) {
    const team = { ...(this.teams[projectId] || emptyTeam()) };
    const p = this.project(projectId) || {};
    team.setupCommand = team.setupCommand || p.setupCommand || '';
    team.baseBranch = team.baseBranch || p.baseBranch || '';
    return team;
  },

  saveSetup(projectId, team) {
    const p = this.projects.find((x) => x.id === projectId);
    if (!p) return;
    this.teamStore.save(projectId, team);
    p.setupCommand = team.setupCommand || undefined;
    p.baseBranch = team.baseBranch || undefined;
    this.saveProjects();
    this.loadTeam(projectId);
  },

  editSetup(projectId, change) {
    this.saveSetup(projectId, { ...this.setup(projectId), ...change });
  },

  addNote(projectId, note) {
    const team = this.setup(projectId);
    if (!team.notes.includes(note)) this.saveSetup(projectId, { ...team, notes: (team.notes ? team.notes + '\n' : '') + note });
  },

  // Takes out the lines that say what is not true any more.
  dropNote(projectId, note) {
    const team = this.setup(projectId);
    const plain = (s) => s.replace(/^[-•* ]+|[-•* ]+$/g, '');
    const lines = team.notes.split('\n');
    const left = lines.filter((l) => plain(l) !== plain(note));
    if (left.length < lines.length) this.saveSetup(projectId, { ...team, notes: left.join('\n') });
  },

  acceptDraft(projectId) {
    const { team } = this.teamDrafts[projectId] || {};
    if (!team) return;
    const { baseBranch } = this.setup(projectId);
    this.dropDraft(projectId);
    this.saveSetup(projectId, { ...team, baseBranch: team.baseBranch || baseBranch });
  },

  dropDraft(projectId) {
    fs.rmSync(this.teamStore.draftFile(projectId), { force: true });
    this.loadTeam(projectId);
  },

  removeRole(projectId, name) {
    const team = this.teams[projectId];
    if (!team) return;
    this.teamStore.save(projectId, { ...team, roles: team.roles.filter((r) => r.name !== name) });
    this.loadTeam(projectId);
  },

  // The project's sub-agents: Backroom's setup first, then the ones in the repository.
  roles(projectId) {
    const mine = (this.teams[projectId] || { roles: [] }).roles;
    return [...mine, ...(this.ownAgents[projectId] || []).filter((a) => !mine.some((r) => r.name === a.name))];
  },

  // Everyone Triage can give a task to, besides the coder.
  helpers(projectId) {
    const own = this.roles(projectId);
    return [...own, ...BUILT_IN.filter((b) => !own.some((r) => r.name === b.name))];
  },

  // What a conversation in this project is started with, read again before every start.
  agentSetup(projectId, role) {
    const p = this.projects.find((x) => x.id === projectId);
    const team = this.teams[projectId] || null;
    if (p && role === 'triage') {
      const prompt = coordinatorPrompt({
        project: p.path,
        isRepo: git.isRepository(p.path),
        team,
        roles: this.helpers(projectId),
        draft: this.teamStore.draftFile(projectId),
        current: team ? this.teamStore.file(projectId) : null,
        language: this.language,
        provider: this.activeProvider,
      });
      return { prompt, agents: null };
    }
    // One of Backroom's own, for a project without such a role.
    const mine = !this.roles(projectId).some((r) => r.name === role) && BUILT_IN.find((r) => r.name === role);
    if (!p || !(team || mine)) return { prompt: null, agents: null };
    const known = team || emptyTeam();
    const prompt = teamPrompt(mine ? { ...known, roles: [...known.roles, mine] } : known, role);
    return { prompt, agents: team ? agentsJSON(team) : null };
  },

  // What the window shows of the setup.
  teamView(projectId) {
    const draft = this.teamDrafts[projectId];
    return {
      setup: this.setup(projectId),
      introduced: isIntroduced(this.teams[projectId]),
      draft: draft || null,
      // Only those from the setup can be taken out here.
      roles: this.helpers(projectId).map((r) => ({ ...r, own: !((this.teams[projectId] || {}).roles || []).some((x) => x.name === r.name) })),
      isRepo: git.isRepository(this.project(projectId).path),
    };
  },

  // MARK: What is going on

  // What a task wants to know, shown above the input of the project's chat; the oldest task first.
  taskQuestion(projectId) {
    for (const t of this.tasksIn(projectId, true).reverse()) {
      const s = this.liveTaskSession(t);
      if (s && s.pending.length) return { task: t.id, title: t.title, pending: s.pending };
    }
    return null;
  },

  // State of a conversation that is open in the background; null when nothing happens there.
  chatState(sel) {
    const s = this.sessions.get(this.selKey(sel));
    if (!s) return null;
    return s.pending.length ? 'needsYou' : s.isThinking ? 'working' : null;
  },

  // The most urgent thing in a project, for its tile: { state, unread }, or null.
  projectState(projectId) {
    const tasks = this.tasksIn(projectId, true);
    const states = tasks.map((t) => this.stateOf(t));
    for (const [key, s] of this.sessions) {
      if (this.projectIdOfKey(key) === projectId && !key.startsWith('t:')) states.push(s.pending.length ? 'needsYou' : s.isThinking ? 'working' : null);
    }
    const state = URGENT.find((x) => states.includes(x));
    if (state) return { state, unread: false };
    return this.triageUnread.has(projectId) || tasks.some((t) => t.unread) ? { state: 'ready', unread: true } : null;
  },

  // Who is at work in a task right now: a sub-agent while one runs, else the task's own role.
  activeRole(t) {
    const s = this.liveTaskSession(t);
    return (s && s.activeRole) || t.role || 'coder';
  },

  // Conversations of a project besides its chat: `open` are worth a row of their own.
  chatsOf(projectId) {
    const open = [];
    const history = [];
    const shown = this.selKey(this.selection);
    for (const info of this.conversations(projectId)) {
      const sel = info.fromClaude ? { kind: 'claude', projectId, file: info.file } : { kind: 'session', projectId, id: info.id };
      if (this.isTriage(sel) || (this.boardChats.get(projectId) || new Set()).has(info.id)) continue;
      const state = this.chatState(sel);
      const isOpenChat = state || this.recentChats.has(info.id) || this.selKey(sel) === shown;
      (isOpenChat ? open : history).push({ ...info, state });
    }
    return { open, history };
  },
};
