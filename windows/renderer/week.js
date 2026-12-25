'use strict';
// The window Weekly Report: the draft of a project's week, to read, change, copy or save. It is put
// together by src/weekreport.js. Mirrors WeekReportView.swift.

(async () => {
  const api = window.backroom;
  const { renderMarkdown } = window.BackroomMarkdown;
  const { Day } = window.BackroomBoard;
  const icon = window.icon;
  const root = document.getElementById('week');
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);
  const shortDay = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric' });
  const dayText = (day) => shortDay.format(Day.date(day));

  let week = null;
  let editing = false;
  let problem = '';
  let saving = null; // the timer of a change that is not on disk yet
  let asked = 0;

  function barHtml() {
    const { projects, projectId, day, end, isLast, edited } = week;
    const refresh = edited
      ? '<button type="button" class="plain-btn" data-act="startOver" title="Drops your changes and puts the draft together again">Start Over</button>'
      : `<button type="button" class="icon-btn" data-act="startOver" title="Put the draft together again" aria-label="Refresh">${icon('refresh', 14)}</button>`;
    return `<select id="week-project" aria-label="Project">${projects.map((p) => `<option value="${esc(p.id)}" ${p.id === projectId ? 'selected' : ''}>${esc(p.name)}</option>`).join('')}</select>
      <button type="button" class="icon-btn" data-act="before" aria-label="Previous week">${icon('chevronLeft', 14)}</button>
      <span>${esc(dayText(day))} – ${esc(dayText(end))}</span>
      <button type="button" class="icon-btn" data-act="after" aria-label="Next week" ${isLast ? 'disabled' : ''}>${icon('chevronRight', 14)}</button>
      <span class="spacer"></span>${refresh}
      <button type="button" class="plain-btn bordered" data-act="edit" aria-pressed="${editing}">${editing ? 'Done' : 'Edit'}</button>
      <button type="button" class="plain-btn bordered" data-act="copy">Copy</button>
      <button type="button" class="plain-btn bordered" data-act="save">Save…</button>`;
  }

  function draw() {
    if (!week.projectId) {
      root.innerHTML = '<div class="page-message"><div class="page-message-title">Add a project first</div>The report is about the tasks of a project.</div>';
      return;
    }
    root.innerHTML = `<header class="window-head"><div class="window-bar">${barHtml()}</div>${problem ? `<div class="error-text" role="alert">${esc(problem)}</div>` : ''}</header>
      ${editing ? '<textarea id="week-edit" aria-label="The report" spellcheck="false"></textarea>' : `<main class="window-body"><div class="md week-text">${renderMarkdown(week.text)}</div></main>`}`;
    if (editing) {
      const field = document.getElementById('week-edit');
      field.value = week.text;
      field.focus();
      field.setSelectionRange(0, 0);
    }
  }

  async function load(which) {
    const mine = ++asked;
    const fresh = await api.action('week', which);
    if (mine !== asked) return; // moved on meanwhile
    week = fresh;
    document.documentElement.style.setProperty('--z', String(week.zoom));
    draw();
  }

  // Writes down what was typed, before anything else happens with the draft.
  async function keep() {
    if (!saving) return;
    clearTimeout(saving);
    saving = null;
    await run(() => api.action('keepWeek', { projectId: week.projectId, day: week.day, text: week.text }));
  }

  async function run(what) {
    try {
      await what();
      problem = '';
    } catch (err) {
      problem = err.message.replace(/^Error invoking remote method '\w+': (Error: )?/, '');
      draw();
    }
  }

  const acts = {
    before: () => load({ projectId: week.projectId, day: Day.adding(-7, week.day) }),
    after: () => load({ projectId: week.projectId, day: Day.adding(7, week.day) }),
    async startOver() {
      await api.action('dropWeek', week);
      await load(week);
    },
    edit() {
      editing = !editing;
      draw();
    },
    copy: () => api.copyText(week.text),
    save: () => api.action('saveWeek', week),
  };

  root.addEventListener('click', async (e) => {
    const link = e.target.closest('.md-link');
    if (link) {
      e.preventDefault();
      api.action('openExternal', link.dataset.href);
    }
    const b = e.target.closest('[data-act]');
    if (!b) return;
    await keep();
    run(acts[b.dataset.act]);
  });
  root.addEventListener('change', async (e) => {
    if (e.target.id !== 'week-project') return;
    const projectId = e.target.value;
    await keep();
    run(() => load({ projectId, day: week.day }));
  });
  root.addEventListener('input', (e) => {
    if (e.target.id !== 'week-edit') return;
    week.text = e.target.value;
    if (!week.edited) {
      week.edited = true;
      root.querySelector('.window-bar').innerHTML = barHtml();
    }
    clearTimeout(saving);
    saving = setTimeout(keep, 400);
  });
  window.addEventListener('beforeunload', () => keep());
  api.onCommand(async (command) => {
    if (!command || command.name !== 'project' || !week || command.id === week.projectId) return;
    if (!week.projects.some((p) => p.id === command.id)) return;
    await keep();
    run(() => load({ projectId: command.id, day: week.day }));
  });
  await load();
})();
