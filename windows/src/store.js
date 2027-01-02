'use strict';
// App state shared by the main process and the window. Mirrors AppStore in BackroomApp.swift.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { EventEmitter } = require('events');
const { createSessionIndex } = require('./sessions');
const { createClaudeImport } = require('./claudeimport');
const outlook = require('./outlook');
const models = require('./models');
const providers = require('./providers');
const { ClaudeSession } = require('./session');
const { readSaved, writeJson } = require('./jsonfile');
const { ClaudeFlags, findClaude } = require('./proc');
const { IncognitoFiles, removeAll } = require('./incognito');
const { TaskStore, isOpen } = require('./taskstore');
const { TeamStore } = require('./team');
const { languageName } = require('./coordinator');
const { sayIn, systemSay } = require('./say');
const { isRepository, isWorktree } = require('./worktree');
const { asModelChoice } = require('./modelchoice');
const { TurnLog } = require('./turnlog');
const { FOLLOW_PACE, followActions } = require('./storefollow');

// How long the balance lasts is looked at again this long after a new charge, and this often without
// one: "right now" ends by itself.
const OUTLOOK_MS = { soon: 3000, tick: 5 * 60 * 1000 };
// The balance is in view all the time.
const BALANCE_MS = 3 * 60 * 1000;

const GENERAL_ID = '00000000-0000-0000-0000-000000000001';

// Settings the window only reads and writes.
const PLAIN_PREFS = ['timelineSpan', 'timelineOpen', 'panelFolded', 'panelWidth', 'askBeforePro'];
// Settings with a number, and what they may be.
const LIMITS = { partMinutes: [2, 60], partLines: [50, 1000], partAgents: [0, 5], aloneMinutes: [5, 240] };

// A conversation that was not used for this long stops its process.
const IDLE_MS = 20 * 60 * 1000;

function uuidUpper() {
  return crypto.randomUUID().toUpperCase();
}

function selKey(sel) {
  if (!sel) return null;
  if (sel.kind === 'newTask') return `new:${sel.projectId}:${sel.token}`;
  if (sel.kind === 'session') return `s:${sel.projectId}:${sel.id}`;
  if (sel.kind === 'claude') return `c:${sel.projectId}:${sel.file}`;
  if (sel.kind === 'task') return `t:${sel.projectId}:${sel.id}`;
  if (sel.kind === 'home') return `h:${sel.projectId}:`;
  if (sel.kind === 'board') return `b:${sel.projectId}:`;
  // Always in General, and never saved.
  if (sel.kind === 'incognito') return `i:${GENERAL_ID}:${sel.token}`;
  return null;
}

function projectIdOfKey(key) {
  if (!key) return null;
  const i = key.indexOf(':');
  const j = key.indexOf(':', i + 1);
  return j > i ? key.slice(i + 1, j) : null;
}

function samePath(a, b, isWin) {
  const norm = (p) => {
    let s = path.resolve(p);
    if (s.endsWith(path.sep)) s = s.slice(0, -1);
    return isWin ? s.toLowerCase() : s;
  };
  return norm(a) === norm(b);
}

class AppStore extends EventEmitter {
  constructor({ paths, prefs, keyStore, deps = {} }) {
    super();
    this.paths = paths;
    this.prefs = prefs;
    this.keyStore = keyStore;
    this.fetchImpl = deps.fetchImpl || globalThis.fetch;
    this.trashItem = deps.trashItem || null;
    this.sessionIndex = createSessionIndex(paths);
    this.turnLog = new TurnLog(paths.configDir);
    this.turnLog.listeners.add(() => this.outlookSoon());
    this.outlook = null;
    // A picture on disk as { mediaType, data }; the app makes large ones smaller (see main.js).
    this.readPicture = deps.readPicture;
    this.claudeImport = createClaudeImport(paths, this.sessionIndex);
    this.providerStore = new providers.ProviderStore(paths.configDir);
    this.flags = deps.flags || new ClaudeFlags();
    this.sessionDeps = {
      fetchImpl: this.fetchImpl,
      claudePath: deps.claudePath || null,
      spawnImpl: deps.spawnImpl || null,
      flags: this.flags,
    };
    this.language = languageName(deps.locale);
    this.systemSay = deps.locale ? sayIn(deps.locale) : systemSay();
    this.selKey = selKey;
    this.projectIdOfKey = projectIdOfKey;

    this.general = { id: GENERAL_ID, name: 'General', path: paths.home };
    this.projects = this.loadProjects();
    this.providers = this.providerStore.load();
    this.sessionLists = {};
    this.claudeLists = {};
    this.selection = null;
    this.sessions = new Map();
    this.titling = new Set();
    this.balances = {};
    this.balanceLoading = false;
    this.destroyed = false;
    this.lastActivity = new Map();
    // Keys of conversations that have got their own id since: a click may still carry the old one.
    this.renamed = new Map();
    // Conversations used since launch; they stay out of the history.
    this.recentChats = new Set();
    // Open incognito sessions, oldest first.
    this.incognito = [];
    // What is shown beside the project's chat (see "The panel" below).
    this.threadFromBoard = false;
    this.threadFull = false;
    this.sideChatOpen = false;
    this.panelBehind = null;
    this.lastGeneral = null;
    this.loadSides();

    // Tasks (see storetasks.js).
    this.taskStore = new TaskStore(paths);
    this.tasks = this.taskStore.load();
    this.taskSetups = new Map();
    this.taskSetupLog = new Map(); // latest output of a running or failed setup command
    this.taskBusy = new Set(); // being closed, merged or reopened right now
    this.taskChanges = new Map(); // what each open task changed so far
    this.taskComments = new Map(); // remarks on the changes that were not sent yet
    this.partJobs = new Map(); // parts Backroom is busy with itself: running the check, or git
    this.taskStates = new Map(this.tasks.map((t) => [t.id, this.stateOf(t)]));

    // Projects and their chats (see storechat.js).
    this.teamStore = new TeamStore(paths);
    this.teams = {};
    this.teamDrafts = {};
    this.ownAgents = {};
    this.chatTokens = new Map(); // chats without a message yet -> their project
    this.ownerSeen = new Map(); // when the owner last did something in a project
    this.reports = new Map(); // what Triage has not been told yet about tasks
    this.reportTurns = new Set(); // the projects where it is answering that
    this.startedAlone = new Map(); // tasks it has started without the owner since they last wrote
    this.followed = new Map(); // what it last told about each task at work (see storefollow.js)
    this.followPace = { ...FOLLOW_PACE };
    this.triageUnread = new Set(); // projects where it said something by itself that the owner has not seen
    this.handTrouble = new Map(); // what could not be handed out, for its next message
    this.askedAgain = new Map(); // how often it was asked to write a block again
    this.baseNews = new Map(); // where new work starts, and newer branches beside it
    this.progress = new Map(); // see storeprogress.js
    this.boards = new Map(); // see storeboard.js
    this.boardHanded = new Map(); // cards it was given and has not answered: item id -> the message
    this.boardProblems = new Map();
    this.boardChats = new Map();
    this.boardRefused = new Map(); // dates it gave without the owner's words, until it has been told
    // How long a task has to be at rest before it counts as ended (tests use less).
    this.reportDelay = 2000;

    for (const p of this.allProjects) {
      try {
        this.claudeImport.linkMemory(p.path);
      } catch {}
      this.sessionLists[p.id] = this.sessionIndex.list(p.path);
    }
    for (const p of this.projects) this.loadTeam(p.id);
    // Bypass has to be allowed in Settings first.
    if (this.modeRaw === models.PERMISSION_MODES.bypass.raw && !prefs.get('allowBypass')) prefs.set('permMode', models.PERMISSION_MODES.auto.raw);
    this.reloadClaude();
    // Start where the owner was: in General's last conversation, or the chat of the project used last.
    this.lastGeneral = this.savedGeneral();
    const start = this.projects.find((p) => p.id === prefs.get('lastProject')) || this.projects[0];
    if (prefs.get('lastProject') === GENERAL_ID && this.lastGeneral) this.selection = this.lastGeneral;
    else this.selection = start ? this.chatSelection(start.id) : { kind: 'newTask', projectId: GENERAL_ID, token: crypto.randomUUID() };
  }

