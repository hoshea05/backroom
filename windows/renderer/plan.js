'use strict';
// The plan of a task, above its input: a strip with its parts, and what can be done now. It opens by
// itself for a new plan and folds when the work starts. Mirrors PlanCard.swift.

// Task id -> { open, state }: whether the owner sees all parts, and the plan's state that was for.
const planOpen = new Map();

function isPlanOpen(t) {
  const { state } = t.plan;
  const was = planOpen.get(t.id);
  if (!was) planOpen.set(t.id, { open: state === 'proposed', state });
  else if (was.state !== state) planOpen.set(t.id, { open: state === 'proposed' ? true : state === 'working' ? false : was.open, state });
  return planOpen.get(t.id).open;
}

// Where the plan is: 'proposed', 'working', 'interrupted' or 'review'.
function planPhase(p, t) {
  if (t.plan.state !== 'working') return t.plan.state;
  return (p.session && p.session.isThinking) || t.checking ? 'working' : 'interrupted';
}

const PART_WORDS = { done: 'done', working: 'working', interrupted: 'interrupted', review: 'finished, waiting for you', proposed: 'waits for you', next: 'next' };

const partPhase = (plan, phase, i) => (i < plan.current ? 'done' : i === plan.current ? phase : 'next');

function stripHtml(plan, phase) {
  return plan.parts
    .map((part, i) => {
      const at = partPhase(plan, phase, i);
      return `<span class="seg ${at}" title="${esc(`Part ${i + 1} of ${plan.parts.length} · ${part.title} · ${PART_WORDS[at]}`)}">${['done', 'review'].includes(at) ? icon('check', 11) : i + 1}</span>`;
    })
    .join('');
}

const usedMinutes = (s) => Math.floor(s.stretchSeconds / 60);

// { icon, title, meta } of the line under the strip.
function planHead(p, t, phase) {
  const { plan } = t;
  const n = plan.parts.length;
  const name = `Part ${plan.current + 1} of ${n}`;
  const part = plan.parts[plan.current] || { title: '' };
  const s = p.session;
  const r = plan.result;
  const check = S.team && S.team.setup.check;
  if (phase === 'proposed') {
    const title = plan.undone ? `Part ${plan.current + 1} is undone` : plan.current === 0 ? 'Plan' : 'New plan for the rest';
    return { icon: `<span class="secondary">${icon('list', 15)}</span>`, title: `${title} · ${count(n, 'part')}`, meta: `${name} waits for you` };
  }
  if (phase === 'review') {
    const bad = r && (r.stopped || (r.check && !r.check.ok));
    const meta = r ? `${r.files === 0 ? 'No files changed' : `${count(r.files, 'file')} changed`}${diffHtml(r.added, r.deleted)}` : '';
    return { icon: `<span class="${bad ? 'orange' : 'green'}">${icon(bad ? 'alertCircle' : 'checkCircle', 15)}</span>`, title: r && r.stopped ? `${name} stopped: ${r.stopped}` : `${name} is finished`, meta };
  }
  const title = `${name} · ${part.title}`;
  if (phase === 'interrupted') return { icon: `<span class="orange">${icon('alertCircle', 15)}</span>`, title, meta: 'Interrupted' };
  const meta = t.checking
    ? `<span title="${esc(check ? `Looking at the result and running ${check}…` : 'Looking at the result…')}">Checking the result…</span>`
    : `<span title="Then it checks its own work">${usedMinutes(s)} of ${S.prefs.partMinutes} min · ${s.stretchLines} of ${S.prefs.partLines} lines</span>`;
  return { icon: spin(true), title, meta };
}

function checkHtml(t) {
  const { plan } = t;
  const r = plan.result;
  let html = '';
  if (r.check) {
    const open = ui.openRows.has('check-' + t.id);
    const label = r.check.ok ? 'Check passed' : plan.failures > 1 ? `Check failed ${plan.failures} times` : 'Check failed';
    html += `<button type="button" class="plan-check" data-do="toggleCheck" data-id="${esc(t.id)}"><span class="${r.check.ok ? 'green' : 'red'}">${icon(r.check.ok ? 'checkCircle' : 'xCircle', 14)}</span>
      <span>${label}</span><span class="secondary small mono ellipsis">${esc(r.check.command)}</span>${icon(open ? 'chevronDown' : 'chevronRight', 11)}</button>`;
    if (open) html += `<pre class="page-log mono short">${esc(r.check.output)}</pre>`;
  } else if (r.files > 0) {
    html += `<div class="secondary small">${S.team && S.team.setup.check ? 'The check did not run.' : "Not checked: this project has no check command. Add one on the project's page."}</div>`;
  }
  if (r.outside && r.outside.length) html += `<div class="plan-line small orange" title="${esc(r.outside.join('\n'))}">${icon('alert', 13)}<span>${esc('Not in the plan: ' + r.outside.join(', '))}</span></div>`;
  return html;
}

const interruptedHtml = (t) => `<div class="plan-line"><span>Part ${t.plan.current + 1} of ${t.plan.parts.length} was interrupted.</span><span class="spacer"></span>${button('reviewPart', t.id, 'See what it did')}</div>`;

function barHtml(name, used, most, unit) {
  return `<div class="plan-bar"><span class="secondary">${name}</span><span class="bar"><span style="width:${Math.min(100, (used / Math.max(1, most)) * 100)}%"></span></span><span class="mono-num secondary">${used} of ${most} ${unit}</span></div>`;
}

