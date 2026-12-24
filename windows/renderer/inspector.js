'use strict';
// The right column: what runs, what it costs and how full the conversation is; or the side chat.
// Mirrors Inspector.swift, RateBadge.swift and SideChat.swift.

function inspRow(k, v, title) {
  return `<div class="insp-row" ${title ? `title="${esc(title)}"` : ''}><span class="k">${esc(k)}</span><span class="v trunc">${esc(v)}</span></div>`;
}

function inspSection(title, content) {
  return { key: title, html: `<div class="insp-section"><div class="insp-section-title">${esc(title)}</div>${content}</div>` };
}

function procElapsed(startedAt) {
  const ms = Date.now() - Number(startedAt || 0);
  return durationStr(Math.max(0, Math.floor(ms / 1000)));
}

function tickProcesses() {
  document.querySelectorAll('.proc-time').forEach((el) => {
    const start = Number(el.getAttribute('data-start'));
    const text = start ? procElapsed(start) : '';
    if (el.textContent !== text) el.textContent = text;
  });
}

// ---------- What runs ----------

const isAgent = (p) => p.kind === 'background' && p.name !== 'Bash';
const processKind = (p) => (p.kind === 'background' && !isAgent(p) ? 'Background' : p.name);

function processHtml(p) {
  const steps = p.steps.length ? ` · ${count(p.steps.length, 'step')}` : '';
  return `<div class="proc-row" data-do="showProcess" data-id="${esc(p.id)}" title="Click for details">${spin(true)}
    <div class="proc-text"><div class="proc-sum">${esc(p.summary || processKind(p))}</div>
      <div class="proc-meta">${esc(processKind(p))} · <span class="proc-time" data-start="${Number(p.startedAt) || 0}"></span>${steps}</div>
      ${p.detail ? `<div class="proc-meta two">${esc(p.detail)}</div>` : ''}</div>
    <button type="button" class="proc-stop" data-do="stopProcess" data-id="${esc(p.id)}" title="${p.kind === 'background' ? 'Stop it; the rest goes on' : 'Stop the running tool (stops this turn)'}">${icon('stopSquare', 9)}</button></div>`;
}

// The command or request in full, with its steps or the end of its output.
let shownProcess = null; // { id, key, output, timer }

function closeProcess() {
  if (!shownProcess) return;
  clearInterval(shownProcess.timer);
  shownProcess = null;
  $('popover-root').innerHTML = '';
}

function renderProcess() {
  if (!shownProcess) return;
  const s = shownSession();
  const p = s && s.key === shownProcess.key && s.processes.find((x) => x.id === shownProcess.id);
  if (!p) {
    closeProcess();
    return;
  }
  const block = (title, text, size) => (text ? `${title ? `<div class="secondary small">${title}</div>` : ''}<pre class="page-log mono ${size}">${esc(text)}</pre>` : '');
  const box = $('process-detail');
  const drawn = setHtml(
    box,
    `<div class="bold">${esc(p.summary || p.name)}</div>${block('', p.request, 'short')}${block('Steps', p.steps.join('\n'), '')}${block('Output', shownProcess.output, '')}`
  );
  if (drawn) for (const pre of box.querySelectorAll('.page-log:not(.short)')) pre.scrollTop = pre.scrollHeight;
}

DO.showProcess = ({ id }, el) => {
  closeProjectList();
  closeProcess();
  const spot = el.getBoundingClientRect();
  $('popover-root').innerHTML = `<div id="process-detail" class="floating" style="right:${Math.round(window.innerWidth - spot.left + 10)}px;top:${Math.round(Math.min(spot.top, window.innerHeight - 420))}px"></div>`;
  const read = async () => {
    const output = await action('processOutput', id).catch(() => '');
    if (!shownProcess || shownProcess.id !== id) return;
    shownProcess.output = output;
    renderProcess();
  };
  shownProcess = { id, key: activeKey, output: '', timer: setInterval(read, 1000) };
  renderProcess();
  read();
};

