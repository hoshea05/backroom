'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const { createPaths } = require('../src/paths');
const { Prefs } = require('../src/prefs');
const providers = require('../src/providers');
const models = require('../src/models');
const sessions = require('../src/sessions');
const { UsageLog } = require('../src/usage');
const { ClaudeSession } = require('../src/session');

const FAKE = path.join(__dirname, 'fixtures', 'fake-claude.js');

function testProvider() {
  const p = providers.deepSeek();
  return {
    ...p,
    keychainService: '',
    offPeakHalfPrice: false,
    mainModel: 'deepseek-flash[1m]',
    proModel: 'deepseek-v4-pro',
    fastModel: 'deepseek-flash',
  };
}

function setup(t, overrides = {}) {
  const created = [];
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-sess-'));
  const configDir = path.join(home, '.claude-ds');
  fs.mkdirSync(configDir, { recursive: true });
  const projectDir = path.join(home, 'proj');
  fs.mkdirSync(projectDir, { recursive: true });
  const paths = createPaths({ home, configDir });
  const prefs = new Prefs(path.join(home, 'prefs.json'), overrides.prefs || {});
  const keyStore = new providers.KeyStore(configDir);
  const sessionIndex = sessions.createSessionIndex(paths);
  const usageLog = new UsageLog(configDir);
  const project = { id: 'P1', name: 'proj', path: projectDir };
  const deps = { claudePath: FAKE, fetchImpl: overrides.fetchImpl };
  const ctx = { home, configDir, projectDir, paths, prefs, keyStore, sessionIndex, usageLog, project, deps, created };
  if (t && t.after) t.after(() => { for (const x of created) { try { x.stop(); } catch {} } });
  return ctx;
}

function makeSession(ctx, opts = {}) {
  const s = new ClaudeSession({
    project: ctx.project,
    resume: opts.resume || null,
    background: !!opts.background,
    paths: ctx.paths,
    prefs: ctx.prefs,
    keyStore: ctx.keyStore,
    sessionIndex: ctx.sessionIndex,
    usageLog: ctx.usageLog,
    deps: { ...ctx.deps, ...(opts.deps || {}) },
  });
  ctx.created.push(s);
  return s;
}

function systemPrompt(args) {
  const inline = args.indexOf('--append-system-prompt');
  if (inline >= 0) return args[inline + 1];
  const file = args.indexOf('--append-system-prompt-file');
  if (file >= 0) return fs.readFileSync(args[file + 1], 'utf8');
  return '';
}

async function waitFor(cond, timeout = 8000, label = 'condition') {
  const start = Date.now();
  while (Date.now() - start < timeout) {
    if (cond()) return;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error('timeout waiting for ' + label);
}

test('send: replies, session id, cost and usage log', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'default';
  s.send('hello there', [], 'natural', testProvider());
  assert.equal(s.busy, true);
  assert.equal(s.items[0].type, 'user');
  assert.equal(s.items[0].text, 'hello there');
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'assistant' && i.text === 'Done.'), 8000, 'turn end');
  assert.equal(s.sessionID, '11111111-2222-3333-4444-555555555555');
  assert.ok(s.items.some((i) => i.type === 'assistant' && i.text === 'Working on: hello there'));
  const think = s.items.find((i) => i.type === 'thinking');
  assert.ok(think);
  assert.equal(think.text, 'Let me think about this.');
  assert.ok(think.seconds >= 0);
  assert.ok(Math.abs(s.costCNY - 6.08) < 1e-6, 'cost ' + s.costCNY);
  assert.equal(s.tokensIn, 1e6);
  assert.equal(s.tokensCached, 2e6);
  assert.equal(s.tokensOut, 5e5);
  assert.equal(s.contextUsed, 1500);
  assert.equal(s.contextWindow, 1000000);
  assert.ok(s.activeSeconds >= 0);
  assert.ok(s.outputs.length === 0);
  // Usage log recorded today's spend.
  const log = JSON.parse(fs.readFileSync(path.join(ctx.configDir, 'backroom-usage.json'), 'utf8'));
  const total = Object.values(log).reduce((a, b) => a + b, 0);
  assert.ok(Math.abs(total - 6.08) < 1e-6);
  // Prefs learned slash commands from init event.
  assert.ok(ctx.prefs.get('slashCommands').includes('review'));
  s.stop();
});

