'use strict';
// A task: the bar above its conversation, what is in the way of it, its plan, and the questions
// before it is merged or discarded. Mirrors TaskView.swift, PlanCard.swift and MergeSheet.

function button(doName, id, label, { primary = false, help = '', disabled = false, data = '' } = {}) {
  return `<button type="button" class="${primary ? 'primary-btn' : 'plain-btn bordered'}" data-do="${doName}" data-id="${esc(id)}" ${data} title="${esc(help)}" ${disabled ? 'disabled' : ''}>${label}</button>`;
}

// ---------- Instead of the conversation ----------

// { title, detail, log, working, buttons } while the task has no conversation to show; null when it has.
function taskMessage(t) {
  const back = button('openChat', t.id, 'Back to chat', { primary: true });
  const forget = button('forgetTask', t.id, 'Remove from list');
  const discard = button('discard', t.id, 'Discard…');
  if (t.busy) return { title: t.open ? 'Closing the task…' : 'Reopening the task…', working: true };
  if (t.phase === 'merged') {
    return {
      title: `Merged into ${t.baseBranch}`,
      detail: `One commit, ${t.mergedCommit.slice(0, 7)}: ${t.title}. Nothing was pushed. The single steps are still on the branch ${t.branch}.`,
      buttons: back + forget,
    };
  }
  if (t.phase === 'discarded') {
    return {
      title: 'This task is closed',
      detail: `Its work is on the branch ${t.branch}. Reopen it to continue the conversation.`,
      buttons: button('reopenTask', t.id, 'Reopen', { primary: true }) + forget,
    };
  }
  if (t.state === 'waiting') {
    return {
      title: 'Not started yet',
      detail: t.waitsFor.map((x) => `It starts after “${x}” is merged.`).join('\n'),
      buttons: back + button('startTask', t.id, 'Start now') + discard,
    };
  }
  if (t.state === 'setupFailed') {
    return {
      title: 'The task could not be set up',
      detail: t.setupError,
      log: t.setupLog,
      buttons:
        button('setUpTask', t.id, 'Try again', { primary: true }) +
        (t.hasFolder ? button('setUpTask', t.id, 'Start without the setup command', { data: 'data-skip="1"' }) : '') +
        discard,
    };
  }
  if (t.phase === 'setup') {
    return { title: 'Preparing a separate copy of the code…', detail: `${t.branch} from ${t.baseBranch}`, log: t.setupLog, working: true, buttons: discard };
  }
  if (t.missing) {
    return {
      title: "The task's folder is missing",
      detail: `${t.worktree} was removed outside Backroom. It can be made again from the branch ${t.branch}; changes that were not committed are gone.`,
      buttons: button('reopenTask', t.id, 'Make it again', { primary: true }) + discard,
    };
  }
  return null;
}

function messageHtml({ title, detail, log, working, buttons }) {
  return `<div class="page-message">${working ? spin(false) : ''}<div class="page-message-title">${esc(title)}</div>
    ${detail ? `<div class="page-message-detail">${esc(detail)}</div>` : ''}
    ${log && log.trim() ? `<pre class="page-log mono">${esc(log.replace(/^\n+|\n+$/g, ''))}</pre>` : ''}
    <div class="page-message-buttons">${buttons || ''}</div></div>`;
}

// ---------- Above the conversation ----------

