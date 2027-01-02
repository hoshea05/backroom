'use strict';
// A project's week on one page, put together from what Backroom and git know. No model writes it, so
// nothing in it is made up; the owner edits the draft. Mirrors WeekReport.swift.

const { run } = require('./worktree');
const { STATE_LABELS, isOpen } = require('./taskstore');
const { Day } = require('./board');
const { sum, costOf } = require('./turnlog');
const { money } = require('./usage');

const MOST_ITEMS = 12;
const MOST_COMMITS = 8;
const STATES_ZH = {
  waiting: '还没开始',
  proHold: '等你选模型',
  working: '正在做',
  settingUp: '正在做',
  needsYou: '等你回答',
  ready: '等你看',
  interrupted: '中断了',
  setupFailed: '没能开始',
};
const isChinese = (s) => /[\u4E00-\u9FFF]/.test(s);

// The week a day ("2026-12-25") is in, Monday to Sunday: { start, end } in milliseconds.
function weekOf(day) {
  const monday = Day.date(day);
  monday.setDate(monday.getDate() - ((monday.getDay() + 6) % 7));
  const next = new Date(monday);
  next.setDate(next.getDate() + 7);
  return { start: monday.setHours(0, 0, 0, 0), end: next.setHours(0, 0, 0, 0) };
}

