'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const { createPaths } = require('../src/paths');
const { Prefs } = require('../src/prefs');
const models = require('../src/models');
const { outlookOf, outlookText } = require('../src/outlook');
const providers = require('../src/providers');
const tools = require('../src/tools');
const sessions = require('../src/sessions');
const { sayIn, sayFor, sayOf } = require('../src/say');
const { WorkClock } = require('../src/workclock');
const { checkpointMessage, outsideMessage, fixMessage } = require('../src/taskplan');
const { createClaudeImport } = require('../src/claudeimport');

function tmpDir(prefix = 'backroom-test-') {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test('paths: blocked folders and ~ expansion', () => {
  const home = tmpDir();
  const cfg = path.join(home, '.claude-ds');
  fs.mkdirSync(cfg, { recursive: true });
  fs.writeFileSync(
    path.join(cfg, 'blocked-paths.txt'),
    '# comment\n~/secret\n\n' + path.join(home, 'other') + '\n'
  );
  const paths = createPaths({ home });
  assert.equal(paths.expand('~/Desktop/x'), path.join(home, 'Desktop/x'));
  assert.equal(paths.blockedFolders().length, 2);
  assert.equal(paths.isBlocked(path.join(home, 'secret')), true);
  assert.equal(paths.isBlocked(path.join(home, 'secret', 'a', 'b')), true);
  assert.equal(paths.isBlocked(path.join(home, 'secret2')), false);
  assert.equal(paths.isBlocked(path.join(home, 'other', 'file')), true);
  assert.equal(paths.isBlocked(path.join(home, 'work')), false);
});

test('pricing: peak / off-peak multipliers and next change', () => {
  const mon2 = Date.UTC(2026, 11, 14, 2, 0, 0); // Monday 02:00 UTC
  assert.equal(new Date(mon2).getUTCDay(), 1);
  assert.equal(models.pricingMultiplier(mon2), 1.0);
  assert.equal(models.pricingMultiplier(mon2 + 3600000 * 2), 0.5); // 04:00
  assert.equal(models.pricingMultiplier(mon2 + 3600000 * 4), 1.0); // 06:00
  assert.equal(models.pricingMultiplier(mon2 + 3600000 * 8), 0.5); // 10:00
  const sat2 = Date.UTC(2026, 11, 19, 2, 0, 0);
  assert.equal(new Date(sat2).getUTCDay(), 6);
  assert.equal(models.pricingMultiplier(sat2), 0.5);
  assert.equal(models.pricingNextChange(mon2), mon2 + 3600000 * 2);
  assert.equal(models.pricingNextChange(mon2 + 3600000 * 3), mon2 + 3600000 * 4);
  assert.equal(
    models.pricingCost({ input: 2, cacheHit: 0.04, output: 8 }, { inputTokens: 1e6, cacheReadInputTokens: 2e6, outputTokens: 5e5 }),
    6.08
  );
});

test('auto-compact limits', () => {
  const price = { cacheHit: 0.04, input: 2, output: 8 };
  assert.equal(models.autoCompactLimit('off', 1000000, 15, price), null);
  assert.equal(models.autoCompactLimit('250000', 1000000, 15, price), 250000);
  assert.equal(models.autoCompactLimit('800000', 1000000, 15, price), 800000);
  assert.equal(models.autoCompactAutoLimit(1000000, 15, price), 250000);
  assert.equal(models.autoCompactAutoLimit(1000000, 3, price), 400000);
  assert.equal(models.autoCompactAutoLimit(200000, 3, price), 120000);
});

test('AskUserQuestion parse and updatedInput', () => {
  const sample = {
    questions: [
      {
        question: 'Pick one?',
        header: 'Choice',
        multiSelect: false,
        options: [
          { label: 'A', description: 'first' },
          { label: 'B', description: 'second' },
        ],
      },
      { question: 'Many?', header: 'Multi', multiSelect: true, options: [{ label: 'X' }, { label: 'Y' }] },
    ],
  };
  const qs = models.parseAskQuestions(sample);
  assert.equal(qs.length, 2);
  assert.equal(qs[0].options.length, 2);
  assert.equal(qs[1].multiSelect, true);
  const upd = models.updatedAskInput(sample, { 'Pick one?': 'A' });
  assert.deepEqual(Object.keys(upd).sort(), ['answers', 'questions']);
  assert.equal(upd.answers['Pick one?'], 'A');
});

test('list continuation matches SelfTest samples', () => {
  const cases = [
    ['1. first', { start: 8, end: 8, insert: '\n2. ' }],
    ['  12) item', { start: 10, end: 10, insert: '\n  13) ' }],
    ['9. last item', { start: 12, end: 12, insert: '\n10. ' }],
    ['- one', { start: 5, end: 5, insert: '\n- ' }],
    ['* star', { start: 6, end: 6, insert: '\n* ' }],
    ['  - nested', { start: 10, end: 10, insert: '\n  - ' }],
    ['- [ ] task', { start: 10, end: 10, insert: '\n- [ ] ' }],
    ['- [x] done', { start: 10, end: 10, insert: '\n- [ ] ' }],
    ['1. ', { start: 0, end: 3, insert: '' }],
    ['- ', { start: 0, end: 2, insert: '' }],
    ['hello', null],
    ['1. line\n2. second', { start: 17, end: 17, insert: '\n3. ' }],
  ];
  for (const [text, expected] of cases) {
    assert.deepEqual(models.nextListLine(text, text.length), expected, text);
  }
});

test('slash suggestions', () => {
  const known = ['compact', 'clear', 'context', 'init', 'model', 'review'];
  assert.deepEqual(models.slashSuggestions(known, '/'), ['compact', 'clear', 'context', 'init', 'review', 'btw']);
  assert.ok(models.slashSuggestions(known, '/co').includes('compact'));
  assert.ok(models.slashSuggestions(known, '/co').includes('context'));
  assert.equal(models.slashSuggestions(known, '/model').length, 0);
  assert.deepEqual(models.slashSuggestions(known, '/comp x'), []);
  assert.deepEqual(models.slashSuggestions(known, '/rev'), ['review']);
});

test('how long the balance lasts, in hours of work', () => {
  const H = 3600000;
  const now = new Date(2026, 11, 17, 12, 0, 0).getTime();
  const round = (x) => Math.round(x * 100) / 100;
  // `hoursAgo`: when it ended.
  const turn = (hoursAgo, cost, hours = 1, more = {}) => ({ deepSeek: true, start: now - (hoursAgo + hours) * H, end: now - hoursAgo * H, use: [{ cost }], ...more });
  assert.equal(outlookOf([turn(5, 1), turn(7, 1)], now), null, 'too little to go by');
  // Nine ordinary hours and a dear one; what is old or not DeepSeek's does not count.
  const usual = Array.from({ length: 9 }, (_, i) => turn(10 + 2 * i, 2));
  const o = outlookOf([...usual, turn(40, 12), turn(24 * 20, 9), { ...turn(70, 50), deepSeek: false }], now);
  assert.deepEqual([o.average, o.dearest, o.current].map(round), [3, 12, 2]);
  assert.ok(round(o.busy) >= 2 && o.busy <= 12, o.busy);
  assert.match(outlookText(o, 90).short, /^≈ .*30 h of work$/);
  assert.match(outlookText(o, 90).note, /Idle time doesn’t count/);
  assert.equal(outlookText(o, 90).low, false);
  // Waiting for an answer is no work: the same hours with an agent at work for half of them cost double.
  const waited = outlookOf([...usual, turn(40, 2)].map((r) => ({ ...r, worked: H / 2 })), now);
  assert.equal(round(waited.average), 4);
  // Two agents at the same time share the clock.
  assert.equal(round(outlookOf([...usual, ...usual], now).average), 4);
  assert.equal(outlookText(o, 0), null);
  assert.equal(outlookText(null, 90), null);
  // Money that goes fast right now counts as it goes.
  const fast = outlookOf([...usual, turn(0.1, 10, 0.5)], now);
  assert.equal(round(fast.current), 20);
  const text = outlookText(fast, 30);
  assert.deepEqual([text.short, text.low], ['≈ 1.5 h at this speed', true]);
});

test('the clock runs only while an agent is at work', () => {
  const clock = new WorkClock();
  clock.ask(5);
  clock.answer(6);
  assert.equal(clock.take(false, 9), 0, 'nothing was at work');
  clock.start(10);
  clock.start(15);
  clock.ask(20); // 10 so far
  clock.start(50); // still waiting
  clock.answer(100);
  clock.stop(105);
  clock.stop(200);
  assert.equal(clock.take(false, 300), 15);
  clock.start(300);
  assert.equal(clock.take(true, 310), 10);
  assert.equal(clock.take(false, 330), 20, 'it went on');
});

test('what Backroom adds is in the language the owner writes in', () => {
  const of = (...texts) => sayFor(...texts)('en', 'zh');
  assert.equal(of('把 README.md 里的 install 那段改一下'), 'zh');
  assert.equal(of('Please ask 李 about the export page and the login page'), 'en');
  assert.equal(of('設定ページを直してください'), 'en', 'Japanese is not Chinese');
  assert.equal(of('先做登录页', 'ok'), 'zh');
  assert.equal(of(), 'en');
  assert.deepEqual(['zh-CN', 'zh-TW', 'en-GB', ''].map((l) => sayIn(l).chinese), [true, true, false, false]);
  const talk = (...texts) => texts.map((text) => ({ type: 'user', text }));
  assert.equal(sayOf(talk('做登录页', 'a', 'b', 'c', 'd', 'e'))('en', 'zh'), 'en', 'only the last few count');
  assert.equal(sayOf([], sayIn('zh'))('en', 'zh'), 'zh');
  // Backroom's own messages are known in both languages.
  for (const say of [sayIn('en'), sayIn('zh')]) {
    const check = { command: 'npm test', ok: false, output: 'boom' };
    for (const text of [checkpointMessage(check, say), outsideMessage(['a.txt'], say), fixMessage(check, say)]) assert.ok(sessions.isInternal(text), text);
  }
});

test("a project folder's name as Claude Code writes it", () => {
  assert.equal(sessions.slug('C:\\我的 app_1'), 'C-----app-1');
});

test('session titles survive a pasted image in the first message', () => {
  const dir = tmpDir();
  // A first user message whose line is far larger than the old 256 KB read window.
  const image = 'A'.repeat(600 * 1024);
  const big = JSON.stringify({
    type: 'user',
    message: {
      role: 'user',
      content: [
        { type: 'image', source: { type: 'base64', media_type: 'image/png', data: image } },
        { type: 'text', text: 'what is this window?' },
      ],
    },
  });
  fs.writeFileSync(path.join(dir, 'big.jsonl'), '{"type":"queue-operation"}\n' + big + '\n');
  const paths = createPaths({ home: dir });
  const idx = sessions.createSessionIndex(paths);
  assert.equal(idx.firstPrompt(path.join(dir, 'big.jsonl')), 'what is this window?');
  // An image with no text still gets a title, so the session is listed.
  const imgOnly = JSON.stringify({
    type: 'user',
    message: { role: 'user', content: [{ type: 'image', source: { type: 'base64', media_type: 'image/png', data: 'AAAA' } }] },
  });
  fs.writeFileSync(path.join(dir, 'img.jsonl'), imgOnly + '\n');
  assert.equal(idx.firstPrompt(path.join(dir, 'img.jsonl')), 'Image');
  // A line over the skip limit is ignored without hiding the next user message.
  const huge = '{"type":"user","message":{"content":"' + 'x'.repeat(200 * 1024) + '"}}\n';
  fs.writeFileSync(path.join(dir, 'skip.jsonl'), huge + JSON.stringify({ type: 'user', message: { content: 'second try' } }) + '\n');
  const lines = [];
  sessions.scanLines(path.join(dir, 'skip.jsonl'), (l) => { lines.push(l); return null; }, { maxLine: 64 * 1024 });
  assert.equal(lines.length, 1);
  assert.ok(lines[0].includes('second try'));
  // The Claude Code importer finds cwd on a line past a huge pasted image too.
  const imp = createClaudeImport(paths, idx);
  fs.mkdirSync(path.join(dir, '.claude', 'projects', 'p'), { recursive: true });
  const claudeFile = path.join(dir, '.claude', 'projects', 'p', 'c1.jsonl');
  const withCwd = JSON.stringify({ type: 'user', cwd: path.join(dir, 'proj'), message: { content: 'hello' } });
  fs.writeFileSync(claudeFile, big + '\n' + withCwd + '\n');
  const assigned = imp.assign([{ id: 'P1', name: 'proj', path: path.join(dir, 'proj') }]);
  assert.equal(assigned.P1.some((x) => x.id === 'c1'), true);
});

test('provider settings, pricing, title parsing', async () => {
  const ds = providers.deepSeek();
  assert.equal(providers.needsKey(ds), true);
  const s = JSON.parse(providers.settingsJSON(ds));
  assert.equal(s.env.ANTHROPIC_BASE_URL, 'https://api.deepseek.com/anthropic');
  assert.equal(s.env.ANTHROPIC_MODEL, 'deepseek-flash[1m]');
  assert.equal(s.env.ANTHROPIC_DEFAULT_OPUS_MODEL, 'deepseek-v4-pro');
  assert.equal(s.env.CLAUDE_CODE_SUBAGENT_MODEL, 'deepseek-flash');
  assert.equal(providers.priceFor(ds, 'deepseek-v4-pro'), ds.proPrice);
  assert.equal(providers.priceFor(ds, 'deepseek-flash[1m]'), ds.mainPrice);
  assert.equal(providers.priceFor(ds, 'deepseek-flash'), ds.mainPrice);

  const home = tmpDir();
  const cfg = path.join(home, '.claude-ds');
  const ks = new providers.KeyStore(cfg);
  assert.equal(ks.hasKey('svc'), false);
  assert.equal(await ks.saveKey('svc', ' secret '), true);
  assert.equal(ks.readKey('svc'), 'secret');
  assert.equal(ks.hasKey('svc'), true);
  const again = new providers.KeyStore(cfg);
  assert.equal(again.readKey('svc'), null, 'nothing before it is opened');
  assert.equal((await again.open()).readKey('svc'), 'secret');
  const refused = new providers.KeyStore(cfg, {
    encrypt: () => {
      throw new Error('no os encryption');
    },
    decrypt: async () => {
      throw new Error('locked');
    },
  });
  const problems = [];
  await refused.open((service) => problems.push(service));
  assert.deepEqual(problems, ['svc']);
  assert.equal(refused.hasKey('svc'), false);
  assert.equal(await refused.saveKey('other', 'abc'), false);
  assert.equal(ks.load().svc, again.load().svc, 'a key that cannot be read stays in the file');

  // Fake provider endpoint for one-shot calls.
  const calls = [];
  const fetchImpl = async (url, opts) => {
    calls.push({ url, body: JSON.parse(opts.body), headers: opts.headers });
    return {
      status: 200,
      json: async () => ({ content: [{ type: 'text', text: '  "Fix tests."  \n' }] }),
    };
  };
  const prov = { ...ds, fastModel: 'deepseek-flash', keychainService: 'svc' };
  const file = path.join(home, 'transcript.jsonl');
  fs.writeFileSync(
    file,
    [
      JSON.stringify({ type: 'user', message: { content: 'Please fix tests' } }),
      JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'Sure' }] } }),
    ].join('\n')
  );
  const title = await providers.makeTitle(file, prov, ks, { fetchImpl });
  assert.equal(title, 'Fix tests');
  assert.equal(calls[0].url, 'https://api.deepseek.com/anthropic/v1/messages');
  assert.equal(calls[0].headers['x-api-key'], 'secret');
  assert.equal(calls[0].body.model, 'deepseek-flash');
  assert.equal(calls[0].body.thinking.type, 'disabled');
});

