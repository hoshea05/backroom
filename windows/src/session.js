'use strict';
// Runs one long-lived `claude` process in stream-json mode and translates its events into
// chat items and permission requests. Mirrors Sources/Backroom/ClaudeSession.swift.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const os = require('os');
const { EventEmitter } = require('events');
const { spawnSync } = require('child_process');
const { StringDecoder } = require('string_decoder');
const crossSpawnModule = require('cross-spawn');
const crossSpawn = crossSpawnModule.spawn || crossSpawnModule;
const models = require('./models');
const providers = require('./providers');
const tools = require('./tools');
const { prefixChars } = require('./sessions');

const HINT_PREFIX = '<backroom-hint>';

function uuid() {
  return crypto.randomUUID();
}

function canonical(v) {
  if (Array.isArray(v)) return '[' + v.map(canonical).join(',') + ']';
  if (v && typeof v === 'object') {
    return '{' + Object.keys(v).sort().map((k) => JSON.stringify(k) + ':' + canonical(v[k])).join(',') + '}';
  }
  return JSON.stringify(v);
}

function sameProvider(a, b) {
  if (!a || !b) return a === b;
  return canonical(a) === canonical(b);
}

function findClaude(paths) {
  const home = paths.home;
  const isWin = paths.isWin;
  const candidates = [];
  if (process.env.BACKROOM_CLAUDE_PATH) candidates.push(process.env.BACKROOM_CLAUDE_PATH);
  if (isWin) {
    candidates.push(path.join(home, '.local', 'bin', 'claude.exe'));
    candidates.push(path.join(home, '.local', 'bin', 'claude.cmd'));
    const appData = process.env.APPDATA || path.join(home, 'AppData', 'Roaming');
    candidates.push(path.join(appData, 'npm', 'claude.cmd'));
    candidates.push(path.join(appData, 'npm', 'claude.exe'));
    candidates.push(path.join(home, '.claude', 'local', 'claude.exe'));
  } else {
    candidates.push(path.join(home, '.local', 'bin', 'claude'));
    candidates.push('/opt/homebrew/bin/claude');
    candidates.push('/usr/local/bin/claude');
  }
  for (const c of candidates) {
    try {
      if (c && fs.existsSync(c)) return c;
    } catch {}
  }
  if (isWin) {
    try {
      const r = spawnSync('where.exe', ['claude'], { encoding: 'utf8', windowsHide: true });
      if (r && r.status === 0 && r.stdout) {
        const line = r.stdout.split(/\r?\n/).map((x) => x.trim()).find(Boolean);
        if (line && fs.existsSync(line)) return line;
      }
    } catch {}
  }
  return null;
}

function killChild(child) {
  if (!child) return;
  if (process.platform === 'win32' && child.pid) {
    try {
      const r = spawnSync('taskkill', ['/pid', String(child.pid), '/t', '/f'], {
        windowsHide: true,
        stdio: 'ignore',
      });
      if (r && r.status === 0) return;
    } catch {}
  }
  try {
    child.kill();
  } catch {}
}

class ClaudeSession extends EventEmitter {
  constructor({ project, resume = null, background = false, paths, prefs, keyStore, sessionIndex, usageLog, deps = {} }) {
    super();
    this.paths = paths;
    this.prefs = prefs;
    this.keyStore = keyStore;
    this.sessionIndex = sessionIndex;
    this.usageLog = usageLog;
    this.fetchImpl = deps.fetchImpl || globalThis.fetch;
    this.spawnImpl = deps.spawnImpl || crossSpawn;
    this.claudePathOverride = deps.claudePath || null;
    this.onDockBadge = deps.onDockBadge || null;
    this.project = project;

    this.items = [];
    this.pending = [];
    this.queue = [];
    this.bgTasks = [];
    this.busy = false;
    this.running = false;
    this.interrupted = false;
    this.sendConfig = null;
    this.costCNY = 0;
    this.sessionID = null;
    this.loading = false;
    this.tokensIn = 0;
    this.tokensOut = 0;
    this.tokensCached = 0;
    this.contextUsed = 0;
    this.contextWindow = 1000000;
    this.outputs = [];
    this.activeSeconds = 0;
    this.compacting = false;
    this.mode = 'backroom-auto';
    this.effort = 'standard';

    this.turnStart = null;
    this.stepIDs = new Set();
    this.stepsPerTurn = 15.0;
    this.compactTurn = false;
    this.postCompact = 0;
    this.lastEvent = Date.now();

    this.provider = null;
    this.startedProvider = null;
    this.startedEffort = null;
    this.process = null;
    this.stdin = null;
    this.buffer = '';
    this.decoder = new StringDecoder('utf8');
    this.promptFile = null;
    this.lastUsage = {};
    this.streamMid = null;
    this.streamBlocks = new Map();
    this.draft = '';
    this.draftAttachments = [];
    this.replaying = false;
    this.destroyed = false;

    this.onSessionID = null;
    this.onTurnEnd = null;
    this.onModeChange = null;

    if (resume && resume.id) {
      this.sessionID = resume.id;
      if (background) {
        this.loading = true;
        const file = resume.file;
        setImmediate(() => {
          if (this.destroyed) return;
          let events = [];
          try {
            events = this.sessionIndex.history(file);
          } catch {}
          this.replay(events);
          this.loading = false;
          this.emitChange();
        });
      } else {
        this.replay(this.sessionIndex.history(resume.file));
      }
    }
  }