test('plan permission: approval bar and tool result', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'plan';
  s.send('please USE_TOOL now', [], 'natural', testProvider());
  await waitFor(() => s.pending.length === 1, 8000, 'pending request');
  const req = s.pending[0];
  assert.equal(req.toolName, 'Bash');
  assert.equal(req.detail, '$ echo hi\ndescription: run echo'.replace('description: ', ''));
  const tool = s.items.find((i) => i.type === 'tool');
  assert.ok(tool);
  assert.equal(tool.result, null);
  assert.equal(tool.meta.kind, 'run');
  assert.equal(tool.meta.label, 'run echo');
  s.answer(req, true);
  assert.equal(s.pending.length, 0);
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'tool' && i.result === 'hi\n'), 8000, 'tool result');
  assert.ok(s.items.some((i) => i.type === 'note' && i.text === 'Allowed: Bash'));
  assert.ok(s.items.some((i) => i.type === 'assistant' && i.text === 'Command ran.'));
  s.stop();
});

test('deny permission; allowing an edit with always keeps the mode', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'plan';
  const modeChanges = [];
  s.onModeChange = (m) => modeChanges.push(m);
  s.send('USE_TOOL', [], 'natural', testProvider());
  await waitFor(() => s.pending.length === 1, 8000, 'pending');
  const editReq = { id: 'plan-edit', toolName: 'Edit', detail: '', input: { file_path: ctx.projectDir + '/a' }, suggestions: [{ type: 'setMode', mode: 'acceptEdits' }] };
  s.pending.push(editReq);
  s.answer(editReq, true, true);
  assert.equal(s.mode, 'plan');
  assert.deepEqual(modeChanges, []);
  await waitFor(() => s.pending.length === 1 && s.pending[0].toolName === 'Bash', 8000, 'bash pending');
  s.answer(s.pending[0], false);
  await waitFor(() => !s.busy, 8000, 'end');
  assert.ok(s.items.some((i) => i.type === 'note' && i.text === 'Denied: Bash'));
  assert.ok(s.items.some((i) => i.type === 'tool' && i.isError === true));
  s.stop();
});

test('auto mode lets the fast model judge risky tools', async (t) => {
  const calls = [];
  const fetchImpl = async (url, opts) => {
    calls.push(JSON.parse(opts.body));
    return { status: 200, json: async () => ({ content: [{ text: '{"decision":"allow","reason":"local echo"}' }] }) };
  };
  const ctx = setup(t, { fetchImpl });
  const s = makeSession(ctx);
  s.mode = 'backroom-auto';
  s.send('USE_TOOL', [], 'natural', testProvider());
  await waitFor(() => s.items.some((i) => i.type === 'note' && i.text.startsWith('Auto-allowed Bash')), 8000, 'auto allow');
  await waitFor(() => !s.busy, 8000, 'end');
  assert.equal(s.pending.length, 0);
  assert.equal(calls.length, 1);
  assert.ok(calls[0].system.includes('safety gate'));
  s.stop();
});

test('auto mode asks when the judge says no or fails', async (t) => {
  const fetchImpl = async () => ({ status: 200, json: async () => ({ content: [{ text: '{"decision":"ask","reason":"runs echo"}' }] }) });
  const ctx = setup(t, { fetchImpl });
  const s = makeSession(ctx);
  s.send('USE_TOOL', [], 'natural', testProvider());
  await waitFor(() => s.pending.length === 1, 8000, 'pending');
  assert.equal(s.pending[0].reason, 'runs echo');
  s.answer(s.pending[0], true);
  await waitFor(() => !s.busy, 8000, 'end');
  s.stop();
});

test('AskUserQuestion: answer and skip', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'bypassPermissions';
  s.send('ASK_QUESTION', [], 'natural', testProvider());
  await waitFor(() => s.pending.length === 1, 8000, 'question pending');
  const req = s.pending[0];
  assert.equal(req.toolName, 'AskUserQuestion');
  s.answerQuestion(req, { 'Which direction?': 'Alpha' });
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'assistant' && i.text.includes('Alpha')), 8000, 'answered');
  assert.ok(s.items.some((i) => i.type === 'note' && i.text.startsWith('Answered: Which direction?')));
  s.send('ASK_QUESTION', [], 'natural', testProvider());
  await waitFor(() => s.pending.length === 1 && s.pending[0].toolName === 'AskUserQuestion', 8000, 'question 2');
  s.skipQuestion(s.pending[0]);
  await waitFor(() => !s.busy, 8000, 'skip end');
  assert.ok(s.items.some((i) => i.type === 'note' && i.text === 'Skipped: AskUserQuestion'));
  s.stop();
});