test('auto judge rules and provider fallback', async () => {
  const home = tmpDir();
  const project = path.join(home, 'proj');
  fs.mkdirSync(project, { recursive: true });
  fs.mkdirSync(path.join(home, 'outside'), { recursive: true });
  fs.mkdirSync(path.join(project, 'sub'), { recursive: true });
  try {
    fs.symlinkSync(path.join(home, 'outside'), path.join(project, 'link'), process.platform === 'win32' ? 'junction' : 'dir');
  } catch {}
  const ds = providers.deepSeek();
  const base = { project, provider: ds, paths: createPaths({ home }) };
  // Path traversal and symlinks must not count as inside the project.
  assert.equal((await providers.autoJudge({ ...base, tool: 'Edit', input: { file_path: path.join(project, 'sub', '..', '..', 'outside', 'x') } })).allow, false);
  assert.equal((await providers.autoJudge({ ...base, tool: 'Write', input: { file_path: path.join(project, 'link', 'new.txt') } })).allow, false);
  assert.equal((await providers.autoJudge({ ...base, tool: 'Edit', input: { file_path: path.join(project, 'sub', 'a.txt') } })).allow, true);
  assert.deepEqual(await providers.autoJudge({ ...base, tool: 'Read', input: {} }), { allow: true, reason: 'read-only' });
  assert.equal((await providers.autoJudge({ ...base, tool: 'Edit', input: { file_path: path.join(project, 'a.txt') } })).allow, true);
  assert.equal((await providers.autoJudge({ ...base, tool: 'Edit', input: { file_path: path.join(home, 'a.txt') } })).allow, false);
  assert.equal((await providers.autoJudge({ ...base, tool: 'ExitPlanMode', input: {} })).allow, false);
  const allowFetch = async () => ({ status: 200, json: async () => ({ content: [{ text: '{"decision":"allow","reason":"local build"}' }] }) });
  const r = await providers.autoJudge({ ...base, tool: 'Bash', input: { command: 'npm test' } }, { fetchImpl: allowFetch });
  assert.deepEqual(r, { allow: true, reason: 'local build' });
  const badFetch = async () => {
    throw new Error('offline');
  };
  const r2 = await providers.autoJudge({ ...base, tool: 'Bash', input: { command: 'rm -rf /' } }, { fetchImpl: badFetch });
  assert.deepEqual(r2, { allow: false, reason: 'safety check unavailable' });
});