// The first line that says something, without Markdown marks and not longer than a sentence or two.
function short(text) {
  const line = String(text || '').split(/\r?\n/).map((l) => l.trim()).find((l) => l && !l.startsWith('```') && !l.startsWith('|')) || '';
  const plain = [...line.replace(/\*\*|`/g, '').replace(/^[#>\-* ]+|[#>\-* ]+$/g, '')];
  return plain.length > 140 ? plain.slice(0, 140).join('') + '…' : plain.join('');
}

// MARK: Git

// What a commit changed and says below its title: { files, added, removed, body }, or null.
async function commitChange(commit, dir) {
  const r = await run(['-c', 'core.quotePath=false', 'show', '--no-renames', '--numstat', '--format=%b%x00', commit], dir);
  const cut = r.out.indexOf('\0');
  if (!r.ok || cut < 0) return null;
  const c = { files: [], added: 0, removed: 0, body: r.out.slice(0, cut).trim() };
  for (const line of r.out.slice(cut + 1).split('\n')) {
    const [added, removed, ...name] = line.split('\t');
    if (!name.length) continue;
    c.added += Number(added) || 0;
    c.removed += Number(removed) || 0;
    c.files.push(name.join('\t'));
  }
  return c;
}

// The titles of the commits on the project's branch in this week that no task made, newest first.
async function otherCommits(project, { start, end }, mine) {
  const r = await run(
    ['log', project.baseBranch || 'HEAD', '--no-merges', '--since=' + new Date(start).toISOString(), '--until=' + new Date(end - 1000).toISOString(), '--format=%H%x09%s', '--', '.'],
    project.path
  );
  if (!r.ok) return [];
  return r.out.split('\n').filter(Boolean).map((l) => [l.slice(0, l.indexOf('\t')), l.slice(l.indexOf('\t') + 1)]).filter(([hash]) => !mine.has(hash)).map(([, title]) => title);
}

// MARK: The draft

// `tasks`: the project's, each with its `state`. `day`: any day of the week. Chinese when the project
// or one of its tasks has a Chinese name.
async function weekReport({ project, tasks, day, turnLog }) {
  const week = weekOf(day);
  const { start, end } = week;
  const zh = [project.name, ...tasks.map((t) => t.title)].some(isChinese);
  const say = (cn, en) => (zh ? cn : en);
  const s = (n) => (n === 1 ? '' : 's');
  const dayFormat = new Intl.DateTimeFormat(zh ? 'zh-CN' : 'en-US', { month: zh ? 'long' : 'short', day: 'numeric' });
  const dayText = (ms) => dayFormat.format(ms);

  const closed = tasks.filter((t) => !isOpen(t) && t.closedAt >= start && t.closedAt < end).sort((a, b) => a.closedAt - b.closedAt);
  const done = closed.filter((t) => t.phase === 'merged');
  // Closed with an answer instead of changes, e.g. something that was looked up.
  const answered = closed.filter((t) => t.phase === 'discarded' && t.answered);
  const discarded = closed.filter((t) => t.phase === 'discarded' && !t.answered);
  const open = tasks.filter((t) => isOpen(t) && t.createdAt < end);

  const changes = [];
  for (const t of done) changes.push(t.mergedCommit ? await commitChange(t.mergedCommit, project.path) : null);
  const others = await otherCommits(project, week, new Set(done.map((t) => t.mergedCommit)));
  // A task may have begun before this week, and cost something then.
  const records = turnLog.between(done.reduce((ms, t) => Math.min(ms, t.createdAt), start), end);
  const taskCost = (t) => {
    const mine = new Set(t.conversations.map((c) => c.id));
    return sum(records.filter((r) => mine.has(r.session)), costOf);
  };

  const lines = [`# ${project.name} ${say('周报', 'weekly report')}`, '', `${dayText(start)} – ${dayText(end - 1000)}`, ''];
  const totals = [say(`完成 ${done.length} 个任务`, `${done.length} task${s(done.length)} finished`)];
  const known = changes.filter(Boolean);
  if (known.length) {
    const files = new Set(known.flatMap((c) => c.files)).size;
    const [added, removed] = [sum(known, (c) => c.added), sum(known, (c) => c.removed)];
    totals.push(say(`改了 ${files} 个文件（+${added} −${removed} 行）`, `${files} file${s(files)} changed (+${added} −${removed} lines)`));
  }
  if (open.length) totals.push(say(`还有 ${open.length} 个开着`, `${open.length} still open`));
  lines.push(totals.join(say('，', ', ')) + say('。', '.'), '');

  // A part with its first few entries; the rest is only counted.
  const list = (title, items, most, text) => {
    lines.push('', '## ' + title, '', ...items.slice(0, most).map(text));
    if (items.length > most) lines.push(say(`- 另外 ${items.length - most} 个`, `- and ${items.length - most} more`));
  };

  lines.pop();
  list(say('做完的', 'Finished'), done, MOST_ITEMS, (t, i) => {
    const change = changes[i];
    const facts = [dayText(t.closedAt)];
    if (change) {
      const n = change.files.length;
      facts.push(say(`${n} 个文件，+${change.added} −${change.removed}`, `${n} file${s(n)}, +${change.added} −${change.removed}`));
    }
    const cost = taskCost(t);
    if (cost >= 0.01) facts.push(say('约 ', 'about ') + money(cost));
    const text = [`- **${t.title}** (${facts.join(say('，', ', '))})`];
    const words = short(t.lastWords);
    if (change && change.body) text.push('  ' + short(change.body));
    else if (words) text.push('  ' + say('它最后说：', 'Its last words: ') + words);
    if (change && change.files.length) {
      text.push('  ' + change.files.slice(0, 4).map((f) => '`' + f + '`').join(' ') + (change.files.length > 4 ? say(' 等', ' and more') : ''));
    }
    // Two spaces at the end of a line keep the next one apart.
    return text.join('  \n');
  });
  if (!done.length) lines.push(say('这一周没有合并任务。', 'No task was merged this week.'));

  if (open.length) {
    // How things stood at the end of an earlier week is not known.
    list(end > Date.now() ? say('还开着的', 'Still open') : say('到今天还开着的', 'Still open today'), open, MOST_ITEMS, (t) => {
      const [now, all] = t.plan ? [t.plan.current + 1, t.plan.parts.length] : [];
      const part = t.plan ? say(`，第 ${now} 段，共 ${all} 段`, `, part ${now} of ${all}`) : '';
      return `- ${t.title} (${zh ? STATES_ZH[t.state] : STATE_LABELS[t.state].toLowerCase()}${part})`;
    });
  }
  if (answered.length) {
    list(say('查清楚的', 'Looked into'), answered, MOST_ITEMS, (t) => {
      const words = short(t.lastWords);
      return '- ' + t.title + (words ? say('：', ': ') + words : '');
    });
  }
  if (discarded.length) list(say('放弃的', 'Discarded'), discarded, MOST_ITEMS, (t) => '- ' + t.title);
  if (others.length) list(say('任务以外的提交', 'Commits outside tasks'), others, MOST_COMMITS, (title) => '- ' + title);

  const cost = sum(records.filter((r) => r.project === project.id && r.end >= start), costOf);
  if (cost > 0) {
    const began = turnLog.began();
    let text = say('约 ', 'About ') + money(cost) + say('，按设置里的单价估算。', ', estimated with the prices in Settings.');
    if (began > start) text += say(`从 ${dayText(began)} 才开始记录。`, ` Recorded only since ${dayText(began)}.`);
    lines.push('', '## ' + say('花费', 'Cost'), '', text);
  }
  return lines.join('\n') + '\n';
}

module.exports = { weekReport, weekOf, commitChange, short };