test('compact command and error results', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'default';
  s.send('/compact', [], 'natural', testProvider());
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'note' && i.text.startsWith('Compacted:')), 8000, 'compact');
  assert.equal(s.contextUsed, 20000);
  assert.ok(s.items.some((i) => i.text === 'Compacted: 120,000 → 20,000 tokens'));
  s.send('ERROR_RESULT', [], 'natural', testProvider());
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'note' && i.text === 'Error: boom happened'), 8000, 'error note');
  s.send('ERROR_LIST', [], 'natural', testProvider());
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'note' && i.text === 'Error: settings not loaded'), 8000, 'error from the list');
  s.stop();
});

test('images and file attachments are sent by path / inline', async (t) => {
  const ctx = setup(t);
  const argsFile = path.join(ctx.home, 'args.jsonl');
  process.env.FAKE_ARGS_FILE = argsFile;
  try {
    const s = makeSession(ctx);
    s.mode = 'default';
    const images = [
      { name: 'pic.png', isImage: true, mediaType: 'image/png', data: 'aGVsbG8=' },
      { name: 'notes.txt', isImage: false, path: path.join(ctx.projectDir, 'notes.txt') },
    ];
    s.send('look at these', images, 'natural', testProvider());
    await waitFor(() => !s.busy && s.items.some((i) => i.type === 'assistant' && i.text === 'Done.'), 8000, 'reply');
    const user = s.items[0];
    assert.equal(user.images.length, 1);
    assert.equal(user.images[0].mediaType, 'image/png');
    assert.equal(user.files.length, 1);
    const recorded = fs.readFileSync(argsFile, 'utf8').trim().split('\n').map((l) => JSON.parse(l))[0];
    assert.equal(recorded.envKey, 'local'); // keyless providers still get a credential value
    assert.ok(recorded.text.includes('Attached files'));
    assert.ok(recorded.text.includes('notes.txt'));
    assert.ok(recorded.args.includes('--input-format'));
    assert.ok(recorded.args.includes('--include-partial-messages'));
    assert.equal(fs.realpathSync(recorded.cwd), fs.realpathSync(ctx.projectDir));
    const settingsIdx = recorded.args.indexOf('--settings');
    const settings = JSON.parse(recorded.args[settingsIdx + 1]);
    assert.equal(settings.env.ANTHROPIC_MODEL, 'deepseek-flash[1m]');
    assert.ok(systemPrompt(recorded.args).includes('HOW YOU WORK'));
    s.stop();
  } finally {
    delete process.env.FAKE_ARGS_FILE;
  }
});

test('replay: saved conversation shows user, thinking, assistant, tools and notes', async (t) => {
  const ctx = setup(t);
  const dir = ctx.sessionIndex.folderFor(ctx.projectDir);
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'sess-1.jsonl');
  const events = [
    { type: 'user', message: { content: 'make a file' } },
    { type: 'assistant', message: { id: 'm1', content: [{ type: 'thinking', thinking: 'Plan it' }, { type: 'text', text: 'Writing file.' }] } },
    { type: 'assistant', message: { id: 'm2', content: [{ type: 'tool_use', id: 'tu1', name: 'Write', input: { file_path: path.join(ctx.projectDir, 'a.txt'), content: 'hi' } }] } },
    { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'tu1', content: 'ok', is_error: false }] } },
    { type: 'assistant', parent_tool_use_id: 'tu1', message: { id: 'ms', content: [{ type: 'text', text: 'hidden sub' }, { type: 'tool_use', id: 'ts1', name: 'Read', input: { file_path: '/x/y' } }] } },
    { type: 'assistant', message: { id: 'm3', content: [{ type: 'text', text: 'All done.' }] } },
  ];
  fs.writeFileSync(file, events.map((e) => JSON.stringify(e)).join('\n'));
  const s = makeSession(ctx, { resume: { id: 'sess-1', title: 't', date: Date.now(), file } });
  assert.equal(s.sessionID, 'sess-1');
  assert.equal(s.items[0].type, 'user');
  assert.equal(s.items[0].text, 'make a file');
  assert.ok(s.items.some((i) => i.type === 'thinking' && i.text === 'Plan it' && i.seconds === 0));
  assert.ok(s.items.some((i) => i.type === 'assistant' && i.text === 'Writing file.'));
  const tool = s.items.find((i) => i.type === 'tool' && i.id === 'tu1');
  assert.equal(tool.result, 'ok');
  assert.equal(tool.meta.kind, 'create');
  const subTool = s.items.find((i) => i.type === 'tool' && i.id === 'ts1');
  assert.equal(subTool.name, '↳ Read');
  assert.ok(!s.items.some((i) => i.text === 'hidden sub'));
  assert.ok(s.outputs.includes(path.join(ctx.projectDir, 'a.txt')));
  assert.ok(s.items.some((i) => i.type === 'assistant' && i.text === 'All done.'));
});

