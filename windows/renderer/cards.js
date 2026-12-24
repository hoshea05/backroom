'use strict';
// What stands between the conversation and the input: a long conversation, the task's plan, and
// what an agent asks. Mirrors ApprovalView.swift, ContextGuard.swift and PendingRequest.

// The question or approval that waits: of the shown conversation, or in the project's chat of one
// of its tasks. { req, more, title }
function currentAsk() {
  const s = shownSession();
  if (s && (s.pending || []).length) return { req: s.pending[0], more: s.pending.length - 1, title: '' };
  if (S && S.question) return { req: S.question.pending[0], more: S.question.pending.length - 1, title: S.question.title };
  return null;
}

function renderContextGuard() {
  const used = Math.floor((session.contextUsed || 0) / 1000);
  // A fresh session would leave the task's folder; incognito has no transcript to sum up.
  const compactOnly = S.selection.kind === 'task' || S.selection.kind === 'incognito';
  const sub = compactOnly
    ? 'Compact it to make the next steps cheaper.'
    : ui.guardFailed
    ? 'Could not write the hand-off note. Try again or Compact.'
    : 'Compact it, or continue in a fresh session from a short hand-off note.';
  return `<div class="banner-card guard">
    <div class="banner-icon orange">${icon('gauge', 17)}</div>
    <div class="banner-text">
      <div class="banner-title">Long conversation: ${used}k tokens resent with every step</div>
      <div class="banner-sub ${ui.guardFailed ? 'red' : ''}">${esc(sub)}</div>
    </div>
    <div class="banner-actions">
      <button type="button" class="plain-btn bordered" data-card="guard-compact" ${session.compacting || ui.guardWorking ? 'disabled' : ''}>${session.compacting ? 'Compacting…' : 'Compact'}</button>
      ${compactOnly ? '' : `<button type="button" class="plain-btn bordered" data-card="guard-new" title="Opens a new session here with a summary in the input; you review it and press Return" ${session.compacting || ui.guardWorking ? 'disabled' : ''}>${ui.guardWorking ? 'Writing note…' : 'New session'}</button>`}
      <button type="button" class="icon-btn tiny" data-card="guard-dismiss" title="Hide for now">${icon('x', 13)}</button>
    </div>
  </div>`;
}

function renderApprovalCard({ req, more, title }) {
  const plan = req.toolName === 'ExitPlanMode';
  const editable = EDIT_TOOLS.has(req.toolName) && req.suggestions && req.suggestions.length;
  const body = plan
    ? `<div class="md approval-plan">${renderMarkdown(req.detail || '')}</div>`
    : `<pre class="approval-detail mono">${esc(req.detail || '')}</pre>`;
  return `<div class="approval-card" data-req-id="${esc(req.id)}">
    ${title ? `<div class="ask-title">${esc(title)}</div>` : ''}<div class="approval-head">
      <span class="accent">${icon(plan ? 'clipboard' : 'shield', 16)}</span>
      <span class="bold">${plan ? 'Approve this plan?' : `Allow ${esc(req.toolName)}?`}</span>
      ${more ? `<span class="secondary">(+${more} more)</span>` : ''}
      ${req.reason ? `<span class="secondary ellipsis">· ${esc(req.reason)}</span>` : ''}
    </div>
    <div class="approval-body ${plan ? 'plan' : ''}">${body}</div>
    <div class="approval-actions">
      <button type="button" class="plain-btn danger-text" data-card="approval-deny">${plan ? 'Keep planning' : 'Deny'}</button>
      <span class="spacer"></span>
      ${editable ? `<button type="button" class="plain-btn" data-card="approval-always">Allow all edits this task</button>` : ''}
      <button type="button" class="primary-btn" data-card="approval-allow">${plan ? 'Approve' : 'Allow'}</button>
    </div>
  </div>`;
}

function questionState(req) {
  if (!ui.question[req.id]) ui.question[req.id] = { picks: {}, others: {} };
  return ui.question[req.id];
}