  // For the running app: asks which options Claude Code knows, clears what a crash left of
  // incognito sessions, and looks at what the open tasks have changed.
  launch() {
    this.flags.probe(this.sessionDeps.claudePath || findClaude(this.paths), this.sessionDeps.spawnImpl || undefined);
    removeAll();
    for (const t of this.tasks) if (t.phase === 'active') this.loadChanges(t.id);
    this.idleTimer = setInterval(() => this.stopIdle(Date.now() - IDLE_MS), 60000);
    this.watchTasks();
    this.readOutlook();
    this.outlookTimer = setInterval(() => this.readOutlook(), OUTLOOK_MS.tick);
    this.balanceTimer = setInterval(() => this.refreshBalance(), BALANCE_MS);
    // What was cut off when Backroom was last closed.
    if (this.page !== GENERAL_ID) {
      this.ownerIsHere(this.page);
      this.catchUp(this.page);
    }
  }

  // Every conversation that was used has a Claude Code process, which takes a few hundred
  // megabytes. One that rests is stopped; the next message starts it again where it was.
  stopIdle(before) {
    for (const [key, s] of this.sessions) {
      if (key === selKey(this.selection) || !(s.lastUsed < before) || !s.isResting) continue;
      s.stop();
      // Nothing in a read-only one can get lost.
      if (key.startsWith('c:')) this.sessions.delete(key);
    }
  }

  // Conversations and tasks in which an agent is at work.
  get workingCount() {
    return new Set([...this.sessions.values()].filter((s) => s.isThinking)).size + this.taskSetups.size;
  }

  later(fn, ms = 0) {
    setTimeout(() => {
      if (!this.destroyed) fn();
    }, ms);
  }

  // MARK: How long the balance lasts

  // Several turns can end at once; one look a few seconds later is enough.
  outlookSoon() {
    if (this.outlookWait) return;
    this.outlookWait = setTimeout(() => {
      this.outlookWait = null;
      if (!this.destroyed) this.readOutlook();
    }, OUTLOOK_MS.soon);
    if (this.outlookWait.unref) this.outlookWait.unref();
  }

  readOutlook(now = Date.now()) {
    this.outlook = outlook.outlookOf(this.turnLog.between(now - outlook.DAYS * 86400000, now + 60000), now);
    this.emitState();
  }

  // One message for the owner, shown over the window.
  notice(text) {
    this.emit('notice', text);
  }

  // Why nothing can be sent to the provider in use, or null.
  missingKey() {
    const p = this.activeProvider;
    if (!providers.needsKey(p) || this.keyStore.hasKey(p.keychainService)) return null;
    return `No API key for ${p.name}. Add it in Settings → Providers.`;
  }

  // MARK: Persistence

  loadProjects() {
    const list = readSaved(this.paths.projectsFile, []);
    if (!Array.isArray(list)) return [];
    return list
      .filter((p) => p && typeof p === 'object' && p.id && p.name && p.path)
      // Other fields: baseBranch and setupCommand for new tasks, copyFiles (local files a task's
      // copy gets when git ignores them), triageSession (the project's chat).
      .map((p) => ({ ...p }));
  }

  saveProjects() {
    writeJson(this.paths.projectsFile, this.projects, { indent: 2 });
  }

  get allProjects() {
    return [this.general, ...this.projects];
  }

  project(id) {
    return this.allProjects.find((p) => p.id === id) || null;
  }

  get effort() {
    return models.asEffort(this.prefs.get('effort')) || 'natural';
  }

  set effort(v) {
    this.prefs.set('effort', v);
    this.emitState();
  }

  get modeRaw() {
    const v = this.prefs.get('permMode');
    const known = models.PERMISSION_ORDER.map((k) => models.PERMISSION_MODES[k].raw);
    return known.includes(v) ? v : models.PERMISSION_MODES.auto.raw;
  }

  set modeRaw(v) {
    this.prefs.set('permMode', v);
    this.emitState();
  }

  get activeProvider() {
    const id = this.prefs.get('activeProvider');
    return this.providers.find((p) => p.id === id) || this.providers[0] || providers.deepSeek();
  }

  set activeProvider(p) {
    if (!p) return;
    this.prefs.set('activeProvider', p.id);
    this.emitState();
    this.refreshBalance();
  }

  emitState() {
    if (!this.destroyed) this.emit('state', this.serializeState());
  }

  emitActiveSession() {
    if (this.destroyed) return;
    this.emit('session', this.activeSessionState());
  }

  // The project's chat, when it is in view beside what is selected.
  emitChat() {
    if (!this.destroyed) this.emit('chat', this.chatBesideState());
  }

  // Both conversations on screen.
  emitViews() {
    this.emitActiveSession();
    this.emitChat();
  }