test('ensure restarts the process with --resume on effort change; bypassed folders refuse', async (t) => {
  const ctx = setup(t);
  const argsFile = path.join(ctx.home, 'args.jsonl');
  process.env.FAKE_ARGS_FILE = argsFile;
  try {
    const s = makeSession(ctx);
    s.mode = 'default';
    s.send('first', [], 'natural', testProvider());
    await waitFor(() => !s.busy && s.sessionID, 8000, 'first turn');
    const before = fs.readFileSync(argsFile, 'utf8').trim().split('\n').length;
    s.send('second', [], 'steps', testProvider());
    await waitFor(() => !s.busy, 8000, 'second turn');
    const lines = fs.readFileSync(argsFile, 'utf8').trim().split('\n').map((l) => JSON.parse(l)).filter((l) => l.args);
    assert.ok(lines.length >= 2);
    const second = lines[lines.length - 1];
    const rIdx = second.args.indexOf('--resume');
    assert.ok(rIdx > 0);
    assert.equal(second.args[rIdx + 1], s.sessionID);
    assert.ok(systemPrompt(second.args).includes('wants to see every part'));
    s.stop();
  } finally {
    delete process.env.FAKE_ARGS_FILE;
  }
  // Blocked project: nothing spawns, a note appears.
  const blockedCtx = setup(t);
  fs.writeFileSync(path.join(blockedCtx.configDir, 'blocked-paths.txt'), blockedCtx.projectDir + '\n');
  const s2 = makeSession(blockedCtx);
  s2.send('hi', [], 'natural', testProvider());
  assert.ok(s2.items.some((i) => i.type === 'note' && i.text.includes('Blocked folder')));
  assert.equal(s2.running, false);
});

test('UTF-8 characters split across stdout chunks are not garbled', () => {
  const ctx = setup(null);
  const s = makeSession(ctx);
  const line = JSON.stringify({ type: 'assistant', message: { id: 'u1', content: [{ type: 'text', text: '中文测试 😀 done' }] } }) + '\n';
  const buf = Buffer.from(line, 'utf8');
  const cut = buf.indexOf(Buffer.from('中', 'utf8')) + 1; // inside the 3-byte character
  s.consume(buf.subarray(0, cut));
  s.consume(buf.subarray(cut));
  const item = s.items.find((i) => i.type === 'assistant');
  assert.equal(item.text, '中文测试 😀 done');
});

test('queue: messages sent while busy run in order after the turn', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'default';
  s.send('first SLOW', [], 'natural', testProvider());
  assert.equal(s.busy, true);
  s.enqueue('second', []);
  s.enqueue('third', [{ name: 'notes.txt', isImage: false, path: path.join(ctx.projectDir, 'notes.txt') }]);
  assert.equal(s.queue.length, 2);
  assert.ok(!s.items.some((i) => i.type === 'user' && i.text === 'second'), 'queued message waits');
  const serialized = s.serialize();
  assert.equal(serialized.queue.length, 2);
  assert.deepEqual(serialized.queue[1].attachments, [{ name: 'notes.txt', isImage: false }]);
  await waitFor(() => !s.busy && s.queue.length === 0, 8000, 'all queued turns done');
  const users = s.items.filter((i) => i.type === 'user').map((i) => i.text);
  assert.deepEqual(users, ['first SLOW', 'second', 'third']);
  assert.equal(s.items.filter((i) => i.type === 'assistant' && i.text === 'Done.').length, 3);
  s.stop();
});

test('queue: remove, clear and serialize keep attachment payloads out of state', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'default';
  s.send('first SLOW', [], 'natural', testProvider());
  s.enqueue('second', [{ name: 'pic.png', isImage: true, mediaType: 'image/png', data: 'aGVsbG8=' }]);
  s.enqueue('third', []);
  assert.equal(s.serialize().queue[0].attachments[0].data, undefined);
  const id = s.queue[0].id;
  s.removeQueued(id);
  assert.equal(s.queue.length, 1);
  assert.equal(s.queue[0].text, 'third');
  s.clearQueue();
  assert.equal(s.queue.length, 0);
  await waitFor(() => !s.busy, 8000, 'first turn end');
  assert.deepEqual(s.items.filter((i) => i.type === 'user').map((i) => i.text), ['first SLOW']);
  s.stop();
});