  emitChange() {
    if (!this.destroyed) this.emit('change');
  }

  replay(events) {
    this.replaying = true;
    try {
      for (const o of events) {
        if (o && o.type === 'user' && o.message && typeof o.message === 'object') {
          const msg = o.message;
          let text = '';
          let pics = [];
          if (typeof msg.content === 'string') text = msg.content;
          else if (Array.isArray(msg.content)) {
            text = msg.content
              .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
              .map((b) => b.text)
              .filter((t) => !t.startsWith(HINT_PREFIX))
              .join('\n');
            pics = msg.content
              .filter((b) => b && b.type === 'image' && b.source && typeof b.source.data === 'string')
              .map((b) => ({ mediaType: b.source.media_type || 'image/png', data: b.source.data }));
          }
          text = String(text || '').trim();
          if (text.startsWith('This session is being continued from a previous conversation')) {
            this.items.push({ type: 'note', id: uuid(), text: 'Conversation compacted (earlier part summarized)' });
          } else if ((text && !text.startsWith('<')) || pics.length > 0) {
            this.items.push({
              type: 'user',
              id: uuid(),
              text: text.startsWith('<') ? '' : text,
              images: pics,
              files: [],
            });
          }
        }
        this.handle(o);
      }
    } finally {
      this.replaying = false;
    }
  }

  resolveClaude() {
    if (this.claudePathOverride) return this.claudePathOverride;
    return findClaude(this.paths);
  }

  start(effortRaw, provider, resume) {
    if (this.process) return;
    if (this.paths.isBlocked(this.project.path)) {
      this.appendNote('Blocked folder. Backroom will not run here.');
      return;
    }
    const claude = this.resolveClaude();
    if (!claude) {
      this.appendNote('Claude Code (claude) not found. Install it first.');
      return;
    }
    const effort = models.getEffort(effortRaw);
    const mode = models.getPermissionMode(this.mode);
    const args = [
      '-p', '--input-format', 'stream-json', '--output-format', 'stream-json',
      '--verbose', '--include-partial-messages', '--permission-prompt-tool', 'stdio',
      '--permission-mode', mode.cliMode, '--allow-dangerously-skip-permissions',
      '--settings', providers.settingsJSON(provider),
    ];
    const worker = provider.mainModel || '';
    if (worker) args.push('--model', worker);
    if (effort.protocolText) {
      if (this.paths.isWin) {
        // Windows command lines cannot reliably carry a multi-line argument (cmd shims);
        // pass the same text through a small temp file instead.
        try {
          if (this.promptFile) {
            try {
              fs.unlinkSync(this.promptFile);
            } catch {}
            this.promptFile = null;
          }
          const file = path.join(os.tmpdir(), 'backroom-prompt-' + uuid() + '.txt');
          fs.writeFileSync(file, effort.protocolText);
          this.promptFile = file;
          args.push('--append-system-prompt-file', file);
        } catch {
          args.push('--append-system-prompt', effort.protocolText);
        }
      } else {
        args.push('--append-system-prompt', effort.protocolText);
      }
    }
    if (resume) args.push('--resume', resume);

    const env = { ...process.env };
    for (const k of Object.keys(env)) {
      const lk = k.toLowerCase();
      if (lk === 'anthropic_api_key' || lk === 'anthropic_auth_token') delete env[k];
    }
    env.CLAUDE_CONFIG_DIR = this.paths.configDir;
    env.CLAUDE_CODE_EFFORT_LEVEL = effort.thinking;
    if (providers.needsKey(provider)) {
      if (this.keyStore) {
        const key = this.keyStore.readKey(provider.keychainService);
        if (key) env.ANTHROPIC_API_KEY = key;
      }
    } else {
      // Keyless endpoints (Ollama, local custom servers) still need some credential value.
      env.ANTHROPIC_API_KEY = 'local';
    }
    const pathKey = Object.keys(env).find((k) => k.toLowerCase() === 'path') || (this.paths.isWin ? 'Path' : 'PATH');
    const currentPath = env[pathKey] || '';
    if (this.paths.isWin) {
      const extra = path.join(this.paths.home, '.local', 'bin');
      env[pathKey] = currentPath + path.delimiter + extra;
    } else {
      const fallback = `${this.paths.home}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`;
      env[pathKey] = (currentPath ? currentPath + ':' : '') + fallback;
    }

    let child;
    try {
      child = this.spawnImpl(claude, args, {
        cwd: this.project.path,
        env,
        stdio: ['pipe', 'pipe', 'pipe'],
        windowsHide: true,
      });
    } catch (err) {
      this.appendNote('Could not start claude: ' + err.message);
      return;
    }
    this.process = child;
    this.stdin = child.stdin;
    this.running = true;
    this.startedEffort = effortRaw;
    this.startedProvider = { ...provider };
    this.provider = { ...provider };
    this.buffer = '';
    this.decoder = new StringDecoder('utf8');

    if (child.stdout) {
      child.stdout.on('data', (chunk) => {
        if (this.process !== child) return;
        this.consume(chunk);
      });
    }
    if (child.stderr) {
      child.stderr.on('data', (chunk) => {
        if (this.process !== child) return;
        const line = String(chunk).trim();
        if (!line || line.includes('unrecognized_model')) return;
        this.appendNote(line);
      });
    }
    if (child.stdin) {
      child.stdin.on('error', () => {});
    }
    child.on('error', (err) => {
      if (this.process !== child) return;
      this.process = null;
      this.stdin = null;
      this.running = false;
      this.busy = false;
      this.appendNote('Could not start claude: ' + (err && err.message ? err.message : String(err)));
    });
    child.on('exit', (code, signal) => {
      if (this.process !== child) return;
      this.running = false;
      this.busy = false;
      this.interrupted = false;
      this.process = null;
      this.stdin = null;
      this.pending = [];
      this.finishRunningTools();
      this.bgTasks = [];
      this.cleanupPromptFile();
      if (code !== 0 && code !== null && !signal) {
        this.appendNote(`Session ended (exit ${code}).`);
      } else {
        this.emitChange();
      }
    });
  }

