'use strict';
// The part of AppStore behind the two windows about what was done: costs next to the bill, and the
// weekly report. Mirrors CostsView.swift and WeekReportView.swift; the window's files only draw.

const fs = require('fs');
const path = require('path');
const { Month, isHelper, costOf } = require('./turnlog');
const { readExport, loadBill, saveBill, keysOf, checkBill } = require('./bill');
const { weekReport, weekOf } = require('./weekreport');
const { Day } = require('./board');

module.exports = {
  // MARK: Costs and Bill

  // A month's records with names, and next to the bill once that is imported. `key`: only this API
  // key of the bill.
  costs({ month, key = null } = {}) {
    const now = Month.of(Date.now());
    const m = Month.isValid(month) && month <= now ? month : now;
    // A turn that runs into the next month is written down there.
    const next = this.turnLog.read(Month.moved(m, 1)).filter((r) => r.start < Month.end(m));
    const names = this.chargeNames();
    const records = [...this.turnLog.read(m), ...next].map((r) => ({ ...r, helper: isHelper(r), name: names(r) }));
    const began = this.turnLog.began();
    const rows = loadBill(this.turnLog.folder, m);
    const keys = rows ? keysOf(rows) : [];
    const only = keys.includes(key) ? key : null;
    return { month: m, isLast: m === now, before: Month.moved(m, -1), after: Month.moved(m, 1), began, records, keys, key: only, check: rows && checkBill(records, rows, { began, key: only }) };
  },

  // What a record is called in the list.
  chargeNames() {
    const projects = new Map(this.allProjects.map((p) => [p.id, p]));
    const titles = new Map();
    for (const p of this.allProjects) for (const s of this.sessionLists[p.id] || []) titles.set(s.id, s.title);
    for (const p of this.projects) if (p.triageSession) titles.set(p.triageSession, 'Triage');
    for (const t of this.tasks) for (const c of t.conversations) titles.set(c.id, t.title);
    return (r) => {
      if (r.kind === 'incognito') return 'Incognito session';
      const project = (projects.get(r.project) || {}).name;
      if (!r.session) return project || 'Unknown';
      const title = titles.get(r.session) || 'Deleted conversation';
      return project ? `${project}: ${title}` : title;
    };
  },

  // What the last seven days cost, and the threads that cost the most: { total, top: [{ title,
  // project, place, cost }] }. `place` is a selection, { chat: project id }, or null when it cannot be
  // opened.
  usageWeek(most = 5) {
    const now = Date.now();
    const tasks = new Map(this.tasks.flatMap((t) => t.conversations.map((c) => [c.id, t])));
    const items = new Map();
    let total = 0;
    for (const r of this.turnLog.between(now - 7 * 86400000, now + 60000)) {
      const cost = costOf(r);
      const item = this.chargedTo(r, tasks.get(r.session));
      if (!items.has(item.id)) items.set(item.id, { ...item, cost: 0 });
      items.get(item.id).cost += cost;
      total += cost;
    }
    const top = [...items.values()].filter((i) => i.cost > 0).sort((a, b) => b.cost - a.cost || (a.id < b.id ? -1 : 1));
    return { total, top: top.slice(0, most) };
  },

  chargedTo(r, task) {
    if (r.kind === 'incognito') return { id: 'incognito', title: 'Incognito sessions', project: null, place: null };
    const p = this.project(r.project);
    const project = p && p.name;
    if (task) return { id: task.id, title: task.title, project, place: { kind: 'task', projectId: task.projectID, id: task.id } };
    if (!r.session) return { id: 'other', title: 'Backroom’s own small calls', project: null, place: null };
    const owner = this.projects.find((x) => x.triageSession === r.session);
    if (owner) return { id: 'triage' + owner.id, title: `Triage, ${owner.name}`, project: owner.name, place: { chat: owner.id } };
    const s = p && (this.sessionLists[p.id] || []).find((x) => x.id === r.session);
    if (s) return { id: s.id, title: s.title, project, place: { kind: 'session', projectId: p.id, id: s.id } };
    // Gone: together, by project.
    return { id: 'past' + (p ? p.id : ''), title: p ? `Other conversations, ${project}` : 'Other conversations', project, place: null };
  },

  // Returns the months the export is about; throws the reason when it cannot be used.
  importBill(files) {
    const months = saveBill(this.turnLog.folder, readExport(files.map(String)));
    if (!months.length) throw new Error('There is no use in this export.');
    return months;
  },

  // MARK: Weekly report

  // The draft for the week `day` is in: the owner's changed one if there is one, or a new one.
  async week({ projectId, day } = {}) {
    const projects = this.projects.map(({ id, name }) => ({ id, name }));
    const project = this.projects.find((p) => p.id === projectId) || this.projects.find((p) => p.id === this.page) || this.projects[0];
    const d = Number.isNaN(Day.number(day)) ? Day.today() : day;
    const { start, end } = weekOf(d);
    const week = { projects, projectId: project ? project.id : null, day: Day.text(new Date(start)), end: Day.text(new Date(end - 1000)), isLast: end > Date.now() };
    if (!project) return week;
    const name = `${project.name} ${week.day}.md`;
    try {
      return { ...week, name, text: fs.readFileSync(this.weekFile(project.id, d), 'utf8'), edited: true };
    } catch {}
    const tasks = this.tasks.filter((t) => t.projectID === project.id).map((t) => ({ ...t, state: this.stateOf(t) }));
    return { ...week, name, text: await weekReport({ project, tasks, day: d, turnLog: this.turnLog }), edited: false };
  },

  weekFile(projectId, day) {
    if (!this.projects.some((p) => p.id === projectId) || Number.isNaN(Day.number(day))) throw new Error('No such report.');
    return path.join(this.paths.configDir, 'backroom-weeks', `${projectId}-${Day.text(new Date(weekOf(day).start))}.md`);
  },

  // Keeps the owner's version, until they start over.
  keepWeek({ projectId, day, text }) {
    const file = this.weekFile(projectId, day);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file + '.tmp', String(text));
    fs.renameSync(file + '.tmp', file);
  },

  dropWeek({ projectId, day }) {
    fs.rmSync(this.weekFile(projectId, day), { force: true });
  },
};