function taskHeadHtml(t) {
  const c = t.changes;
  const changed = c && c.files > 0;
  const counts = changed && !ui.showChanges ? `<span class="diff-add">+${c.added}</span><span class="diff-del">−${c.deleted}</span>` : '';
  return `<div class="chat-head">
    <button type="button" class="plain-btn back" data-do="openChat" title="Back to the project's chat">${icon('chevronLeft', 13)}<span>Chat</span></button>
    <div class="head-title" title="${esc(`${t.request}\n\n${roleName(t.role)}, on ${t.branch} from ${t.baseBranch}`)}"><div class="head-name">${esc(t.title)}</div>
      <div class="head-state">${dot(t.state, t.unread, t.label)}<span>${esc(t.label)}</span></div></div>
    ${t.state === 'interrupted' ? button('continueTask', t.id, 'Continue', { primary: true, help: 'Backroom or Claude Code stopped in the middle of the work' }) : ''}
    <button type="button" class="plain-btn bordered" data-do="toggleChanges" title="See what this task changed, file by file (Ctrl+Shift+D)">${ui.showChanges ? 'Conversation' : 'Changes'}${counts}</button>
    ${button('merge', t.id, 'Merge…', { disabled: !changed || ['working', 'needsYou'].includes(t.state), help: `Put the changes on ${t.baseBranch} as one commit` })}
    ${button('discard', t.id, 'Discard…')}</div>`;
}

function setupBarHtml() {
  const draft = S.team && S.team.draft;
  if (!draft) return '';
  const p = activeProject();
  return `<div class="chat-head setup-bar"><span class="head-title">${esc(draft.team ? `I wrote down what I learned about ${p.name}.` : 'The suggested project setup cannot be read.')}</span>
    ${button('openHome', p.id, 'Look at it')}
    ${draft.team ? button('acceptDraft', p.id, 'Use it', { primary: true, help: 'Every agent in this project is told this from now on' }) : ''}</div>`;
}

function incognitoHeadHtml() {
  return `<div class="chat-head" title="Claude does not use or write memory here. Files it changes stay changed, the messages still go to the provider, and the cost counts as usual.">
    ${icon('eyeOff', 15)}<span class="bold">Incognito</span><span class="head-title secondary">Not saved, and gone when you end it or quit Backroom</span>
    ${button('endIncognito', S.selection.token, 'End', { help: 'End this session. Its messages cannot be brought back.' })}</div>`;
}

function renderChatHead() {
  const t = shownTask();
  let html = '';
  if (t) html = taskHeadHtml(t);
  else if (S.isTriage) html = setupBarHtml();
  else if (S.selection && S.selection.kind === 'incognito') html = incognitoHeadHtml();
  setHtml($('chat-head'), html);
}

// ---------- The plan ----------

// Above the input of a task: its plan, the part that runs, or what the last part did.
function planCardHtml(t) {
  const plan = t.plan;
  const name = `Part ${plan.current + 1} of ${plan.parts.length}`;
  const part = plan.parts[plan.current];
  const check = (S.team && S.team.setup.check) || '';
  const line = (text, right = '') => `<div class="plan-line">${spin(false)}<span class="ellipsis">${esc(text)}</span><span class="spacer"></span>${right}</div>`;
  if (t.checking) return line(plan.state === 'working' ? `${name}: looking at the result${check ? ` and running ${check}` : ''}…` : 'One moment…');
  if (session.isThinking) {
    if (plan.state !== 'working' || !part) return '';
    const used = `${Math.floor(session.stretchSeconds / 60)} of ${S.prefs.partMinutes} min · ${session.stretchLines} of ${S.prefs.partLines} lines`;
    return line(`${name}: ${part.title}`, `<span class="secondary small mono-num" title="Then it checks its own work">${esc(used)}</span>`);
  }
  if (plan.state === 'proposed') return proposalHtml(t, plan);
  if (plan.state === 'review') return reviewHtml(t, plan, name, check);
  return `<div class="plan-line"><span>${name} was interrupted.</span><span class="spacer"></span>${button('reviewPart', t.id, 'See what it did')}</div>`;
}