  appendNote(text) {
    this.items.push({ type: 'note', id: uuid(), text });
    this.emitChange();
  }

  cleanupPromptFile() {
    if (!this.promptFile) return;
    try {
      fs.unlinkSync(this.promptFile);
    } catch {}
    this.promptFile = null;
  }

  stop() {
    const child = this.process;
    if (!child) return;
    this.process = null;
    this.stdin = null;
    this.running = false;
    this.busy = false;
    this.interrupted = false;
    killChild(child);
    this.finishRunningTools();
    this.bgTasks = [];
    this.cleanupPromptFile();
  }

  // Tools that were still running when a turn ended are no longer active; don't let them
  // linger in the Processes list (the chat keeps its own running state from `result`).
  finishRunningTools() {
    for (let i = 0; i < this.items.length; i++) {
      const it = this.items[i];
      if (it && it.type === 'tool' && it.result == null && it.startedAt) {
        this.items[i] = { ...it, result: '' };
      }
    }
  }

  ensure(effortRaw, provider) {
    if (this.running && effortRaw === this.startedEffort && sameProvider(provider, this.startedProvider)) return;
    if (this.running) this.stop();
    this.start(effortRaw, provider, this.sessionID);
  }

  send(text, images = [], effortRaw, provider) {
    if (this.busy) {
      this.enqueue(text, images);
      return;
    }
    const trimmed = String(text || '').trim();
    const pics = images.filter((a) => a && (a.isImage || a.data));
    if (!trimmed && pics.length === 0) return;
    this.ensure(effortRaw, provider);
    if (!this.running) return;
    const files = images.filter((a) => a && !a.isImage && a.path).map((a) => a.path);
    this.items.push({
      type: 'user',
      id: uuid(),
      text: trimmed,
      images: pics.map((p) => ({ mediaType: p.mediaType || 'image/png', data: p.data })),
      files,
    });
    let prompt = trimmed;
    if (files.length) {
      prompt +=
        (prompt ? '\n\n' : '') +
        'Attached files (read them with the Read tool):\n' +
        files.map((f) => '- ' + f).join('\n');
    }
    if (pics.length === 0) {
      this.write({ type: 'user', message: { role: 'user', content: prompt } });
    } else {
      const blocks = pics.map((p) => ({
        type: 'image',
        source: { type: 'base64', media_type: p.mediaType || 'image/png', data: p.data },
      }));
      if (prompt) blocks.push({ type: 'text', text: prompt });
      this.write({ type: 'user', message: { role: 'user', content: blocks } });
    }
    if (trimmed === '/compact') {
      this.compacting = true;
      this.compactTurn = true;
    }
    this.busy = true;
    this.turnStart = Date.now();
    this.stepIDs = new Set();
    this.emitChange();
  }

  enqueue(text, attachments = []) {
    const trimmed = String(text || '').trim();
    const atts = (attachments || []).filter((a) => a && (a.isImage || a.data || a.path));
    if (!trimmed && atts.length === 0) return;
    this.queue.push({ id: uuid(), text: trimmed, attachments: atts, queuedAt: Date.now() });
    this.emitChange();
  }

  removeQueued(id) {
    const before = this.queue.length;
    this.queue = this.queue.filter((q) => q.id !== id);
    if (this.queue.length !== before) this.emitChange();
  }

  clearQueue() {
    if (!this.queue.length) return;
    this.queue = [];
    this.emitChange();
  }

  // Send the next queued message now (used after a turn that paused the queue: Stop or an
  // error). While a turn is running the queue waits for its result.
  resumeQueue() {
    return this.drainQueue();
  }

  drainQueue() {
    if (this.destroyed || this.busy) return false;
    if (!this.queue.length || this.pending.length) return false;
    const cfg = this.sendConfig
      ? this.sendConfig()
      : { effort: this.startedEffort, provider: this.startedProvider };
    if (!cfg || !cfg.provider || !cfg.effort) return false;
    const next = this.queue.shift();
    this.send(next.text, next.attachments || [], cfg.effort, cfg.provider);
    if (!this.busy) {
      // The process could not be started; keep the message queued.
      this.queue.unshift(next);
      this.emitChange();
      return false;
    }
    return true;
  }