test('queue: pauses after an error or Stop and resumes on request', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'default';
  s.send('SLOW ERROR_RESULT', [], 'natural', testProvider());
  s.enqueue('after failure', []);
  await waitFor(() => !s.busy && s.items.some((i) => i.type === 'note' && i.text === 'Error: boom happened'), 8000, 'error');
  assert.equal(s.queue.length, 1, 'queue paused after error');
  assert.ok(!s.items.some((i) => i.type === 'user' && i.text === 'after failure'));
  assert.equal(s.resumeQueue(), true);
  await waitFor(() => !s.busy && s.queue.length === 0, 8000, 'resumed turn');
  assert.ok(s.items.some((i) => i.type === 'user' && i.text === 'after failure'));

  s.send('SLOW stop', [], 'natural', testProvider());
  s.enqueue('after stop', []);
  await waitFor(() => s.busy, 2000, 'busy');
  s.interrupt();
  await waitFor(() => !s.busy, 8000, 'stopped turn end');
  assert.equal(s.queue.length, 1, 'queue paused after Stop');
  assert.equal(s.resumeQueue(), true);
  await waitFor(() => !s.busy && s.queue.length === 0, 8000, 'resumed after stop');
  assert.ok(s.items.some((i) => i.type === 'user' && i.text === 'after stop'));
  s.stop();
});

test('processes: live tools and background shells appear and clear', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'default';
  s.send('USE_TOOL', [], 'natural', testProvider());
  await waitFor(() => s.pending.length === 1, 8000, 'pending');
  let procs = s.serialize().processes;
  assert.equal(procs.length, 1);
  assert.equal(procs[0].kind, 'tool');
  assert.equal(procs[0].name, 'Bash');
  assert.ok(procs[0].startedAt > 0);
  s.answer(s.pending[0], true);
  await waitFor(() => !s.busy, 8000, 'end');
  assert.equal(s.serialize().processes.length, 0);

  s.send('BG_START', [], 'natural', testProvider());
  await waitFor(() => !s.busy && s.bgTasks.length === 1, 8000, 'background started');
  procs = s.serialize().processes;
  assert.equal(procs.length, 1);
  assert.equal(procs[0].kind, 'background');
  assert.equal(procs[0].taskId, 'bg123');
  assert.equal(procs[0].summary, 'background job');
  assert.ok(procs[0].outputPath.endsWith('bg123.output'));
  s.consume(
    JSON.stringify({
      type: 'user',
      message: {
        role: 'user',
        content:
          '<task-notification>\n<task-id>bg123</task-id>\n<status>completed</status>\n<summary>Background command done</summary>\n</task-notification>',
      },
    }) + '\n'
  );
  assert.equal(s.serialize().processes.length, 0);
  s.stop();
});

test('processes: background task can be stopped from the panel', async (t) => {
  const ctx = setup(t);
  const s = makeSession(ctx);
  s.mode = 'plan';
  s.send('BG_START', [], 'natural', testProvider());
  await waitFor(() => !s.busy && s.bgTasks.length === 1, 8000, 'background started');
  const procs = s.serialize().processes;
  assert.equal(procs.length, 1);
  assert.equal(s.stopProcess(procs[0].id), true);
  await waitFor(() => s.serialize().processes.length === 0, 8000, 'background stopped');
  s.stop();
});

test('permission modes: only Auto, Plan and Bypass', () => {
  assert.deepEqual(models.PERMISSION_ORDER, ['auto', 'plan', 'bypass']);
  assert.equal(models.getPermissionMode('default').raw, 'backroom-auto');
  assert.equal(models.getPermissionMode('acceptEdits').raw, 'backroom-auto');
});