  serializeState() {
    return {
      home: this.paths.home,
      configDir: this.paths.configDir,
      blockedCount: this.paths.blockedFolders().length,
      projects: this.allProjects,
      providers: this.providers,
      activeProviderId: this.activeProvider.id,
      activeProviderHasKey: !this.missingKey(),
      prefs: {
        effort: this.effort,
        permMode: this.modeRaw,
        activeProvider: this.prefs.get('activeProvider') || '',
        allowBypass: !!this.prefs.get('allowBypass'),
        autoCompact: this.prefs.get('autoCompact') || 'auto',
        textZoom: Number(this.prefs.get('textZoom')) || 1,
        ...Object.fromEntries(PLAIN_PREFS.map((k) => [k, this.prefs.get(k)])),
        ...Object.fromEntries(Object.keys(LIMITS).map((k) => [k, this.prefs.get(k)])),
        slashCommands: this.prefs.get('slashCommands') || ['compact', 'clear', 'context', 'init'],
      },
      selection: this.selection,
      selectionKey: selKey(this.selection),
      chatKey: selKey(this.chatBeside()),
      isTriage: this.isTriage(this.selection),
      info: this.info(this.selection),
      away: this.ownerIsAway(this.page),
      chats: this.chatsOf(this.page),
      states: Object.fromEntries(this.allProjects.map((p) => [p.id, this.projectState(p.id)])),
      tasks: this.tasks.map((t) => this.taskView(t)),
      incognito: this.incognito.map((token, i) => ({
        token,
        title: i === 0 ? 'Incognito' : `Incognito ${i + 1}`,
        state: this.chatState({ kind: 'incognito', token }),
      })),
      chatState: this.page === GENERAL_ID ? null : this.chatState(this.chatSelection(this.page)),
      team: this.page === GENERAL_ID ? null : this.teamView(this.page),
      triageUnread: this.triageUnread.has(this.page),
      board: this.board(this.page),
      handed: this.handedCards(this.page),
      boardProblem: this.boardProblems.get(this.page) || null,
      progress: this.progressOf(this.page),
      panel: this.panelShown,
      panelFolded: !!this.prefs.get('panelFolded'),
      threadFromBoard: this.threadFromBoard,
      threadFull: this.threadFull,
      sideChatOpen: this.sideChatOpen,
      hasSideChat: this.hasSideChat(this.selection),
      draftWaits: this.projects.filter((p) => this.teamDrafts[p.id]).map((p) => p.id),
      titling: [...this.titling],
      balances: this.balances,
      balanceLoading: this.balanceLoading,
      outlook: this.balanceOutlook(),
    };
  }

  // { short, detail, low } for the balance in view; null while there is nothing to go by.
  balanceOutlook() {
    const balance = this.balances[this.activeProvider.id];
    return balance && balance.cny ? outlook.outlookText(this.outlook, balance.cny) : null;
  }

  // The project the window shows.
  get page() {
    return (this.selection && this.selection.projectId) || GENERAL_ID;
  }

  activeSessionState() {
    if (!this.selection) return { key: null, state: null };
    const s = this.sessionFor(this.selection);
    return { key: selKey(this.selection), state: s ? s.serialize() : null };
  }

  // The project's chat, while something else is selected beside it: { key, state }, or null.
  chatBesideState() {
    const sel = this.chatBeside();
    const s = sel && this.sessionFor(sel);
    return s ? { key: selKey(sel), state: s.serialize() } : { key: null, state: null };
  }

  // MARK: The panel

  // Shown beside the project's chat: a task or a separate conversation. General has no chat of its
  // own, so its conversations take the main place.
  isThread(sel) {
    if (!sel || sel.projectId === GENERAL_ID) return false;
    return sel.kind === 'task' || (['session', 'claude', 'newTask'].includes(sel.kind) && !this.isTriage(sel));
  }

  // The project's chat when it is in view without being selected.
  chatBeside() {
    if (this.page === GENERAL_ID || this.isTriage(this.selection)) return null;
    return this.threadFull && this.isThread(this.selection) ? null : this.chatSelection(this.page);
  }

  // It shows something other than the list of threads: that was asked for, so folding does not hide it.
  get panelHasPage() {
    return ['board', 'home'].includes((this.selection || {}).kind) || this.isThread(this.selection);
  }

  // General has only its list of conversations there, so it is always open.
  get panelShown() {
    return this.page === GENERAL_ID || !this.prefs.get('panelFolded') || this.panelHasPage;
  }

  // Folds the panel away, or brings it back with what it showed.
  togglePanel() {
    if (this.page === GENERAL_ID) return;
    if (this.panelShown) {
      this.panelBehind = this.panelHasPage ? this.selection : null;
      this.prefs.set('panelFolded', true);
      if (this.panelHasPage) this.openChat(this.page);
    } else {
      this.prefs.set('panelFolded', false);
      const behind = this.panelBehind;
      this.panelBehind = null;
      if (behind && behind.projectId === this.page) this.select(behind);
    }
    this.emitState();
  }

  // The list of threads beside the chat, also when it was folded.
  showThreads(projectId) {
    this.prefs.set('panelFolded', false);
    this.openChat(projectId);
  }

  // From a thread back to the list or the board it was opened from.
  closeThread() {
    if (this.threadFromBoard) this.select({ kind: 'board', projectId: this.page });
    else this.showThreads(this.page);
  }

  setThreadFull(full) {
    this.threadFull = !!full && this.isThread(this.selection);
    if (!this.threadFull) this.triageUnread.delete(this.page);
    this.emitState();
    this.emitViews();
  }

  // Whether the selection is a conversation that is in view and can be asked about.
  hasSideChat(sel) {
    if (!sel) return false;
    if (sel.kind === 'task') {
      const t = this.task(sel.id);
      return !!t && t.phase === 'active' && !this.taskBusy.has(t.id) && isWorktree(t.worktree);
    }
    return ['session', 'newTask', 'incognito'].includes(sel.kind);
  }

  // Turns to that conversation and opens its side chat, or closes it if it is open. Without `sel` it
  // is the one in view.
  toggleSideChat(sel = this.selection) {
    if (!this.hasSideChat(sel)) return;
    const open = !(this.sideChatOpen && selKey(sel) === selKey(this.selection));
    if (selKey(sel) !== selKey(this.selection)) this.select(sel);
    this.sideChatOpen = open;
    this.emitState();
  }

  pushAll() {
    this.emitState();
    this.emitViews();
    this.refreshBalance();
  }

  // MARK: Conversations

  conversations(inProjectId) {
    const own = this.sessionLists[inProjectId] || [];
    const ownIds = new Set(own.map((s) => s.id));
    const claude = (this.claudeLists[inProjectId] || []).filter((s) => !ownIds.has(s.id));
    return [...own, ...claude].sort((a, b) => b.date - a.date);
  }

  reloadClaude() {
    // Renaming or titling many conversations asks for this repeatedly; one pass covers them.
    if (this.claudeReload) return;
    this.claudeReload = true;
    setImmediate(() => {
      this.claudeReload = false;
      if (this.destroyed) return;
      let result = {};
      try {
        result = this.claudeImport.assign(this.projects);
      } catch {}
      this.claudeLists = result;
      this.emitState();
    });
  }

  // What the small calls of Backroom's own need.
  get callDeps() {
    return { fetchImpl: this.fetchImpl, turnLog: this.turnLog };
  }