  // Change this conversation's Effort level (saved per session; the store sets the default
  // for new conversations).
  setEffort(raw) {
    if (!models.EFFORT_ORDER.includes(raw)) return;
    if (this.effort === raw) return;
    this.effort = raw;
    if (this.sessionID && this.sessionIndex && typeof this.sessionIndex.setEffort === 'function') {
      this.sessionIndex.setEffort(this.sessionID, raw);
    }
    this.emitChange();
  }

  setMode(rawMode) {
    this.mode = models.getPermissionMode(rawMode).raw;
    if (this.running) {
      const m = models.getPermissionMode(this.mode);
      this.write({
        type: 'control_request',
        request_id: uuid(),
        request: { subtype: 'set_permission_mode', mode: m.cliMode },
      });
    }
  }

  autoCompactLimit(provider) {
    const p = provider || this.startedProvider;
    if (!p) return null;
    const setting = this.prefs.get('autoCompact') || 'auto';
    return models.autoCompactLimit(setting, this.contextWindow, this.stepsPerTurn, p.mainPrice);
  }

  compact(effortRaw, provider) {
    if (this.busy) return;
    this.send('/compact', [], effortRaw, provider);
  }

  interrupt() {
    this.interrupted = true;
    this.write({
      type: 'control_request',
      request_id: uuid(),
      request: { subtype: 'interrupt' },
    });
  }

  // Stop one entry from the Processes panel: a background shell through the CLI's
  // stop_task control request (the CLI answers with a task-notification), or the running
  // tool of the current turn through interrupt (same as the Stop button).
  stopProcess(procId) {
    const key = String(procId || '');
    if (!key) return false;
    if (key.startsWith('bg-')) {
      const taskId = key.slice(3);
      return this.write({
        type: 'control_request',
        request_id: uuid(),
        request: { subtype: 'stop_task', task_id: taskId },
      });
    }
    this.interrupt();
    return true;
  }

  answer(req, allow, always = false) {
    let inner;
    if (allow) {
      inner = { behavior: 'allow', updatedInput: req.input };
      if (always && req.suggestions && req.suggestions.length) {
        inner.updatedPermissions = req.suggestions;
      }
    } else {
      inner = { behavior: 'deny', message: 'The owner denied this action in Backroom.' };
    }
    this.write({
      type: 'control_response',
      response: { subtype: 'success', request_id: req.id, response: inner },
    });
    if (allow && req.toolName === 'ExitPlanMode' && this.mode === 'plan') {
      this.setMode(models.PERMISSION_MODES.auto.raw);
      if (this.onModeChange) this.onModeChange(models.PERMISSION_MODES.auto.raw);
    }
    this.pending = this.pending.filter((p) => p.id !== req.id);
    this.items.push({
      type: 'note',
      id: uuid(),
      text: (allow ? 'Allowed: ' : 'Denied: ') + req.toolName,
    });
    this.emitChange();
  }

  answerQuestion(req, answers) {
    const updated = models.updatedAskInput(req.input, answers);
    this.write({
      type: 'control_response',
      response: {
        subtype: 'success',
        request_id: req.id,
        response: { behavior: 'allow', updatedInput: updated },
      },
    });
    this.pending = this.pending.filter((p) => p.id !== req.id);
    const summary = Object.keys(answers || {})
      .map((k) => `${k} → ${answers[k]}`)
      .join('; ');
    this.items.push({ type: 'note', id: uuid(), text: 'Answered: ' + prefixChars(summary, 160) });
    this.emitChange();
  }

  skipQuestion(req) {
    this.write({
      type: 'control_response',
      response: {
        subtype: 'success',
        request_id: req.id,
        response: { behavior: 'deny', message: 'The owner skipped the question.' },
      },
    });
    this.pending = this.pending.filter((p) => p.id !== req.id);
    this.items.push({ type: 'note', id: uuid(), text: 'Skipped: AskUserQuestion' });
    this.emitChange();
  }

  write(obj) {
    if (!this.stdin) return false;
    try {
      this.stdin.write(JSON.stringify(obj) + '\n');
      return true;
    } catch (err) {
      this.appendNote('Write failed: ' + (err && err.message ? err.message : String(err)));
      return false;
    }
  }

  consume(chunk) {
    this.buffer += typeof chunk === 'string' ? chunk : this.decoder.write(chunk);
    let idx;
    let any = false;
    while ((idx = this.buffer.indexOf('\n')) >= 0) {
      const line = this.buffer.slice(0, idx);
      this.buffer = this.buffer.slice(idx + 1);
      if (!line.trim()) continue;
      let o;
      try {
        o = JSON.parse(line);
      } catch {
        continue;
      }
      if (o && typeof o === 'object') {
        this.handle(o);
        any = true;
      }
    }
    if (any) this.emitChange();
  }

