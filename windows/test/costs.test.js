'use strict';
// The record of every turn, DeepSeek's export and the comparison of the two; and the weekly report,
// which says what git and the task list say and nothing else. Mirrors BillTest.swift and WeekTest.swift.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const zlib = require('zlib');

const { TurnLog, Month } = require('../src/turnlog');
const { parseExport, readExport, loadBill, saveBill, keysOf, checkBill } = require('../src/bill');
const { weekReport, weekOf } = require('../src/weekreport');
const { Day } = require('../src/board');
const { money, countText } = require('../src/usage');
const providers = require('../src/providers');
const { open, waitFor, sh, PROJECT } = require('./fixtures/workspace');

const at = (time) => Date.parse(`2026-12-${time}:00+08:00`);
const use = (miss, hit, out, cost, model = 'deepseek-flash') => ({ model, miss, hit, out, cost });
const turn = (from, to, u, more) => ({ start: at(from), end: at(to), kind: 'turn', session: 's', provider: 'DeepSeek', deepSeek: true, use: [u], ...more });

function folder(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-bill-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

// ---------- The export, in the form DeepSeek gives since autumn 2026 ----------

const hour = (n) => String(n).padStart(2, '0');
const span = (day, h) => `2026-12-${day}T${hour(h)}:00:00+08:00,2026-12-${day}T${hour(h + 1)}:00:00+08:00`;
const amount = (day, h, key, hit, miss, out) =>
  [['input_cache_hit_tokens', '0.02', hit], ['input_cache_miss_tokens', '1', miss], ['output_tokens', '4', out], ['request_count', '', 5]]
    .map(([type, price, n]) => `account-7,${span(day, h)},deepseek-flash,${key},sk-masked,${type},${price},${n}`)
    .join('\r\n');
const cost = (day, h, cny, model = 'deepseek-flash') => `account-7,${span(day, h)},${model},Paid,${cny},CNY`;
const HOME = '"mac, home"';
const AMOUNTS =
  '\uFEFF' +
  [
    'user_id,start_time_iso,end_time_iso,model,api_key_name,api_key,type,price,amount',
    amount(21, 9, HOME, 100000, 50000, 10000),
    amount(21, 11, HOME, 200000, 0, 20000),
    amount(21, 12, HOME, 0, 100000, 20000),
    amount(21, 15, HOME, 0, 100000, 10000),
    amount(21, 15, 'phone', 0, 100000, 10000),
    amount(19, 8, 'phone', 0, 100000, 10000),
    amount(21, 20, 'phone', 0, 100000, 0),
  ].join('\r\n') +
  '\r\n';
const COSTS = [
  'user_id,start_time_iso,end_time_iso,model,wallet_type,cost,currency',
  ...[cost(21, 9, '0.0920000000000000'), cost(21, 11, '0.20'), cost(21, 12, '0.18'), cost(21, 15, '0.28'), cost(19, 8, '0.14'), cost(21, 20, '0.10'), cost(21, 20, '0.05', '')],
].join('\n');

// A ZIP archive of texts: { name: [text, compressed] }.
function zipOf(files) {
  const parts = [];
  const list = [];
  let at = 0;
  for (const [name, [text, compressed]] of Object.entries(files)) {
    const data = compressed ? zlib.deflateRawSync(text) : Buffer.from(text);
    const [local, entry] = [Buffer.alloc(30), Buffer.alloc(46)];
    local.write('PK\x03\x04', 'latin1');
    local.writeUInt16LE(name.length, 26);
    entry.write('PK\x01\x02', 'latin1');
    entry.writeUInt16LE(compressed ? 8 : 0, 10);
    entry.writeUInt32LE(data.length, 20);
    entry.writeUInt16LE(name.length, 28);
    entry.writeUInt32LE(at, 42);
    parts.push(local, Buffer.from(name), data);
    list.push(entry, Buffer.from(name));
    at += 30 + name.length + data.length;
  }
  const end = Buffer.alloc(22);
  end.write('PK\x05\x06', 'latin1');
  end.writeUInt16LE(Object.keys(files).length, 10);
  end.writeUInt32LE(at, 16);
  return Buffer.concat([...parts, ...list, end]);
}

test('costs: every charge is one record', (t) => {
  const dir = folder(t);
  const log = new TurnLog(dir);
  let changes = 0;
  log.listeners.add(() => (changes += 1));
  assert.equal(log.began(), null);
  const usage = { 'deepseek-flash[1m]': { inputTokens: 1000000, cacheReadInputTokens: 0, outputTokens: 0 } };
  const deepSeek = providers.deepSeek();
  const now = Date.now();
  const paid = providers.charge(deepSeek, usage, { kind: 'turn', start: now - 60000, session: 'abc' }, { turnLog: log });
  providers.charge(deepSeek, usage, { kind: 'title', start: now }, { turnLog: log });
  providers.charge(providers.ollama(), usage, { kind: 'incognito', start: now }, { turnLog: log });
  providers.charge(deepSeek, {}, { kind: 'turn', start: now }, { turnLog: log });
  const month = Month.of(Date.now());
  const kept = log.read(month);
  assert.equal(kept.length, 3, 'an empty one is none');
  assert.equal(changes, 3);
  const first = kept.find((r) => r.session === 'abc');
  assert.deepEqual(first.use, [use(1000000, 0, 0, paid, 'deepseek-flash')]);
  assert.ok(paid > 0 && Math.abs(first.start - (now - 60000)) < 1);
  assert.equal(kept.filter((r) => r.deepSeek).length, 2);

  fs.appendFileSync(log.file(month), '{"half\n');
  assert.equal(log.read(month).length, 3, 'a broken line costs only itself');
  log.add(turn('20T10:00', '20T10:01', use(1, 0, 0, 0)));
  assert.ok(log.read('2026-12').some((r) => r.start === at('20T10:00')));
  assert.equal(Month.of(Date.parse('2026-11-30T16:30:00Z')), '2026-12', "the month is Beijing's");
  assert.equal(Month.end('2026-12'), Date.parse('2026-12-31T16:00:00Z'));
  assert.deepEqual([Month.moved('2026-12', 1), Month.moved('2026-01', -1)], ['2027-01', '2025-12']);
  assert.deepEqual([0, 0.004, 1.5].map(money), ['¥0.00', '<¥0.01', '¥1.50']);
  assert.deepEqual([12, 1234, 2500000].map(countText), ['12', '1.2K', '2.5M']);
});

test("bill: DeepSeek's export is read", (t) => {
  const bill = parseExport([COSTS, AMOUNTS]);
  assert.equal(bill.length, 8);
  assert.deepEqual(keysOf(bill), ['mac, home', 'phone']);
  assert.deepEqual(bill.find((r) => r.start === at('21T09:00')), { start: at('21T09:00'), end: at('21T10:00'), model: 'deepseek-flash', key: 'mac, home', hit: 100000, miss: 50000, out: 10000, cost: 0.092 });
  const shared = bill.filter((r) => r.start === at('21T15:00'));
  assert.equal(shared.length, 2);
  for (const r of shared) assert.ok(Math.abs(r.cost - 0.14) < 1e-9, 'costs are shared out by key');

  assert.throws(() => parseExport([AMOUNTS]), /Only the tokens .*both CSV files/);
  assert.throws(() => parseExport([COSTS]), /Only the costs/);
  assert.throws(() => parseExport(['a,b\n1,2']), /not a usage export/);
  assert.throws(() => parseExport(['utc_date,amount\nx,1', 'utc_date,cost\nx,1']), /utc_date/);
  assert.throws(() => parseExport([AMOUNTS, COSTS.replaceAll('CNY', 'USD')]), /USD/);

  const dir = folder(t);
  const zip = path.join(dir, 'usage.ZIP');
  fs.writeFileSync(zip, zipOf({ 'export/amount-2026-12.csv': [AMOUNTS, true], 'export/cost-2026-12.csv': [COSTS, false], '__MACOSX/._cost.csv': ['x', false] }));
  assert.deepEqual(readExport([zip]), bill, 'the ZIP file reads the same');
  fs.writeFileSync(zip, 'no zip');
  assert.throws(() => readExport([zip]), /cannot be opened/);

  // Kept without the account and the key, and replaced by a later export.
  assert.equal(loadBill(dir, '2026-12'), null);
  assert.deepEqual(saveBill(dir, bill), ['2026-12']);
  assert.deepEqual(loadBill(dir, '2026-12'), bill);
  assert.doesNotMatch(fs.readFileSync(path.join(dir, 'bill-2026-12.json'), 'utf8'), /account-7|sk-masked/);
  const later = bill.filter((r) => r.start >= at('21T00:00')).map((r, i) => (i ? r : { ...r, miss: r.miss + 1 }));
  saveBill(dir, later);
  const kept = loadBill(dir, '2026-12');
  assert.equal(kept.length, 8, 'a later export replaces only its days');
  assert.equal(kept.find((r) => r.start === later[0].start).miss, later[0].miss);
});

test('bill: next to the record', () => {
  const bill = parseExport([COSTS, AMOUNTS]);
  const records = [
    turn('20T00:00', '20T00:00', use(0, 0, 1, 0)), // only to start the record
    turn('21T09:10', '21T09:20', use(30000, 100000, 5000, 0.052)),
    turn('21T09:30', '21T09:31', use(20000, 0, 5000, 0.04), { kind: 'title', session: undefined }),
    turn('21T11:50', '21T12:10', use(100000, 200000, 40000, 0.264)),
    turn('21T15:05', '21T15:30', use(100000, 0, 10000, 0.14)),
    turn('21T18:00', '21T18:01', use(100000, 0, 10000, 0.14)),
    turn('22T10:00', '22T10:01', use(100000, 0, 10000, 0.14)),
    turn('21T09:00', '21T09:01', use(5, 5, 5, 5), { deepSeek: false }),
  ];
  const began = at('20T00:00');
  const check = checkBill(records, bill, { began });
  const status = (time, c = check) => (c.blocks.find((b) => b.start === at(time)) || {}).status;
  assert.deepEqual(
    ['21T09:00', '20T00:00', '21T11:00', '21T15:00', '21T20:00', '21T18:00', '19T08:00', '22T10:00'].map((x) => status(x)),
    ['agrees', 'onlyHere', 'price', 'billMore', 'onlyBill', 'onlyHere', 'before', 'later']
  );
  assert.deepEqual([check.agreeing, check.turns], [2, 7]);
  assert.equal(check.blocks.find((b) => b.start === at('21T11:00')).end, at('21T13:00'), 'a turn across two hours joins them');
  assert.ok(Math.abs(check.bill - 1.042) < 1e-9 && Math.abs(check.fees - 0.05) < 1e-9);
  const own = checkBill(records, bill, { began, key: 'mac, home' });
  assert.deepEqual([status('21T15:00', own), status('21T20:00', own)], ['agrees', undefined]);
  assert.equal(status('21T15:00', checkBill([turn('21T15:05', '21T15:30', use(900000, 0, 10000, 1))], bill, { began })), 'hereMore');
});

test('costs: turns, side questions and small calls are recorded for whom they belong to', async (t) => {
  const c = open(t, { replies: [{ match: 'hello', say: 'Hi.' }] });
  c.store.openChat(PROJECT, 'hello there, my friend');
  const month = () => c.store.costs({});
  await waitFor(() => month().records.some((r) => r.kind === 'turn'), 'the turn');
  const r = month().records.find((x) => x.kind === 'turn');
  assert.equal(r.name, 'mine: Triage');
  assert.equal(r.project, PROJECT);
  assert.ok(r.start <= r.end && r.use[0].hit > 0);
  assert.deepEqual([month().check, month().isLast], [null, true]);

  // Neither has a turn of its own: what they used comes with the next result.
  const s = c.store.sessionFor(c.store.selection);
  s.openSince = null;
  const before = Date.now();
  s.askSide('and this?', c.store.activeProvider);
  assert.ok(s.openSince >= before);
  const stopped = s.openSince;
  s.turnStart = stopped - 5000;
  const claude = s.process;
  s.endRun();
  claude.kill();
  assert.equal(s.openSince, stopped, 'the earlier one stays');
  s.bgTasks = [{ id: 'x', role: 'coder' }];
  s.addCost({ modelUsage: { m: { inputTokens: 1e6 } } }, null);
  assert.ok(Math.abs(month().records.at(-1).start - stopped) < 1, 'the record covers all its use');
  assert.ok(s.openSince >= stopped, 'a sub-agent goes on');

  await providers.judgeDepth('Please find out why the build fails', c.store.activeProvider, c.store.keyStore, {
    ...c.store.callDeps,
    fetchImpl: async () => ({ status: 200, json: async () => ({ usage: { input_tokens: 7, output_tokens: 1 }, content: [{ text: 'low' }] }) }),
  });
  const small = month().records.at(-1);
  assert.deepEqual([small.kind, small.helper, small.name, small.session], ['depth', true, 'Unknown', undefined]);
});

test('weekly report: what git and the tasks say', async (t) => {
  const c = open(t, { project: { name: '小店' } });
  const { store, dir } = c;
  const now = Date.now();
  const today = Day.today();
  const week = weekOf(today);
  assert.equal(new Date(week.start).getDay(), 1);
  const lastWeek = week.start - 3 * 86400000;
  const inWeek = Math.max(week.start + 1000, now - 60000); // also in the week's first minutes
  const commit = (file, text, message, ms) => {
    fs.writeFileSync(path.join(dir, file), text);
    sh(dir, 'add', '-A');
    process.env.GIT_COMMITTER_DATE = new Date(ms).toISOString();
    sh(dir, 'commit', '-qm', message);
    delete process.env.GIT_COMMITTER_DATE;
    return sh(dir, 'rev-parse', 'HEAD');
  };
  sh(dir, 'commit', '-q', '--amend', '-m', 'first', '--date', new Date(lastWeek).toISOString());
  const old = commit('a.txt', '1\n', '旧的', lastWeek);
  const login = commit('登录.txt', '1\n2\n3\n', '修好登录\n\n登录页在断网时不再卡住。', inWeek);
  const cart = commit('a.txt', '2\n', '购物车加优惠码', inWeek);
  commit('b.txt', 'x\n', '手动改了说明', inWeek);

  let n = 0;
  const task = (title, phase, more = {}) => ({
    ...{ id: `T${++n}`, projectID: PROJECT, title, request: 'x', phase, worktree: path.join(dir, 'none'), branch: 'b', conversations: [], createdAt: inWeek },
    ...(phase === 'active' || phase === 'setup' ? {} : { closedAt: inWeek }),
    ...more,
  });
  store.tasks = [
    task('上周的事', 'merged', { closedAt: lastWeek, mergedCommit: old, createdAt: lastWeek }),
    task('修好登录', 'merged', { mergedCommit: login, lastWords: '不该出现', conversations: [{ id: 's1' }] }),
    task('购物车加优惠码', 'merged', { mergedCommit: cart, lastWords: '**加好了**，结账时可以填 `优惠码`。\n\n细节' }),
    task('换主题色', 'discarded'),
    task('查支付方式', 'discarded', { answered: true, lastWords: '用系统自带的就行。' }),
    task('导出订单', 'active', { plan: { parts: [{ title: 'a' }, { title: 'b' }], current: 1 } }),
    task('发邮件', 'setup', { queued: true }),
  ];
  const spent = (session, yuan) => store.turnLog.add({ start: inWeek, end: inWeek, kind: 'turn', project: PROJECT, session, provider: 'P', deepSeek: true, use: [use(1, 0, 0, yuan)] });
  spent('s1', 1.5);
  spent('chat', 0.5);

  const draft = await store.week({ projectId: PROJECT });
  const { text } = draft;
  for (const part of [
    '完成 2 个任务，改了 2 个文件（+4 −1 行），还有 2 个开着。',
    '1 个文件，+3 −0，约 ¥1.50)',
    '  登录页在断网时不再卡住。',
    '`登录.txt`',
    '它最后说：加好了，结账时可以填 优惠码。',
    '- 导出订单 (等你看，第 2 段，共 2 段)',
    '- 发邮件 (还没开始)',
    '## 查清楚的\n\n- 查支付方式：用系统自带的就行。',
    '## 放弃的\n\n- 换主题色',
    '- 手动改了说明',
    '约 ¥2.00',
  ]) assert.ok(text.includes(part), part + '\n' + text);
  for (const part of ['不该出现', '- 修好登录', '上周', '旧的']) assert.ok(!text.includes(part), part);

  const last = (await store.week({ projectId: PROJECT, day: Day.adding(-7, today) })).text;
  for (const part of ['完成 1 个任务', '上周的事']) assert.ok(last.includes(part), part + '\n' + last);
  for (const part of ['导出订单', '## 花费']) assert.ok(!last.includes(part), part);

  // The owner's version stays for this week, until they start over.
  assert.deepEqual([draft.edited, draft.isLast], [false, true]);
  store.keepWeek({ projectId: PROJECT, day: today, text: '我改的' });
  const kept = await store.week({ projectId: PROJECT, day: draft.day });
  assert.deepEqual([kept.text, kept.edited], ['我改的', true]);
  store.dropWeek({ projectId: PROJECT, day: draft.day });
  assert.equal((await store.week({ projectId: PROJECT })).text, text);
  assert.throws(() => store.keepWeek({ projectId: '../x', day: today, text: '' }));

  const empty = await weekReport({ project: { id: 'x', name: 'Shop', path: dir }, tasks: [], day: Day.adding(-60, today), turnLog: store.turnLog });
  assert.match(empty, /0 tasks finished[^]*No task was merged this week\./);
});
