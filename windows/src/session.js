'use strict';
// Runs one long-lived `claude` process in stream-json mode and translates its events into
// chat items and permission requests. Mirrors Sources/Backroom/ClaudeSession.swift.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const os = require('os');
const { EventEmitter } = require('events');
const { StringDecoder } = require('string_decoder');
const models = require('./models');
const switching = require('./modelchoice');
const providers = require('./providers');
const tools = require('./tools');
const blocks = require('./blocks');
const { prefixChars, isInternal } = require('./sessions');
const { sayFor, systemSay } = require('./say');
const { WorkClock } = require('./workclock');
const { UsageMeter, savedTotal } = require('./usagemeter');
const { crossSpawn, findClaude, killTree, ClaudeFlags } = require('./proc');
const { isWorktree } = require('./worktree');
const { taskPrompt, roleLabel } = require('./taskstore');

// A block with this start is for Claude only and never shown.
const HINT_PREFIX = '<backroom-hint>';
const hint = (text) => `${HINT_PREFIX}\n${text}\n</backroom-hint>`;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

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

// The file an edit tool is about to change; null for other tools.
function editedFile(tool, input) {
  return (models.EDIT_TOOLS.has(tool) && input && (input.file_path || input.notebook_path)) || null;
}

// A summary alone keeps the code and loses the owner: 250-400K tokens become about 10K. So it is told
// what must not get lost. One line, as a command is.
const COMPACT =
  '/compact Keep as completely as you can, before anything about code: every request, decision, rule and preference ' +
  'of the owner, in their own words and with the reason they gave; what was promised to them; what is done, still open or waiting for ' +
  'them; names and numbers of tasks and cards with their state; what was tried and did not work. Newer words of the owner replace older ' +
  'ones. Leave out tool output, file contents and details that can be read again from the files.';

// A message the way Claude Code takes it: pictures inline, other files by path.
function messageContent(text, attachments) {
  const pics = attachments.filter((a) => a && (a.isImage || a.data));
  const files = attachments.filter((a) => a && !a.isImage && a.path).map((a) => a.path);
  let prompt = text;
  if (files.length) {
    const say = text ? sayFor(text) : systemSay();
    prompt += `${prompt ? '\n\n' : ''}${say('Attached files (read them with the Read tool):', '附件（用 Read 工具读）：')}\n${files.map((f) => '- ' + f).join('\n')}`;
  }
  const images = pics.map((p) => ({ mediaType: p.mediaType || 'image/png', data: p.data }));
  if (!images.length) return { content: prompt, images, files };
  const content = images.map((p) => ({ type: 'image', source: { type: 'base64', media_type: p.mediaType, data: p.data } }));
  if (prompt) content.push({ type: 'text', text: prompt });
  return { content, images, files };
}