function proposalHtml(t, plan) {
  const title = plan.undone ? `Part ${plan.current + 1} is undone` : plan.current === 0 ? 'Plan' : 'New plan for the rest';
  const rows = plan.parts.map((p, i) => {
    const finished = i < plan.current;
    const files = !finished && p.files.length ? `<span class="plan-files mono" title="${esc(p.files.join('\n'))}">${esc(p.files.join(', '))}</span>` : '';
    return `<div class="plan-row" title="${esc(p.done)}"><span class="plan-no">${finished ? `<span class="green">${icon('check', 12)}</span>` : i + 1}</span>
      <span class="plan-text"><span class="${finished ? 'secondary' : ''}">${esc(p.title)}</span>${files}</span>
      ${!finished && p.effort !== 'low' ? '<span class="secondary small" title="The agent expects this part to be hard">thinks more</span>' : ''}</div>`;
  });
  const start = plan.current === 0 && !plan.undone ? 'Start' : `Start part ${plan.current + 1}`;
  return `<div class="plan-title">${title}</div><div class="plan-rows">${rows.join('')}</div>
    <div class="plan-buttons">${button('startPart', t.id, start, { primary: true })}<span class="secondary small">Or write below what should be different.</span></div>`;
}

function reviewHtml(t, plan, name, check) {
  const r = plan.result;
  const last = plan.current >= plan.parts.length - 1;
  const next = plan.parts[plan.current + 1];
  let html = `<div class="plan-title">${esc(r && r.stopped ? `${name} stopped: ${r.stopped}` : `${name} is finished`)}</div>`;
  if (r) {
    html += `<div class="plan-line"><span>${r.files === 0 ? 'No files changed' : `${count(r.files, 'file')} changed`}</span>${diffHtml(r.added, r.deleted)}</div>`;
    if (r.check) {
      const open = ui.openRows.has('check-' + t.id);
      const label = r.check.ok ? 'Check passed' : plan.failures > 1 ? `Check failed ${plan.failures} times` : 'Check failed';
      html += `<button type="button" class="plan-check" data-do="toggleCheck" data-id="${esc(t.id)}"><span class="${r.check.ok ? 'green' : 'red'}">${icon(r.check.ok ? 'checkCircle' : 'xCircle', 14)}</span>
        <span>${label}</span><span class="secondary small mono ellipsis">${esc(r.check.command)}</span>${icon(open ? 'chevronDown' : 'chevronRight', 11)}</button>`;
      if (open) html += `<pre class="page-log mono short">${esc(r.check.output)}</pre>`;
    } else if (r.files > 0) {
      html += `<div class="secondary small">${check ? 'The check did not run.' : "Not checked: this project has no check command. Add one on the project's page."}</div>`;
    }
    if (r.outside && r.outside.length) html += `<div class="plan-line small orange" title="${esc(r.outside.join('\n'))}">${icon('alert', 13)}<span>${esc('Not in the plan: ' + r.outside.join(', '))}</span></div>`;
  }
  let buttons;
  if (r && r.stopped) buttons = button('resumePart', t.id, 'Go on with this part', { primary: true }) + (last ? '' : button('startPart', t.id, 'Next part'));
  else if (last) buttons = button('merge', t.id, 'Merge…', { primary: true, disabled: !(t.changes && t.changes.files) });
  else buttons = button('startPart', t.id, 'Continue', { primary: true, help: 'Next: ' + next.title });
  if (!ui.showChanges) buttons += button('toggleChanges', t.id, 'Look at the changes');
  if (r && r.files > 0) {
    buttons += button('undoPart', t.id, 'Undo this part', { help: "Puts the files back as they were before this part. The undone work stays in the task's branch." });
  }
  const hint = last ? 'That was the last part. You can also write below what should be different.' : `Next: ${next.title}. Or write below what should be different.`;
  return `${html}<div class="plan-buttons">${buttons}</div><div class="secondary small">${esc(hint)}</div>`;
}