  sessionOptions(project) {
    return {
      project,
      paths: this.paths,
      prefs: this.prefs,
      keyStore: this.keyStore,
      sessionIndex: this.sessionIndex,
      turnLog: this.turnLog,
      deps: this.sessionDeps,
    };
  }

  // What every conversation needs from the app.
  wire(s) {
    s.mode = this.modeRaw;
    s.onModeChange = (m) => {
      this.modeRaw = m;
    };
    s.onAttention = (kind) => this.emit('attention', kind);
    s.sendConfig = () => (this.missingKey() ? null : { effort: s.effort, provider: this.activeProvider });
    s.workLimit = () => this.chatLimit();
    if (!s.incognito) {
      s.onEffortChange = (e) => this.sessionIndex.setEffort(s.sessionID, e);
      if (s.sessionID) s.restoreThinking(this.sessionIndex.thinking(s.sessionID));
      s.onThinkingChange = (v) => this.sessionIndex.setThinking(s.sessionID, v);
      s.modelChoice = (s.sessionID && this.sessionIndex.modelChoice(s.sessionID)) || 'auto';
      s.onModelChoiceChange = (choice) => this.sessionIndex.setModelChoice(s.sessionID, choice);
    }
    // Thinking depth: the owner's choice if there is one, else judged for each message.
    s.judgeDepth = (text) => {
      const provider = (s.incognito && s.startedProvider) || this.activeProvider;
      return providers.judgeDepth(text, provider, this.keyStore, this.callDeps);
    };
  }

  // Keeps a live conversation under its row and passes its changes on.
  attach(s, sel) {
    this.sessions.set(selKey(sel), s);
    s.on('change', () => {
      if (this.selection && this.sessions.get(selKey(this.selection)) === s) this.emitActiveSession();
      else if (!this.destroyed && this.sessions.get(selKey(this.chatBeside())) === s) this.emitChat();
      const t = sel.kind === 'task' ? this.task(sel.id) : null;
      if (t) this.refreshTaskState(t.id);
      // Conversations change many times a second; the list of threads only hears about what it shows.
      const line = t ? this.progressLine(t) : '';
      const now = `${s.pending.length}|${s.pending.length ? s.pending[0].id : ''}|${s.isThinking}|${s.activeRole || ''}|${line}`;
      if (this.lastActivity.get(s) === now) return;
      this.lastActivity.set(s, now);
      this.emitState();
    });
  }

  sessionFor(sel) {
    if (!sel || sel.kind === 'home' || sel.kind === 'board') return null;
    if (sel.kind === 'task') return this.taskSession(sel.id);
    if (sel.kind === 'incognito') return this.incognitoSession(sel.token);
    const key = selKey(sel);
    if (this.sessions.has(key)) return this.sessions.get(key);
    const project = this.project(sel.projectId);
    if (!project) return null;
    const lists = sel.kind === 'claude' ? this.claudeLists : this.sessionLists;
    const info = sel.kind === 'newTask' ? null : this.info(sel) || (lists[project.id] || []).find((x) => x.id === sel.id) || null;
    if (sel.kind === 'claude' && !info) return null;
    // One from Claude Code is read-only until the owner continues it.
    const s = new ClaudeSession({ ...this.sessionOptions(project), resume: info, imported: sel.kind === 'claude', background: true });
    this.wire(s);
    if (info) this.attachSide(s, this.sideKeyOf.conversation(info.id));
    // Each conversation remembers its own Effort; a saved one wins, else the default.
    s.effort = models.asEffort(this.sessionIndex.efforts()[s.sessionID]) || this.effort;
    const triage = this.isTriage(sel);
    if (triage) {
      s.role = 'triage';
      const draft = this.teamStore.draftFile(project.id);
      // Claude Code does not make folders outside the project unasked.
      fs.mkdirSync(path.dirname(draft), { recursive: true });
      // Without git there are no tasks, and the chat does the work itself.
      if (isRepository(project.path)) s.allowedFile = draft;
      s.context = (message) => this.chatContext(project.id, message);
    }
    s.agentSetup = () => this.agentSetup(project.id, s.role);
    s.onIdle = () => {
      this.checkpoint(s);
      if (triage) this.sendReports(project.id);
    };
    s.onTurnStart = () => {
      if (s.sessionID) this.recentChats.add(s.sessionID);
      // Reports and checkpoints go on without the owner.
      if (triage && !this.reportTurns.has(project.id) && s.aloneSeconds === 0) this.ownerIsHere(project.id);
    };
    s.onSessionID = (sid) => this.sessionStarted(s, project.id, sid);
    s.onTurnEnd = () => {
      if (this.destroyed) return;
      this.refresh(project.id);
      this.refreshBalance();
      if (triage) {
        this.loadTeam(project.id);
        this.takeWork(project.id, s);
      } else this.nameConversation(s, project);
      this.emitState();
      // After the session is done with the turn: a waiting message may start the next one.
      this.later(() => {
        this.checkpoint(s);
        if (triage) this.sendReports(project.id);
      });
    };
    // The chat's answer to a report never came.
    if (triage) s.onBroken = () => this.reportTurns.delete(project.id);
    if (triage) s.onUnqueued = (text) => this.takeBackMessage(project.id, text);
    this.attach(s, sel);
    return s;
  }

  // Claude Code has given a conversation its id; from now on it is a saved one.
  sessionStarted(s, projectId, sid) {
    if (this.destroyed || s.imported) return;
    this.sessionIndex.setEffort(sid, s.effort);
    this.sessionIndex.setThinking(sid, s.fixedThinking);
    this.sessionIndex.setModelChoice(sid, s.modelChoice);
    if (!s.sideKey) this.attachSide(s, this.sideKeyOf.conversation(sid));
    this.recentChats.add(sid);
    const p = this.projects.find((x) => x.id === projectId);
    if (s.role === 'triage' && p && p.triageSession !== sid) {
      p.triageSession = sid;
      this.saveProjects();
    }
    const sel = { kind: 'session', projectId, id: sid };
    if (this.sessions.get(selKey(sel)) === s) return;
    // From now on it has one row, under its own name.
    const before = [...this.sessions].filter(([, x]) => x === s).map(([key]) => key);
    const shown = before.includes(selKey(this.selection));
    this.sessions.set(selKey(sel), s);
    for (const key of before) {
      this.sessions.delete(key);
      this.renamed.set(key, selKey(sel));
      if (key.startsWith('new:')) this.chatTokens.delete(key.slice(`new:${projectId}:`.length));
    }
    this.refresh(projectId);
    this.watchListing(s, projectId);
    if (shown) this.select(sel);
    else {
      this.emitState();
      this.emitChat();
    }
  }

  // A new session's transcript is written a moment after it starts; list it in the sidebar as soon
  // as it exists instead of waiting for the turn to end.
  watchListing(s, projectId) {
    this.later(() => {
      if (!s.busy) return;
      this.refresh(projectId);
      if ((this.sessionLists[projectId] || []).some((x) => x.id === s.sessionID)) this.emitState();
      else this.watchListing(s, projectId);
    }, 400);
  }