test('tool meta, folded rows, headline and live line', () => {
  assert.deepEqual(tools.lineDiff('a\nb', 'a\nc'), [1, 1]);
  assert.deepEqual(tools.lineDiff('', 'x\ny'), [2, 0]);
  const home = '/Users/me';
  const items = [
    { type: 'tool', id: '1', name: 'Read', summary: '/p/a.txt', result: 'x', isError: false, meta: tools.makeMeta('Read', { file_path: '/p/a.txt' }, '') },
    { type: 'tool', id: '2', name: 'Read', summary: '/p/b.txt', result: 'y', isError: false, meta: tools.makeMeta('Read', { file_path: '/p/b.txt' }, '') },
    { type: 'tool', id: '3', name: 'Write', summary: '/Users/me/p/c.txt', result: 'ok', isError: false, meta: tools.makeMeta('Write', { file_path: '/Users/me/p/c.txt', content: '1\n2\n3' }, 'detail') },
    { type: 'tool', id: '4', name: 'Edit', summary: '/Users/me/p/c.txt', result: 'ok', isError: false, meta: tools.makeMeta('Edit', { file_path: '/Users/me/p/c.txt', old_string: '1', new_string: '1\n1b' }, 'edit') },
    { type: 'tool', id: '5', name: 'Bash', summary: 'ls', result: 'files', isError: false, meta: tools.makeMeta('Bash', { command: 'ls -la', description: 'List files' }, '$ ls -la') },
  ];
  const rows = tools.stepRows(items, home);
  assert.equal(rows.length, 4);
  assert.equal(rows[0].text, 'Read 2 files');
  assert.equal(rows[1].text, 'Created c.txt');
  assert.equal(rows[1].added, 3);
  assert.equal(rows[2].text, 'Edited c.txt');
  assert.equal(rows[2].added, 1);
  assert.deepEqual(rows[2].fileLines, ['~/p/c.txt  +1']);
  assert.equal(rows[3].text, 'List files');
  assert.equal(
    tools.headline(items),
    'Created and edited c.txt, read 2 files, ran a command'
  );
  const live = tools.liveLine([
    { type: 'tool', id: '9', name: 'Write', summary: '', result: null, isError: false, meta: tools.makeMeta('Write', { file_path: '/p/out.md', content: 'x' }, '') },
  ]);
  assert.equal(live, 'Writing out.md');
  assert.equal(tools.liveLine([{ type: 'thinking', id: 't', text: 'x', seconds: 2 }]), 'Thinking…');
  // Subagent steps count toward its agent line.
  const sub = [
    { type: 'tool', id: 'a', name: 'Agent', summary: '', result: null, isError: false, meta: tools.makeMeta('Agent', { description: 'review' }, '') },
    { type: 'tool', id: 'b', name: '↳ Read', summary: '', result: 'r', isError: false, meta: tools.makeMeta('Read', { file_path: '/p/x' }, '') },
  ];
  const rsub = tools.stepRows(sub, home);
  assert.equal(rsub.length, 1);
  assert.equal(rsub[0].steps, 1);
  assert.equal(rsub[0].running, true);
});