  // Partial streaming (--include-partial-messages): deltas grow the same thinking/assistant
  // items; the final assistant event replaces each block's text (no duplication).
  handleStreamEvent(o) {
    if (typeof o.parent_tool_use_id === 'string') return; // subagent output stays hidden
    const ev = o.event;
    if (!ev || typeof ev !== 'object') return;
    if (ev.type === 'message_start') {
      const msg = ev.message && typeof ev.message === 'object' ? ev.message : {};
      this.streamMid = typeof msg.id === 'string' && msg.id ? msg.id : uuid();
      this.streamBlocks = new Map();
    } else if (ev.type === 'content_block_start') {
      const idx = ev.index;
      const mid = this.streamMid;
      const cb = ev.content_block;
      if (!mid || typeof idx !== 'number' || !cb || typeof cb !== 'object') return;
      if (cb.type === 'text') {
        const existing = this.items.find((it) => it && it.id === mid && it.type === 'assistant');
        const base = existing ? existing.text || '' : '';
        if (!existing) this.items.push({ type: 'assistant', id: mid, text: '' });
        this.streamBlocks.set(idx, { mid, kind: 'text', base, text: '', startedAt: Date.now(), finalized: false });
      } else if (cb.type === 'thinking') {
        const existing = this.items.find((it) => it && it.id === mid && it.type === 'thinking');
        const base = existing ? (existing.text ? existing.text + '\n\n' : '') : '';
        if (!existing) this.items.push({ type: 'thinking', id: mid, text: '', seconds: 0 });
        this.streamBlocks.set(idx, { mid, kind: 'thinking', base, text: '', startedAt: Date.now(), finalized: false });
      }
    } else if (ev.type === 'content_block_delta') {
      const b = this.streamBlocks.get(ev.index);
      if (!b || b.finalized) return;
      const d = ev.delta || {};
      if (b.kind === 'text' && d.type === 'text_delta' && typeof d.text === 'string') {
        b.text += d.text;
        this.flushStreamBlocks();
      } else if (b.kind === 'thinking' && d.type === 'thinking_delta' && typeof d.thinking === 'string') {
        b.text += d.thinking;
        this.flushStreamBlocks();
      }
    } else if (ev.type === 'message_stop') {
      this.flushStreamBlocks();
      const ab =
        ev.abandoned_blocks && typeof ev.abandoned_blocks === 'object'
          ? ev.abandoned_blocks
          : o.abandoned_blocks && typeof o.abandoned_blocks === 'object'
          ? o.abandoned_blocks
          : null;
      const fromIdx = ab && typeof ab.from_block_index === 'number' ? ab.from_block_index : Infinity;
      this.removeProvisionalBlocks(fromIdx);
      this.streamMid = null;
      this.streamBlocks.clear();
    }
  }

  // A block that never got its final `assistant` event (empty block, or a stream the CLI
  // abandoned before retrying) must not leave an empty/stale bubble behind.
  removeProvisionalBlocks(abandonedFrom) {
    const keys = [...this.streamBlocks.keys()].sort((a, b) => b - a);
    for (const idx of keys) {
      const b = this.streamBlocks.get(idx);
      if (!b) continue;
      if (b.finalized && idx < abandonedFrom) continue;
      const type = b.kind === 'text' ? 'assistant' : 'thinking';
      const i = this.items.findIndex((it) => it && it.id === b.mid && it.type === type);
      if (i < 0) continue;
      let base = b.base;
      if (b.kind === 'thinking' && base.endsWith('\n\n')) base = base.slice(0, -2);
      if (!base) this.items.splice(i, 1);
      else this.items[i] = { ...this.items[i], text: base };
    }
  }

  flushStreamBlocks() {
    for (const b of this.streamBlocks.values()) {
      if (b.finalized || !b.text) continue;
      const type = b.kind === 'text' ? 'assistant' : 'thinking';
      const idx = this.items.findIndex((it) => it && it.id === b.mid && it.type === type);
      if (idx < 0) continue;
      this.items[idx] = { ...this.items[idx], text: b.base + b.text };
    }
  }

  takeStreamBlock(mid, kind) {
    const keys = [...this.streamBlocks.keys()].sort((a, b) => a - b);
    for (const k of keys) {
      const b = this.streamBlocks.get(k);
      if (b && !b.finalized && b.kind === kind && b.mid === mid) {
        b.finalized = true;
        return b;
      }
    }
    return null;
  }

