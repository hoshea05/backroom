'use strict';
// Turns Claude Code's running totals into what one turn used. Mirrors UsageMeter.swift.
//
// `modelUsage` in a `result` is a running total, and a resumed conversation goes on from the
// total its transcript saved. That total is of earlier turns, so the first result after a resume
// must not be charged as a whole. A process that was killed did not save, so its total can also
// start lower.

const fs = require('fs');

const KEYS = ['inputTokens', 'cacheReadInputTokens', 'outputTokens'];

const isMap = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
const count = (u, key) => Number(u && u[key]) || 0;

// A total that is lower than before was started again, so all of it is new.
function minus(total, before) {
  const out = {};
  for (const [model, u] of Object.entries(total)) {
    out[model] = {};
    for (const key of KEYS) {
      const now = count(u, key);
      const then = count(before[model], key);
      out[model][key] = now >= then ? now - then : now;
    }
  }
  return out;
}

class UsageMeter {
  constructor() {
    // The total of the last result, also when that came from an earlier process.
    this.last = {};
    // This process has not finished a turn yet.
    this.first = true;
  }

  processStarted() {
    this.first = true;
  }

  // What to charge for one result. `saved` reads the total the conversation was resumed with; it
  // is only asked when Claude Code (before about 2.1.330) does not say what is new by itself.
  charge(result, saved = () => ({})) {
    const total = result && result.modelUsage;
    if (!isMap(total)) return {};
    // Claude Code may report nothing at all when it fails; the next total goes on from before.
    if (!Object.values(total).some((u) => KEYS.some((k) => count(u, k) > 0))) return {};
    const { last, first } = this;
    this.last = total;
    this.first = false;
    const said = result.model_usage_since_last_result;
    const fresh = isMap(said) ? said : minus(total, first ? saved() : last);
    if (!first || !Object.keys(last).length) return fresh;
    // The process before this one was stopped during a turn, which had no result: its use is in
    // the total this one started with, on top of the last result.
    const start = minus(total, fresh);
    const goesOn = Object.entries(last).every(([model, u]) => KEYS.every((k) => count(start[model], k) >= count(u, k)));
    return goesOn ? minus(total, last) : fresh;
  }
}

// The total Claude Code saved in a transcript when it last stopped; empty if there is none.
function savedTotal(file) {
  if (!file) return {};
  try {
    const data = fs.readFileSync(file);
    const start = data.lastIndexOf('{"type":"cost-state"');
    if (start < 0) return {};
    const end = data.indexOf(0x0a, start);
    const o = JSON.parse(data.subarray(start, end < 0 ? data.length : end).toString('utf8'));
    return isMap(o.modelUsage) ? o.modelUsage : {};
  } catch {
    return {};
  }
}

module.exports = { UsageMeter, savedTotal };
