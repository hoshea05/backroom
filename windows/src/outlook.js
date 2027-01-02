'use strict';
// How long the balance lasts. Money goes in bursts: in a week of real records 4 hours took half of
// it. So it is counted in hours of work, not in days, as a range from a busy hour to an average one;
// and while money goes fast right now, by that speed. Mirrors Outlook.swift.

const DAYS = 14;
const HOUR = 3600000;
// What counts as "right now".
const WINDOW = HOUR / 2;
// Less than this in an hour was a title or a check, not work.
const LEAST = 0.05;

const costOf = (r) => r.use.reduce((n, u) => n + u.cost, 0);

// From the records of every turn (see turnlog.js), in CNY per clock hour in which the model worked:
// { average, busy (one in ten is dearer), dearest, current (right now; null when nothing was spent in
// the last minutes) }. null until there are a few hours of work to go by.
function outlookOf(records, now = Date.now()) {
  const hours = new Map();
  let recent = 0;
  for (const r of records) {
    if (!r.deepSeek || r.end <= now - DAYS * 24 * HOUR || r.end > now + 60000) continue;
    const cost = costOf(r);
    // A long turn did not cost everything in its last minute.
    const length = Math.max(r.end - Math.min(r.start, r.end), 1000);
    const first = r.end - length;
    for (let h = Math.floor(first / HOUR); h <= Math.floor(r.end / HOUR); h += 1) {
      const part = Math.min(r.end, (h + 1) * HOUR) - Math.max(first, h * HOUR);
      if (part > 0) hours.set(h, (hours.get(h) || 0) + (cost * part) / length);
    }
    recent += (cost * Math.max(0, r.end - Math.max(first, now - WINDOW))) / length;
  }
  const work = [...hours.values()].filter((v) => v >= LEAST).sort((a, b) => a - b);
  if (work.length < 5) return null;
  return {
    average: work.reduce((n, v) => n + v, 0) / work.length,
    busy: work[Math.round((work.length - 1) * 0.9)],
    dearest: work[work.length - 1],
    current: recent >= LEAST ? (recent * HOUR) / WINDOW : null,
  };
}

function span(hours) {
  if (hours < 1) return `${Math.max(1, Math.round(hours * 60))} min`;
  return hours < 3 ? `${hours.toFixed(1)} h` : `${Math.round(hours)} h`;
}

// { short: a few words, e.g. "≈ 5–17 h of work", detail, low: it could be gone within two hours }
function outlookText(o, balance) {
  if (!o || !(balance > 0) || !(o.average > 0)) return null;
  const yuan = (v) => '¥' + v.toFixed(2);
  const usual = `Only hours with work count. One costs about ${yuan(o.average)} on average and ${yuan(o.busy)} when it is busy; the dearest of the last ${DAYS} days cost ${yuan(o.dearest)}. An estimate, not a limit.`;
  if (o.current && o.current > o.average) {
    const left = balance / o.current;
    return { short: `≈ ${span(left)} at this speed`, detail: `${yuan(o.current)} an hour in the last 30 minutes. ${usual}`, low: left < 2 };
  }
  const few = balance / Math.max(o.busy, o.average);
  const [a, b] = [span(few), span(balance / o.average)];
  const range = a === b ? a : few >= 3 ? `${Math.round(few)}–${b}` : `${a} – ${b}`;
  return { short: `≈ ${range} of work`, detail: usual, low: few < 2 };
}

module.exports = { DAYS, outlookOf, outlookText };