  handle(o) {
    const now = Date.now();
    const prevLast = this.lastEvent;
    this.lastEvent = now;
    try {
      if (o.type === 'stream_event') {
        this.handleStreamEvent(o);
        return;
      }
      switch (o.type) {
        case 'system': {
          if (o.subtype === 'init' && typeof o.session_id === 'string') {
            this.sessionID = o.session_id;
            if (this.onSessionID) this.onSessionID(o.session_id);
            if (Array.isArray(o.slash_commands) && o.slash_commands.length) {
              this.prefs.set('slashCommands', o.slash_commands);
            }
          }
          if (o.subtype === 'compact_boundary' && o.compact_metadata && typeof o.compact_metadata === 'object') {
            const pre = Number(o.compact_metadata.pre_tokens) || 0;
            const post = Number(o.compact_metadata.post_tokens) || 0;
            this.contextUsed = post;
            this.postCompact = post;
            this.compacting = false;
            this.items.push({
              type: 'note',
              id: uuid(),
              text: `Compacted: ${pre.toLocaleString('en-US')} → ${post.toLocaleString('en-US')} tokens`,
            });
          }
          break;
        }
        case 'assistant': {
          const msg = o.message;
          if (!msg || typeof msg !== 'object' || !Array.isArray(msg.content)) return;
          const mid = typeof msg.id === 'string' && msg.id ? msg.id : uuid();
          const isSub = typeof o.parent_tool_use_id === 'string';
          if (!this.replaying && !isSub && !this.stepIDs.has(mid)) this.stepIDs.add(mid);
          if (!isSub && msg.usage && typeof msg.usage === 'object') {
            const u = msg.usage;
            const used =
              (Number(u.input_tokens) || 0) +
              (Number(u.cache_read_input_tokens) || 0) +
              (Number(u.cache_creation_input_tokens) || 0);
            if (used > 0) this.contextUsed = used;
          }
          for (const block of msg.content) {
            if (!block || typeof block !== 'object') continue;
            if (block.type === 'thinking') {
              const t = String(block.thinking || '').trim();
              if (!t || isSub) continue;
              const sb = this.takeStreamBlock(mid, 'thinking');
              if (sb) {
                sb.text = t;
                const secs = Math.max(1, (now - sb.startedAt) / 1000);
                const idx = this.items.findIndex((it) => it && it.id === mid && it.type === 'thinking');
                if (idx >= 0) {
                  const old = this.items[idx];
                  this.items[idx] = { ...old, text: sb.base + t, seconds: old.seconds + (this.replaying ? 0 : secs) };
                } else {
                  this.items.push({ type: 'thinking', id: mid, text: sb.base + t, seconds: this.replaying ? 0 : secs });
                }
              } else {
                const secs = Math.max(1, (now - prevLast) / 1000);
                const idx = this.items.findIndex((it) => it && it.id === mid && it.type === 'thinking');
                if (idx >= 0) {
                  const old = this.items[idx];
                  this.items[idx] = { ...old, text: old.text + '\n\n' + t, seconds: old.seconds + secs };
                } else {
                  this.items.push({ type: 'thinking', id: mid, text: t, seconds: this.replaying ? 0 : secs });
                }
              }
            } else if (block.type === 'text') {
              const t = String(block.text || '');
              if (!t || isSub) continue;
              const sb = this.takeStreamBlock(mid, 'text');
              if (sb) {
                sb.text = t;
                const idx = this.items.findIndex((it) => it && it.id === mid && it.type === 'assistant');
                if (idx >= 0) this.items[idx] = { ...this.items[idx], text: sb.base + t };
                else this.items.push({ type: 'assistant', id: mid, text: sb.base + t });
              } else {
                const idx = this.items.findIndex((it) => it && it.id === mid && it.type === 'assistant');
                if (idx >= 0) {
                  const old = this.items[idx];
                  this.items[idx] = { ...old, text: old.text + t };
                } else {
                  this.items.push({ type: 'assistant', id: mid, text: t });
                }
              }
            } else if (block.type === 'tool_use') {
              const tid = typeof block.id === 'string' && block.id ? block.id : uuid();
              const raw = typeof block.name === 'string' ? block.name : 'tool';
              const name = (isSub ? '↳ ' : '') + raw;
              const input = block.input && typeof block.input === 'object' ? block.input : {};
              if (models.EDIT_TOOLS.has(raw)) {
                const f = input.file_path || input.notebook_path;
                if (f) {
                  this.outputs = this.outputs.filter((x) => x !== f);
                  this.outputs.push(f);
                }
              }
              const meta = tools.makeMeta(raw, input, ClaudeSession.detail(raw, input, this.paths.home));
              this.items.push({
                type: 'tool',
                id: tid,
                name,
                summary: ClaudeSession.summary(name, input, this.paths.home),
                result: null,
                isError: false,
                meta,
                bgRequested: raw === 'Bash' && input.run_in_background === true,
                startedAt: this.replaying ? null : now,
              });
            }
          }
          break;
        }
        case 'user': {
          const msg = o.message;
          if (!msg || typeof msg !== 'object') return;
          if (typeof msg.content === 'string') {
            if (msg.content.includes('<task-notification>')) this.handleTaskNotification(msg.content);
            return;
          }
          if (!Array.isArray(msg.content)) return;
          for (const block of msg.content) {
            if (!block || typeof block !== 'object') continue;
            if (block.type === 'text' && typeof block.text === 'string' && block.text.includes('<task-notification>')) {
              this.handleTaskNotification(block.text);
              continue;
            }
            if (block.type !== 'tool_result') continue;
            const tid = typeof block.tool_use_id === 'string' ? block.tool_use_id : '';
            const isErr = !!block.is_error;
            const text = ClaudeSession.textOf(block.content);
            const idx = this.items.findIndex((it) => it && it.type === 'tool' && it.id === tid);
            if (idx >= 0) {
              this.items[idx] = { ...this.items[idx], result: prefixChars(text, 4000), isError: isErr };
              if (!this.replaying) this.trackBackgroundResult(this.items[idx], text, now);
            }
          }
          break;
        }
        case 'control_request': {
          const rid = o.request_id;
          const req = o.request;
          if (typeof rid !== 'string' || !req || req.subtype !== 'can_use_tool') return;
          const name = typeof req.tool_name === 'string' ? req.tool_name : 'tool';
          const input = req.input !== undefined && req.input !== null ? req.input : {};
          const detail = ClaudeSession.detail(name, input && typeof input === 'object' ? input : {}, this.paths.home);
          const request = {
            id: rid,
            toolName: name,
            detail,
            input,
            suggestions: Array.isArray(req.permission_suggestions) ? req.permission_suggestions : [],
            reason: '',
          };
          if (name === 'AskUserQuestion') {
            this.pending.push(request);
            if (this.onDockBadge) this.onDockBadge('!');
            return;
          }
          if (this.mode === models.PERMISSION_MODES.auto.raw) {
            const dict = input && typeof input === 'object' ? input : {};
            const projPath = this.project.path;
            const prov = this.provider || this.startedProvider || providers.deepSeek();
            providers
              .autoJudge(
                {
                  tool: name,
                  input: dict,
                  project: projPath,
                  provider: prov,
                  home: this.paths.home,
                  keyStore: this.keyStore,
                },
                { fetchImpl: this.fetchImpl }
              )
              .then((v) => {
                if (this.destroyed) return;
                if (v.allow) {
                  this.write({
                    type: 'control_response',
                    response: {
                      subtype: 'success',
                      request_id: rid,
                      response: { behavior: 'allow', updatedInput: input },
                    },
                  });
                  this.items.push({
                    type: 'note',
                    id: uuid(),
                    text: `Auto-allowed ${name}: ${v.reason}`,
                  });
                } else {
                  request.reason = v.reason;
                  this.pending.push(request);
                  if (this.onDockBadge) this.onDockBadge('!');
                }
                this.emitChange();
              })
              .catch(() => {});
            return;
          }
          this.pending.push(request);
          if (this.onDockBadge) this.onDockBadge('!');
          break;
        }
        case 'result': {
          this.busy = false;
          this.streamMid = null;
          this.streamBlocks.clear();
          const wasInterrupted = this.interrupted;
          this.interrupted = false;
          const wasCompacting = this.compacting || this.compactTurn;
          this.compacting = false;
          this.compactTurn = false;
          this.finishRunningTools();
          if (!wasCompacting && this.stepIDs.size > 0) {
            this.stepsPerTurn = this.stepsPerTurn * 0.6 + this.stepIDs.size * 0.4;
          }
          if (this.turnStart != null) {
            this.activeSeconds += (now - this.turnStart) / 1000;
            this.turnStart = null;
          }
          if (this.onTurnEnd) this.onTurnEnd();
          if (o.modelUsage && typeof o.modelUsage === 'object') {
            this.addCost(o.modelUsage);
            let w = 0;
            for (const u of Object.values(o.modelUsage)) {
              const cw = Number(u && u.contextWindow) || 0;
              if (cw > w) w = cw;
            }
            if (w > 0) this.contextWindow = w;
          }
          if (this.onDockBadge) this.onDockBadge('✓');
          let paused = false;
          let compactScheduled = false;
          if (wasInterrupted) {
            // Interrupted on purpose (Stop); a queued message waits instead of running
            // straight away.
            paused = true;
          } else if (o.is_error === true) {
            const r = o.result;
            this.items.push({
              type: 'note',
              id: uuid(),
              text: 'Error: ' + (r !== undefined && r !== null ? String(r) : 'unknown'),
            });
            paused = true;
          } else {
            const limit = this.autoCompactLimit();
            if (
              !wasCompacting &&
              this.pending.length === 0 &&
              limit != null &&
              this.contextUsed > limit &&
              this.contextUsed > this.postCompact + 50000 &&
              this.startedEffort &&
              this.startedProvider
            ) {
              this.items.push({
                type: 'note',
                id: uuid(),
                text: `Auto-compacting: ${Math.floor(this.contextUsed / 1000)}K over the ${Math.floor(limit / 1000)}K limit`,
              });
              const effort = this.startedEffort;
              const prov = this.startedProvider;
              compactScheduled = true;
              setTimeout(() => {
                if (!this.destroyed) this.compact(effort, prov);
              }, 0);
            }
          }
          if (!paused && !compactScheduled && this.queue.length) this.drainQueue();
          break;
        }
        default:
          break;
      }
    } finally {
      // lastEvent already advanced
    }
  }