  // MARK: Incognito

  // Opens a new incognito session, or the one that is still empty. Always in General.
  newIncognito() {
    const empty = this.incognito.filter((token) => {
      const s = this.sessions.get(selKey({ kind: 'incognito', token }));
      return !s || !s.items.length;
    });
    const token = empty.pop() || crypto.randomUUID();
    if (!this.incognito.includes(token)) this.incognito.push(token);
    this.select({ kind: 'incognito', projectId: GENERAL_ID, token });
  }

  // Unlike other conversations nothing is remembered about it: no title, no Effort, no list entry.
  incognitoSession(token) {
    const sel = { kind: 'incognito', projectId: GENERAL_ID, token };
    if (this.sessions.has(selKey(sel))) return this.sessions.get(selKey(sel));
    if (!this.incognito.includes(token)) return null;
    const s = new ClaudeSession(this.sessionOptions(this.general));
    s.incognito = new IncognitoFiles(this.paths.configDir);
    this.wire(s);
    s.effort = this.effort;
    s.onIdle = () => this.checkpoint(s);
    s.onTurnEnd = () => {
      this.refreshBalance();
      this.later(() => this.checkpoint(s));
    };
    this.attach(s, sel);
    return s;
  }

  // Ends it for good. Resolves when its process and files are gone.
  async endIncognito(token) {
    const key = selKey({ kind: 'incognito', token });
    const s = this.sessions.get(key);
    this.sessions.delete(key);
    this.incognito = this.incognito.filter((t) => t !== token);
    if (selKey(this.selection) === key) this.newTask(GENERAL_ID);
    else this.emitState();
    if (s) await s.endIncognito();
  }

  info(sel) {
    if (!sel) return null;
    if (sel.kind === 'session') return (this.sessionLists[sel.projectId] || []).find((s) => s.id === sel.id) || null;
    if (sel.kind === 'claude') return (this.claudeLists[sel.projectId] || []).find((s) => s.file === sel.file) || null;
    return null;
  }

  select(sel) {
    if (!sel) return;
    const before = this.selection;
    this.selection = { ...sel, projectId: sel.projectId || GENERAL_ID };
    if (selKey(before) !== selKey(this.selection)) {
      // A thread closes to where it was opened; a fresh one starts beside the chat.
      if (!this.isThread(this.selection)) Object.assign(this, { threadFromBoard: false, threadFull: false });
      else if (!this.isThread(before)) this.threadFromBoard = before.kind === 'board';
      if (!this.hasSideChat(this.selection)) this.sideChatOpen = false;
    }
    if (this.page === GENERAL_ID) this.rememberGeneral();
    const live = this.sessions.get(selKey(this.selection));
    if (live) live.lastUsed = Date.now();
    this.prefs.set('lastProject', this.selection.projectId);
    // The project's chat stays on screen beside its pages and threads.
    if (!this.threadFull) this.triageUnread.delete(this.selection.projectId);
    if (sel.kind === 'task' && this.task(sel.id)) {
      this.updateTask(sel.id, { unread: false });
      this.loadChanges(sel.id);
    }
    this.emitState();
    this.emitViews();
  }

  newTask(projectId) {
    if (this.project(projectId)) this.select({ kind: 'newTask', projectId, token: crypto.randomUUID() });
  }

  // Turns the whole window to a project. General opens where the owner was there.
  openProject(id) {
    this.refresh(id);
    if (id === GENERAL_ID) this.openGeneral();
    else this.openChat(id);
  }

  // Already there, it stays where it is. Else the conversation used last if it still exists, one that
  // waits or is at work, or the newest; a new one only when there is none.
  openGeneral() {
    if (this.page === GENERAL_ID) {
      this.emitState();
      return;
    }
    const listed = this.conversations(GENERAL_ID).map((s) =>
      s.fromClaude ? { kind: 'claude', projectId: GENERAL_ID, file: s.file } : { kind: 'session', projectId: GENERAL_ID, id: s.id }
    );
    const inState = (state) => listed.find((sel) => this.chatState(sel) === state);
    const last = this.isGeneral(this.lastGeneral) ? this.lastGeneral : inState('needsYou') || inState('working') || listed[0];
    if (last) this.select(last);
    else this.newTask(GENERAL_ID);
  }

  // A conversation in General that still exists.
  isGeneral(sel) {
    if (!sel || sel.projectId !== GENERAL_ID) return false;
    if (sel.kind === 'incognito') return this.incognito.includes(sel.token);
    return this.sessions.has(selKey(sel)) || !!this.info(sel);
  }

  // Where General opens again, also after a restart. A new or an incognito one is not written down.
  rememberGeneral() {
    this.lastGeneral = this.selection;
    const { kind, id, file } = this.selection;
    this.prefs.set('lastGeneral', kind === 'session' ? { kind, id } : kind === 'claude' ? { kind, file } : null);
  }

  savedGeneral() {
    const saved = this.prefs.get('lastGeneral');
    const sel = saved && { ...saved, projectId: GENERAL_ID };
    // Claude Code's own are listed a moment later.
    return sel && (sel.kind === 'session' ? this.isGeneral(sel) : false) ? sel : null;
  }

  // Where new work begins: the project's chat. General has none and opens on a new conversation.
  startNew(id) {
    if (id === GENERAL_ID) this.newTask(id);
    else this.openChat(id);
  }

  refresh(projectId) {
    const p = this.project(projectId);
    if (!p) return;
    this.sessionLists[projectId] = this.sessionIndex.list(p.path);
  }

  continueClaude(info, projectId) {
    const project = this.project(projectId);
    if (!project) return null;
    if (this.paths.isBlocked(project.path)) return 'That folder is blocked.';
    if (!this.claudeImport.copyForResume(info, project.path)) return 'Could not copy the conversation.';
    this.sessions.delete(selKey({ kind: 'claude', projectId, file: info.file }));
    this.recentChats.add(info.id);
    this.refresh(projectId);
    this.select({ kind: 'session', projectId, id: info.id });
    return null;
  }

  async continueFresh(s, project) {
    if (!s || !s.sessionID) return false;
    const id = s.sessionID;
    const file = this.sessionIndex.transcript(id, project.path);
    if (!file) return false;
    const title =
      this.sessionIndex.names()[id] ||
      ((this.sessionLists[project.id] || []).find((x) => x.id === id) || {}).title ||
      'the previous session';
    let note = null;
    try {
      note = await providers.makeHandOff(file, this.activeProvider, this.keyStore, this.callDeps);
    } catch {}
    if (!note) return false;
    if (s.role === 'triage') this.startChatOver(project.id);
    else this.newTask(project.id);
    const fresh = this.sessionFor(this.selection);
    if (fresh) fresh.draft = `Continuing from \u201C${title}\u201D:\n${note}\n\n`;
    this.emitState();
    this.emitViews();
    return true;
  }