test('streaming: partial deltas grow text; final assistant blocks replace without duplicating', () => {
  const ctx = setup(null);
  const s = makeSession(ctx);
  const feed = (o) => s.consume(JSON.stringify(o) + '\n');
  const ev = (event) => ({ type: 'stream_event', event });
  const text = () => (s.items.find((i) => i.type === 'assistant') || {}).text;
  const think = () => (s.items.find((i) => i.type === 'thinking') || {}).text;

  feed(ev({ type: 'message_start', message: { id: 'msg_s1' } }));
  feed(ev({ type: 'content_block_start', index: 0, content_block: { type: 'thinking', thinking: '' } }));
  feed(ev({ type: 'content_block_delta', index: 0, delta: { type: 'thinking_delta', thinking: 'Think ' } }));
  feed({ type: 'system', subtype: 'noise' });
  assert.equal(think(), 'Think ');
  feed(ev({ type: 'content_block_delta', index: 0, delta: { type: 'thinking_delta', thinking: 'hard.' } }));
  assert.equal(think(), 'Think hard.');
  feed({ type: 'assistant', message: { id: 'msg_s1', content: [{ type: 'thinking', thinking: 'Think hard.' }] } });
  assert.equal(think(), 'Think hard.'); // final replaced, not appended twice
  feed(ev({ type: 'content_block_stop', index: 0 }));
  feed(ev({ type: 'content_block_start', index: 1, content_block: { type: 'text', text: '' } }));
  feed(ev({ type: 'content_block_delta', index: 1, delta: { type: 'text_delta', text: 'Hello' } }));
  assert.equal(text(), 'Hello');
  feed(ev({ type: 'content_block_delta', index: 1, delta: { type: 'text_delta', text: ', ' } }));
  feed(ev({ type: 'content_block_delta', index: 1, delta: { type: 'text_delta', text: 'world' } }));
  assert.equal(text(), 'Hello, world');
  feed({ type: 'assistant', message: { id: 'msg_s1', content: [{ type: 'text', text: 'Hello, world' }] } });
  feed(ev({ type: 'content_block_stop', index: 1 }));
  feed(ev({ type: 'message_stop' }));
  assert.equal(text(), 'Hello, world');
  assert.equal(s.items.filter((i) => i.type === 'assistant').length, 1);
  assert.equal(s.items.filter((i) => i.type === 'thinking').length, 1);
  // Subagent partials stay hidden.
  s.consume(JSON.stringify({ type: 'stream_event', parent_tool_use_id: 'tu1', event: { type: 'message_start', message: { id: 'sub1' } } }) + '\n');
  s.consume(JSON.stringify(ev({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } })) + '\n');
  s.consume(JSON.stringify(ev({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'secret' } })) + '\n');
  assert.ok(!s.items.some((i) => i.text === 'secret' || i.id === 'sub1'));

  // Abandoned stream (no final assistant event) and empty blocks leave no stale bubble.
  feed(ev({ type: 'message_start', message: { id: 'msg_abandoned' } }));
  feed(ev({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } }));
  feed(ev({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'partial' } }));
  feed(ev({ type: 'message_stop', abandoned_blocks: { api_message_id: 'msg_abandoned', from_block_index: 0 } }));
  assert.ok(!s.items.some((i) => i.id === 'msg_abandoned' || i.text === 'partial'));
  feed(ev({ type: 'message_start', message: { id: 'msg_empty' } }));
  feed(ev({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } }));
  feed(ev({ type: 'message_stop' }));
  assert.ok(!s.items.some((i) => i.id === 'msg_empty'));
});

test('effort: kept per session and serialized in the snapshot', () => {
  const ctx = setup(null);
  const s = makeSession(ctx);
  s.sessionID = 'sess-effort-1';
  assert.equal(s.serialize().effort, 'natural');
  s.setEffort('steps');
  assert.equal(s.effort, 'steps');
  assert.equal(s.serialize().effort, 'steps');
  s.setEffort('bogus');
  assert.equal(s.effort, 'steps');
});

// MARK: Work while a turn runs

const { ClaudeFlags } = require('../src/proc');
const { IncognitoFiles } = require('../src/incognito');
const ALL_FLAGS = { promptSnapshot: true, agents: true, effort: true, replayMessages: true, noPersistence: true };

// A session against a fake Claude Code that knows all options and answers by `rules`.
function modern(t, rules = [], opts = {}) {
  const ctx = setup(t, opts);
  const log = path.join(ctx.home, 'log.jsonl');
  const replies = path.join(ctx.home, 'replies.json');
  fs.writeFileSync(replies, JSON.stringify(rules));
  fs.writeFileSync(log, '');
  process.env.FAKE_ARGS_FILE = log;
  process.env.FAKE_REPLIES = replies;
  t.after(() => {
    delete process.env.FAKE_ARGS_FILE;
    delete process.env.FAKE_REPLIES;
  });
  const s = makeSession(ctx, { deps: { flags: new ClaudeFlags(ALL_FLAGS) } });
  s.mode = 'default';
  const provider = testProvider();
  const read = () => fs.readFileSync(log, 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l));
  return { ctx, s, read, go: (text, how) => s.send(text, [], s.effort, provider, how) };
}
const texts = (s, type) => s.items.filter((i) => i.type === type).map((i) => i.text);