function renderQuestionCard({ req, more, title }) {
  const qs = pure.parseAskQuestions(req.input);
  const st = questionState(req);
  let body = '';
  if (!qs.length) {
    body = `<pre class="approval-detail mono">${esc(req.detail || '')}</pre>`;
  } else {
    body = `<div class="question-list">`;
    for (const q of qs) {
      const picks = st.picks[q.id] || new Set();
      body += `<div class="question-block" data-qblock="${q.id}">`;
      if (q.header) body += `<div class="q-header">${esc(q.header.toUpperCase())}</div>`;
      body += `<div class="q-text">${esc(q.text)}</div>`;
      if (q.multiSelect) body += `<div class="q-hint">Pick one or more</div>`;
      for (const opt of q.options) {
        const chosen = picks.has(opt.label);
        body += `<button type="button" class="q-option ${chosen ? 'selected' : ''}" data-qid="${q.id}" data-label="${esc(opt.label)}">
          <span class="q-mark ${chosen ? 'on' : ''}">${icon(chosen ? 'checkCircle' : 'circle', 16)}</span>
          <span class="q-opt-body"><span class="q-opt-label">${esc(opt.label)}</span>${opt.detail ? `<span class="q-opt-detail">${esc(opt.detail)}</span>` : ''}</span>
        </button>`;
      }
      body += `<input type="text" class="q-other" data-qother="${q.id}" placeholder="Other answer…" />`;
      body += `</div>`;
    }
    body += `</div>`;
  }
  return `<div class="approval-card question-card" data-req-id="${esc(req.id)}">
    ${title ? `<div class="ask-title">${esc(title)}</div>` : ''}<div class="approval-head">
      <span class="accent">${icon('messageQuestion', 16)}</span>
      <span class="bold">Claude has a question</span>
      ${more ? `<span class="secondary">(+${more} more)</span>` : ''}
    </div>
    ${body}
    <div class="approval-actions">
      <button type="button" class="plain-btn" data-card="question-skip">Skip</button>
      <span class="spacer"></span>
      <button type="button" class="primary-btn" data-card="question-submit" id="question-submit" disabled>Send answer</button>
    </div>
  </div>`;
}

function questionAnswers(req) {
  const qs = pure.parseAskQuestions(req.input);
  const st = questionState(req);
  const out = {};
  for (const q of qs) {
    const other = String(st.others[q.id] || '').trim();
    if (other) {
      out[q.text] = other;
      continue;
    }
    const picks = st.picks[q.id] || new Set();
    const picked = q.options.map((o) => o.label).filter((l) => picks.has(l));
    if (picked.length) out[q.text] = picked.join(', ');
  }
  return out;
}

function updateQuestionSubmitState() {
  const card = document.querySelector('.question-card');
  const ask = currentAsk();
  if (!card || !ask) return;
  const req = ask.req;
  const qs = pure.parseAskQuestions(req.input);
  const st = questionState(req);
  const all =
    qs.length > 0 &&
    qs.every((q) => {
      const other = String(st.others[q.id] || '').trim();
      return !!other || (st.picks[q.id] && st.picks[q.id].size > 0);
    });
  const btn = $('question-submit');
  if (btn) btn.disabled = !all;
}

function cardEntries() {
  const s = shownSession();
  const sel = S.selection;
  if (!s) return [];
  if (sel.kind === 'claude') {
    const info = S.info;
    const project = activeProject();
    const size =
      info && info.size > 3000000
        ? `Long conversation (${formatBytes(info.size)}). Continuing resends its history; a new session is cheaper.`
        : `Continuing copies it into ${project.name}; the original stays untouched.`;
    const html = `<div class="imported-bar">
      <div class="imported-text"><div class="bold">From Claude Code · read-only</div><div class="secondary small">${esc(size)}</div></div>
      <button type="button" class="primary-btn" data-card="continue-claude">Continue with ${esc(activeProvider().name)}</button>
    </div>`;
    return [{ key: 'imported', html }];
  }
  const entries = [];
  const ask = currentAsk();
  const dismissedAt = ui.dismissedGuard.get(S.selectionKey) || 0;
  if (S.prefs.autoCompact === 'off' && !ui.showChanges && s.contextUsed > Math.max(300000, dismissedAt + 100000) && !s.busy && !s.pending.length) {
    entries.push({ key: 'guard', html: renderContextGuard() });
  }
  const t = shownTask();
  if (t && t.plan && !s.pending.length) {
    const plan = planCardHtml(t);
    if (plan) entries.push({ key: 'plan', html: `<div class="plan-wrap"><div class="plan-card">${plan}</div></div>` });
  }
  if (ask) entries.push({ key: 'ask-' + ask.req.id, html: ask.req.toolName === 'AskUserQuestion' ? renderQuestionCard(ask) : renderApprovalCard(ask) });
  return entries;
}

