'use strict';
// How long the balance lasts. Money goes in bursts: in a week of real records 4 hours took half of
// it. So it is counted in hours of work, not in days, as a range from a busy hour to an average one;
// and when the last half hour of work was dearer than usual, by that speed. Mirrors Outlook.swift.
//
// The clock runs only while an agent works: time in which nothing was at work is taken out, also
// between two turns of the same hour, so being idle never changes the numbers. Agents at work at the
// same time share the clock.

const { costOf, workingOf } = require('./turnlog');

const DAYS = 14;
const HOUR = 3600000;
// What counts as the latest speed.
const LATEST = HOUR / 2;

// From the records of every turn (see turnlog.js), in CNY per hour of work: { average, busy (one in ten
// is dearer), dearest, current (in the last half hour of work, however long ago that was; a turn counts
// once it has ended) }. null until there are a few hours of work to go by.
function outlookOf(records, now = Date.now()) {
  // Every turn adds its speed where it starts and takes it away where it ends.
  const marks = [];
  for (const r of records) {
    if (!r.deepSeek || r.end <= now - DAYS * 24 * HOUR || r.end > now + 60000) continue;
    const length = workingOf(r);
    const speed = costOf(r) / length;
    marks.push({ at: r.end - length, speed, turns: 1 }, { at: r.end, speed: -speed, turns: -1 });
  }
  marks.sort((a, b) => a.at - b.at);
  // Stretches of work, oldest first, with what was idle between them left out.
  const stretches = [];
  let speed = 0;
  let turns = 0;
  marks.forEach((m, i) => {
    const time = turns > 0 ? m.at - marks[i - 1].at : 0;
    if (time > 0) stretches.push({ time, cost: speed * time });
    turns += m.turns;
    speed = turns === 0 ? 0 : speed + m.speed;
  });
  const worked = stretches.reduce((n, s) => n + s.time, 0);
  if (worked < 3 * HOUR) return null;
  const average = (stretches.reduce((n, s) => n + s.cost, 0) / worked) * HOUR;
  const hours = pieces(stretches, HOUR).sort((a, b) => a - b);
  const [current = average] = pieces(stretches, LATEST);
  return { average, busy: hours[Math.round((hours.length - 1) * 0.9)], dearest: hours[hours.length - 1], current };
}

// What an hour cost in every whole piece of work of this size, the newest first.
function pieces(stretches, size) {
  const out = [];
  let time = 0;
  let cost = 0;
  for (const s of [...stretches].reverse()) {
    let left = s.time;
    while (left > 0) {
      const part = Math.min(left, size - time);
      time += part;
      cost += (s.cost * part) / s.time;
      left -= part;
      if (time < size - 1) continue;
      out.push((cost / size) * HOUR);
      time = 0;
      cost = 0;
    }
  }
  return out;
}

function span(hours) {
  if (hours < 1) return `${Math.max(1, Math.round(hours * 60))} min`;
  return hours < 3 ? `${hours.toFixed(1)} h` : `${Math.round(hours)} h`;
}

// { short: a few words, e.g. "≈ 5–17 h of work", note: what that means, in one sentence, detail, low:
// it could be gone within two hours }
function outlookText(o, balance) {
  if (!o || !(balance > 0) || !(o.average > 0)) return null;
  const yuan = (v) => '¥' + v.toFixed(2);
  const usual = `An hour of work costs about ${yuan(o.average)} on average and ${yuan(o.busy)} when it is busy; the dearest of the last ${DAYS} days cost ${yuan(o.dearest)}. An estimate, not a limit.`;
  // A hair above the average is not a burst.
  if (o.current > o.average * 1.1) {
    const left = balance / o.current;
    return {
      short: `≈ ${span(left)} at this speed`,
      note: 'Working time only, at the speed of your last 30 minutes of work. Idle time doesn’t count.',
      detail: `${yuan(o.current)} an hour in the last 30 minutes of work. ${usual}`,
      low: left < 2,
    };
  }
  const few = balance / Math.max(o.busy, o.average);
  const [a, b] = [span(few), span(balance / o.average)];
  const range = a === b ? a : few >= 3 ? `${Math.round(few)}–${b}` : `${a} – ${b}`;
  return {
    short: `≈ ${range} of work`,
    note: 'Working time only: less when it is busy, more on average. Idle time doesn’t count.',
    detail: usual,
    low: few < 2,
  };
}

module.exports = { DAYS, outlookOf, outlookText };
