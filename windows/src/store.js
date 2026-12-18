'use strict';
// App state shared by the main process and the window. Mirrors AppStore in BackroomApp.swift.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { EventEmitter } = require('events');
const { createSessionIndex } = require('./sessions');
const { createClaudeImport } = require('./claudeimport');
const { UsageLog } = require('./usage');
const models = require('./models');
const providers = require('./providers');
const { ClaudeSession } = require('./session');

const GENERAL_ID = '00000000-0000-0000-0000-000000000001';

function uuidUpper() {
  return crypto.randomUUID().toUpperCase();
}

function selKey(sel) {
  if (!sel) return null;
  if (sel.kind === 'newTask') return `new:${sel.projectId}:${sel.token}`;
  if (sel.kind === 'session') return `s:${sel.projectId}:${sel.id}`;
  if (sel.kind === 'claude') return `c:${sel.projectId}:${sel.file}`;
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

function noteItem(text) {
  return { type: 'note', id: crypto.randomUUID(), text };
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
    this.usageLog = new UsageLog(paths.configDir);
    this.claudeImport = createClaudeImport(paths, this.sessionIndex);
    this.providerStore = new providers.ProviderStore(paths.configDir);
    this.sessionDeps = { fetchImpl: this.fetchImpl, claudePath: deps.claudePath || null, spawnImpl: deps.spawnImpl || null };

    this.general = { id: GENERAL_ID, name: 'General', path: paths.home };
    this.projects = this.loadProjects();
    this.providers = this.providerStore.load();
    this.sessionLists = {};
    this.claudeLists = {};
    this.expanded = new Set();
    this.selection = null;
    this.sessions = new Map();
    this.titling = new Set();
    this.balances = {};
    this.balanceLoading = false;
    this.destroyed = false;

    for (const p of this.allProjects) {
      try {
        this.claudeImport.linkMemory(p.path);
      } catch {}
      this.sessionLists[p.id] = this.sessionIndex.list(p.path);
    }
    this.expanded.add(GENERAL_ID);
    if (this.projects[0]) this.expanded.add(this.projects[0].id);
    const firstProject = this.projects[0] ? this.projects[0].id : GENERAL_ID;
    this.selection = { kind: 'newTask', projectId: firstProject, token: crypto.randomUUID() };
    this.reloadClaude();
  }

  // MARK: Persistence

  loadProjects() {
    try {
      const list = JSON.parse(fs.readFileSync(this.paths.projectsFile, 'utf8'));
      if (Array.isArray(list)) {
        return list
          .filter((p) => p && typeof p === 'object' && p.id && p.name && p.path)
          .map((p) => ({ id: p.id, name: p.name, path: p.path, ...(p.lastSessionID ? { lastSessionID: p.lastSessionID } : {}) }));
      }
    } catch {}
    return [];
  }

  saveProjects() {
    try {
      fs.mkdirSync(path.dirname(this.paths.projectsFile), { recursive: true });
      fs.writeFileSync(this.paths.projectsFile, JSON.stringify(this.projects, null, 2));
    } catch {}
  }

  get allProjects() {
    return [this.general, ...this.projects];
  }

  project(id) {
    return this.allProjects.find((p) => p.id === id) || null;
  }

  get effort() {
    const v = this.prefs.get('effort');
    return models.EFFORT_ORDER.includes(v) ? v : 'standard';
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

  serializeState() {
    return {
      home: this.paths.home,
      configDir: this.paths.configDir,
      blockedCount: this.paths.blockedRoots().length,
      projects: this.allProjects,
      providers: this.providers,
      activeProviderId: this.activeProvider.id,
      activeProviderHasKey: (() => {
        const p = this.activeProvider;
        return !providers.needsKey(p) || this.keyStore.hasKey(p.keychainService);
      })(),
      prefs: {
        effort: this.effort,
        permMode: this.modeRaw,
        activeProvider: this.prefs.get('activeProvider') || '',
        allowBypass: !!this.prefs.get('allowBypass'),
        autoCompact: this.prefs.get('autoCompact') || 'auto',
        textZoom: Number(this.prefs.get('textZoom')) || 1,
        showInspector: this.prefs.get('showInspector') !== false,
        slashCommands: this.prefs.get('slashCommands') || ['compact', 'clear', 'context', 'init'],
      },
      selection: this.selection,
      selectionKey: selKey(this.selection),
      expanded: [...this.expanded],
      sessionLists: this.sessionLists,
      claudeLists: this.claudeLists,
      titling: [...this.titling],
      balances: this.balances,
      balanceLoading: this.balanceLoading,
      pace: this.usageLog.combinedPace(),
      // Raw local map only: peers merge maps per machine, merged totals would double count.
      usage: this.usageLog.days(),
    };
  }

  activeSessionState() {
    if (!this.selection) return { key: null, state: null };
    const s = this.sessionFor(this.selection);
    return { key: selKey(this.selection), state: s ? s.serialize() : null };
  }

  pushAll() {
    this.emitState();
    this.emitActiveSession();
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
    const list = this.projects;
    setImmediate(() => {
      if (this.destroyed) return;
      let result = {};
      try {
        result = this.claudeImport.assign(list);
      } catch {}
      this.claudeLists = result;
      this.emitState();
    });
  }

  sessionFor(sel) {
    const key = selKey(sel);
    if (this.sessions.has(key)) return this.sessions.get(key);
    const project = this.project(sel.projectId);
    if (!project) return null;
    let s;
    const common = {
      project,
      paths: this.paths,
      prefs: this.prefs,
      keyStore: this.keyStore,
      sessionIndex: this.sessionIndex,
      usageLog: this.usageLog,
      deps: this.sessionDeps,
    };
    if (sel.kind === 'newTask') {
      s = new ClaudeSession(common);
    } else if (sel.kind === 'session') {
      const info = (this.sessionLists[project.id] || []).find((x) => x.id === sel.id) || null;
      s = new ClaudeSession({ ...common, resume: info, background: true });
    } else if (sel.kind === 'claude') {
      const info = (this.claudeLists[project.id] || []).find((x) => x.file === sel.file);
      if (!info) return null;
      s = new ClaudeSession({ ...common, resume: info, background: true });
    } else return null;

    // Each conversation remembers its own Effort; a saved one wins, else the default.
    const savedEffort = s.sessionID && this.sessionIndex.efforts ? this.sessionIndex.efforts()[s.sessionID] : null;
    s.effort = models.EFFORT_ORDER.includes(savedEffort) ? savedEffort : this.effort;
    s.sendConfig = () => {
      const provider = this.activeProvider;
      if (providers.needsKey(provider) && !this.keyStore.hasKey(provider.keychainService)) return null;
      return { effort: s.effort, provider };
    };
    s.onSessionID = (sid) => {
      if (this.destroyed) return;
      if (this.sessionIndex && typeof this.sessionIndex.setEffort === 'function') this.sessionIndex.setEffort(sid, s.effort);
      const skey = selKey({ kind: 'session', projectId: project.id, id: sid });
      if (!this.sessions.has(skey)) {
        this.sessions.set(skey, s);
        this.refresh(project.id);
        const cur = this.selection;
        if (cur && cur.kind === 'newTask' && cur.projectId === project.id && this.sessions.get(selKey(cur)) === s) {
          this.selection = { kind: 'session', projectId: project.id, id: sid };
          this.emitState();
          this.emitActiveSession();
        } else {
          this.emitState();
        }
      }
    };
    s.onTurnEnd = () => {
      if (this.destroyed) return;
      this.refresh(project.id);
      const sid = s.sessionID;
      if (sid && this.sessionIndex.names()[sid] === undefined) {
        const info = (this.sessionLists[project.id] || []).find((x) => x.id === sid);
        if (info) this.summarizeTitle(info, project.id);
      }
      this.emitState();
      this.refreshBalance();
    };
    s.onModeChange = (m) => {
      this.modeRaw = m;
    };
    s.mode = this.modeRaw;
    s.on('change', () => {
      if (this.selection && this.sessions.get(selKey(this.selection)) === s) this.emitActiveSession();
      // A new session's transcript is written a moment after it starts; list it in the
      // sidebar as soon as it exists instead of waiting for the turn to end.
      if (s.sessionID && s.busy) {
        const listed = (this.sessionLists[project.id] || []).some((x) => x.id === s.sessionID);
        if (!listed && Date.now() - (s._lastListCheck || 0) > 400) {
          s._lastListCheck = Date.now();
          this.refresh(project.id);
          if ((this.sessionLists[project.id] || []).some((x) => x.id === s.sessionID)) this.emitState();
        }
      }
    });
    this.sessions.set(key, s);
    return s;
  }

  info(sel) {
    if (!sel) return null;
    if (sel.kind === 'session') return (this.sessionLists[sel.projectId] || []).find((s) => s.id === sel.id) || null;
    if (sel.kind === 'claude') return (this.claudeLists[sel.projectId] || []).find((s) => s.file === sel.file) || null;
    return null;
  }

  select(sel) {
    if (!sel) return;
    if (!this.expanded.has(sel.projectId)) this.expanded.add(sel.projectId);
    this.selection = sel;
    this.emitState();
    this.emitActiveSession();
  }

  newTask(projectId) {
    if (!this.project(projectId)) return;
    this.expanded.add(projectId);
    this.selection = { kind: 'newTask', projectId, token: crypto.randomUUID() };
    this.emitState();
    this.emitActiveSession();
  }

  toggleProject(projectId) {
    if (this.expanded.has(projectId)) this.expanded.delete(projectId);
    else {
      this.refresh(projectId);
      this.expanded.add(projectId);
    }
    this.emitState();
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
    this.refresh(projectId);
    this.selection = { kind: 'session', projectId, id: info.id };
    this.emitState();
    this.emitActiveSession();
    return null;
  }

  async continueFresh(s, project) {
    if (!s || !s.sessionID) return false;
    const id = s.sessionID;
    const file = path.join(this.sessionIndex.folderFor(project.path), id + '.jsonl');
    const title =
      this.sessionIndex.names()[id] ||
      ((this.sessionLists[project.id] || []).find((x) => x.id === id) || {}).title ||
      'the previous session';
    let note = null;
    try {
      note = await providers.makeHandOff(file, this.activeProvider, this.keyStore, { fetchImpl: this.fetchImpl });
    } catch {}
    if (!note) return false;
    this.expanded.add(project.id);
    this.selection = { kind: 'newTask', projectId: project.id, token: crypto.randomUUID() };
    const fresh = this.sessionFor(this.selection);
    if (fresh) fresh.draft = `Continuing from \u201C${title}\u201D:\n${note}\n\n`;
    this.emitState();
    this.emitActiveSession();
    return true;
  }

  rename(s, projectId, title) {
    this.sessionIndex.rename(s.id, title);
    this.refresh(projectId);
    this.reloadClaude();
    this.emitState();
  }

  summarizeTitle(s, projectId) {
    if (this.titling.has(s.id)) return;
    this.titling.add(s.id);
    const provider = this.activeProvider;
    this.emitState();
    providers
      .makeTitle(s.file, provider, this.keyStore, { fetchImpl: this.fetchImpl })
      .then((title) => {
        if (this.destroyed) return;
        this.titling.delete(s.id);
        if (title) this.rename(s, projectId, title);
        else this.emitState();
      })
      .catch(() => {
        this.titling.delete(s.id);
        this.emitState();
      });
  }

  summarizeAll(projectId) {
    const custom = this.sessionIndex.names();
    for (const s of this.conversations(projectId)) {
      if (custom[s.id] === undefined) this.summarizeTitle(s, projectId);
    }
  }

  async deleteSession(s, projectId) {
    if (s.fromClaude) {
      this.claudeImport.setOverride(s.file, null);
      const cur = this.selection;
      if (cur && cur.kind === 'claude' && cur.projectId === projectId && cur.file === s.file) {
        this.newTask(projectId);
      } else this.emitState();
      this.reloadClaude();
      return;
    }
    const key = selKey({ kind: 'session', projectId, id: s.id });
    const old = this.sessions.get(key);
    if (old) {
      old.stop();
      this.sessions.delete(key);
    }
    await this.sessionIndex.trash(s, { trashItem: this.trashItem });
    this.refresh(projectId);
    if (this.selection && selKey(this.selection) === key) {
      this.newTask(projectId);
    } else {
      this.emitState();
    }
  }

  move(s, from, to) {
    if (from === to) return null;
    const dest = this.project(to);
    if (!dest) return null;
    if (this.paths.isBlocked(dest.path)) return 'That folder is blocked.';
    if (s.fromClaude) {
      this.claudeImport.setOverride(s.file, to);
      this.reloadClaude();
      this.expanded.add(to);
      this.selection = { kind: 'claude', projectId: to, file: s.file };
      this.emitState();
      this.emitActiveSession();
      return null;
    }
    const key = selKey({ kind: 'session', projectId: from, id: s.id });
    const old = this.sessions.get(key);
    if (old) {
      old.stop();
      this.sessions.delete(key);
    }
    const dir = this.sessionIndex.folderFor(dest.path);
    try {
      fs.mkdirSync(dir, { recursive: true });
      fs.renameSync(s.file, path.join(dir, s.id + '.jsonl'));
    } catch (err) {
      return 'Could not move: ' + (err && err.message ? err.message : String(err));
    }
    try {
      this.claudeImport.linkMemory(dest.path);
    } catch {}
    this.refresh(from);
    this.refresh(to);
    this.expanded.add(to);
    this.selection = { kind: 'session', projectId: to, id: s.id };
    this.emitState();
    this.emitActiveSession();
    return null;
  }

  drop(items, targetId) {
    if (!items || !items.length) return false;
    const item = items[0];
    if (typeof item !== 'string') return false;
    if (item.startsWith('project:')) {
      const id = item.slice(8);
      if (id === targetId) return false;
      const from = this.projects.findIndex((p) => p.id === id);
      if (from < 0) return false;
      const [p] = this.projects.splice(from, 1);
      if (targetId === GENERAL_ID) this.projects.splice(0, 0, p);
      else {
        const to = this.projects.findIndex((x) => x.id === targetId);
        this.projects.splice(to < 0 ? 0 : to, 0, p);
      }
      this.saveProjects();
      this.emitState();
      return true;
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
      return this.move(s, from, targetId) === null;
    }
    return false;
  }

  addProjectPath(dirPath) {
    if (!dirPath) return null;
    if (this.paths.isBlocked(dirPath)) return 'That folder is blocked (see blocked-paths.txt).';
    if (samePath(dirPath, this.paths.home, this.paths.isWin)) return 'The home folder is already General.';
    if (this.projects.some((p) => samePath(p.path, dirPath, this.paths.isWin))) return null;
    const p = { id: uuidUpper(), name: path.basename(dirPath), path: dirPath };
    this.projects.push(p);
    this.saveProjects();
    try {
      this.claudeImport.linkMemory(p.path);
    } catch {}
    this.sessionLists[p.id] = this.sessionIndex.list(p.path);
    this.newTask(p.id);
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

  moveProject(id, offset) {
    const i = this.projects.findIndex((p) => p.id === id);
    if (i < 0) return;
    const j = i + offset;
    if (j < 0 || j >= this.projects.length) return;
    const [p] = this.projects.splice(i, 1);
    this.projects.splice(j, 0, p);
    this.saveProjects();
    this.emitState();
  }

  removeProject(id) {
    for (const [key, s] of [...this.sessions.entries()]) {
      if (projectIdOfKey(key) === id) {
        s.stop();
        this.sessions.delete(key);
      }
    }
    this.projects = this.projects.filter((p) => p.id !== id);
    delete this.sessionLists[id];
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

  saveKey(providerId, key) {
    const p = this.providers.find((x) => x.id === providerId);
    if (!p || !p.keychainService) return { ok: false, length: 0 };
    const trimmed = String(key || '').trim();
    if (!trimmed) return { ok: false, length: 0 };
    const ok = this.keyStore.saveKey(p.keychainService, trimmed);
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

  // Toolbar picker: Effort belongs to the active conversation (saved per session).
  setEffort(raw) {
    if (!models.EFFORT_ORDER.includes(raw)) return;
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s) s.setEffort(raw);
    this.emitActiveSession();
    this.emitState();
  }

  // Settings: the default Effort for new conversations.
  setDefaultEffort(raw) {
    if (!models.EFFORT_ORDER.includes(raw)) return;
    this.effort = raw;
    this.emitState();
  }

  setMode(raw) {
    const known = models.PERMISSION_ORDER.map((k) => models.PERMISSION_MODES[k].raw);
    if (!known.includes(raw)) return;
    if (raw === models.PERMISSION_MODES.bypass.raw && !this.prefs.get('allowBypass')) return;
    this.prefs.set('permMode', raw);
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s) s.setMode(raw);
    this.emitState();
    this.emitActiveSession();
  }

  setPref(key, value) {
    const allowed = ['allowBypass', 'autoCompact', 'textZoom', 'showInspector'];
    if (!allowed.includes(key)) return;
    this.prefs.set(key, value);
    if (key === 'allowBypass' && !value && this.modeRaw === models.PERMISSION_MODES.bypass.raw) {
      const auto = models.PERMISSION_MODES.auto.raw;
      this.prefs.set('permMode', auto);
      const s = this.selection ? this.sessionFor(this.selection) : null;
      if (s) s.setMode(auto);
      this.emitActiveSession();
    }
    this.emitState();
  }

  setDraft(key, text) {
    const s = this.sessions.get(key);
    if (s) s.draft = text;
  }

  sendActive(text, attachments) {
    const sel = this.selection;
    if (!sel) return;
    const s = this.sessionFor(sel);
    if (!s) return;
    const provider = this.activeProvider;
    if (providers.needsKey(provider) && !this.keyStore.hasKey(provider.keychainService)) {
      s.items.push(noteItem(`No API key for ${provider.name}. Add it in Settings → Providers.`));
      s.emitChange();
      return;
    }
    if (s.busy) {
      s.enqueue(text, attachments || []);
      return;
    }
    s.send(text, attachments || [], s.effort, provider);
  }

  stopProcessActive(procId) {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s) return s.stopProcess(procId);
    return false;
  }

  removeQueuedActive(id) {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s) s.removeQueued(id);
  }

  resumeQueueActive() {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s && !s.busy) s.resumeQueue();
  }

  clearQueueActive() {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s) s.clearQueue();
  }

  compactActive() {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s) s.compact(s.effort, this.activeProvider);
  }

  interruptActive() {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (s) s.interrupt();
  }

  answerActive(reqId, allow, always) {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (!s) return;
    const req = s.pending.find((r) => r.id === reqId);
    if (req) s.answer(req, allow, always);
  }

  answerQuestionActive(reqId, answers) {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (!s) return;
    const req = s.pending.find((r) => r.id === reqId);
    if (req) s.answerQuestion(req, answers);
  }

  skipQuestionActive(reqId) {
    const s = this.selection ? this.sessionFor(this.selection) : null;
    if (!s) return;
    const req = s.pending.find((r) => r.id === reqId);
    if (req) s.skipQuestion(req);
  }

  async continueFreshActive() {
    const sel = this.selection;
    if (!sel) return false;
    const project = this.project(sel.projectId);
    const s = this.sessionFor(sel);
    if (!project || !s) return false;
    return this.continueFresh(s, project);
  }

  stopAll() {
    for (const s of this.sessions.values()) s.stop();
  }

  destroy() {
    this.destroyed = true;
    this.stopAll();
  }
}

module.exports = { AppStore, GENERAL_ID, selKey, projectIdOfKey };
