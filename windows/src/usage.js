'use strict';
// Estimated daily spend history (~/.claude-ds/backroom-usage.json) for the balance ETA.
// Mirrors Sources/Backroom/UsageLog.swift.
//
// Spend from other Backrooms on the tailnet is merged in: every host/ping exposes its raw
// local daily map (`days()`), each machine keeps the other machines' maps in
// `backroom-usage-peers.json`, and `combinedDays()` sums local + peers so the pace/ETA is
// one shared calculation whichever machine you look at. Peers never exchange merged totals
// (that would double count).

const fs = require('fs');
const path = require('path');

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

// Keeps only finite numeric day -> CNY entries (from JSON or a peer).
function cleanDays(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return {};
  const out = {};
  for (const [k, v] of Object.entries(raw)) {
    if (typeof v === 'number' && Number.isFinite(v)) out[k] = v;
  }
  return out;
}

function sameDays(a, b) {
  if (!a || !b) return false;
  const ak = Object.keys(a);
  const bk = Object.keys(b);
  if (ak.length !== bk.length) return false;
  return ak.every((k) => Object.prototype.hasOwnProperty.call(b, k) && a[k] === b[k]);
}

class UsageLog {
  constructor(configDir) {
    this.file = path.join(configDir, 'backroom-usage.json');
    this.peersFile = path.join(configDir, 'backroom-usage-peers.json');
    this.cache = null;
    this.peersCache = null;
  }

  load() {
    if (this.cache) return this.cache;
    try {
      const d = cleanDays(JSON.parse(fs.readFileSync(this.file, 'utf8')));
      this.cache = d;
    } catch {
      this.cache = {};
    }
    return this.cache;
  }

  save(d) {
    this.cache = d;
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      fs.writeFileSync(this.file, JSON.stringify(sortedObject(d), null, 2));
    } catch {
      // ignore
    }
  }

  loadPeers() {
    if (this.peersCache) return this.peersCache;
    try {
      const raw = JSON.parse(fs.readFileSync(this.peersFile, 'utf8'));
      const out = {};
      if (raw && typeof raw === 'object' && !Array.isArray(raw)) {
        for (const [id, days] of Object.entries(raw)) out[id] = cleanDays(days);
      }
      this.peersCache = out;
    } catch {
      this.peersCache = {};
    }
    return this.peersCache;
  }

  savePeers(peers) {
    this.peersCache = peers;
    try {
      fs.mkdirSync(path.dirname(this.peersFile), { recursive: true });
      const sorted = {};
      for (const id of Object.keys(peers).sort()) sorted[id] = sortedObject(peers[id]);
      fs.writeFileSync(this.peersFile, JSON.stringify(sorted, null, 2));
    } catch {
      // ignore
    }
  }

  // This machine's own daily spend (raw, never merged). Sent in /ping and host state.
  days() {
    return { ...this.load() };
  }

  // Stores the last seen raw daily map of another machine (keyed by its Tailscale id).
  // No-op when unchanged so the file is not rewritten on every 15 s poll.
  mergePeer(id, days) {
    if (!id || typeof id !== 'string') return false;
    if (!days || typeof days !== 'object' || Array.isArray(days)) return false;
    const clean = cleanDays(days);
    const peers = { ...this.loadPeers() };
    if (sameDays(peers[id], clean)) return false;
    peers[id] = clean;
    this.savePeers(peers);
    return true;
  }

  // Local daily spend plus every known peer's daily spend, summed per day.
  combinedDays() {
    const sum = { ...this.load() };
    for (const days of Object.values(this.loadPeers())) {
      for (const [day, cost] of Object.entries(days)) sum[day] = (sum[day] || 0) + cost;
    }
    return sum;
  }

  add(cost, date = new Date()) {
    if (!(cost > 0)) return;
    const d = { ...this.load() };
    const key = dayKey(date);
    d[key] = (d[key] || 0) + cost;
    this.save(d);
  }

  dailyPace(now = new Date(), window = 7, days = null) {
    const d = days || this.load();
    if (!d || Object.keys(d).length === 0) return null;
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

  // The shared pace across this machine and every known peer.
  combinedPace(now = new Date(), window = 7) {
    return this.dailyPace(now, window, this.combinedDays());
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

module.exports = { UsageLog, dayKey, formatETA, eta, cleanDays };