function renderCards() {
  if (!S) return;
  const cards = $('cards');
  const scrolls = ['.question-list', '.approval-body', '.plan-rows'];
  const card = () => (cards.querySelector('.approval-card') || cards.querySelector('.plan-card') || { dataset: {} }).dataset.reqId;
  const before = card();
  const tops = scrolls.map((q) => [q, (cards.querySelector(q) || {}).scrollTop || 0]);
  const typing = document.activeElement && document.activeElement.closest('#cards .q-other');
  const caret = typing && [typing.getAttribute('data-qother'), typing.selectionStart, typing.selectionEnd];
  ui.cardBlocks = patchBlocks(cards, cardEntries(), ui.cardBlocks, true);
  const ask = currentAsk();
  cards.querySelectorAll('.q-other').forEach((inp) => {
    const text = questionState(ask.req).others[inp.getAttribute('data-qother')] || '';
    if (inp.value !== text) inp.value = text;
  });
  // The same card keeps its scroll position and the caret; a new one starts at the top.
  if (before === card()) {
    for (const [q, top] of tops) {
      const el = cards.querySelector(q);
      if (el && el.scrollTop !== top) el.scrollTop = top;
    }
    const inp = caret && cards.querySelector(`.q-other[data-qother="${caret[0]}"]`);
    if (inp && document.activeElement !== inp) {
      inp.focus({ preventScroll: true });
      inp.setSelectionRange(caret[1], caret[2]);
    }
  }
  updateQuestionSubmitState();
}

function wireCards() {
  const cards = $('cards');
  cards.addEventListener('click', (e) => {
    const opt = e.target.closest('.q-option');
    if (opt) {
      if (!currentAsk()) return;
      const { req } = currentAsk();
      const qs = pure.parseAskQuestions(req.input);
      const qid = Number(opt.getAttribute('data-qid'));
      const label = opt.getAttribute('data-label');
      const q = qs.find((x) => x.id === qid);
      if (!q) return;
      const st = questionState(req);
      let set = new Set(st.picks[qid] || []);
      if (q.multiSelect) {
        if (set.has(label)) set.delete(label);
        else set.add(label);
      } else {
        set = set.has(label) ? new Set() : new Set([label]);
      }
      st.picks[qid] = set;
      if (set.size) st.others[qid] = '';
      renderCards();
      return;
    }
    const btn = e.target.closest('[data-card]');
    if (!btn || !session) return;
    const a = btn.getAttribute('data-card');
    if (a === 'guard-compact') {
      action('compact').catch(apiError);
    } else if (a === 'guard-new') {
      ui.guardWorking = true;
      ui.guardFailed = false;
      renderCards();
      action('continueFresh')
        .then((ok) => {
          ui.guardWorking = false;
          ui.guardFailed = !ok;
          renderCards();
        })
        .catch((err) => {
          ui.guardWorking = false;
          ui.guardFailed = true;
          renderCards();
          apiError(err);
        });
    } else if (a === 'guard-dismiss') {
      ui.dismissedGuard.set(S.selectionKey, session.contextUsed || 0);
      renderCards();
    } else if (a === 'approval-allow' || a === 'approval-deny' || a === 'approval-always') {
      if (!currentAsk()) return;
      const { req } = currentAsk();
      action('answer', { reqId: req.id, allow: a !== 'approval-deny', always: a === 'approval-always' }).catch(apiError);
    } else if (a === 'question-skip') {
      if (!currentAsk()) return;
      const { req } = currentAsk();
      delete ui.question[req.id];
      action('skipQuestion', { reqId: req.id }).catch(apiError);
    } else if (a === 'question-submit') {
      if (!currentAsk()) return;
      const { req } = currentAsk();
      const answers = questionAnswers(req);
      delete ui.question[req.id];
      action('answerQuestion', { reqId: req.id, answers }).catch(apiError);
    } else if (a === 'continue-claude') {
      const sel = S.selection;
      const { info } = S;
      if (!info) return;
      actOrSay('continueClaude', { info, projectId: sel.projectId });
    }
  });

  cards.addEventListener('input', (e) => {
    const inp = e.target.closest('.q-other');
    if (!inp || !currentAsk()) return;
    const { req } = currentAsk();
    const qid = Number(inp.getAttribute('data-qother'));
    const st = questionState(req);
    const v = inp.value;
    st.others[qid] = v;
    if (v.trim()) {
      st.picks[qid] = new Set();
      const block = inp.closest('.question-block');
      if (block) {
        block.querySelectorAll('.q-option').forEach((n) => {
          n.classList.remove('selected');
          const mark = n.querySelector('.q-mark');
          if (mark) {
            mark.classList.remove('on');
            mark.innerHTML = icon('circle', 16);
          }
        });
      }
    }
    // The card already shows this; don't rebuild it mid-typing.
    for (const e of cardEntries()) if (ui.cardBlocks.has(e.key)) ui.cardBlocks.get(e.key).html = e.html;
    updateQuestionSubmitState();
  });
}