Object.assign(DO, {
  toggleChanges: () => showChanges(!ui.showChanges),
  forgetTask: ({ id }) => act('forgetTask', id),
  reopenTask: ({ id }) => actOrSay('reopenTask', id),
  discard: ({ id }) => askDiscard(id),
  startPart: ({ id }) => act('startPart', id),
  resumePart: ({ id }) => act('resumePart', id),
  undoPart: ({ id }) => act('undoPart', id),
  reviewPart: ({ id }) => act('reviewPart', id),
  toggleCheck: ({ id }) => {
    if (!ui.openRows.delete('check-' + id)) ui.openRows.add('check-' + id);
    renderCards();
  },
});

// ---------- Before it is closed ----------

function askDiscard(id) {
  openModal({ type: 'discard', id });
}

function discardHtml(m) {
  const t = taskOf(m.id) || {};
  return `<div class="modal small-modal"><div class="modal-body"><div class="modal-title">Discard “${esc(t.title)}”?</div>
    <div class="alert-text secondary">The agent stops and the task's folder is removed. Its work is committed to the branch ${esc(t.branch)}, so you can reopen the task later. Files that git ignores, such as build output, are deleted.</div></div>
    <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn danger" data-do="discardNow" data-id="${esc(m.id)}">Discard task</button></div></div>`;
}

DO.discardNow = ({ id }) => {
  closeModal();
  act('discardTask', id);
};

function openMerge(id) {
  const t = taskOf(id);
  if (t) openModal({ type: 'merge', id, message: t.title, working: false, conflicts: [], problem: '' });
}

// Confirms a merge, and says what is in the way when git cannot do it.
function mergeHtml(m) {
  const t = taskOf(m.id) || {};
  const conflicts = m.conflicts.length > 0;
  const off = m.working ? 'disabled' : '';
  const body = conflicts
    ? `<div class="alert-text secondary">Both changed the same lines in these files. Nothing was merged. The agent can combine both sides in the task; then merge again.</div>
       <pre class="page-log mono short">${esc(m.conflicts.slice(0, 12).join('\n') + (m.conflicts.length > 12 ? '\n…' : ''))}</pre>`
    : `<div class="alert-text secondary">All changes of this task become one commit on ${esc(t.baseBranch)}. The task closes and its folder is removed; its branch stays. Nothing is pushed.</div>
       <textarea id="merge-message" class="text-input" rows="2" placeholder="Commit message" ${off}>${esc(m.message)}</textarea>`;
  const go = conflicts
    ? `<button type="button" class="primary-btn" data-do="resolveConflicts" ${off}>Let the agent resolve it</button>`
    : `<button type="button" class="primary-btn" data-do="mergeNow" id="merge-now" ${off || !m.message.trim() ? 'disabled' : ''}>Merge</button>`;
  return `<div class="modal small-modal wide"><div class="modal-body"><div class="modal-title">${esc(conflicts ? `This task conflicts with ${t.baseBranch}` : `Merge into ${t.baseBranch}`)}</div>
    ${body}${m.problem ? `<div class="problem">${esc(m.problem)}</div>` : ''}</div>
    <div class="modal-footer">${m.working ? spin(false) : ''}<span class="spacer"></span><button type="button" class="plain-btn" data-modal="close" ${off}>Cancel</button>${go}</div></div>`;
}

DO.mergeNow = async () => {
  const m = ui.modal;
  const t = taskOf(m.id);
  if (!t || m.working || !m.message.trim()) return;
  Object.assign(m, { working: true, problem: '' });
  renderModal();
  try {
    const r = await action('mergeTask', { id: m.id, message: m.message.trim() });
    if (r.merged) {
      if (ui.modal === m) closeModal();
      return;
    }
    m.conflicts = r.conflicts || [];
    m.problem = r.error || (r.nothing ? `${t.baseBranch} already has everything this task changed. You can discard the task.` : '');
  } catch (err) {
    m.problem = err.message;
  } finally {
    m.working = false;
  }
  if (ui.modal === m) renderModal();
};

DO.resolveConflicts = () => {
  const { id, conflicts } = ui.modal;
  closeModal();
  act('resolveConflicts', { id, files: conflicts });
};