DO.stopProcess = ({ id }) => act('stopProcess', id);

// ---------- The rate ----------

function timeLabel(ms, now) {
  const d = new Date(ms);
  const n = new Date(now);
  const sameDay = d.toDateString() === n.toDateString();
  const pad = (x) => String(x).padStart(2, '0');
  const hm = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  if (sameDay) return hm;
  const wd = d.toLocaleDateString('en-US', { weekday: 'short' });
  return `${wd} ${hm}`;
}

// DeepSeek's current rate; a click shows how long it lasts.
function rateHtml() {
  const now = Date.now();
  const peak = pure.pricingMultiplier(now) === 1;
  const until = pure.pricingNextChange(now);
  const untilText = until ? (peak ? 'Full price until ' : 'Half price until ') + timeLabel(until, now) : '';
  const note = peak
    ? 'DeepSeek peak hours: full price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Big tasks are half price outside these hours.'
    : 'DeepSeek off-peak: half price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Chinese public holidays are off-peak all day (not detected here).';
  const open = ui.openRows.has('rate');
  return `<button type="button" class="rate-badge" data-do="toggleRate" title="${esc((untilText ? untilText + '. ' : '') + note)}"><span class="state-dot ${peak ? 'orange' : 'green'}"></span><span>${peak ? 'Peak' : 'Off-peak ½'}</span></button>
    ${open ? `<div class="rate-note"><div class="bold">${peak ? 'Peak — full price' : 'Off-peak — half price'}</div>${untilText ? `<div class="accent bold">${esc(untilText)}</div>` : ''}<div class="secondary small">${esc(note)}</div></div>` : ''}`;
}

DO.toggleRate = () => {
  if (!ui.openRows.delete('rate')) ui.openRows.add('rate');
  renderInspector();
};

// ---------- The details ----------

