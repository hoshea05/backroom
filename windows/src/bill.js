'use strict';
// DeepSeek's own numbers, from the ZIP its usage page exports, and the comparison with Backroom's
// record. The export has one row per hour (older ones: per day), model and API key. It does not list
// single requests. Mirrors Bill.swift.
//
// A row: { start, end, model, key, miss, hit, out, cost }, times in milliseconds, cost in CNY. `model`
// is empty for fees that belong to none, such as web searches. The account and the key itself are
// never kept, only the key's name.

const fs = require('fs');
const path = require('path');
const { readJson, writeJson } = require('./jsonfile');
const { unzip } = require('./zip');
const { Month, sum, tokensOf } = require('./turnlog');

const HOUR = 3600000;

// MARK: Reading the export

// The rows in the ZIP, or in the two CSV files that are in it.
function readExport(files) {
  const texts = [];
  for (const file of files) {
    const data = fs.readFileSync(file);
    if (!/\.zip$/i.test(file)) {
      texts.push(data.toString('utf8'));
      continue;
    }
    try {
      for (const f of unzip(data, (name) => /\.csv$/i.test(name) && !name.includes('__MACOSX'))) texts.push(f.data.toString('utf8'));
    } catch {
      throw new Error('This ZIP file cannot be opened.');
    }
  }
  return parseExport(texts);
}

const time = (s) => (/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(Z|[+-]\d\d:?\d\d)$/.test(s || '') ? Date.parse(s) : NaN);

function parseExport(texts) {
  const tables = texts.map(table);
  const withColumn = (name) => tables.filter((t) => t.length && t[0][name] !== undefined).flat();
  const amounts = withColumn('amount');
  const costs = withColumn('cost');
  if (!amounts.length && !costs.length) throw new Error('This is not a usage export of DeepSeek, or it is empty.');
  if (!amounts.length || !costs.length) {
    throw new Error(`Only ${amounts.length ? 'the tokens' : 'the costs'} are in here. Choose the ZIP file, or both CSV files together.`);
  }
  // One hour of one model: its rows by key, and what each key's tokens are worth. The costs come per
  // model only, and are shared out by it.
  const slots = new Map();
  const slotOf = (r) => {
    const [start, end, model] = [time(r.start_time_iso), time(r.end_time_iso), r.model || ''];
    if (!(start < end)) {
      throw new Error('The export has a form Backroom does not know: no start_time_iso and end_time_iso. Its columns: ' + Object.keys(r).sort().join(', '));
    }
    const id = JSON.stringify([start, end, model]);
    if (!slots.has(id)) slots.set(id, { rows: new Map(), worth: new Map(), row: (key) => ({ start, end, model, key, miss: 0, hit: 0, out: 0, cost: 0 }) });
    return slots.get(id);
  };
  for (const r of amounts) {
    const s = slotOf(r);
    const key = r.api_key_name || '';
    const type = r.type || '';
    const n = Number(r.amount) || 0;
    if (!s.rows.has(key)) s.rows.set(key, s.row(key));
    const kind = type.includes('cache_hit') ? 'hit' : type.includes('cache_miss') ? 'miss' : type.includes('output') ? 'out' : null;
    if (kind) s.rows.get(key)[kind] += n;
    s.worth.set(key, (s.worth.get(key) || 0) + n * (Number(r.price) || 0));
  }
  for (const r of costs) {
    const currency = r.currency || 'CNY';
    if (currency !== 'CNY') throw new Error(`This bill is in ${currency}. Backroom counts in CNY and cannot compare them.`);
    const s = slotOf(r);
    if (!s.rows.size) s.rows.set('', s.row(''));
    const all = sum([...s.worth.values()], (v) => v);
    for (const [key, row] of s.rows) row.cost += (Number(r.cost) || 0) * (all > 0 ? (s.worth.get(key) || 0) / all : 1 / s.rows.size);
  }
  return [...slots.values()].flatMap((s) => [...s.rows.values()]).filter((r) => tokensOf(r) > 0 || r.cost > 0).sort(inOrder);
}

const compare = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const inOrder = (a, b) => a.start - b.start || compare(a.model, b.model) || compare(a.key, b.key);

// The lines of a CSV file by the names in its first line.
function table(text) {
  const lines = [[]];
  let field = '';
  let quoted = false;
  for (const c of text) {
    if (c === '"') quoted = !quoted;
    else if (quoted) field += c;
    else if (c === ',' || c === '\n') {
      lines[lines.length - 1].push(field);
      field = '';
      if (c === '\n') lines.push([]);
    } else if (c !== '\r' && c !== '\uFEFF') field += c;
  }
  lines[lines.length - 1].push(field);
  const names = lines[0].map((s) => s.trim().toLowerCase());
  return lines
    .slice(1)
    .filter((l) => l.length === names.length && !(l.length === 1 && !l[0]))
    .map((l) => Object.fromEntries(l.map((v, i) => [names[i], v])));
}

// MARK: Keeping it

const billFile = (folder, month) => path.join(folder, `bill-${month}.json`);

