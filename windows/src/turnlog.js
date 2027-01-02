'use strict';
// Every charge on a line of its own in `backroom-turns/<month>.jsonl`: when, what for, which project
// and conversation, tokens per model and cost. It holds no text: names are looked up when it is
// shown, so nothing of a deleted or incognito conversation stays behind. Mirrors TurnLog.swift.
//
// A record: { id, start, end, kind, project, session, provider, deepSeek, use: [{ model, miss, hit, out, cost }], worked },
// times in milliseconds here and in seconds in the file. `worked` is how long an agent was really at work in
// it, without waiting for the owner; older records do not have it. `start` is when the first request can have
// gone out, so all of the use lies in between. `miss`, `hit` and `out` are the tokens the provider
// had not cached, had cached, and wrote; `cost` is in CNY, with the prices of that moment.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

// 'turn' and 'incognito' are the owner's, the others small calls of Backroom's own.
const HELPERS = ['check', 'depth', 'title', 'handOff'];
const isHelper = (record) => HELPERS.includes(record.kind);

const sum = (list, of) => list.reduce((n, x) => n + of(x), 0);
const tokensOf = (use) => use.miss + use.hit + use.out;
const costOf = (record) => sum(record.use, (u) => u.cost);

// How long it worked, for outlook.js: never nothing, because that divides by it.
function workingOf(record) {
  const length = Math.max(record.end - record.start, 0);
  return Math.max(Math.min(record.worked ?? length, length), 1000);
}

// A calendar month in Beijing, which is how DeepSeek bills, written "2026-12". Beijing is always
// eight hours ahead.
const BEIJING = 8 * 3600000;
const Month = {
  of: (ms) => new Date(ms + BEIJING).toISOString().slice(0, 7),
  isValid: (id) => /^\d{4}-(0[1-9]|1[0-2])$/.test(String(id)),
  start: (id) => Date.parse(id + '-01T00:00:00Z') - BEIJING,
  moved(id, by) {
    const [y, m] = id.split('-').map(Number);
    return new Date(Date.UTC(y, m - 1 + by, 1)).toISOString().slice(0, 7);
  },
  end: (id) => Month.start(Month.moved(id, 1)),
};

function readLine(line) {
  try {
    const r = JSON.parse(line);
    if (!r || !(r.start <= r.end) || !Array.isArray(r.use)) return null;
    const n = (v) => Number(v) || 0;
    const use = r.use.map((u) => ({ model: String(u.model || ''), miss: n(u.miss), hit: n(u.hit), out: n(u.out), cost: n(u.cost) }));
    const { worked, ...rest } = r;
    return { ...rest, start: r.start * 1000, end: r.end * 1000, use, ...(typeof worked === 'number' ? { worked: worked * 1000 } : {}) };
  } catch {
    return null;
  }
}

class TurnLog {
  constructor(configDir) {
    this.folder = path.join(configDir, 'backroom-turns');
    this.listeners = new Set();
  }

  file(month) {
    return path.join(this.folder, month + '.jsonl');
  }

  add(record) {
    if (!(sum(record.use, tokensOf) > 0)) return;
    const line = { id: crypto.randomUUID().toUpperCase(), ...record, start: record.start / 1000, end: record.end / 1000 };
    if (typeof record.worked === 'number') line.worked = record.worked / 1000;
    try {
      fs.mkdirSync(this.folder, { recursive: true });
      // Appending, so that a long month costs no more than a short one, and a crash one line at most.
      fs.appendFileSync(this.file(Month.of(record.end)), JSON.stringify(line) + '\n', { mode: 0o600 });
    } catch {
      return; // no record is worth stopping a turn for
    }
    for (const tell of this.listeners) tell();
  }

  // The records that ended in a month, oldest first. A line that cannot be read is left out.
  read(month) {
    let text;
    try {
      text = fs.readFileSync(this.file(month), 'utf8');
    } catch {
      return [];
    }
    return text.split('\n').filter(Boolean).map(readLine).filter(Boolean).sort((a, b) => a.end - b.end);
  }

  // The records that ended in a span of time.
  between(from, to) {
    const out = [];
    for (let m = Month.of(from); Month.start(m) < to; m = Month.moved(m, 1)) out.push(...this.read(m).filter((r) => r.end >= from && r.end < to));
    return out;
  }

  // When recording began; null before the first record.
  began() {
    let files = [];
    try {
      files = fs.readdirSync(this.folder);
    } catch {}
    for (const f of files.sort()) {
      const month = f.slice(0, -6);
      const records = f.endsWith('.jsonl') && Month.isValid(month) ? this.read(month) : [];
      if (records.length) return records.reduce((first, r) => Math.min(first, r.start), Infinity);
    }
    return null;
  }
}

module.exports = { TurnLog, Month, isHelper, sum, tokensOf, costOf, workingOf };