function renderInspector() {
  if (!S) return;
  const ins = $('inspector');
  const chat = !$('chat-col').classList.contains('hidden') && S.selection && S.selection.kind !== 'claude';
  const side = chat && ui.side;
  $('side').classList.toggle('hidden', !side);
  ins.classList.toggle('hidden', !chat || side || !S.prefs.showDetails);
  if (side) renderSide();
  if (ins.classList.contains('hidden')) return;
  const project = activeProject();
  const provider = activeProvider();
  const s = shownSession();
  const sections = [];
  // First, so it is in view whenever something runs.
  if (s && s.processes.length) sections.push({ ...inspSection(`Running (${s.processes.length})`, s.processes.map(processHtml).join('')), key: 'running' });
  sections.push(inspSection(
    'Environment',
    inspRow('Folder', project ? basenameAny(project.path) : '', project ? tilde(project.path) : '') +
      inspRow('Provider', provider.name || '') +
      inspRow('Model', String(provider.mainModel || '').replace(/\[1m\]/g, ''))
  ));

  let usage = provider.offPeakHalfPrice ? rateHtml() : '';
  if (String(provider.baseURL || '').includes('api.deepseek.com')) {
    const bal = S.balances ? S.balances[provider.id] : null;
    usage += `<div class="insp-row"><span class="k">Balance</span><span class="v"><span class="v-inline">${
      S.balanceLoading ? spin(true) : ''
    }<span class="mono-num">${esc(bal ? bal.text : '–')}</span><button type="button" class="icon-btn tiny" data-insp="refresh-balance" title="Refresh balance">${icon('refresh', 13)}</button></span></span></div>`;
    if (bal && bal.cny != null) {
      const eta = s ? pure.usageEta(bal.cny, s.costCNY, s.activeSeconds, S.pace) : null;
      const etaTitle =
        eta == null
          ? 'Shows after the first completed task (needs a little spend history).'
          : 'Estimated time until the balance runs out at your recent spend. Display only — no limit is enforced.';
      usage += `<div class="insp-row eta-row" title="${esc(etaTitle)}"><span class="k">Est. runs out in</span><span class="v eta-v"><span class="mono-num">${esc(
        eta ? eta.text : '–'
      )}</span>${eta && eta.detail ? `<span class="eta-detail">${esc(eta.detail)}</span>` : ''}</span></div>`;
    }
  }
  if (s && s.tokensIn + s.tokensCached + s.tokensOut > 0) {
    const total = s.tokensIn + s.tokensCached + s.tokensOut;
    const cacheTotal = s.tokensIn + s.tokensCached;
    const cacheHit = cacheTotal > 0 ? ((s.tokensCached / cacheTotal) * 100).toFixed(0) + '%' : '–';
    usage += `<div class="insp-sub">This session</div>`;
    usage += inspRow('Tokens', shortNum(total));
    usage += inspRow('Cache hit', cacheHit);
    usage += inspRow('Cost (est.)', '¥' + (Number(s.costCNY) || 0).toFixed(2));
    usage += inspRow('Active', durationStr(s.activeSeconds));
  }
  sections.push(inspSection('Usage', usage));

  if (s) {
    const used = Number(s.contextUsed) || 0;
    const limit = Math.max(Number(s.contextWindow) || 1, 1);
    const pct = (used / limit) * 100;
    let autoLimit = 0;
    try {
      autoLimit = pure.autoCompactAutoLimit(s.contextWindow, s.stepsPerTurn, provider.mainPrice);
    } catch {}
    const cur = S.prefs.autoCompact || 'auto';
    const opts = config.autoCompactChoices.map(([v, l]) => {
      const label = v === 'auto' ? `Auto (${Math.floor(autoLimit / 1000)}K)` : l;
      return `<option value="${v}" ${cur === v ? 'selected' : ''}>${esc(label)}</option>`;
    }).join('');
    sections.push(inspSection(
      'Context',
      `<div class="ctx-line"><span class="mono-num">${shortNum(used)} / ${shortNum(limit)}</span><span class="secondary">${Math.round(pct)}%</span></div>
      <div class="ctx-bar"><div class="ctx-fill ${pct > 70 ? 'danger' : ''}" style="width:${Math.min(100, Math.max(0, pct))}%"></div></div>
      <button type="button" class="insp-btn" data-insp="compact" ${s.busy || !s.sessionID ? 'disabled' : ''} title="Summarize the conversation so far to free context (same as /compact)">${icon('compress', 14)}<span>${s.compacting ? 'Compacting…' : 'Compact'}</span></button>
      <div class="insp-row"><span class="k">Auto-compact at</span><select id="autocompact-select" title="After a turn, compact when the context is over this size. Auto weighs the cost of compacting against what it saves on later steps, kept between 250K and 400K.">${opts}</select></div>`
    ));
  } else {
    sections.push(inspSection('Context', ''));
  }

  if (s && s.outputs && s.outputs.length) {
    const all = [...s.outputs].reverse();
    const showAll = ui.showAllOutputs.has(S.selectionKey);
    const list = showAll ? all : all.slice(0, 5);
    let out = list
      .map(
        (f) =>
          `<button type="button" class="output-link" data-menu="output" data-insp="open-output" data-path="${esc(f)}" title="${esc(f)}">${icon('docText', 14)}<span>${esc(basenameAny(f))}</span></button>`
      )
      .join('');
    if (s.outputs.length > 5) {
      out += `<button type="button" class="link-btn" data-insp="toggle-outputs">${showAll ? 'Show fewer' : `Show all (${s.outputs.length})`}</button>`;
    }
    sections.push(inspSection('Outputs', out));
  }
  ui.inspBlocks = patchBlocks(ins, sections, ui.inspBlocks, false);
  tickProcesses();
  renderProcess();
  if (ui.inspectorSelKey !== S.selectionKey) ins.scrollTop = 0;
  ui.inspectorSelKey = S.selectionKey;
}