// The rows of a month, or null when no bill was imported.
function loadBill(folder, month) {
  const { rows } = readJson(billFile(folder, month), {});
  return Array.isArray(rows) ? rows : null;
}

// Puts an export into its months, which it returns. What an earlier one said about the same days is replaced.
function saveBill(folder, rows) {
  const from = rows.reduce((t, r) => Math.min(t, r.start), Infinity);
  const to = rows.reduce((t, r) => Math.max(t, r.end), -Infinity);
  const months = [...new Set(rows.map((r) => Month.of(r.start)))].sort();
  for (const month of months) {
    const old = (loadBill(folder, month) || []).filter((r) => r.end <= from || r.start >= to);
    const all = [...old, ...rows.filter((r) => Month.of(r.start) === month)].sort(inOrder);
    if (!writeJson(billFile(folder, month), { rows: all }, { mode: 0o600 })) throw new Error('The bill could not be saved.');
  }
  return months;
}

const keysOf = (rows) => [...new Set(rows.map((r) => r.key))].filter(Boolean).sort();

// MARK: Comparing

const near = (here, bill, least, part) => Math.abs(here - bill) <= Math.max(least, bill * part);
const tokensAgree = ({ here, bill }) =>
  // What only one side knows never agrees, however small it is.
  tokensOf(here) > 0 === tokensOf(bill) > 0 && ['miss', 'hit', 'out'].every((k) => near(here[k], bill[k], 50, 0.01));
const costAgrees = ({ here, bill }) => near(here.cost, bill.cost, 0.01, 0.02);

// Backroom's record of a month next to the bill.
//
// The bill counts whole hours, so a turn is compared together with everything else in its hours.
// Hours that a turn runs across are taken as one block; in a block that agrees, every turn does.
//
// Returns { blocks: [{ start, end, turns, lines: [{ model, here, bill }], status, here, bill }], fees, bill, turns,
// agreeing }. `began`: when Backroom started to keep records. `key`: only this API key of the bill.
function checkBill(records, billRows, { began = null, key = null } = {}) {
  const all = key === null ? billRows : billRows.filter((r) => r.key === key);
  const fees = sum(all.filter((r) => !r.model), (r) => r.cost);
  const rows = all.filter((r) => r.model);
  const mine = records.filter((r) => r.deepSeek);
  const span = (t) => {
    const start = Math.floor(t.start / HOUR) * HOUR;
    return { start, end: Math.max(Math.ceil(t.end / HOUR) * HOUR, start + HOUR) };
  };

  const blocks = [];
  for (const { start, end } of [...rows, ...mine.map(span)].sort((a, b) => a.start - b.start || a.end - b.end)) {
    const last = blocks[blocks.length - 1];
    if (last && start < last.end) last.end = Math.max(last.end, end);
    else blocks.push({ start, end, turns: [], models: new Map() });
  }
  const at = (ms) => {
    let [low, high] = [0, blocks.length - 1];
    while (low < high) {
      const mid = Math.ceil((low + high) / 2);
      if (blocks[mid].start <= ms) low = mid;
      else high = mid - 1;
    }
    return blocks[low];
  };
  const add = (block, model, side, use) => {
    const none = () => ({ miss: 0, hit: 0, out: 0, cost: 0 });
    if (!block.models.has(model)) block.models.set(model, { model, here: none(), bill: none() });
    const line = block.models.get(model)[side];
    for (const k of Object.keys(line)) line[k] += use[k];
  };
  for (const t of mine) {
    const block = at(span(t).start);
    block.turns.push(t);
    for (const u of t.use) add(block, u.model, 'here', u);
  }
  for (const r of rows) add(at(r.start), r.model, 'bill', r);

  // The export is made at some moment; later hours are simply not in it yet.
  const billEnd = billRows.reduce((t, r) => Math.max(t, r.end), -Infinity);
  const done = blocks.map(({ models, ...b }) => {
    const lines = [...models.values()].sort((x, y) => compare(x.model, y.model));
    const block = { ...b, lines, here: sum(lines, (l) => l.here.cost), bill: sum(lines, (l) => l.bill.cost) };
    return { ...block, status: statusOf(block, began, billEnd) };
  });
  return {
    blocks: done,
    fees,
    bill: fees + sum(done, (b) => b.bill),
    turns: mine.length,
    agreeing: sum(done.filter((b) => b.status === 'agrees'), (b) => b.turns.length),
  };
}

function statusOf(b, began, billEnd) {
  if (b.lines.every(tokensAgree)) return b.lines.every(costAgrees) ? 'agrees' : 'price';
  const [bill, here] = ['bill', 'here'].map((side) => sum(b.lines, (l) => tokensOf(l[side])));
  if (bill > here && (began === null || b.start < began)) return 'before';
  if (!b.turns.length) return 'onlyBill';
  if (b.start >= billEnd) return 'later';
  return bill === 0 ? 'onlyHere' : bill > here ? 'billMore' : 'hereMore';
}

module.exports = { readExport, parseExport, loadBill, saveBill, keysOf, checkBill };