  // A project keeps one chat: an empty one takes over, the old one becomes history. Open tasks go on.
  startChatOver(projectId) {
    const project = this.project(projectId);
    if (!project) return;
    for (const [key, s] of [...this.sessions]) {
      if (s.role !== 'triage' || key.split(':')[1] !== projectId) continue;
      this.sessions.delete(key);
      s.stop();
    }
    for (const [token, id] of [...this.chatTokens]) if (id === projectId) this.chatTokens.delete(token);
    this.recentChats.delete(project.triageSession);
    delete project.triageSession;
    this.saveProjects();
    this.select(this.chatSelection(projectId));
  }

  rename(s, projectId, title) {
    this.sessionIndex.rename(s.id, title);
    this.refresh(projectId);
    this.reloadClaude();
    this.emitState();
  }

  // Asks the provider's fast model for a short title (a few tenths of a cent) and saves it.
  async summarizeTitle(s, projectId) {
    if (await this.makeTitle(s, true)) this.titlesChanged(projectId, s.fromClaude);
  }

  // A new conversation gets a short title after its first answer.
  async nameConversation(s, project) {
    const id = s.sessionID;
    const file = id && this.sessionIndex.names()[id] === undefined && this.sessionIndex.transcript(id, project.path);
    if (file && (await this.makeTitle({ id, file }))) this.titlesChanged(project.id);
  }

  // Titles every conversation in the project that has no name of its own yet, a few at a time.
  async summarizeAll(projectId) {
    const custom = this.sessionIndex.names();
    const open = this.conversations(projectId).filter((s) => custom[s.id] === undefined);
    for (let i = 0; i < open.length && !this.destroyed; i += 4) {
      await Promise.all(open.slice(i, i + 4).map((s) => this.makeTitle(s)));
      this.titlesChanged(projectId, i + 4 >= open.length && open.some((s) => s.fromClaude));
    }
  }

  titlesChanged(projectId, fromClaude) {
    this.refresh(projectId);
    if (fromClaude) this.reloadClaude();
    this.emitState();
  }

  async makeTitle(s, replacing = false) {
    if (this.titling.has(s.id)) return false;
    this.titling.add(s.id);
    this.emitState();
    const title = await providers.makeTitle(s.file, this.activeProvider, this.keyStore, this.callDeps).catch(() => null);
    this.titling.delete(s.id);
    // The owner may have named it in the meantime.
    const wanted = title && !this.destroyed && (replacing || this.sessionIndex.names()[s.id] === undefined);
    if (wanted) this.sessionIndex.rename(s.id, title);
    this.emitState();
    return !!wanted;
  }

  // MARK: Deleting and moving

  // Backroom conversations go to the Recycle Bin; Claude Code ones are only hidden, never deleted.
  async deleteSession(s, projectId) {
    if (!this.isTriage({ kind: 'session', projectId, id: s.id })) this.removeSides([this.sideKeyOf.conversation(s.id)]);
    if (s.fromClaude) {
      this.claudeImport.setOverride(s.file, null);
      const cur = this.selection;
      if (cur && cur.kind === 'claude' && cur.projectId === projectId && cur.file === s.file) {
        this.startNew(projectId);
      } else this.emitState();
      this.reloadClaude();
      return;
    }
    if (this.isTriage({ kind: 'session', projectId, id: s.id })) return; // the project's chat stays
    const key = selKey({ kind: 'session', projectId, id: s.id });
    const live = this.sessions.get(key);
    this.sessions.delete(key);
    this.sessionLists[projectId] = (this.sessionLists[projectId] || []).filter((x) => x.id !== s.id);
    if (selKey(this.selection) === key) this.startNew(projectId);
    else this.emitState();
    // Claude Code writes to the file until it has ended, and would bring it back.
    if (live) await live.stopAndWait();
    await this.sessionIndex.trash(s, { trashItem: this.trashItem });
    this.refresh(projectId);
    this.emitState();
  }

  // Moves a conversation to another project (General included). Returns why it cannot.
  move(s, from, to) {
    if (from === to) return null;
    const dest = this.project(to);
    if (!dest) return null;
    if (this.paths.isBlocked(dest.path)) return 'That folder is blocked.';
    if (s.fromClaude) {
      this.claudeImport.setOverride(s.file, to);
      this.reloadClaude();
      this.select({ kind: 'claude', projectId: to, file: s.file });
      return null;
    }
    if (this.isTriage({ kind: 'session', projectId: from, id: s.id })) return "The project's chat stays with its project.";
    const dir = this.sessionIndex.folderFor(dest.path);
    const target = path.join(dir, s.id + '.jsonl');
    if (fs.existsSync(target)) return `${dest.name} has this conversation already.`;
    this.moveFile(s, from, to, target);
    return null;
  }

  async moveFile(s, from, to, target) {
    const key = selKey({ kind: 'session', projectId: from, id: s.id });
    const live = this.sessions.get(key);
    this.sessions.delete(key);
    if (live) await live.stopAndWait();
    try {
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.renameSync(s.file, target);
    } catch (err) {
      this.notice('Could not move the conversation: ' + err.message);
      this.refresh(from);
      this.emitState();
      return;
    }
    try {
      this.claudeImport.linkMemory(this.project(to).path);
    } catch {}
    this.recentChats.add(s.id);
    this.refresh(from);
    this.refresh(to);
    this.select({ kind: 'session', projectId: to, id: s.id });
  }

  drop(items, targetId) {
    if (!items || !items.length) return false;
    const item = items[0];
    if (typeof item !== 'string') return false;
    if (item.startsWith('project:')) {
      const id = item.slice(8);
      if (id === targetId) return false;
      // Dragged down it lands behind the row, else the last place could not be reached.
      const [from, to] = [id, targetId].map((x) => this.projects.findIndex((p) => p.id === x));
      return this.moveProject(id, Math.max(0, to) + (to > from ? 1 : 0));
    }
    if (item.startsWith('session:')) {
      const rest = item.slice(8);
      const parts = rest.split('|');
      if (parts.length < 3) return false;
      const from = parts[0];
      const kind = parts[1];
      const value = parts.slice(2).join('|');
      if (!this.project(from)) return false;
      const s =
        kind === 'c'
          ? (this.claudeLists[from] || []).find((x) => x.file === value)
          : (this.sessionLists[from] || []).find((x) => x.id === value);
      if (!s) return false;
      const problem = this.move(s, from, targetId);
      if (problem) this.notice(problem);
      return !problem;
    }
    return false;
  }