test('a message sent while Claude works is read in the same turn', async (t) => {
  const { s, go } = modern(t, [{ match: 'work', wait: true }]);
  go('work');
  await waitFor(() => texts(s, 'assistant').length > 0, 4000, 'turn');
  s.enqueue('also this', []);
  assert.equal(s.serialize().queue[0].handedOver, true);
  assert.deepEqual(texts(s, 'user'), ['work']);
  await waitFor(() => !s.busy, 4000, 'end');
  assert.deepEqual(texts(s, 'user'), ['work', 'also this']);
  assert.equal(s.queue.length, 0);
});

test('a message Claude has not read can be taken back, and Send now cuts the reply short', async (t) => {
  const { s, go, read } = modern(t, [{ match: 'NEVER_READS', wait: true }]);
  go('NEVER_READS');
  await waitFor(() => texts(s, 'assistant').length > 0, 4000, 'turn');
  s.enqueue('one', []);
  s.enqueue('/compact', []);
  s.enqueue('two', []);
  assert.deepEqual(s.queue.map((q) => q.handedOver), [true, false, false], 'what is behind a command keeps its place');
  s.removeQueued(s.queue[0].id);
  await waitFor(() => s.queue.length === 2, 4000, 'taken back');
  s.clearQueue();
  assert.equal(s.queue.length, 0);
  s.enqueue('now', []);
  s.sendQueuedNow();
  await waitFor(() => !s.busy, 4000, 'cut short');
  assert.equal(s.turnOutcome.kind, 'finished');
  assert.ok(!texts(s, 'note').some((x) => x.startsWith('Error')));
  assert.ok(read().some((l) => l.control && l.control.subtype === 'cancel_async_message'));
});

test('thinking depth changes without a restart; the owner\'s choice wins', async (t) => {
  const { s, go, read } = modern(t, [{ match: 'hard', wait: true }]);
  let depth = 'high';
  s.judgeDepth = async () => depth;
  go('hard one');
  await waitFor(() => s.thinking === 'high' && read().some((l) => l.control), 4000, 'judged');
  assert.deepEqual(read().find((l) => l.control).control, { subtype: 'apply_flag_settings', settings: { effortLevel: 'high' } });
  s.enqueue('go on', []);
  await waitFor(() => !s.busy, 4000, 'end');
  const args = read()[0].args;
  assert.equal(args[args.indexOf('--effort') + 1], 'low');
  const chosen = [];
  s.onThinkingChange = (v) => chosen.push(v);
  s.fixThinking('max');
  go('easy');
  await waitFor(() => !s.busy, 4000, 'end 2');
  assert.equal(s.thinking, 'max');
  s.fixThinking(null);
  assert.deepEqual(chosen, ['max', null]);
  assert.equal(read().filter((l) => l.args).map((l) => l.args.length).every((n) => n === args.length), true, 'one process');
});

test('the limit: Claude is asked to wrap up, and stopped when it does not', async (t) => {
  const { s, go } = modern(t, [{ match: 'IGNORES_LIMIT', wait: true }, { match: 'obeys', wait: true }]);
  s.workLimit = () => new models.WorkLimit({ minutes: 0.005, lines: 1000 }); // 0.3 s
  s.limitTick = 20;
  s.limitGrace = 100;
  go('IGNORES_LIMIT');
  await waitFor(() => !s.busy, 6000, 'stopped');
  assert.equal(s.turnOutcome.kind, 'limit');
  assert.ok(texts(s, 'note').some((x) => x.startsWith('Time for a check')));
  assert.ok(texts(s, 'note').some((x) => x.startsWith('Stopped by Backroom: it took longer')));
  assert.equal(s.takeLimit(), true);
  assert.equal(s.takeLimit(), false);
  go('obeys');
  assert.equal(s.stretchSeconds, 0);
  await waitFor(() => !s.busy, 6000, 'wrapped up');
  assert.equal(s.turnOutcome.kind, 'wrappedUp');
  assert.ok(!texts(s, 'user').some((x) => x.includes('backroom-hint')));
  assert.ok(s.aloneSeconds > 0);
});