test('display blocks fold tools and allow/deny notes', () => {
  const items = [
    { type: 'user', id: 'u', text: 'hi' },
    { type: 'tool', id: 't1' },
    { type: 'note', id: 'n1', text: 'Allowed: Bash' },
    { type: 'thinking', id: 'k1', text: 'x', seconds: 1 },
    { type: 'assistant', id: 'a', text: 'done' },
    { type: 'note', id: 'n2', text: 'Other note' },
  ];
  const blocks = tools.groupBlocks(items);
  assert.deepEqual(blocks.map((b) => b.kind), ['single', 'tools', 'single', 'single']);
  assert.equal(blocks[1].items.length, 3);
});

test('session index: list, rename, history, excerpt, tail', () => {
  const home = tmpDir();
  const paths = createPaths({ home });
  const si = sessions.createSessionIndex(paths);
  const project = path.join(home, 'proj');
  const dir = si.folderFor(project);
  fs.mkdirSync(dir, { recursive: true });
  assert.equal(si.folderFor(project).endsWith(sessions.slug(project)), true);
  const f1 = path.join(dir, 'aaa.jsonl');
  fs.writeFileSync(
    f1,
    [
      JSON.stringify({ type: 'user', isMeta: true, message: { content: 'meta' } }),
      JSON.stringify({ type: 'user', isSidechain: true, message: { content: 'side' } }),
      JSON.stringify({ type: 'user', message: { content: 'First prompt that is really quite long indeed' } }),
      JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'Reply one' }] } }),
    ].join('\n')
  );
  const list = si.list(project);
  assert.equal(list.length, 1);
  assert.equal(list[0].id, 'aaa');
  const chars = [...list[0].title];
  assert.equal(chars.length, 25);
  assert.ok(list[0].title.endsWith('…'));
  const hist = si.history(f1);
  assert.equal(hist.length, 2);
  assert.ok(si.excerpt(f1).includes('User: First prompt'));
  assert.ok(si.tail(f1).includes('Assistant: Reply one'));
  si.rename('aaa', 'My title');
  assert.equal(si.list(project)[0].title, 'My title');
  assert.equal(si.names().aaa, 'My title');
  si.rename('aaa', '   ');
  assert.equal(si.names().aaa, undefined);
  // Empty-session file has no title, so it is skipped.
  fs.writeFileSync(path.join(dir, 'bbb.jsonl'), JSON.stringify({ type: 'summary', summary: 'x' }));
  assert.equal(si.list(project).length, 1);
});