function wireInspector() {
  const ins = $('inspector');
  ins.addEventListener('click', (e) => {
    const el = e.target.closest('[data-insp]');
    if (!el) return;
    const a = el.getAttribute('data-insp');
    if (a === 'refresh-balance') action('refreshBalance').catch(apiError);
    else if (a === 'compact') action('compact').catch(apiError);
    else if (a === 'open-output') action('openPath', el.getAttribute('data-path')).catch(apiError);
    else if (a === 'toggle-outputs') {
      if (!S) return;
      const k = S.selectionKey;
      if (ui.showAllOutputs.has(k)) ui.showAllOutputs.delete(k);
      else ui.showAllOutputs.add(k);
      renderInspector();
    }
  });
  ins.addEventListener('change', (e) => {
    if (e.target && e.target.id === 'autocompact-select') {
      action('setPref', { key: 'autoCompact', value: e.target.value }).catch(apiError);
    }
  });
  $('side-text').addEventListener('input', (e) => fitSideText(e.target));
  $('side-text').addEventListener('keydown', (e) => {
    if (e.isComposing || e.keyCode === 229 || e.key !== 'Enter' || e.shiftKey) return;
    e.preventDefault();
    const text = e.target.value.trim();
    if (!text || !S.activeProviderHasKey) {
      if (text) act('askSide', text); // says what is missing
      return;
    }
    e.target.value = '';
    fitSideText(e.target);
    act('askSide', text);
  });
}

MENU.output = ({ path }) => [{ label: 'Show in Explorer', onClick: () => act('showInFolder', path) }];

// ---------- The side chat ----------

// A second, small conversation about the first one. Claude sees everything said so far, and
// nothing asked here goes into the main conversation.
function openSide(open) {
  ui.side = open;
  renderInspector();
  if (open) $('side-text').focus();
}

Object.assign(DO, {
  closeSide: () => openSide(false),
  clearSide: () => act('clearSide'),
  cancelSide: ({ id }) => act('cancelSide', id),
});

function fitSideText(el) {
  el.style.height = 'auto';
  el.style.height = Math.min(el.scrollHeight, 140) + 'px';
}

function sideEntry(q) {
  let answer = `<div class="side-wait">${spin(true)}<span>Thinking…</span><button type="button" class="link-btn" data-do="cancelSide" data-id="${esc(q.id)}">Cancel</button></div>`;
  if (q.answer != null) answer = `<div class="md">${renderMarkdown(q.answer)}</div>`;
  else if (q.error != null) answer = `<div class="problem">${esc(q.error)}</div>`;
  return { key: q.id, html: `<div class="side-exchange"><div class="side-question">${esc(q.question)}</div>${answer}</div>` };
}

function renderSide() {
  const s = shownSession();
  const list = (s && s.side) || [];
  const done = list.some((q) => q.answer != null || q.error != null);
  setHtml(
    $('side-head'),
    `<span class="bold">Side chat</span><span class="spacer"></span>${done ? '<button type="button" class="link-btn" data-do="clearSide">Clear</button>' : ''}<button type="button" class="icon-btn tiny" data-do="closeSide" title="Close (Ctrl+;)">${icon('x', 13)}</button>`
  );
  const started = !!(s && s.sessionID);
  const empty = started
    ? 'Ask about this conversation. Claude answers from what it already knows, also while it works, and nothing here is added to the conversation.'
    : 'Send a first message, then ask about it here.';
  const box = $('side-list');
  const atEnd = box.scrollHeight - box.scrollTop - box.clientHeight < 60;
  ui.sideBlocks = patchBlocks(box, list.length ? list.map(sideEntry) : [{ key: 'empty', html: `<div class="secondary small">${empty}</div>` }], ui.sideBlocks, false);
  if (atEnd) box.scrollTop = box.scrollHeight;
  $('side-text').disabled = !started || s.loading;
}