// What the current part shows besides its name, when all parts are open.
function currentHtml(p, t, phase, part) {
  if (phase === 'interrupted') return interruptedHtml(t);
  if (phase === 'working') {
    if (t.checking) return '<div class="secondary small">Checking the result…</div>';
    const s = p.session;
    return `${barHtml('Time', usedMinutes(s), S.prefs.partMinutes, 'min')}${barHtml('Lines', s.stretchLines, S.prefs.partLines, 'lines')}
      <div class="secondary small">${s.stretchLines ? 'Then it checks its own work.' : 'Nothing changed yet — the part counts from the first edit.'}</div>`;
  }
  const r = t.plan.result;
  if (phase === 'review' && r) {
    return `${part.summary ? `<div class="plan-summary">${esc(part.summary)}</div>` : ''}<div class="plan-line"><span>${r.files === 0 ? 'No files changed' : `${count(r.files, 'file')} changed`}</span>${diffHtml(r.added, r.deleted)}</div>${checkHtml(t)}`;
  }
  return part.done ? `<div class="secondary small">Finished when: ${esc(part.done)}</div>` : '';
}

function partsHtml(p, t, phase) {
  const { plan } = t;
  return plan.parts
    .map((part, i) => {
      const at = partPhase(plan, phase, i);
      const files = at !== 'done' && part.files.length ? `<div class="plan-files mono" title="${esc(part.files.join('\n'))}">${esc(part.files.join(', '))}</div>` : '';
      let more = '';
      if (at === 'done') more = part.summary ? `<div class="plan-summary secondary">${esc(part.summary)}</div>` : '';
      else if (i === plan.current) more = currentHtml(p, t, phase, part);
      else if (part.done) more = `<div class="secondary small">Finished when: ${esc(part.done)}</div>`;
      return `<div class="plan-row${i === plan.current ? ' current' : ''}"><span class="plan-no ${at}">${['done', 'review'].includes(at) ? icon('check', 11) : i + 1}</span>
        <div class="plan-text"><div class="plan-name"><span>${esc(part.title)}</span>${part.effort === 'max' && at !== 'done' ? '<span class="tag" title="The agent expects this part to be hard">thinks more</span>' : ''}</div>${files}${more}</div></div>`;
    })
    .join('');
}

function planActions(p, t, phase) {
  const { plan } = t;
  const r = plan.result;
  const n = plan.current + 1;
  const idle = !(p.session && p.session.isThinking);
  if (phase === 'proposed') {
    const start = plan.current === 0 && !plan.undone ? 'Start' : `Start part ${n}`;
    return `<div class="plan-buttons">${button('startPart', t.id, start, { primary: true, disabled: !idle })}<span class="secondary small">Or write below what should be different.</span></div>`;
  }
  if (phase !== 'review') return '';
  const last = plan.current >= plan.parts.length - 1;
  const next = plan.parts[plan.current + 1];
  let buttons;
  if (r && r.stopped) buttons = button('resumePart', t.id, 'Go on with this part', { primary: true }) + (last ? '' : button('startPart', t.id, 'Next part'));
  else if (last) buttons = button('mergeTask', t.id, 'Merge', { primary: true, disabled: !(t.changes && t.changes.files), help: `Put the changes on ${t.baseBranch} as one commit` });
  else buttons = button('startPart', t.id, 'Continue', { primary: true, help: 'Next: ' + next.title });
  if (!p.showChanges) buttons += button('toggleChanges', t.id, 'Look at the changes');
  if (r && r.files > 0) buttons += button('undoPart', t.id, 'Undo this part', { help: "Puts the files back as they were before this part. The undone work stays in the task's branch." });
  const hint = last ? 'That was the last part. You can also write below what should be different.' : `Next: ${next.title}. Or write below what should be different.`;
  return `<div class="plan-buttons">${buttons}</div><div class="secondary small">${esc(hint)}</div>`;
}

function planCardHtml(p, t) {
  const phase = planPhase(p, t);
  // Between two states, e.g. while a part is being undone.
  if (t.checking && t.plan.state !== 'working') return `<div class="plan-card"><div class="plan-line">${spin(true)}<span>One moment…</span></div></div>`;
  const open = isPlanOpen(t);
  const head = planHead(p, t, phase);
  let body = '';
  if (open) body = `<div class="divider"></div><div class="plan-rows">${partsHtml(p, t, phase)}</div>`;
  else if (phase === 'interrupted') body = interruptedHtml(t);
  else if (phase === 'review' && t.plan.result) body = checkHtml(t);
  return `<div class="plan-card"><button type="button" class="plan-head" data-do="togglePlan" data-id="${esc(t.id)}" title="${open ? 'Hide the plan' : 'Show all parts'}">
      <span class="plan-strip">${stripHtml(t.plan, phase)}</span>
      <span class="plan-line">${head.icon}<span class="plan-title">${esc(head.title)}</span><span class="spacer"></span><span class="plan-meta">${head.meta}</span><span class="plan-chevron${open ? ' open' : ''}">${icon('chevronDown', 12)}</span></span></button>
    ${body}${planActions(p, t, phase)}</div>`;
}

Object.assign(DO, {
  togglePlan: ({ id }, el) => {
    const was = planOpen.get(id);
    planOpen.set(id, { ...was, open: !was.open });
    renderCards(paneOf(el));
  },
  startPart: ({ id }) => act('startPart', id),
  resumePart: ({ id }) => act('resumePart', id),
  undoPart: ({ id }) => act('undoPart', id),
  reviewPart: ({ id }) => act('reviewPart', id),
  toggleCheck: ({ id }, el) => {
    if (!ui.openRows.delete('check-' + id)) ui.openRows.add('check-' + id);
    renderCards(paneOf(el));
  },
});