  // Moves a project to a place in the list: `slot` 0 is before the first one after General, which
  // stays first. False when nothing moved.
  moveProject(id, slot) {
    const from = this.projects.findIndex((p) => p.id === id);
    if (from < 0) return false;
    const place = Math.max(0, Math.min(Number(slot) || 0, this.projects.length));
    const to = place > from ? place - 1 : place;
    if (to === from) return false;
    const [p] = this.projects.splice(from, 1);
    this.projects.splice(to, 0, p);
    this.saveProjects();
    this.emitState();
    return true;
  }

  addProjectPath(dirPath) {
    if (!dirPath) return null;
    if (this.paths.isBlocked(dirPath)) return 'That folder is blocked (see blocked-paths.txt).';
    if (samePath(dirPath, this.paths.home, this.paths.isWin)) return 'The home folder is already General.';
    const known = this.projects.find((p) => samePath(p.path, dirPath, this.paths.isWin));
    if (known) {
      this.openProject(known.id);
      return null;
    }
    const p = { id: uuidUpper(), name: path.basename(dirPath) || dirPath, path: dirPath };
    this.projects.push(p);
    this.saveProjects();
    try {
      this.claudeImport.linkMemory(p.path);
    } catch {}
    this.sessionLists[p.id] = this.sessionIndex.list(p.path);
    this.loadTeam(p.id);
    this.openChat(p.id);
    this.reloadClaude();
    return null;
  }

  renameProject(id, name) {
    const p = this.projects.find((x) => x.id === id);
    if (!p || !name || !name.trim()) return;
    p.name = name;
    this.saveProjects();
    this.emitState();
  }

  // Removes from the list only; the folder and its transcripts stay on disk.
  removeProject(id) {
    // Its worktrees would stay behind with no way to reach them from the app.
    const open = this.tasks.filter((t) => t.projectID === id && isOpen(t)).length;
    if (open) {
      this.notice(`This project has ${open} open task${open === 1 ? '' : 's'}. Discard ${open === 1 ? 'it' : 'them'} first.`);
      return;
    }
    const project = this.project(id) || {};
    // The side chats of its tasks and conversations go with it.
    const talks = [...(this.sessionLists[id] || []), ...(this.claudeLists[id] || [])].map((s) => s.id);
    this.removeSides([
      ...this.tasks.filter((t) => t.projectID === id).map((t) => this.sideKeyOf.task(t.id)),
      ...[...talks, project.triageSession].filter(Boolean).map((x) => this.sideKeyOf.conversation(x)),
    ]);
    this.tasks = this.tasks.filter((t) => t.projectID !== id);
    this.taskStore.save(this.tasks);
    for (const [key, s] of [...this.sessions.entries()]) {
      if (projectIdOfKey(key) === id) {
        s.stop();
        this.sessions.delete(key);
      }
    }
    this.projects = this.projects.filter((p) => p.id !== id);
    for (const map of [this.sessionLists, this.claudeLists, this.teams, this.teamDrafts, this.ownAgents]) delete map[id];
    const chats = [this.ownerSeen, this.reports, this.startedAlone, this.triageUnread, this.handTrouble, this.askedAgain, this.baseNews];
    const boards = [this.boards, this.boardRefused, this.boardHanded, this.boardProblems, this.boardChats, this.progress];
    for (const map of [...chats, ...boards]) map.delete(id);
    for (const [token, p] of [...this.chatTokens]) if (p === id) this.chatTokens.delete(token);
    this.saveProjects();
    if (this.selection && this.selection.projectId === id) this.newTask(GENERAL_ID);
    else this.emitState();
    this.reloadClaude();
  }

  // MARK: Providers

  saveProviders() {
    this.providerStore.save(this.providers);
  }

  addProvider(kind) {
    let template;
    if (kind === 'deepseek') template = providers.deepSeek();
    else if (kind === 'ollama') template = providers.ollama();
    else template = providers.custom();
    this.providers.push(template);
    this.saveProviders();
    this.emitState();
    return template.id;
  }

  updateProvider(updated) {
    if (!updated || !updated.id) return;
    const i = this.providers.findIndex((p) => p.id === updated.id);
    if (i < 0) return;
    const clean = {
      id: updated.id,
      name: String(updated.name || ''),
      baseURL: String(updated.baseURL || ''),
      keychainService: String(updated.keychainService || ''),
      mainModel: String(updated.mainModel || ''),
      proModel: String(updated.proModel || ''),
      fastModel: String(updated.fastModel || ''),
      mainPrice: {
        cacheHit: Number(updated.mainPrice && updated.mainPrice.cacheHit) || 0,
        input: Number(updated.mainPrice && updated.mainPrice.input) || 0,
        output: Number(updated.mainPrice && updated.mainPrice.output) || 0,
      },
      proPrice: {
        cacheHit: Number(updated.proPrice && updated.proPrice.cacheHit) || 0,
        input: Number(updated.proPrice && updated.proPrice.input) || 0,
        output: Number(updated.proPrice && updated.proPrice.output) || 0,
      },
      offPeakHalfPrice: !!updated.offPeakHalfPrice,
    };
    this.providers[i] = clean;
    this.saveProviders();
    this.emitState();
    if (this.activeProvider.id === clean.id) this.refreshBalance();
  }

  removeProvider(id) {
    if (this.providers.length <= 1) return false;
    this.providers = this.providers.filter((p) => p.id !== id);
    this.saveProviders();
    if (this.prefs.get('activeProvider') === id || !this.providers.some((p) => p.id === this.prefs.get('activeProvider'))) {
      this.prefs.set('activeProvider', this.providers[0].id);
    }
    this.emitState();
    this.refreshBalance();
    return true;
  }

  useProvider(id) {
    const p = this.providers.find((x) => x.id === id);
    if (p) this.activeProvider = p;
  }

  async saveKey(providerId, key) {
    const p = this.providers.find((x) => x.id === providerId);
    if (!p || !p.keychainService) return { ok: false, length: 0 };
    const trimmed = String(key || '').trim();
    if (!trimmed) return { ok: false, length: 0 };
    const ok = await this.keyStore.saveKey(p.keychainService, trimmed);
    if (ok) this.emitState();
    return { ok, length: trimmed.length };
  }

  providerHasKey(providerId) {
    const p = this.providers.find((x) => x.id === providerId);
    if (!p || !p.keychainService) return false;
    return this.keyStore.hasKey(p.keychainService);
  }

  async refreshBalance() {
    const provider = this.activeProvider;
    const token = (this.balanceToken || 0) + 1;
    this.balanceToken = token;
    this.balanceLoading = true;
    this.emitState();
    let balance = null;
    try {
      balance = await providers.fetchBalance(provider, { keyStore: this.keyStore, fetchImpl: this.fetchImpl });
    } catch {}
    if (this.balanceToken !== token || this.destroyed) return;
    this.balanceLoading = false;
    this.balances = { ...this.balances, [provider.id]: balance };
    this.emitState();
  }

  // MARK: Actions on the active session