test('one sub-agent too many is stopped; a running one keeps the conversation at work', async (t) => {
  const agent = (id) => ({ type: 'assistant', message: { id: 'm' + id, content: [{ type: 'tool_use', id, name: 'Agent', input: { description: 'look', subagent_type: 'reviewer' } }] } });
  const task = { task_id: 'a1', task_type: 'local_agent', subagent_type: 'rules-checker', description: 'look' };
  const { s, go, read } = modern(t, [
    { match: 'agents', events: [agent('t1'), { type: 'system', subtype: 'background_tasks_changed', tasks: [task] }, { type: 'system', subtype: 'task_started', task_id: 'a1', tool_use_id: 't1', prompt: 'Check it' }, { type: 'system', subtype: 'task_progress', task_id: 'a1', description: 'Reading a.js' }, agent('t2'), { type: 'system', subtype: 'task_started', task_id: 'a2', tool_use_id: 't2' }] },
  ]);
  s.workLimit = () => new models.WorkLimit();
  s.idleDelay = 10;
  let idle = 0;
  s.onIdle = () => (idle += 1);
  go('agents');
  await waitFor(() => !s.busy, 4000, 'end');
  assert.equal(s.isThinking, true);
  assert.equal(s.activeRole, 'rules-checker');
  const [p] = s.serialize().processes;
  assert.deepEqual([p.name, p.detail, p.request, p.steps], ['Rules checker', 'Reading a.js', 'Check it', ['Reading a.js']]);
  await waitFor(() => read().some((l) => l.control && l.control.task_id === 'a2'), 4000, 'second stopped');
  s.consume(JSON.stringify({ type: 'system', subtype: 'task_notification', task_id: 'a1' }) + '\n');
  assert.equal(s.isThinking, false);
  await waitFor(() => idle === 1, 2000, 'idle');
});

test('side chat answers without adding to the conversation', async (t) => {
  const { s, go } = modern(t);
  s.askSide('too early', testProvider());
  assert.equal(s.side.length, 0);
  go('hello');
  await waitFor(() => !s.busy, 4000, 'end');
  const n = s.items.length;
  s.askSide('why?', testProvider());
  await waitFor(() => s.side[0].answer, 4000, 'answer');
  s.askSide('and?', testProvider());
  await waitFor(() => s.side[1].answer, 4000, 'answer 2');
  assert.deepEqual(s.side.map((q) => q.answer), ['Side: why? #0', 'Side: and? #1']);
  assert.equal(s.items.length, n);
  s.clearSide();
  assert.equal(s.side.length, 0);
});

test('what Claude has to know goes along unseen; edits outside the plan ask', async (t) => {
  const { s, go, read } = modern(t);
  s.context = () => 'Open tasks now: none';
  s.agentSetup = () => ({ prompt: 'ROLE: X', agents: '{"a":{}}' });
  go('hello');
  await waitFor(() => !s.busy, 4000, 'end');
  assert.deepEqual(texts(s, 'user'), ['hello']);
  const [first] = read();
  assert.ok(first.text.startsWith('<backroom-hint>\nOpen tasks now: none'));
  assert.ok(systemPrompt(first.args).includes('ROLE: X'));
  assert.ok(first.args.includes('--agents'));
  s.mode = 'backroom-auto';
  s.editGate = () => 'not in the plan for this part';
  const file = path.join(s.project.path, 'x.js');
  const ask = (id) => s.consume(JSON.stringify({ type: 'control_request', request_id: id, request: { subtype: 'can_use_tool', tool_name: 'Edit', input: { file_path: file } } }) + '\n');
  ask('r1');
  assert.equal(s.pending[0].reason, 'not in the plan for this part');
  s.answer(s.pending[0], true);
  ask('r2');
  await waitFor(() => texts(s, 'note').some((x) => x.startsWith('Auto-allowed Edit')), 2000, 'allowed after that');
});

test('incognito: nothing is saved, and it cannot be replaced', async (t) => {
  const { ctx, s, go, read } = modern(t);
  s.incognito = new IncognitoFiles(ctx.configDir);
  go('secret');
  await waitFor(() => !s.busy, 4000, 'end');
  assert.ok(read()[0].args.includes('--no-session-persistence'));
  assert.ok(fs.existsSync(s.incognito.folder));
  s.setEffort('steps');
  assert.equal(s.effort, 'natural');
  s.send('again', [], 'natural', { ...testProvider(), name: 'Other' });
  await waitFor(() => !s.busy, 4000, 'end 2');
  assert.ok(texts(s, 'note').some((x) => x.includes('stays on DeepSeek')));
  await s.endIncognito();
  assert.equal(s.items.length, 0);
  assert.equal(fs.existsSync(s.incognito.folder), false);
  const old = makeSession(ctx, { deps: { flags: new ClaudeFlags({}) } });
  old.incognito = new IncognitoFiles(ctx.configDir);
  assert.equal(old.send('x', [], 'natural', testProvider()), false);
  assert.ok(texts(old, 'note')[0].includes('needs a newer Claude Code'));
});