class ClaudeSession extends EventEmitter {
  constructor({ project, resume = null, imported = false, background = false, paths, prefs, keyStore, sessionIndex, turnLog, deps = {} }) {
    super();
    this.paths = paths;
    this.prefs = prefs;
    this.keyStore = keyStore;
    this.sessionIndex = sessionIndex;
    this.turnLog = turnLog;
    this.fetchImpl = deps.fetchImpl || globalThis.fetch;
    this.spawnImpl = deps.spawnImpl || crossSpawn;
    this.flags = deps.flags || new ClaudeFlags();
    this.claudePathOverride = deps.claudePath || null;
    this.project = project;
    // A Claude Code conversation shown read-only until the owner continues it. It never starts a
    // process and never turns into a Backroom conversation by itself.
    this.imported = imported;

    this.items = [];
    this.clock = new WorkClock(); // how long it was really at work since the last charge
    this.pending = [];
    this.judging = new Set(); // request ids the Auto safety check is still looking at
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
    // When it hands back to the owner (saved per session; new sessions start from Settings).
    this.effort = 'natural';
    // Thinking depth right now, and the owner's choice for this conversation (null = automatic).
    this.thinking = models.USUAL;
    this.fixedThinking = null;
    this.startedThinking = null;
    // The owner's choice of model ('auto', 'main' or 'pro', see modelchoice.js), the one in use
    // ('main' or 'pro'), and the one an agent asked for with a mark (null = the choice decides).
    this.modelChoice = 'auto';
    this.modelTier = 'main';
    this.startedTier = null;
    this.agentTier = null;
    // Per message of this turn: the mark in it and whether it also called a tool. Only the last
    // message, without a tool call, can switch the model.
    this.messageRequests = new Map();
    this.lastAssistantMid = null;
    // Counts the owner's messages, so a late answer about an old one is ignored.
    this.ownerTurn = 0;

    // Who this conversation works as: 'coder', 'triage' (the project's chat) or a sub-agent.
    this.role = 'coder';
    // Set when it works on a task (see taskstore.js); `project.path` is then the task's worktree.
    this.task = null;
    // The one file the project's chat may write.
    this.allowedFile = null;
    // IncognitoFiles for a session that is not kept: Claude Code runs without saving it, so its
    // process is all there is and cannot be replaced without losing what was said.
    this.incognito = null;
    this.toldProvider = false;

    // Work since the owner last said something, and over all stretches since then.
    this.stretchSeconds = 0;
    this.stretchLines = 0;
    this.stretchAgents = 0;
    this.aloneSeconds = 0;
    // Tool calls of sub-agents over the limit; they are stopped as soon as they have an id.
    this.extraAgents = new Set();
    // How often the limit is looked at, and how long Claude has to wrap up (tests use less).
    this.limitTick = 5000;
    this.limitGrace = 60000;
    this.idleDelay = 2000;
    this.limitTimer = null;
    this.wrapUpAt = null;
    this.wrapUpID = null; // the request to wrap up, until Claude Code has read it
    this.limitReason = null;

    // How the last turn ended: { kind: 'finished' | 'stopped' | 'failed' | 'limit' | 'wrappedUp', reason }.
    this.turnOutcome = { kind: 'finished' };
    // What Claude wrote in the current or last turn.
    this.turnText = '';
    // First item of the running turn, so its answer never comes from an earlier one.
    this.turnFirstItem = 0;
    // Claude Code started the turn itself (background work that ended); no message did.
    this.turnSelfStarted = false;
    // Triage's answers about tasks by themselves: row -> short ids of those tasks.
    this.about = {};
    this.aboutNext = null;
    // Files the owner allowed although `editGate` asked.
    this.allowedEdits = new Set();

    // Side chat: questions about this conversation that do not become part of it.
    this.side = []; // { id, question, answer, error }
    this.saveSide = null; // keeps the finished answers; null = they are not kept

    // Live tools: tool call -> { name, main, startedAt, agent, background }.
    this.liveTools = new Map();
    // Commands the turn waits for that Claude Code can move to the background.
    this.movable = new Set();
    this.moveWhenPossible = false;
    // The turn was cut short to send a message, not to stop the work.
    this.redirecting = false;
    // Claude Code reports its background work itself (else it is read from tool results).
    this.reportsTasks = false;

    this.turnStart = null;
    // Since when tokens may have been used that no result has reported yet.
    this.openSince = null;
    this.stepIDs = new Set();
    this.stepsPerTurn = 15.0;
    this.compactTurn = false;
    this.postCompact = 0;
    this.lastEvent = Date.now();
    // What the owner has answered to questions, besides their messages.
    this.answersGiven = [];

    this.provider = null;
    this.startedProvider = null;
    this.startedEffort = null;
    this.process = null;
    this.stdin = null;
    this.buffer = '';
    this.decoder = new StringDecoder('utf8');
    this.startedSetup = '';
    this.tempFiles = [];
    this.meter = new UsageMeter();
    this.streamMid = null;
    this.streamBlocks = new Map();
    this.draft = '';
    this.draftAttachments = [];
    this.replaying = false;
    this.destroyed = false;

    this.places = null; // while an old conversation is read: item -> position

    // Set by the store.
    this.onSessionID = null;
    this.onTurnStart = null; // a turn was handed to Claude Code; its end calls onTurnEnd
    // ({ completed: it ended normally, selfStarted, answer: the last text of that turn alone }).
    this.onTurnEnd = null;
    this.onUnqueued = null; // (text) a waiting message was taken out before Claude read it
    this.onModelChoiceChange = null;
    this.onIdle = null; // its last sub-agent ended while no turn was running
    this.onModeChange = null;
    this.onEffortChange = null;
    this.onThinkingChange = null;
    this.onAttention = null; // 'ask' = needs an answer, 'done' = a turn has ended
    this.judgeDepth = null; // async (text) => how hard a message of the owner is
    this.workLimit = null; // () => WorkLimit; null = no limit
    this.editGate = null; // (file) => why Auto has to ask before it is edited, or null
    this.agentSetup = null; // () => { prompt, agents }: the project's briefing and sub-agents
    this.context = null; // (message) => what Claude has to know with every message, e.g. the open tasks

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

  get pending() {
    return this.asks;
  }

  // While the owner has to answer, it is not at work.
  set pending(list) {
    const before = this.asks ? this.asks.length : 0;
    this.asks = list;
    if (!before && list.length) this.clock.ask();
    else if (before && !list.length) this.clock.answer();
  }

  emitChange() {
    if (!this.destroyed) this.emit('change');
  }

  note(text) {
    this.items.push({ type: 'note', id: uuid(), text });
  }

  attention(kind) {
    if (this.onAttention && !this.replaying) this.onAttention(kind);
  }

  // An agent is at work. A server it left running in the background does not count.
  get isThinking() {
    return this.busy || this.bgTasks.some((t) => t.role);
  }

  // The sub-agent at work, if any.
  get activeRole() {
    const bg = this.bgTasks.filter((t) => t.role).pop();
    if (bg) return bg.role;
    const live = [...this.liveTools.values()].filter((t) => t.agent).pop();
    return live ? live.agent : null;
  }

  replay(events) {
    this.replaying = true;
    this.places = { map: new Map(), upTo: 0 };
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
          if (text) {
            this.markAnswer();
            this.noteReport(text);
          }
          // Pictures with Backroom's own messages are not the owner's either.
          if (isInternal(text)) pics = [];
          if (text.startsWith('This session is being continued from a previous conversation')) {
            this.items.push({ type: 'note', id: uuid(), text: 'Conversation compacted (earlier part summarized)' });
          } else if ((text && !isInternal(text)) || pics.length > 0) {
            this.items.push({
              type: 'user',
              id: uuid(),
              text: isInternal(text) ? '' : text,
              images: pics,
              files: [],
            });
          }
        }
        this.handle(o);
      }
    } finally {
      this.markAnswer();
      this.replaying = false;
      this.places = null;
    }
  }

  // A report on tasks goes to Triage; its answer is about those.
  noteReport(text) {
    const tasks = blocks.reportTasks(text);
    this.aboutNext = tasks.length ? { tasks, from: this.items.length } : null;
  }

  // The answer to the report is there.
  markAnswer() {
    const next = this.aboutNext;
    this.aboutNext = null;
    const item = next && this.items.slice(next.from).filter((i) => i.type === 'assistant' && blocks.visibleText(i.text)).pop();
    if (item) this.about = { ...this.about, [item.id]: next.tasks };
  }

  resolveClaude() {
    if (this.claudePathOverride) return this.claudePathOverride;
    return findClaude(this.paths);
  }

  // A text or JSON argument. Windows command lines cannot reliably carry a long or multi-line one
  // (cmd shims), so there it goes through a small file.
  tempFile(name, text) {
    const file = path.join(os.tmpdir(), `backroom-${name}-${uuid()}.txt`);
    fs.writeFileSync(file, text, { mode: 0o600 });
    this.tempFiles.push(file);
    return file;
  }

  // Why it cannot run here, or null.
  refusal(claude) {
    if (this.paths.isBlocked(this.project.path)) return 'Blocked folder. Backroom will not run here.';
    // Without its worktree the agent would run in another folder, or not at all.
    if (this.task && !isWorktree(this.task.worktree)) return `The task's worktree is missing: ${this.task.worktree}`;
    if (!claude) return 'Claude Code (claude) not found. Install it first.';
    if (this.incognito) {
      this.flags.probeNow(claude);
      // Never fall back to a session that is saved.
      if (!this.flags.noPersistence) {
        return 'Incognito needs a newer Claude Code. Update it with `claude update`, then restart Backroom.';
      }
    }
    return null;
  }

  setup() {
    return (this.agentSetup && this.agentSetup()) || { prompt: null, agents: null };
  }

  startArgs(effort, provider, resume, setup) {
    const args = [
      '-p', '--input-format', 'stream-json', '--output-format', 'stream-json',
      '--verbose', '--include-partial-messages', '--permission-prompt-tool', 'stdio',
      '--permission-mode', models.getPermissionMode(this.mode).cliMode, '--allow-dangerously-skip-permissions',
      '--settings', providers.settingsJSON(provider),
    ];
    // A resumed conversation keeps its old model name otherwise.
    const worker = switching.workerModel(provider, this.modelTier);
    if (worker) args.push('--model', worker);
    // The project's chat has rules of its own, not the ones for changing code. An incognito session
    // cannot be restarted, so it gets no rule about switching the model.
    const pro = !this.incognito && this.modelChoice === 'pro';
    const limit = this.workLimit ? this.workLimit() : undefined;
    const rules =
      this.role === 'triage'
        ? null
        : models.protocolText(effort, { inTask: !!this.task, limit, provider: pro ? provider : null, tier: this.modelTier });
    const extra = [rules, this.task && taskPrompt(this.task), setup.prompt].filter(Boolean).join('\n\n');
    if (extra && this.paths.isWin) args.push('--append-system-prompt-file', this.tempFile('prompt', extra));
    else if (extra) args.push('--append-system-prompt', extra);
    // Claude Code otherwise keeps the prompt of the conversation's first message, so a changed
    // Effort would only change the thinking depth and not the way of working.
    if (this.flags.promptSnapshot) args.push('--system-prompt-snapshot', 'off');
    if (this.flags.agents && setup.agents) {
      args.push('--agents', this.paths.isWin && this.flags.agentsFile ? this.tempFile('agents', setup.agents) : setup.agents);
    }
    if (this.flags.replayMessages) args.push('--replay-user-messages');
    if (this.flags.effort) args.push('--effort', this.thinking);
    if (this.incognito) args.push('--no-session-persistence');
    else if (resume) args.push('--resume', resume);
    return args;
  }

  startEnv(provider) {
    const env = { ...process.env };
    for (const k of Object.keys(env)) {
      if (['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'CLAUDE_CODE_EFFORT_LEVEL'].includes(k.toUpperCase())) delete env[k];
    }
    env.CLAUDE_CONFIG_DIR = this.paths.configDir;
    // The variable would also overrule the effort of every sub-agent.
    if (!this.flags.effort) env.CLAUDE_CODE_EFFORT_LEVEL = this.thinking;
    if (this.incognito) {
      this.incognito.create();
      env.CLAUDE_CODE_DISABLE_AUTO_MEMORY = '1';
      env.CLAUDE_CODE_TMPDIR = this.incognito.folder;
    }
    if (!providers.needsKey(provider)) {
      // Keyless endpoints (Ollama, local custom servers) still need some credential value.
      env.ANTHROPIC_API_KEY = 'local';
    } else {
      const key = this.keyStore && this.keyStore.readKey(provider.keychainService);
      if (key) env.ANTHROPIC_API_KEY = key;
    }
    const pathKey = Object.keys(env).find((k) => k.toLowerCase() === 'path') || (this.paths.isWin ? 'Path' : 'PATH');
    const extra = this.paths.isWin
      ? [path.join(this.paths.home, '.local', 'bin')]
      : [`${this.paths.home}/.local/bin`, '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin', '/bin', '/usr/sbin', '/sbin'];
    env[pathKey] = [env[pathKey], ...extra].filter(Boolean).join(path.delimiter);
    return env;
  }

  start(effort, provider, resume) {
    if (this.process || this.imported) return;
    if (!switching.canUsePro(provider)) this.modelTier = 'main';
    const claude = this.resolveClaude();
    const why = this.refusal(claude);
    if (why) {
      this.appendNote(why);
      return;
    }
    if (this.incognito && this.sessionID) {
      this.sessionID = null;
      this.contextUsed = 0;
      this.note('Claude Code had stopped. Incognito is not saved, so Claude does not know what was said above.');
    }
    const setup = this.setup();
    const args = this.startArgs(effort, provider, resume, setup);
    const env = this.startEnv(provider);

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
    this.meter.processStarted();
    this.reportsTasks = false;
    this.toldProvider = false;
    this.startedEffort = effort;
    this.startedThinking = this.thinking;
    this.startedTier = this.modelTier;
    this.startedSetup = JSON.stringify(setup);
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
    // Whole lines only: a piece can end in the middle of a character.
    let errorText = '';
    const errorDecoder = new StringDecoder('utf8');
    if (child.stderr) {
      child.stderr.on('data', (chunk) => {
        if (this.process !== child) return;
        errorText += errorDecoder.write(chunk);
        const lines = errorText.split('\n');
        errorText = lines.pop();
        this.errorLines(lines);
      });
    }
    if (child.stdin) {
      child.stdin.on('error', () => {});
    }
    child.on('error', (err) => {
      if (this.process !== child) return;
      this.endRun();
      this.appendNote('Could not start claude: ' + (err && err.message ? err.message : String(err)));
    });
    child.on('exit', (code, signal) => {
      if (this.process !== child) return;
      // Its last words can still be on their way. A command it left in the background can hold
      // the output open for good, so this does not wait long.
      let done = false;
      const ended = () => {
        if (done || this.process !== child) return;
        done = true;
        this.errorLines([errorText]);
        this.ended(code, signal);
      };
      child.once('close', ended);
      setTimeout(ended, 1000);
    });
  }

  errorLines(lines) {
    // Known harmless warning for non-Claude model names.
    const text = lines.map((l) => l.trim()).filter((l) => l && !l.includes('unrecognized_model')).join('\n');
    if (text) this.appendNote(text);
  }

  // Claude Code ended by itself: it crashed, was killed, or refused to start.
  ended(code, signal) {
    const working = this.busy;
    this.endRun();
    if (working) {
      this.note(`Claude Code stopped in the middle of its work (${signal ? 'signal ' + signal : 'exit ' + code}). Send a message to go on.`);
      if (this.onBroken) this.onBroken();
    } else if (code && !signal) this.note(`Session ended (exit ${code}).`);
    this.emitChange();
  }

  // Nothing would be lost if its process ended now.
  get isResting() {
    return (
      this.running &&
      !this.isThinking &&
      !this.bgTasks.length &&
      !this.loading &&
      !this.incognito &&
      !this.pending.length &&
      !this.queue.length &&
      !this.judging.size &&
      !this.side.some((q) => !q.answer && !q.error)
    );
  }

  appendNote(text) {
    this.note(text);
    this.emitChange();
  }

  stop() {
    const child = this.process;
    if (!child) return;
    this.process = null; // its exit event is expected; don't report it
    killTree(child);
    this.endRun();
  }

  // Stops and waits until Claude Code is really gone, so nothing writes to its folder any more.
  // It is asked to end by itself first (Windows has no softer way than ending the process by
  // force), so that it can save what the conversation has cost.
  async stopAndWait(ms = 1500) {
    const child = this.process;
    if (!child) return;
    const gone = child.exitCode !== null || child.signalCode ? Promise.resolve() : new Promise((r) => child.once('exit', r));
    if (this.busy) this.control({ subtype: 'interrupt' });
    this.process = null; // its exit event is expected; don't report it
    this.endRun();
    try {
      child.stdin.end();
    } catch {}
    if (await Promise.race([gone.then(() => true), sleep(ms)])) return;
    killTree(child);
    if (await Promise.race([gone.then(() => true), sleep(2000)])) return;
    try {
      child.kill('SIGKILL');
    } catch {}
    await Promise.race([gone, sleep(2000)]);
  }

  // Ends an incognito session and removes its files. A running turn is stopped first, so that
  // Claude Code still says what it cost.
  async endIncognito() {
    this.onTurnEnd = null;
    this.onIdle = null;
    this.clearQueue();
    if (this.busy) {
      this.interrupt();
      for (let i = 0; i < 50 && this.busy; i++) await sleep(100);
    }
    await this.stopAndWait();
    this.items = [];
    this.side = [];
    if (this.incognito) this.incognito.remove();
  }

  // The process is gone: nothing it was doing can still be running, waiting for an answer
  // or compacting.
  endRun() {
    this.process = null;
    this.stdin = null;
    this.running = false;
    this.busy = false;
    this.interrupted = false;
    this.compacting = false;
    this.compactTurn = false;
    this.redirecting = false;
    // What a stopped turn used comes with the next result.
    this.openSince ??= this.turnStart;
    this.turnStart = null;
    this.streamMid = null;
    this.streamBlocks.clear();
    this.messageRequests.clear();
    this.lastAssistantMid = null;
    this.pending = [];
    this.clock.stop();
    this.judging.clear();
    this.finishRunningTools();
    this.bgTasks = [];
    this.wrapUpID = null;
    // Messages it had not read yet wait here again.
    this.queue = this.queue.map((q) => (q.handedOver ? { ...q, handedOver: false } : q));
    for (const q of this.side) if (!q.answer && !q.error) this.answerSide(q.id, null, 'Claude Code stopped before it answered.');
    for (const f of this.tempFiles) fs.rm(f, { force: true }, () => {});
    this.tempFiles = [];
  }

  // Position of an item; the one being updated is nearly always near the end.
  itemIndex(id, type) {
    // An old conversation asks this for every tool result, so its rows are looked up in a table.
    if (this.places) {
      const { map } = this.places;
      for (; this.places.upTo < this.items.length; this.places.upTo++) {
        const it = this.items[this.places.upTo];
        map.set(it.type + it.id, this.places.upTo);
      }
      const at = map.get(type + id);
      return at === undefined ? -1 : at;
    }
    for (let i = this.items.length - 1; i >= 0; i--) {
      const it = this.items[i];
      if (it && it.id === id && it.type === type) return i;
    }
    return -1;
  }

  // Items are always replaced, never edited in place: the window compares
  // references to find what changed.
  upsertItem(item) {
    const i = this.itemIndex(item.id, item.type);
    if (i >= 0) this.items[i] = { ...this.items[i], ...item };
    else this.items.push(item);
  }

  // Tools that were still running when a turn ended are no longer active; don't let them
  // linger in the Processes list (the chat keeps its own running state from `result`).
  finishRunningTools() {
    if (this.liveTools.size) {
      this.items = this.items.map((it) => (it.type === 'tool' && it.result == null && this.liveTools.has(it.id) ? { ...it, result: '' } : it));
    }
    this.liveTools.clear();
    this.movable.clear();
  }

  // Settings changed: restart on the same session so the next turn uses them.
  ensure(effort, provider) {
    const same = sameProvider(provider, this.startedProvider);
    if (this.running && this.incognito) {
      this.applyThinking();
      if (!same && !this.toldProvider) {
        this.toldProvider = true;
        this.note(
          `This incognito session stays on ${this.provider.name}, with the settings it started with. Start a new one to use the changed provider.`
        );
      }
      return;
    }
    const routed = switching.tierOf(this.modelChoice, provider);
    const wanted = switching.canUsePro(provider) ? this.agentTier || routed : 'main';
    if (
      this.running &&
      same &&
      effort === this.startedEffort &&
      this.modelTier === this.startedTier &&
      this.modelTier === wanted &&
      JSON.stringify(this.setup()) === this.startedSetup &&
      this.applyThinking()
    ) {
      return;
    }
    // A new start would end the sub-agents that are at work.
    if (this.running && same && this.isThinking && this.applyThinking()) return;
    // A restart the agent did not ask for goes back to where the conversation's choice starts.
    this.agentTier = null;
    this.modelTier = routed;
    this.stop();
    this.start(effort, provider, this.sessionID);
  }

  // MARK: Model

  // The model this conversation uses right now, or will start on with its next turn.
  shownTier(provider) {
    if (!this.running || !this.startedTier) return switching.tierOf(this.modelChoice, provider);
    return switching.canUsePro(provider) ? this.startedTier : 'main';
  }

  // The owner changed the choice: the next turn starts on the newly chosen model. An idle process is
  // left alone until then, so a side question or a background command is not cut off.
  setModelChoice(choice, provider) {
    if (!switching.asModelChoice(choice) || choice === this.modelChoice) return;
    this.modelChoice = choice;
    this.agentTier = null;
    if (this.onModelChoiceChange) this.onModelChoiceChange(choice);
    if (!this.running) this.modelTier = switching.tierOf(choice, provider);
    this.emitChange();
  }

  // The model the last message of the turn asked for. One that called a tool cannot switch.
  requestedModel() {
    const last = this.messageRequests.get(this.lastAssistantMid);
    return last && !last.tool ? last.tier : null;
  }

  // Goes on with the same conversation on the model the agent asked for, without the owner. False
  // when that could not be done.
  switchModel(tier, effort, provider) {
    if (this.incognito || !this.sessionID || (tier === 'pro' && !switching.canUsePro(provider))) return false;
    const before = this.modelTier;
    this.stop();
    this.agentTier = tier;
    this.modelTier = tier;
    this.start(effort, provider, this.sessionID);
    if (!this.running) {
      this.agentTier = null;
      this.modelTier = before;
      return false;
    }
    this.note(tier === 'pro' ? `Switched to ${switching.proName(provider)} for a hard step` : `Back to the main model (${switching.mainName(provider)})`);
    if (!this.write({ type: 'user', message: { role: 'user', content: switching.switchedMessage(provider, tier) } })) {
      this.note('Could not continue after switching models.');
      return false;
    }
    this.beginTurn();
    return true;
  }

  control(request) {
    return this.write({ type: 'control_request', request_id: uuid(), request });
  }

  // Changes the thinking depth without a restart, which would end background commands.
  applyThinking() {
    if (this.thinking === this.startedThinking) return true;
    if (!this.flags.effort) return false;
    if (!this.control({ subtype: 'apply_flag_settings', settings: { effortLevel: this.thinking } })) return false;
    this.startedThinking = this.thinking;
    return true;
  }

  // The owner picks the thinking depth, or leaves it to Backroom (null).
  fixThinking(value) {
    if (value === this.fixedThinking) return;
    this.fixedThinking = value;
    if (this.onThinkingChange) this.onThinkingChange(value);
    this.useDepth(value || models.USUAL);
    this.emitChange();
  }

  // For a conversation that is opened again.
  restoreThinking(value) {
    this.fixedThinking = value;
    this.thinking = value || this.thinking;
  }

  // Also while Claude works: it counts from the next step on.
  useDepth(value) {
    this.thinking = this.fixedThinking || value;
    if (this.running) this.applyThinking();
  }

  // MARK: Send

  // `stretch`: who the message comes from, for the limits. 'owner', or Backroom itself, which goes
  // on with the 'same' stretch of work or starts the 'next' one.
  // `depth`: how hard the work is, when that is known already.
  // Returns false when the message was not sent, so the caller can keep the text.
  send(text, attachments = [], effort, provider, { stretch = 'owner', depth = null } = {}) {
    // The old messages would land behind the new one.
    if (this.loading) return false;
    if (this.busy) {
      this.enqueue(text, attachments, { stretch, depth });
      return true;
    }
    this.interrupted = false;
    const trimmed = String(text || '').trim();
    const { content, images, files } = messageContent(trimmed, attachments);
    if (!trimmed && !images.length && !files.length) return false;
    if (stretch === 'owner' || depth) this.thinking = this.fixedThinking || depth || models.USUAL;
    this.ensure(effort, provider);
    if (!this.running) return false;
    const context = !trimmed.startsWith('/') && this.context ? this.context(trimmed) : null;
    const blocksOf = (c) => (Array.isArray(c) ? c : [{ type: 'text', text: c }]);
    const full = context ? [{ type: 'text', text: hint(context) }, ...blocksOf(content)] : content;
    if (!this.write({ type: 'user', message: { role: 'user', content: full } })) return false;
    this.noteReport(trimmed);
    // What a summary has to keep is not the owner's text.
    const shown = trimmed === COMPACT ? '/compact' : trimmed;
    if (!isInternal(trimmed)) this.items.push({ type: 'user', id: uuid(), text: shown, images, files });
    if (/^\/compact(\s|$)/.test(trimmed)) {
      this.compacting = true;
      this.compactTurn = true;
    } else {
      if (stretch !== 'same') this.resetStretch();
      if (stretch === 'owner') this.aloneSeconds = 0;
      this.ownerTurn += 1;
      if (stretch === 'owner' && !depth && !this.fixedThinking && this.judgeDepth) this.judge(trimmed, this.ownerTurn);
    }
    this.beginTurn();
    this.emitChange();
    return true;
  }

  // Asked while Claude already works on the message.
  async judge(text, turn) {
    const depth = await this.judgeDepth(text).catch(() => models.USUAL);
    if (this.ownerTurn !== turn || !this.busy || depth === models.USUAL) return;
    this.useDepth(depth);
    this.emitChange();
  }

  // For Backroom's own messages: an old conversation is read from disk first.
  async sendWhenLoaded(text, provider, stretch = 'owner', attachments = []) {
    while (this.loading && !this.destroyed) await sleep(100);
    if (!this.destroyed) this.send(text, attachments, this.effort, provider, { stretch });
  }

  beginTurn(selfStarted = false) {
    this.busy = true;
    this.turnSelfStarted = selfStarted;
    this.turnFirstItem = this.items.length;
    this.messageRequests.clear();
    this.lastAssistantMid = null;
    this.lastUsed = Date.now();
    this.turnStart = Date.now();
    this.clock.start();
    this.stepIDs = new Set();
    this.turnText = '';
    if (this.onTurnStart) this.onTurnStart();
    this.watchLimit();
  }

  // The last reply of the turn that just ended, without Backroom's own blocks. Never an earlier turn's,
  // and never an earlier message of the same turn.
  answerInTurn() {
    const last = this.items.slice(this.turnFirstItem).filter((i) => i.type === 'assistant').pop();
    return last ? blocks.visibleText(last.text).trim() : '';
  }

  // The plan in the last turn's text, handed out once.
  takePlan() {
    const parts = blocks.parsePlan(this.turnText);
    if (parts) this.turnText = '';
    return parts;
  }

  // The work handed out in the last turn, once.
  takeWork() {
    const work = blocks.parseWork(this.turnText);
    if (work) this.turnText = '';
    return work;
  }

  // The last turn had to stop because it got long. True once, so nobody answers it twice.
  takeLimit() {
    if (!['limit', 'wrappedUp'].includes(this.turnOutcome.kind)) return false;
    this.turnOutcome = { kind: 'finished' };
    return true;
  }

  // MARK: Limit

  resetStretch() {
    this.stretchSeconds = 0;
    this.stretchLines = 0;
    this.stretchAgents = 0;
    this.wrapUpAt = null;
    this.limitReason = null;
  }

  // Counts while an agent works. Time in which it waits for the owner does not count.
  watchLimit() {
    if (this.limitTimer || !this.workLimit) return;
    let last = Date.now();
    const tick = this.limitTick;
    this.limitTimer = setInterval(() => {
      if (!this.isThinking || this.destroyed) {
        clearInterval(this.limitTimer);
        this.limitTimer = null;
        return;
      }
      const now = Date.now();
      // A PC that was asleep did not work.
      if (!this.pending.length && !this.compactTurn) {
        const worked = Math.min(now - last, tick * 2) / 1000;
        this.stretchSeconds += worked;
        this.aloneSeconds += worked;
      }
      last = now;
      this.checkLimit(now);
    }, tick);
    if (this.limitTimer.unref) this.limitTimer.unref();
  }

  // Close to the limit Claude is asked to wrap up; if it is still at work past the limit, it is stopped.
  checkLimit(now) {
    if (!this.workLimit || this.compactTurn || this.pending.length) return;
    const limit = this.workLimit();
    const used = limit.used(this.stretchSeconds, this.stretchLines);
    if (this.wrapUpAt === null) {
      if (used < 0.8) return;
      this.wrapUpAt = now;
      if (!this.busy || !this.flags.replayMessages) return;
      const id = uuid();
      if (this.write({ type: 'user', uuid: id, message: { role: 'user', content: hint(limit.wrapUp) } })) {
        this.wrapUpID = id;
        this.appendNote('Time for a check: Claude was asked to finish its step');
      }
      return;
    }
    if (used < 1 || now - this.wrapUpAt < this.limitGrace) return;
    this.wrapUpAt = now;
    const reason = limit.reason(this.stretchSeconds, this.stretchLines);
    if (!this.limitReason) this.note('Stopped by Backroom: ' + reason);
    this.limitReason = reason;
    for (const t of this.bgTasks) if (t.role) this.stopProcess('bg-' + t.id);
    if (this.busy) this.interrupt();
    this.emitChange();
  }

  // MARK: Side chat

  // Asks about the conversation without adding to it, also while Claude works. The answer comes
  // from what is already in the conversation; it uses no tools.
  askSide(text, provider) {
    const question = String(text || '').trim();
    // A read-only Claude Code conversation has to be continued first.
    if (!question || !this.sessionID || this.imported) return;
    const history = this.side.filter((q) => q.answer).map((q) => ({ question: q.question, response: q.answer })).slice(-20);
    const id = uuid();
    this.side = [...this.side, { id, question, answer: null, error: null }];
    // A new process would know nothing of an incognito session.
    if (!this.running && !this.incognito) {
      this.agentTier = null;
      this.modelTier = switching.tierOf(this.modelChoice, provider);
      this.start(this.effort, provider, this.sessionID);
    }
    this.openSince ??= Date.now(); // counted in the next result
    const sent =
      this.running && this.write({ type: 'control_request', request_id: id, request: { subtype: 'side_question', question, history } });
    if (!sent) this.answerSide(id, null, 'Claude Code could not be started.');
    this.emitChange();
  }

  cancelSide(id) {
    this.write({ type: 'control_cancel_request', request_id: id });
    this.side = this.side.filter((q) => q.id !== id);
    this.emitChange();
  }

  clearSide() {
    this.side = this.side.filter((q) => !q.answer && !q.error);
    if (this.saveSide) this.saveSide(this.side);
    this.emitChange();
  }

  answerSide(id, answer, error) {
    this.side = this.side.map((q) => (q.id === id ? { ...q, answer: answer || null, error: answer ? null : error || 'No answer.' } : q));
    if (answer && this.saveSide) this.saveSide(this.side);
  }

  // MARK: Queue

  enqueue(text, attachments = [], { stretch = 'owner', depth = null } = {}) {
    const trimmed = String(text || '').trim();
    const atts = (attachments || []).filter((a) => a && (a.isImage || a.data || a.path));
    if (!trimmed && atts.length === 0) return;
    // handedOver: Claude Code has it and reads it after its current step. Otherwise it waits here
    // for the end of the turn.
    const q = { id: uuid(), text: trimmed, attachments: atts, queuedAt: Date.now(), handedOver: false, stretch, depth };
    // Claude Code reads a message between two steps of the same turn. Commands such as /compact
    // need a turn of their own, and what is behind one keeps its place.
    if (
      this.busy &&
      this.running &&
      this.flags.replayMessages &&
      !this.compacting &&
      !this.compactTurn &&
      !trimmed.startsWith('/') &&
      this.queue.every((x) => x.handedOver)
    ) {
      const { content } = messageContent(trimmed, atts);
      q.handedOver = this.write({ type: 'user', uuid: q.id, message: { role: 'user', content } });
    }
    this.queue.push(q);
    this.emitChange();
  }

  // Do not wait for the current step: a running command or sub-agent goes on in the background and
  // Claude reads the messages in the same turn; a reply being written is cut short.
  sendQueuedNow() {
    if (!this.busy || !this.queue.some((q) => q.handedOver)) {
      this.resumeQueue();
      return;
    }
    if (this.movable.size) this.moveToBackground();
    // It can be moved a few seconds after it started; a short one ends by itself.
    else if (!this.pending.length && [...this.liveTools.values()].some((t) => t.main && t.name === 'Bash')) this.moveWhenPossible = true;
    else {
      this.redirecting = true;
      this.control({ subtype: 'interrupt' });
    }
  }

  moveToBackground() {
    this.moveWhenPossible = false;
    this.control({ subtype: 'background_tasks' });
  }

  // Claude Code has read a message that was sent while it worked: it is part of the chat now.
  delivered(id) {
    if (id === this.wrapUpID) {
      this.wrapUpID = null;
      return;
    }
    const q = this.queue.find((x) => x.id === id);
    if (!q) return;
    this.queue = this.queue.filter((x) => x !== q);
    if (q.stretch !== 'same') this.resetStretch();
    if (q.stretch === 'owner') this.aloneSeconds = 0;
    if (q.depth) this.useDepth(q.depth);
    if (isInternal(q.text)) return;
    const { images, files } = messageContent(q.text, q.attachments);
    this.items.push({ type: 'user', id: uuid(), text: q.text, images, files });
  }

  takeBack(id) {
    this.control({ subtype: 'cancel_async_message', message_uuid: id });
  }

  removeQueued(id) {
    // Claude Code may be reading it right now; its answer ("cancelled") removes the row.
    if (this.queue.some((q) => q.id === id && q.handedOver)) this.takeBack(id);
    else this.unqueue((q) => q.id === id);
    this.emitChange();
  }

  clearQueue() {
    for (const q of this.queue) if (q.handedOver) this.takeBack(q.id);
    this.unqueue((q) => !q.handedOver);
    this.emitChange();
  }

  // Takes messages out that Claude never read.
  unqueue(which) {
    const gone = this.queue.filter(which);
    this.queue = this.queue.filter((q) => !gone.includes(q));
    if (this.onUnqueued) for (const q of gone) this.onUnqueued(q.text);
  }

  // Send the next queued message now (used after a turn that paused the queue: Stop or an
  // error). While a turn is running the queue waits for its result.
  resumeQueue() {
    return this.drainQueue();
  }

  drainQueue() {
    if (this.destroyed || this.busy || !this.queue.length || this.pending.length) return false;
    // What Claude Code already has goes first, and it starts that turn itself.
    if (this.queue.some((q) => q.handedOver)) return false;
    const cfg = this.sendConfig ? this.sendConfig() : { effort: this.startedEffort, provider: this.startedProvider };
    if (!cfg || !cfg.provider || !cfg.effort) return false;
    const next = this.queue.shift();
    this.send(next.text, next.attachments || [], cfg.effort, cfg.provider, { stretch: next.stretch, depth: next.depth });
    if (!this.busy) {
      // The process could not be started; keep the message queued.
      this.queue.unshift(next);
      this.emitChange();
      return false;
    }
    return true;
  }

  // Changing when it stops needs a new process, which an incognito session cannot have.
  get stopsFixed() {
    return !!this.incognito && this.running;
  }

  // When this conversation hands back to the owner (the store saves it and sets the default for
  // new conversations).
  setEffort(raw) {
    if (!models.EFFORT_ORDER.includes(raw) || this.effort === raw || this.stopsFixed) return;
    this.effort = raw;
    if (this.onEffortChange) this.onEffortChange(raw);
    this.emitChange();
  }

  setMode(rawMode) {
    this.mode = models.getPermissionMode(rawMode).raw;
    if (this.running) {
      const m = models.getPermissionMode(this.mode);
      this.control({ subtype: 'set_permission_mode', mode: m.cliMode });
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
    this.send(COMPACT, [], effortRaw, provider);
  }

  interrupt() {
    if (!this.busy) return;
    this.interrupted = true;
    this.control({ subtype: 'interrupt' });
  }

  // Stop one entry from the Processes panel: a background shell through the CLI's
  // stop_task control request (the CLI answers with a task-notification), or the running
  // tool of the current turn through interrupt (same as the Stop button).
  stopProcess(procId) {
    const key = String(procId || '');
    if (!key) return false;
    if (key.startsWith('bg-')) {
      return this.control({ subtype: 'stop_task', task_id: key.slice(3) });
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
      const file = editedFile(req.toolName, req.input);
      if (file) this.allowedEdits.add(file);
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
    this.answered(req);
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
    this.answered(req);
    this.answersGiven.push(...Object.values(answers || {}).map(String));
    const summary = Object.keys(answers || {})
      .map((k) => `${k} → ${answers[k]}`)
      .join('; ');
    this.items.push({ type: 'note', id: uuid(), text: 'Answered: ' + prefixChars(summary, 160) });
    this.emitChange();
  }

  // The owner has decided. From here on Claude is the one to be waited for.
  answered(req) {
    this.pending = this.pending.filter((p) => p.id !== req.id);
    this.aloneSeconds = 0;
    this.lastEvent = Date.now();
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
    this.answered(req);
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
    // Only the new text can hold a line end; a long line (an image) arrives in many chunks.
    const text = typeof chunk === 'string' ? chunk : this.decoder.write(chunk);
    let start = 0;
    let idx;
    let any = false;
    while ((idx = text.indexOf('\n', start)) >= 0) {
      const line = this.buffer + text.slice(start, idx);
      this.buffer = '';
      start = idx + 1;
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
    this.buffer += text.slice(start);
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
        const existing = this.items[this.itemIndex(mid, 'assistant')];
        const base = existing ? existing.text || '' : '';
        if (!existing) this.items.push({ type: 'assistant', id: mid, text: '' });
        this.streamBlocks.set(idx, { mid, kind: 'text', base, text: '', startedAt: Date.now(), finalized: false });
      } else if (cb.type === 'thinking') {
        const existing = this.items[this.itemIndex(mid, 'thinking')];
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
      const i = this.itemIndex(b.mid, type);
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
      const idx = this.itemIndex(b.mid, type);
      if (idx < 0) continue;
      const text = b.base + b.text;
      this.items[idx] = { ...this.items[idx], text: b.kind === 'text' ? switching.withoutMarks(text) : text };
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
        case 'control_response': {
          const r = o.response;
          if (r && r.request_id) this.answerSide(r.request_id, r.response && r.response.response, r.error);
          break;
        }
        case 'command_lifecycle': {
          if (o.state === 'cancelled') this.unqueue((q) => q.id === o.command_uuid);
          break;
        }
        case 'system': {
          // A turn Claude Code starts itself: a message it still had, or background work that ended.
          // Only a handed-over message is the owner's; otherwise it is a background turn.
          if (o.subtype === 'init' && !this.busy && !this.replaying) this.beginTurn(!this.queue.some((q) => q.handedOver));
          this.taskEvent(o.subtype, o);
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
          if (!isSub && !this.replaying) {
            const entry = this.messageRequests.get(mid) || { tier: null, tool: false };
            entry.tool = entry.tool || msg.content.some((b) => b && b.type === 'tool_use');
            entry.tier = switching.requestIn(msg.content.map((b) => (b && b.type === 'text' ? b.text : '')).join('')) || entry.tier;
            this.messageRequests.set(mid, entry);
            this.lastAssistantMid = mid;
          }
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
              const secs = this.replaying ? 0 : Math.max(1, (now - (sb ? sb.startedAt : prevLast)) / 1000);
              const old = this.items[this.itemIndex(mid, 'thinking')];
              const base = sb ? sb.base : old ? old.text + '\n\n' : '';
              this.upsertItem({ type: 'thinking', id: mid, text: base + t, seconds: (old ? old.seconds : 0) + secs });
            } else if (block.type === 'text') {
              // Model marks are instructions for Backroom, not chat text.
              const t = switching.withoutMarks(block.text);
              if (!t || isSub) continue;
              if (!this.replaying) this.turnText += t + '\n';
              const sb = this.takeStreamBlock(mid, 'text');
              const old = this.items[this.itemIndex(mid, 'assistant')];
              const base = sb ? sb.base : old ? old.text : '';
              this.upsertItem({ type: 'assistant', id: mid, text: base + t });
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
                startedAt: this.replaying ? null : now,
              });
              if (!this.replaying) this.toolStarted(tid, raw, input, meta, isSub, now);
            }
          }
          break;
        }
        case 'user': {
          const msg = o.message;
          if (!msg || typeof msg !== 'object') return;
          if (o.isReplay === true) {
            this.delivered(o.uuid);
            return;
          }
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
            if (this.incognito) this.incognito.noteOutput(text);
            const idx = this.itemIndex(tid, 'tool');
            if (idx >= 0) {
              this.items[idx] = { ...this.items[idx], result: prefixChars(text, 4000), isError: isErr };
              if (!this.replaying) {
                this.trackBackgroundResult(this.items[idx], text, now);
                this.liveTools.delete(tid);
              }
            }
          }
          break;
        }
        case 'control_request': {
          const rid = o.request_id;
          const req = o.request;
          if (!this.running || typeof rid !== 'string' || !req || req.subtype !== 'can_use_tool') return;
          const name = typeof req.tool_name === 'string' ? req.tool_name : 'tool';
          const input = req.input !== undefined && req.input !== null ? req.input : {};
          const detail = ClaudeSession.approvalDetail(name, input);
          const request = {
            id: rid,
            toolName: name,
            detail,
            input,
            suggestions: Array.isArray(req.permission_suggestions) ? req.permission_suggestions : [],
            reason: '',
          };
          const ask = () => {
            this.pending = [...this.pending, request];
            this.attention('ask');
          };
          // Not a permission check: the owner must pick an answer, in every mode.
          if (name === 'AskUserQuestion') {
            ask();
            return;
          }
          const auto = this.mode === models.PERMISSION_MODES.auto.raw;
          const file = editedFile(name, input);
          const why = auto && file && !this.allowedEdits.has(file) && this.editGate ? this.editGate(file) : null;
          if (why) {
            request.reason = why;
            ask();
            return;
          }
          if (auto) {
            const dict = input && typeof input === 'object' ? input : {};
            const projPath = this.project.path;
            const prov = this.provider || this.startedProvider || providers.deepSeek();
            this.judging.add(rid);
            providers
              .autoJudge(
                {
                  tool: name,
                  input: dict,
                  project: projPath,
                  provider: prov,
                  paths: this.paths,
                  keyStore: this.keyStore,
                  task: this.task,
                  allowedFile: this.allowedFile,
                  given: this.items.flatMap((i) => (i.type === 'user' ? i.files || [] : [])),
                },
                { fetchImpl: this.fetchImpl, turnLog: this.turnLog }
              )
              .catch(() => ({ allow: false, reason: 'safety check unavailable' }))
              .then((v) => {
                // Stopped, cancelled or restarted while the check ran: nobody waits for it now.
                if (!this.judging.delete(rid) || this.destroyed) return;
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
                  ask();
                }
                this.emitChange();
              });
            return;
          }
          ask();
          break;
        }
        case 'control_cancel_request': {
          // Claude Code no longer needs the answer (the turn was stopped).
          this.judging.delete(o.request_id);
          this.pending = this.pending.filter((p) => p.id !== o.request_id);
          break;
        }
        case 'result': {
          this.busy = false;
          this.lastUsed = Date.now();
          this.streamMid = null;
          this.streamBlocks.clear();
          const wasInterrupted = this.interrupted;
          this.interrupted = false;
          const redirected = this.redirecting;
          this.redirecting = false;
          this.moveWhenPossible = false;
          const wasCompacting = this.compacting || this.compactTurn;
          this.compacting = false;
          this.compactTurn = false;
          this.markAnswer();
          const requested = this.requestedModel();
          this.finishRunningTools();
          if (!wasCompacting && this.stepIDs.size > 0) {
            this.stepsPerTurn = this.stepsPerTurn * 0.6 + this.stepIDs.size * 0.4;
          }
          const began = this.turnStart;
          if (this.turnStart != null) {
            this.activeSeconds += (now - this.turnStart) / 1000;
            this.turnStart = null;
          }
          // Not read before the turn ended: it would start a turn of its own.
          if (this.wrapUpID) {
            this.takeBack(this.wrapUpID);
            this.wrapUpID = null;
          }
          if (!wasCompacting) {
            if (this.limitReason) this.turnOutcome = { kind: 'limit', reason: this.limitReason };
            else if (wasInterrupted) this.turnOutcome = { kind: 'stopped' };
            else if (o.is_error === true && !redirected) this.turnOutcome = { kind: 'failed' };
            // Asked to wrap up: it ended by itself, but only because of that.
            else this.turnOutcome = { kind: this.wrapUpAt === null ? 'finished' : 'wrappedUp' };
          }
          const completed = !wasCompacting && !redirected && o.is_error !== true && this.turnOutcome.kind === 'finished';
          if (this.onTurnEnd) this.onTurnEnd({ completed, selfStarted: this.turnSelfStarted, answer: completed ? this.answerInTurn() : '' });
          this.attention('done');
          if (o.modelUsage && typeof o.modelUsage === 'object') {
            this.addCost(o, began);
            let w = 0;
            for (const u of Object.values(o.modelUsage)) {
              const cw = Number(u && u.contextWindow) || 0;
              if (cw > w) w = cw;
            }
            if (w > 0) this.contextWindow = w;
          } else if (!this.busy) this.clock.stop();
          let paused = false;
          let compactScheduled = false;
          let switched = false;
          // Only where nothing would be cut off, and to Pro only where the owner chose it.
          const maySwitch = () =>
            !wasCompacting && !this.pending.length && !this.bgTasks.length && this.role !== 'triage' && !this.incognito && !!this.startedEffort &&
            !!this.startedProvider && !!requested && requested !== this.modelTier && (requested === 'main' || this.modelChoice === 'pro');
          if (wasInterrupted) {
            // Interrupted on purpose (Stop); a queued message waits instead of running
            // straight away. Approvals of the stopped turn are void and would block the queue.
            this.pending = [];
            this.judging.clear();
            paused = true;
          } else if (redirected) {
            // Cut short for a message, which starts the next turn.
          } else if (o.is_error === true) {
            const r = o.result;
            this.items.push({
              type: 'note',
              id: uuid(),
              text: 'Error: ' + (r ? String(r) : (Array.isArray(o.errors) && o.errors.filter(Boolean).join('\n')) || 'unknown'),
            });
            paused = true;
          } else if (maySwitch() && this.switchModel(requested, this.startedEffort, this.startedProvider)) {
            switched = true;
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
              const effort = this.startedEffort;
              const prov = this.startedProvider;
              compactScheduled = true;
              setTimeout(() => {
                // The next part, or a message, may have started in the meantime.
                if (this.destroyed || this.busy) return;
                this.note(`Auto-compacting: ${Math.floor(this.contextUsed / 1000)}K over the ${Math.floor(limit / 1000)}K limit`);
                this.compact(effort, prov);
              }, 0);
            }
          }
          if (!paused && !compactScheduled && !switched && this.queue.length) this.drainQueue();
          break;
        }
        default:
          break;
      }
    } finally {
      // lastEvent already advanced
    }
  }

  // Charges what is new in a `result` (see usagemeter.js).
  // `began`: when its turn started.
  addCost(result, began) {
    const provider = this.provider;
    if (!provider) return;
    const fresh = this.meter.charge(result, () =>
      savedTotal(this.sessionID && this.sessionIndex.transcript(this.sessionID, this.project.path))
    );
    for (const use of Object.values(fresh)) {
      this.tokensIn += Number(use.inputTokens) || 0;
      this.tokensCached += Number(use.cacheReadInputTokens) || 0;
      this.tokensOut += Number(use.outputTokens) || 0;
    }
    const start = Math.min(this.openSince ?? Infinity, began ?? Infinity, Date.now());
    // A sub-agent that goes on in the background is counted in the next result.
    const goesOn = this.bgTasks.some((t) => t.role);
    this.openSince = goesOn ? Date.now() : null;
    const source = { kind: this.incognito ? 'incognito' : 'turn', start, project: this.project.id, worked: this.clock.take(goesOn || this.busy) };
    if (!this.incognito) source.session = this.sessionID;
    this.costCNY += providers.charge(provider, fresh, source, { turnLog: this.turnLog });
  }

  // MARK: Processes

  toolStarted(id, name, input, meta, isSub, now) {
    this.stretchLines += meta.added + meta.removed;
    const isAgent = !isSub && (name === 'Agent' || name === 'Task');
    this.liveTools.set(id, {
      name,
      main: !isSub,
      startedAt: now,
      agent: isAgent ? input.subagent_type || 'general-purpose' : null,
      background: name === 'Bash' && input.run_in_background === true,
    });
    if (!isAgent) return;
    this.stretchAgents += 1;
    const limit = this.workLimit ? this.workLimit() : null;
    if (limit && this.stretchAgents > limit.agents) {
      this.extraAgents.add(id);
      this.note(`Stopped a sub-agent: at most ${limit.agents} per part`);
    }
  }

  trackBackgroundResult(item, text, now) {
    const live = this.liveTools.get(item.id) || {};
    const task = (id, outputPath) => ({
      id,
      summary: (item.meta && item.meta.label) || item.summary || item.name,
      outputPath,
      startedAt: live.startedAt || now,
      status: 'running',
      role: null, // name of the sub-agent; null = a command
      toolID: item.id,
      detail: '',
      request: (item.meta && item.meta.detail) || '',
      steps: [],
    });
    const m = text.match(
      /(?:Command running in background with ID:|moved to the background \(ID:|manually backgrounded by user with ID:)\s*([A-Za-z0-9_-]+)/
    );
    if (m) {
      const out =
        text.match(/Output is (?:being )?written to:\s*([^\n]+?)(?:\.\s*(?:You will be notified|$))/) ||
        text.match(/Output is (?:being )?written to:\s*([^\n]+?)\.?(?:\n|$)/);
      const outputPath = out ? out[1].trim() : '';
      if (this.bgTasks.some((t) => t.id === m[1])) this.updateBackground(m[1], { outputPath });
      // Without a row although Claude Code reports them itself: it has ended already.
      else if (!this.reportsTasks) this.bgTasks.push(task(m[1], outputPath));
      return;
    }
    // A background shell whose start text uses other wording: keep tracking it under the tool call
    // id so it still shows in Running and can be stopped.
    if (!this.reportsTasks && live.background && !item.isError && !this.bgTasks.some((t) => t.id === item.id)) {
      this.bgTasks.push(task(item.id, ''));
    }
  }

  updateBackground(id, change) {
    this.bgTasks = this.bgTasks.map((t) => (t.id === id ? { ...t, ...change } : t));
  }

  // Claude Code's own reports about sub-agents and commands. Sub-agents run in the background by
  // default: their tool call returns at once, long before the work is done.
  taskEvent(kind, o) {
    if (this.replaying) return;
    const id = String(o.task_id || '');
    const wasThinking = this.isThinking;
    const known = this.bgTasks.find((t) => t.id === id);
    if (kind === 'background_tasks_changed') {
      this.reportsTasks = true;
      this.bgTasks = (Array.isArray(o.tasks) ? o.tasks : [])
        .filter((t) => t && t.task_id)
        .map((t) => {
          const type = String(t.task_type || '');
          const role = t.subagent_type || (type !== 'local_bash' && type.includes('agent') ? 'general-purpose' : null);
          return (
            this.bgTasks.find((x) => x.id === t.task_id) || {
              id: t.task_id,
              summary: t.description || '',
              outputPath: '',
              startedAt: Number(t.start_time) || Date.now(),
              status: 'running',
              role,
              toolID: '',
              detail: '',
              request: '',
              steps: [],
            }
          );
        });
    } else if (kind === 'task_started') {
      // A sub-agent's own commands belong to its row.
      if (o.owned_by_subagent === true) return;
      const tool = String(o.tool_use_id || '');
      if (this.extraAgents.delete(tool)) this.stopProcess('bg-' + id);
      if (o.is_backgrounded === false) {
        this.movable.add(id);
        if (this.moveWhenPossible) this.moveToBackground();
      }
      if (known) {
        const item = this.items[this.itemIndex(tool, 'tool')];
        this.updateBackground(id, { toolID: tool, request: o.prompt || (item && item.meta && item.meta.detail) || '' });
      }
    } else if (kind === 'task_progress') {
      if (!known || typeof o.description !== 'string') return;
      const steps = known.steps[known.steps.length - 1] === o.description ? known.steps : [...known.steps, o.description].slice(-50);
      this.updateBackground(id, { detail: o.description, steps });
    } else if (kind === 'task_updated') {
      if (o.patch && o.patch.is_backgrounded === true) this.movable.delete(id);
    } else if (kind === 'task_notification') {
      this.movable.delete(id);
      this.bgTasks = this.bgTasks.filter((t) => t.id !== id);
    } else return;
    // Claude Code usually answers with a turn of its own; without one nobody else would notice.
    if (wasThinking && !this.isThinking) {
      setTimeout(() => {
        if (!this.destroyed && !this.isThinking && this.onIdle) this.onIdle();
      }, this.idleDelay);
    }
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
      if (status !== 'running') this.bgTasks.splice(i, 1);
    }
  }

  // What is running right now in this conversation: live tools, sub-agents and background shells.
  processes() {
    const out = [];
    const shown = new Set(this.bgTasks.map((t) => t.toolID));
    for (const [id, live] of this.liveTools) {
      const it = live.main && !shown.has(id) ? this.items[this.itemIndex(id, 'tool')] : null;
      if (!it || it.result != null) continue;
      const m = it.meta || {};
      const summary = m.label || it.summary || '';
      out.push({ id, kind: 'tool', name: it.name, summary, startedAt: live.startedAt, outputPath: '', detail: '', request: m.detail || '', steps: [] });
    }
    for (const t of this.bgTasks) {
      const { summary, startedAt, outputPath, detail, request, steps } = t;
      const name = t.role ? roleLabel(t.role) : 'Bash';
      out.push({ id: 'bg-' + t.id, kind: 'background', name, summary, startedAt, outputPath, taskId: t.id, detail, request, steps });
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
      stopsFixed: this.stopsFixed,
      stretchSeconds: this.stretchSeconds,
      stretchLines: this.stretchLines,
      thinking: this.thinking,
      fixedThinking: this.fixedThinking,
      modelChoice: this.modelChoice,
      tier: this.startedTier && this.running ? this.startedTier : null,
      about: this.about,
      imported: this.imported,
      isThinking: this.isThinking,
      incognito: !!this.incognito,
      side: this.side,
      autoCompactLimit: this.autoCompactLimit(),
      stepsPerTurn: this.stepsPerTurn,
      draft: this.draft,
      queue: this.queue.map((q) => ({
        id: q.id,
        text: q.text,
        attachments: (q.attachments || []).map((a) => ({ name: a.name || '', isImage: !!a.isImage })),
        queuedAt: q.queuedAt,
        handedOver: q.handedOver,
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

  // Everything the owner says yes to. Only something enormous is cut, and then that is said first.
  static approvalDetail(name, input, limit = 50000) {
    const d = input && typeof input === 'object' ? input : {};
    if (name === 'ExitPlanMode' && typeof d.plan === 'string') return d.plan;
    const isText = (key) => typeof d[key] === 'string';
    const everywhere = '(everywhere in the file)';
    const marked = (text, sign) => `${sign} ${text.replace(/\n/g, `\n${sign} `)}`;
    const change = (c) => [
      ...(typeof c.old_string === 'string' ? [marked(c.old_string, '-')] : []),
      ...(typeof c.new_string === 'string' ? [marked(c.new_string, '+')] : []),
      ...(c.replace_all === true ? [everywhere] : []),
    ];
    const edits = Array.isArray(d.edits) && d.edits.every((e) => e && typeof e === 'object') ? d.edits : null;
    const lines = [
      ...(isText('command') ? ['$ ' + d.command] : []),
      ...['description', 'file_path', 'notebook_path'].filter(isText).map((k) => d[k]),
      ...change(d),
      ...(edits || []).flatMap(change),
      ...['content', 'new_source'].filter(isText).map((k) => d[k]),
    ];
    // Whatever else belongs to it, such as the cell of a notebook or a command in the background.
    const texts = ['command', 'description', 'file_path', 'notebook_path', 'old_string', 'new_string', 'content', 'new_source'];
    const isShown = (k) => (texts.includes(k) ? isText(k) : k === 'edits' ? !!edits : k === 'replace_all' && typeof d[k] === 'boolean');
    const rest = Object.fromEntries(Object.entries(d).filter(([k]) => !isShown(k)));
    if (Object.keys(rest).length) lines.push(JSON.stringify(rest, null, 2));
    const text = lines.join('\n');
    return text.length > limit ? `NOT SHOWN IN FULL: the first ${limit} of ${text.length} characters.\n\n${text.slice(0, limit)}` : text;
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

module.exports = { ClaudeSession, sameProvider };