  // Where the conversation with this key is: what is selected, or the project's chat beside it. Without
  // a key it is the selection; null when it is not in view any more.
  inView(key) {
    if (!key) return this.selection;
    const now = this.renamed.get(key) || key;
    return [this.selection, this.chatBeside()].find((sel) => sel && selKey(sel) === now) || null;
  }

  withActive(fn, key) {
    const s = this.sessionFor(this.inView(key));
    return s ? fn(s) : undefined;
  }

  // The ... menu: Stops belongs to the conversation (saved per session).
  setEffort(raw, key) {
    if (!models.EFFORT_ORDER.includes(raw)) return;
    this.withActive((s) => s.setEffort(raw), key);
    this.emitViews();
  }

  // Settings: the default Effort for new conversations.
  setDefaultEffort(raw) {
    if (!models.EFFORT_ORDER.includes(raw)) return;
    this.effort = raw;
    this.emitState();
  }

  // Thinking depth of a conversation; anything else than a known depth = automatic.
  setThinking(raw, key) {
    this.withActive((s) => s.fixThinking(models.asThinking(raw)), key);
  }

  // The model of a conversation: 'auto', 'main' or 'pro'. A task remembers its own.
  setModelChoice(choice, key) {
    const sel = this.inView(key);
    const s = this.sessionFor(sel);
    if (!s || !asModelChoice(choice)) return;
    if (sel.kind === 'task') this.setTaskModel(sel.id, choice);
    else s.setModelChoice(choice, this.activeProvider);
  }

  setMode(raw, key) {
    const known = models.PERMISSION_ORDER.map((k) => models.PERMISSION_MODES[k].raw);
    if (!known.includes(raw)) return;
    if (raw === models.PERMISSION_MODES.bypass.raw && !this.prefs.get('allowBypass')) return;
    this.prefs.set('permMode', raw);
    this.withActive((s) => s.setMode(raw), key);
    this.emitState();
    this.emitViews();
  }

  setPref(key, value) {
    if (LIMITS[key]) {
      const [min, max] = LIMITS[key];
      this.prefs.set(key, Math.min(Math.max(Math.round(Number(value)) || min, min), max));
      this.emitState();
      return;
    }
    if (!['allowBypass', 'autoCompact', 'textZoom', ...PLAIN_PREFS].includes(key)) return;
    this.prefs.set(key, value);
    if (key === 'allowBypass' && !value) {
      const auto = models.PERMISSION_MODES.auto.raw;
      if (this.modeRaw === models.PERMISSION_MODES.bypass.raw) this.prefs.set('permMode', auto);
      // Every open conversation, not just the visible one: a background task must not keep
      // running without approvals after the owner turned this off.
      for (const s of new Set(this.sessions.values())) {
        if (s.mode === models.PERMISSION_MODES.bypass.raw) s.setMode(auto);
      }
      this.emitViews();
    }
    this.emitState();
  }

  setDraft(key, text) {
    const s = this.sessions.get(key);
    if (s) s.draft = text;
  }

  // False when the text was not sent, so the window can keep it.
  sendActive(text, attachments, key) {
    const s = this.sessionFor(this.inView(key));
    if (!s) return false;
    const noKey = this.missingKey();
    if (noKey) {
      s.appendNote(noKey);
      return false;
    }
    s.draft = '';
    if (s.send(text, attachments || [], s.effort, this.activeProvider)) return true; // queues it while a turn is running
    s.draft = text;
    return false;
  }

  // /clear: a fresh conversation in the same place.
  clearActive(key) {
    const sel = this.inView(key);
    if (!sel) return;
    if (sel.kind === 'incognito') {
      this.endIncognito(sel.token);
      this.newIncognito();
    } else if (sel.kind === 'task') {
      this.withActive((s) => s.appendNote('A task keeps one conversation. Use /compact to shorten it, or create a new task.'), key);
    } else if (this.isTriage(sel)) this.startChatOver(sel.projectId);
    else this.newTask(sel.projectId);
  }

  askSideActive(text, key) {
    const noKey = this.missingKey();
    if (noKey) this.notice(noKey);
    else this.withActive((s) => s.askSide(text, this.activeProvider), key);
  }

  stopProcessActive(procId, key) {
    return this.withActive((s) => s.stopProcess(procId), key) || false;
  }

  removeQueuedActive(id, key) {
    this.withActive((s) => s.removeQueued(id), key);
  }

  resumeQueueActive(key) {
    this.withActive((s) => !s.busy && s.resumeQueue(), key);
  }

  clearQueueActive(key) {
    this.withActive((s) => s.clearQueue(), key);
  }

  compactActive(key) {
    this.withActive((s) => s.compact(s.effort, this.activeProvider), key);
  }

  interruptActive(key) {
    this.withActive((s) => s.interrupt(), key);
  }

  // Any conversation may have asked: one in view, or a task whose question shows in the list.
  withRequest(reqId, fn) {
    for (const s of new Set(this.sessions.values())) {
      const req = s && s.pending.find((r) => r.id === reqId);
      if (req) return fn(s, req);
    }
    return undefined;
  }

  answerActive(reqId, allow, always) {
    this.withRequest(reqId, (s, req) => s.answer(req, allow, always));
  }

  answerQuestionActive(reqId, answers) {
    this.withRequest(reqId, (s, req) => s.answerQuestion(req, answers));
  }

  skipQuestionActive(reqId) {
    this.withRequest(reqId, (s, req) => s.skipQuestion(req));
  }

  async continueFreshActive(key) {
    const sel = this.inView(key);
    if (!sel) return false;
    const project = this.project(sel.projectId);
    const s = this.sessionFor(sel);
    if (!project || !s) return false;
    return this.continueFresh(s, project);
  }

  stopAll() {
    this.stopJobs();
    for (const s of new Set(this.sessions.values())) {
      s.stop();
      if (s.incognito) s.incognito.remove();
    }
  }

  // For quitting: a short wait lets each conversation save what it used; then it is ended.
  async quit() {
    this.destroyed = true;
    this.stopJobs();
    const all = [...new Set(this.sessions.values())];
    await Promise.all(all.map((s) => s.stopAndWait(1500)));
    for (const s of all) if (s.incognito) s.incognito.remove();
  }

  destroy() {
    this.destroyed = true;
    clearInterval(this.idleTimer);
    clearInterval(this.followTimer);
    clearInterval(this.outlookTimer);
    clearInterval(this.balanceTimer);
    clearTimeout(this.outlookWait);
    this.stopAll();
  }
}

Object.assign(
  AppStore.prototype,
  require('./storetasks'),
  require('./storechat'),
  require('./storeboard'),
  require('./storeprogress'),
  require('./storesides'),
  require('./storereports'),
  followActions
);

module.exports = { AppStore, GENERAL_ID, selKey, projectIdOfKey };