  addCost(mu) {
    const provider = this.provider || this.startedProvider;
    if (!provider) return;
    const mult = provider.offPeakHalfPrice ? models.pricingMultiplier() : 1.0;
    let added = 0;
    for (const model of Object.keys(mu)) {
      const u = mu[model] || {};
      const delta = {};
      for (const key of ['inputTokens', 'cacheReadInputTokens', 'outputTokens']) {
        const now = Number(u[key]) || 0;
        const before = Number(this.lastUsage[model] && this.lastUsage[model][key]) || 0;
        delta[key] = now >= before ? now - before : now;
      }
      const cost = models.pricingCost(providers.priceFor(provider, model), delta) * mult;
      this.costCNY += cost;
      added += cost;
      this.tokensIn += delta.inputTokens || 0;
      this.tokensCached += delta.cacheReadInputTokens || 0;
      this.tokensOut += delta.outputTokens || 0;
    }
    this.lastUsage = mu;
    if (String(provider.baseURL || '').includes('api.deepseek.com') && this.usageLog) {
      this.usageLog.add(added);
    }
  }

  trackBackgroundResult(item, text, now) {
    if (!item || !text) return;
    const idm = text.match(/(?:Command running in background with ID:|moved to the background \(ID:)\s*([A-Za-z0-9_-]+)/);
    if (!idm) {
      // A background shell whose start text uses wording we don't know yet: keep tracking it
      // under the tool call id so it still shows in Processes and can be stopped.
      if (item.bgRequested && !item.isError) {
        const label = (item.meta && item.meta.label) || item.summary || 'Bash';
        if (!this.bgTasks.some((t) => t.id === item.id)) {
          this.bgTasks.push({
            id: item.id,
            summary: label,
            command: item.summary || '',
            outputPath: '',
            startedAt: item.startedAt || now,
            status: 'running',
          });
        }
      }
      return;
    }
    const id = idm[1];
    if (this.bgTasks.some((t) => t.id === id)) return;
    let outputPath = '';
    const pm = text.match(/Output is (?:being )?written to:\s*([^\n]+?)(?:\.\s*(?:You will be notified|$))/);
    if (pm) outputPath = pm[1].trim();
    if (!outputPath) {
      const pm2 = text.match(/Output is (?:being )?written to:\s*([^\n]+)/);
      if (pm2) outputPath = pm2[1].trim().replace(/\.$/, '');
    }
    const label = (item.meta && item.meta.label) || item.summary || 'Bash';
    this.bgTasks.push({
      id,
      summary: label,
      command: item.summary || '',
      outputPath,
      startedAt: item.startedAt || now,
      status: 'running',
    });
  }

  handleTaskNotification(text) {
    if (this.replaying) return;
    const blocks = String(text || '').match(/<task-notification>[\s\S]*?<\/task-notification>/g) || [];
    for (const block of blocks) {
      const idm = block.match(/<task-id>([\s\S]*?)<\/task-id>/);
      const stm = block.match(/<status>([\s\S]*?)<\/status>/);
      if (!idm) continue;
      const id = idm[1].trim();
      const status = stm ? stm[1].trim() : 'completed';
      const i = this.bgTasks.findIndex((t) => t.id === id);
      if (i < 0) continue;
      if (status === 'running') this.bgTasks[i].status = 'running';
      else this.bgTasks.splice(i, 1);
    }
  }

  // What is running right now in this conversation: live tools/subagents and background shells.
  processes() {
    const out = [];
    for (const it of this.items) {
      if (it && it.type === 'tool' && it.result == null && it.startedAt && !String(it.name || '').startsWith('↳ ')) {
        const m = it.meta || {};
        out.push({
          id: it.id,
          kind: 'tool',
          name: String(it.name || 'tool'),
          summary: m.label || it.summary || '',
          startedAt: it.startedAt,
        });
      }
    }
    for (const t of this.bgTasks) {
      if (!t || t.status !== 'running') continue;
      out.push({
        id: 'bg-' + t.id,
        kind: 'background',
        name: 'Bash',
        summary: t.summary || '',
        startedAt: t.startedAt,
        outputPath: t.outputPath || '',
        taskId: t.id,
      });
    }
    return out;
  }

  serialize() {
    return {
      items: this.items,
      pending: this.pending,
      busy: this.busy,
      running: this.running,
      costCNY: this.costCNY,
      sessionID: this.sessionID,
      loading: this.loading,
      tokensIn: this.tokensIn,
      tokensOut: this.tokensOut,
      tokensCached: this.tokensCached,
      contextUsed: this.contextUsed,
      contextWindow: this.contextWindow,
      outputs: this.outputs,
      activeSeconds: this.activeSeconds,
      compacting: this.compacting,
      mode: this.mode,
      effort: this.effort,
      stepsPerTurn: this.stepsPerTurn,
      draft: this.draft,
      queue: this.queue.map((q) => ({
        id: q.id,
        text: q.text,
        attachments: (q.attachments || []).map((a) => ({ name: a.name || '', isImage: !!a.isImage })),
        queuedAt: q.queuedAt,
      })),
      processes: this.processes(),
    };
  }

  static summary(name, input, home) {
    const d = input && typeof input === 'object' ? input : {};
    if (typeof d.command === 'string') return d.command;
    if (typeof d.file_path === 'string') return home ? d.file_path.split(home).join('~') : d.file_path;
    if (typeof d.pattern === 'string') return d.pattern;
    if (typeof d.description === 'string') return d.description;
    if (typeof d.url === 'string') return d.url;
    return '';
  }

  static detail(name, input, home) {
    const d = input && typeof input === 'object' ? input : {};
    if (name === 'ExitPlanMode' && typeof d.plan === 'string') return d.plan;
    const lines = [];
    if (typeof d.command === 'string') lines.push('$ ' + d.command);
    if (typeof d.description === 'string') lines.push(d.description);
    if (typeof d.file_path === 'string') lines.push(d.file_path);
    if (typeof d.old_string === 'string' && typeof d.new_string === 'string') {
      lines.push('- ' + prefixChars(d.old_string, 1500).replace(/\n/g, '\n- '));
      lines.push('+ ' + prefixChars(d.new_string, 1500).replace(/\n/g, '\n+ '));
    } else if (typeof d.content === 'string') {
      lines.push(prefixChars(d.content, 3000));
    }
    if (lines.length === 0) {
      let s = '';
      try {
        s = JSON.stringify(d, null, 2);
      } catch {}
      if (s) lines.push(prefixChars(s, 3000));
    }
    return lines.join('\n');
  }

  static textOf(content) {
    if (typeof content === 'string') return content;
    if (Array.isArray(content)) {
      return content
        .filter((b) => b && typeof b.text === 'string')
        .map((b) => b.text)
        .join('\n');
    }
    return '';
  }
}

module.exports = { ClaudeSession, findClaude, sameProvider };