test('claude import: config links, actions, assign, copyForResume', () => {
  const home = tmpDir();
  const paths = createPaths({ home });
  const si = sessions.createSessionIndex(paths);
  const ci = createClaudeImport(paths, si);
  // Fake ~/.claude setup.
  fs.mkdirSync(path.join(home, '.claude', 'agents'), { recursive: true });
  fs.mkdirSync(path.join(home, '.claude', 'skills', 'pm'), { recursive: true });
  fs.writeFileSync(path.join(home, '.claude', 'skills', 'pm', 'SKILL.md'), '# pm');
  fs.mkdirSync(path.join(home, '.claude', 'skills', 'deepseek-delegate'), { recursive: true });
  fs.writeFileSync(path.join(home, '.claude', 'skills', 'deepseek-delegate', 'SKILL.md'), '# ds');
  fs.writeFileSync(path.join(home, '.claude', 'CLAUDE.md'), 'global rules');
  const report = ci.importConfig();
  assert.ok(report.some((r) => r.startsWith('Skills: pm')));
  assert.ok(!report.join(' ').includes('deepseek-delegate'));
  assert.equal(fs.existsSync(path.join(paths.configDir, 'agents')), true);
  assert.equal(fs.lstatSync(path.join(paths.configDir, 'skills', 'pm')).isSymbolicLink(), true);
  assert.ok(fs.readFileSync(path.join(paths.configDir, 'CLAUDE.md'), 'utf8').includes('@' + path.join(home, '.claude', 'CLAUDE.md')));

  // Transcript assignment.
  const projA = path.join(home, 'work', 'alpha');
  const projB = path.join(home, 'work', 'beta');
  fs.mkdirSync(projA, { recursive: true });
  fs.mkdirSync(projB, { recursive: true });
  const projIdA = 'AAAAAAAA-0000-0000-0000-000000000001';
  const projIdB = 'BBBBBBBB-0000-0000-0000-000000000002';
  const cDir = path.join(home, '.claude', 'projects', 'some');
  fs.mkdirSync(cDir, { recursive: true });
  const tx = path.join(cDir, 's1.jsonl');
  const lines = [
    JSON.stringify({ type: 'user', cwd: projA, message: { content: 'fix alpha build' } }),
    JSON.stringify({ type: 'assistant', cwd: projA, message: { content: [{ type: 'text', text: `work in ${projA}/src` }] } }),
    JSON.stringify({ type: 'assistant', cwd: projA, message: { content: [{ type: 'tool_use', id: 'toolu_1', name: 'Edit', input: { file_path: `${projA}/x.js` } }] } }),
    JSON.stringify({ type: 'attachment', uuid: 'u-drop', parentUuid: 'u-root' }),
    JSON.stringify({ type: 'user', uuid: 'u-keep', parentUuid: 'u-drop', cwd: projA, message: { content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: [{ type: 'tool_reference', x: 1 }] }] } }),
  ];
  fs.writeFileSync(tx, lines.join('\n'));
  const assigned = ci.assign([{ id: projIdA, name: 'alpha', path: projA }, { id: projIdB, name: 'beta', path: projB }]);
  assert.equal((assigned[projIdA] || []).length, 1);
  assert.equal(assigned[projIdA][0].fromClaude, true);
  assert.equal((assigned[projIdB] || []).length, 0);

  // Copy for resume: keeps user/assistant, drops attachment, remaps parentUuid, replaces bad blocks.
  const s = assigned[projIdA][0];
  assert.equal(ci.copyForResume(s, projA), true);
  const dst = path.join(si.folderFor(projA), 's1.jsonl');
  assert.equal(fs.existsSync(dst), true);
  const copied = fs.readFileSync(dst, 'utf8').trim().split('\n').map((l) => JSON.parse(l));
  assert.ok(copied.every((o) => ['user', 'assistant', 'system', 'summary'].includes(o.type)));
  const keptUser = copied.find((o) => o.uuid === 'u-keep');
  assert.equal(keptUser.parentUuid, 'u-root');
  assert.deepEqual(keptUser.message.content[0].content[0], { type: 'text', text: '[tool_reference omitted]' });

  // Blocked mentions hide the conversation.
  const tx2 = path.join(cDir, 's2.jsonl');
  const blockedPath = path.join(home, 'secret');
  fs.mkdirSync(blockedPath, { recursive: true });
  fs.writeFileSync(path.join(paths.configDir, 'blocked-paths.txt'), blockedPath + '\n');
  fs.writeFileSync(
    tx2,
    [
      JSON.stringify({ type: 'user', cwd: projA, message: { content: 'read secret' } }),
      JSON.stringify({ type: 'assistant', cwd: projA, message: { content: [{ type: 'text', text: `open ${blockedPath}/x` }] } }),
    ].join('\n')
  );
  const assigned2 = ci.assign([{ id: projIdA, name: 'alpha', path: projA }]);
  const ids = (assigned2[projIdA] || []).map((x) => x.id);
  assert.ok(ids.includes('s1'));
  assert.ok(!ids.includes('s2'));

  // Memory linking never deletes an existing folder that has any files (even dotfiles).
  const homeMem = path.join(home, '.claude', 'projects', sessions.slug(home), 'memory');
  fs.mkdirSync(homeMem, { recursive: true });
  const memDir = path.join(si.folderFor(projA), 'memory');
  fs.mkdirSync(memDir, { recursive: true });
  fs.writeFileSync(path.join(memDir, '.keep'), 'keep me');
  ci.linkMemory(projA);
  assert.equal(fs.lstatSync(memDir).isSymbolicLink(), false);
  assert.equal(fs.readFileSync(path.join(memDir, '.keep'), 'utf8'), 'keep me');

  // Windows-style backslash paths inside JSON-escaped tool inputs still match.
  const winProj = 'C:\\work\\proj';
  const winTx = path.join(cDir, 'win.jsonl');
  const winLines = [JSON.stringify({ type: 'user', cwd: '/elsewhere', message: { content: 'windows work' } })];
  for (let i = 0; i < 3; i++) {
    winLines.push(
      JSON.stringify({
        type: 'assistant',
        cwd: '/elsewhere',
        message: { content: [{ type: 'tool_use', id: 'w' + i, name: 'Edit', input: { file_path: winProj + '\\src\\a' + i + '.js' } }] },
      })
    );
  }
  fs.writeFileSync(winTx, winLines.join('\n'));
  const winAssigned = ci.assign([{ id: 'W1', name: 'win', path: winProj }]);
  assert.equal((winAssigned.W1 || []).some((x) => x.id === 'win'), true);
  // A tool input that touches a blocked Windows folder hides the conversation.
  fs.writeFileSync(path.join(paths.configDir, 'blocked-paths.txt'), 'C:\\secret\n');
  const winBlocked = path.join(cDir, 'winblocked.jsonl');
  fs.writeFileSync(
    winBlocked,
    [
      JSON.stringify({ type: 'user', cwd: '/elsewhere', message: { content: 'read it' } }),
      JSON.stringify({
        type: 'assistant',
        cwd: '/elsewhere',
        message: { content: [{ type: 'tool_use', id: 'b1', name: 'Read', input: { file_path: 'C:\\secret\\keys.txt' } }] },
      }),
    ].join('\n')
  );
  const winAssigned2 = ci.assign([{ id: 'W1', name: 'win', path: winProj }]);
  assert.equal((winAssigned2.W1 || []).some((x) => x.id === 'winblocked'), false);
});

test('provider store round trip and defaults', () => {
  const dir = tmpDir();
  const ps = new providers.ProviderStore(dir);
  const defaults = ps.load();
  assert.equal(defaults.length, 2);
  assert.equal(defaults[0].name, 'DeepSeek');
  assert.equal(defaults[1].name, 'Ollama (local)');
  const custom = providers.custom();
  assert.ok(custom.keychainService.startsWith('backroom-custom-'));
  ps.save([custom]);
  assert.equal(ps.load()[0].id, custom.id);
});
