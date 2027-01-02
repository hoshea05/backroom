'use strict';
// A task: the bar above its conversation, what is in the way of it, and the questions before it is
// merged or discarded. Mirrors TaskPane.swift, TaskHeader.swift and MergeSheet.

function button(doName, id, label, { primary = false, help = '', disabled = false, data = '' } = {}) {
  return `<button type="button" class="${primary ? 'primary-btn' : 'plain-btn bordered'}" data-do="${doName}" data-id="${esc(id)}" ${data} title="${esc(help)}" ${disabled ? 'disabled' : ''}>${label}</button>`;
}

// ---------- Instead of the conversation ----------

// { title, detail, log, working, buttons } while the task has no conversation to show; null when it has.
function taskMessage(t) {
  const back = button('closeThread', t.id, 'Back', { primary: true });
  const forget = button('forgetTask', t.id, 'Remove from list');
  const discard = button('discard', t.id, 'Discard…');
  if (t.busy) return { title: t.open ? 'Closing the task…' : 'Reopening the task…', working: true };
  if (t.phase === 'merged') {
    return {
      title: `Merged into ${t.baseBranch}`,
      detail: `One commit, ${t.mergedCommit.slice(0, 7)}: ${t.title}. Nothing was pushed.`,
      buttons: back + forget,
    };
  }
  if (t.phase === 'discarded') {
    return {
      title: t.answered ? 'Done, no files changed' : 'This task is closed',
      detail: `Its work is on the branch ${t.branch}. Reopen it to continue the conversation.`,
      buttons: button('reopenTask', t.id, 'Reopen', { primary: true }) + forget,
    };
  }
  if (t.state === 'proHold') {
    const p = activeProvider();
    const range = pure.proCostRange(p);
    return {
      title: 'Triage chose the Pro model for this task',
      detail: `${pure.proName(p)} costs ${range ? `about ${range}` : 'much more than'} the main model (${pure.mainName(p)}) per token (half price off-peak). Start it on the main model, or allow Pro. You can change it later in this thread's … menu.`,
      buttons: button('proHold', t.id, 'Start on Main', { primary: true }) + button('proHold', t.id, 'Start on Pro', { data: 'data-pro="1"' }) + discard,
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

function backHtml() {
  const others = taskGroups(activeProject().id).needsYou.filter((x) => x.id !== S.selection.id).length;
  const help = `Back to the ${S.threadFromBoard ? 'board' : 'threads'}${others ? `. ${others === 1 ? '1 other needs' : `${others} others need`} you.` : ''}`;
  return `<button type="button" class="icon-btn back" data-do="closeThread" title="${help}" aria-label="Back">${icon('chevronLeft', 15)}${others ? `<span class="tb-count">${others}</span>` : ''}</button>`;
}

const fullHtml = () =>
  `<button type="button" class="icon-btn" data-do="threadFull" title="${S.threadFull ? 'Show the chat beside it' : 'Use the whole window'}">${icon(S.threadFull ? 'shrink' : 'expand', 14)}</button>`;

const canMerge = (t) => !!t.changes && t.changes.files > 0 && !['working', 'needsYou'].includes(t.state);

function taskHeadHtml(p, t) {
  const c = t.changes;
  const counts = c && c.files > 0 && !p.showChanges ? diffHtml(c.added, c.deleted) : '';
  const ratio = pure.proCostRange(activeProvider());
  const quiet = taskMessage(t); // what it says below has the buttons
  let actions = '';
  if (t.pro && t.open) {
    actions += `<span class="pro-badge" title="${esc(`The Pro model costs ${ratio ? `about ${ratio}` : 'much more than'} the main model per token (half price off-peak). Pick Main or Auto in the thread's … menu to stop using Pro.`)}">Pro${ratio ? ` ~${ratio}` : ''}</span>`;
  }
  if (!quiet) {
    if (t.state === 'interrupted') actions += button('continueTask', t.id, 'Continue', { primary: true, help: 'Backroom or Claude Code stopped in the middle of the work' });
    actions += `<button type="button" class="plain-btn bordered" data-do="toggleChanges" title="See what this task changed, file by file (Ctrl+Shift+D)">${p.showChanges ? 'Conversation' : 'Changes'}${counts}</button>`;
    if (canMerge(t)) actions += button('mergeTask', t.id, 'Merge', { primary: true, help: `Put the changes on ${t.baseBranch} as one commit` });
  }
  const more = t.open ? `<button type="button" class="icon-btn" data-do="threadMore" data-id="${esc(t.id)}" title="Model, merge with a message, discard" aria-label="More">${icon('more', 16)}</button>` : '';
  return `<div class="chat-head thread-bar">${backHtml()}
    <div class="head-title" title="${esc(`${t.label} · ${t.title}\n${roleName(t.role)}, on ${t.branch} from ${t.baseBranch}`)}"><div class="head-name">${esc(t.title)}</div>
      <div class="head-state">${dot(t.state, true, t.label)}<span>${esc(t.busy ? 'One moment…' : t.label)}</span></div></div>
    <div class="head-actions">${actions}</div><div class="head-tools">${fullHtml()}${more}</div></div>`;
}

// A conversation that is no task.
function chatHeadHtml() {
  return `<div class="chat-head thread-bar">${backHtml()}<div class="head-title"><div class="head-name">${esc(S.info ? S.info.title : 'New separate chat')}</div><div class="head-state">Works in the project folder itself</div></div><div class="head-tools">${fullHtml()}</div></div>`;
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
    <span class="spacer"></span>${button('endIncognito', S.selection.token, 'End', { help: 'End this session. Its messages cannot be brought back.' })}</div>`;
}

function renderChatHead(p) {
  let html = '';
  if (p.task) html = taskHeadHtml(p, p.task);
  else if (p === panes.panel) html = chatHeadHtml();
  else if (p.isTriage) html = setupBarHtml();
  else if (p.kind === 'incognito') html = incognitoHeadHtml();
  setHtml(p.els.head, html);
}

Object.assign(DO, {
  closeThread: () => act('closeThread'),
  threadFull: () => act('setThreadFull', !S.threadFull),
  threadMore: ({ id }, el) => {
    const r = el.getBoundingClientRect();
    showMenu(r.right - 200, r.bottom + 4, threadItems(taskOf(id)));
  },
  toggleChanges: () => showChanges(!panes.panel.showChanges),
  forgetTask: ({ id }) => act('forgetTask', id),
  reopenTask: ({ id }) => actOrSay('reopenTask', id),
  discard: ({ id }) => askDiscard(id),
});

function threadItems(t) {
  const p = activeProvider();
  const items = [];
  if (pure.canUsePro(p)) {
    const ratio = pure.proCostRange(p);
    const help = `Model for this task: Auto is ${pure.mainName(p)}, also for hard work. Pro is ${pure.proName(p)}. Pro costs ${ratio ? `about ${ratio}` : 'much more than'} the main model per token; pick Main or Auto to stop using Pro. Main or Pro pins it; a change applies from the next turn.`;
    items.push(modelItem(t.model, help, (choice) => act('setTaskModel', { id: t.id, choice })));
  }
  items.push({ label: 'Merge with a message…', disabled: !canMerge(t), onClick: () => openMerge(t.id) }, { separator: true }, { label: 'Discard…', danger: true, onClick: () => askDiscard(t.id) });
  return items;
}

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

// A session that is saved nowhere has something in it.
function endIncognitoHtml(m) {
  return `<div class="modal small-modal"><div class="modal-body"><div class="modal-title">End this incognito session?</div><div class="alert-text secondary">Its messages are not saved and cannot be brought back.</div></div>
    <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn danger" data-do="endIncognitoNow" data-id="${esc(m.token)}">End session</button></div></div>`;
}

DO.discardNow = ({ id }) => {
  closeModal();
  act('discardTask', id);
};

function openMerge(id) {
  const t = taskOf(id);
  if (t) openModal({ type: 'merge', id, message: t.commit || t.title, working: false, conflicts: [], problem: '' });
}

// Confirms a merge, and says what is in the way when git cannot do it.
function mergeHtml(m) {
  const t = taskOf(m.id) || {};
  const conflicts = m.conflicts.length > 0;
  const off = m.working ? 'disabled' : '';
  const body = conflicts
    ? `<div class="alert-text secondary">Both changed the same lines in these files. Nothing was merged. The agent can combine both sides in the task; then merge again.</div>
       <pre class="page-log mono short">${esc(m.conflicts.slice(0, 12).join('\n') + (m.conflicts.length > 12 ? '\n…' : ''))}</pre>`
    : `<div class="alert-text secondary">All changes of this task become one commit on ${esc(t.baseBranch)}. The task closes, and its folder and branch are removed. Nothing is pushed.</div>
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
