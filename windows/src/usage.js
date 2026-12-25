'use strict';
// Estimated daily spend history (~/.claude-ds/backroom-usage.json) for the balance ETA.
// Mirrors Sources/Backroom/UsageLog.swift.

const path = require('path');
const { readSaved, writeJson } = require('./jsonfile');

function dayKey(date) {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

function sortedObject(d) {
  const sorted = {};
  for (const k of Object.keys(d).sort()) sorted[k] = d[k];
  return sorted;
}

// Keeps only finite numeric day -> CNY entries.
function cleanDays(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return {};
  const out = {};
  for (const [k, v] of Object.entries(raw)) {
    if (typeof v === 'number' && Number.isFinite(v)) out[k] = v;
  }
  return out;
}

class UsageLog {
  constructor(configDir) {
    this.file = path.join(configDir, 'backroom-usage.json');
    this.cache = null;
  }

  load() {
    if (!this.cache) this.cache = cleanDays(readSaved(this.file, {}));
    return this.cache;
  }

  save(d) {
    this.cache = d;
    writeJson(this.file, sortedObject(d), { indent: 2 });
  }

  add(cost, date = new Date()) {
    if (!(cost > 0)) return;
    const d = { ...this.load() };
    const key = dayKey(date);
    d[key] = (d[key] || 0) + cost;
    this.save(d);
  }

  dailyPace(now = new Date(), window = 7) {
    const d = this.load();
    if (Object.keys(d).length === 0) return null;
    let oldest = null;
    for (let i = 0; i < window; i++) {
      const day = new Date(now);
      day.setDate(day.getDate() - i);
      if (d[dayKey(day)] !== undefined) oldest = i;
    }
    if (oldest === null) return null;
    let sum = 0;
    for (let i = 0; i <= oldest; i++) {
      const day = new Date(now);
      day.setDate(day.getDate() - i);
      sum += d[dayKey(day)] || 0;
    }
    // Count today by the part that has passed, not as a whole day: at the start of a day
    // (or on the first day of use) averaging a nearly empty day with full ones would halve
    // the pace and make the ETA look longer than it is.
    const startOfDay = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const elapsedToday = Math.max((now.getTime() - startOfDay.getTime()) / 86400000, 1 / 1440);
    // First day only: in the first hour there is too little of the day to extrapolate from,
    // so return null and let the session's own burn rate answer instead.
    if (oldest === 0 && elapsedToday < 1 / 24) return null;
    const perDay = sum / (oldest + elapsedToday);
    return perDay > 0 ? { perDay, days: oldest + 1 } : null;
  }
}

function formatETA(days) {
  if (days * 1440 < 1) return '~1m';
  if (days >= 1) {
    const whole = Math.floor(days);
    const h = Math.floor((days - whole) * 24);
    return h > 0 ? `~${whole}d ${h}h` : `~${whole}d`;
  }
  const minutes = Math.floor(days * 1440);
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  if (h > 0) return m > 0 ? `~${h}h ${m}m` : `~${h}h`;
  return `~${m}m`;
}

function eta(balance, sessionCost, activeSeconds, pace) {
  if (!(balance > 0)) return null;
  if (pace && pace.perDay > 0) {
    const label = pace.days === 1 ? "today's pace" : `${pace.days}-day avg`;
    return {
      text: formatETA(balance / pace.perDay),
      detail: `at ¥${pace.perDay.toFixed(2)}/day (${label})`,
    };
  }
  if (!(sessionCost > 0) || !(activeSeconds >= 60)) return null;
  const perHour = sessionCost / (activeSeconds / 3600);
  if (!(perHour > 0)) return null;
  return {
    text: formatETA(balance / perHour / 24) + ' active',
    detail: `at this session's pace (¥${perHour.toFixed(2)}/h active)`,
  };
}

// Amounts and tokens the way every window writes them.
const money = (v) => (v > 0 && v < 0.01 ? '<¥0.01' : '¥' + v.toFixed(2));
const countText = (n) => (n >= 1e6 ? (n / 1e6).toFixed(1) + 'M' : n >= 1000 ? (n / 1000).toFixed(1) + 'K' : String(Math.floor(n)));

module.exports = { money, countText, UsageLog, dayKey, formatETA, eta };
