'use strict';
// The panel beside the chat: the project's threads by what they need, with what the owner can do right
// on their row. In General, which has no chat of its own, the conversations. Mirrors ThreadsPanel.swift,
// TaskButtons.swift and ThreadAsk.swift.

const STATE_COLOR = {
  working: 'accent',
  settingUp: 'accent',
  needsYou: 'blue',
  proHold: 'blue',
  interrupted: 'blue',
  ready: 'blue',
  setupFailed: 'red',
  waiting: 'ring',
  discarded: 'ring',
  merged: 'green',
  done: 'green',
};
const STATE_LABEL = {
  needsYou: 'Needs you',
  working: 'Working',
  ready: 'Ready for you',
  interrupted: 'Interrupted',
  setupFailed: 'Setup failed',
  settingUp: 'Setting up',
  proHold: 'Allow Pro?',
  waiting: 'Next',
};

// Blue needs the owner, the accent colour is working, a ring has not started. One that was looked
// at already is less loud.
function dot(state, unread, title) {
  const color = state === 'ready' && !unread ? 'seen' : STATE_COLOR[state] || 'seen';
  return `<span class="state-dot ${color}" title="${esc(title || STATE_LABEL[state] || '')}"></span>`;
}

function tasksIn(projectId, open) {
  const time = (t) => t.closedAt || t.createdAt;
  return S.tasks.filter((t) => t.projectID === projectId && t.open === open).sort((a, b) => time(b) - time(a));
}

// The groups of open tasks, each in the order it is shown. What the owner set aside on the board is in Later.
function taskGroups(projectId) {
  const open = tasksIn(projectId, true).filter((t) => !S.board || !parkedAt(S.board, t.id, t.state));
  const waiting = open.filter((t) => ![...AT_WORK, 'waiting'].includes(t.state));
  return {
    // What holds an agent up comes before finished work.
    needsYou: [...waiting.filter((t) => t.state !== 'ready'), ...waiting.filter((t) => t.state === 'ready')],
    working: open.filter((t) => AT_WORK.includes(t.state)),
    // The one that starts first on top.
    next: open.filter((t) => t.state === 'waiting').reverse(),
  };
}

const sessionSelection = (s, projectId) => (s.fromClaude ? { kind: 'claude', projectId, file: s.file } : { kind: 'session', projectId, id: s.id });
const isFreshChat = () => S.selection && S.selection.kind === 'newTask' && !S.isTriage;
const isSelected = (sel) => selKeyOf(sel) === S.selectionKey;

// "now", "6m", "3h", "2d": short enough to stand beside a title.
function ago(ms) {
  const s = Math.max(0, (Date.now() - ms) / 1000);
  if (s < 60) return 'now';
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  return s < 86400 ? `${Math.floor(s / 3600)}h` : `${Math.floor(s / 86400)}d`;
}

// ---------- What the owner can do with a thread ----------

function taskButtons(t) {
  const b = (name, label, primary, help = '', data = '') => button(name, t.id, label, { primary, help, data, disabled: t.busy });
  switch (t.state) {
    case 'waiting':
      return t.waitsFor.length ? '' : b('startTask', 'Start now');
    case 'proHold':
      return b('proHold', 'Start on Main', true) + b('proHold', 'Start on Pro', false, '', 'data-pro="1"');
    case 'interrupted':
      return b('continueTask', 'Continue');
    case 'setupFailed':
      return b('setUpTask', 'Try again', true) + b('openTask', 'Look at it');
    case 'ready':
      if (t.planWaits) return b('openTask', 'Look at it', true);
      if (t.changes && t.changes.files) {
        return b('mergeTask', 'Merge', true, `Put the changes on ${t.baseBranch} as one commit`) + b('seeChanges', `Changes${diffHtml(t.changes.added, t.changes.deleted)}`);
      }
      return t.changes ? b('closeTask', 'Close', false, 'Take it off the list. It changed no files.') : b('openTask', 'Look at it');
    default:
      return '';
  }
}

// What an agent asks, with its answers as buttons when one click is enough.
function threadAskHtml(t) {
  const req = t.pending[0];
  if (!req) return '';
  const look = button('openTask', t.id, 'Look at it', { primary: true });
  const html = (text, buttons) => `<div class="thread-line asks">${esc(text)}</div><div class="thread-buttons">${buttons}</div>`;
  if (req.toolName === 'ExitPlanMode') return html('It has a plan for you to approve.', look);
  if (req.toolName !== 'AskUserQuestion') return html(`It asks to use ${req.toolName}.`, look);
  const questions = pure.parseAskQuestions(req.input);
  const q = questions[0];
  const text = (q && q.text) || 'It has a question for you.';
  if (questions.length !== 1 || q.multiSelect || !q.options.length || q.options.length > 4) return html(text, look);
  return html(text, q.options.map((o, i) => button('answerThread', t.id, esc(o.label), { primary: i === 0, help: o.detail || '', data: `data-req="${esc(req.id)}" data-option="${i}"` })).join(''));
}

// ---------- Rows ----------

function rowHtml({ mark, title, when, line = '', lines = 1, below = '', attrs = '', help = '' }) {
  return `<div class="thread-row" role="button" ${attrs} title="${esc(help)}">
    <span class="thread-mark">${AT_WORK.includes(mark) ? spin(true) : dot(mark, true)}</span>
    <div class="thread-text"><div class="thread-head"><span class="thread-title">${esc(title)}</span>${when ? `<span class="thread-age" data-at="${when}">${ago(when)}</span>` : ''}</div>
      ${line ? `<div class="thread-line${lines > 1 ? ' two' : ''}">${esc(line)}</div>` : ''}${below}</div></div>`;
}

function taskRowHtml(t) {
  const asks = t.busy ? '' : threadAskHtml(t);
  const buttons = taskButtons(t);
  return rowHtml({
    mark: t.state,
    title: t.title,
    when: t.at,
    line: t.busy ? 'One moment…' : asks ? '' : t.line,
    lines: ['ready', 'setupFailed'].includes(t.state) ? 2 : 1,
    below: asks || (buttons ? `<div class="thread-buttons">${buttons}</div>` : ''),
    attrs: `data-do="openTask" data-menu="task" data-id="${esc(t.id)}"`,
    help: `${t.label} · ${t.title}`,
  });
}

// Something nobody has started: on the board for later, given to Triage, or done without a task.
function itemRowHtml(row) {
  const note = (row.item.note || '').split(/\r?\n/).find((l) => l.trim()) || '';
  return rowHtml({
    mark: row.column === 'done' ? 'done' : 'waiting',
    title: row.title,
    when: row.column === 'done' ? row.item.doneAt : 0,
    line: row.column === 'next' ? 'With Triage' : note.trim(),
    below: row.column === 'later' ? `<div class="thread-buttons">${button('startLater', row.id, 'Start', { help: 'Give it to Triage, who makes a thread of it' })}</div>` : '',
    attrs: `data-do="openBoard" data-menu="boardItem" data-id="${esc(row.id)}"`,
    help: 'On the board',
  });
}

const rowOf = (row) => (row.task ? taskRowHtml(row.task) : itemRowHtml(row));
const groupHead = (name, n) => `<div class="group-head">${name} · ${n}</div>`;

// Later and Done start folded.
function foldHtml(name, list, projectId, rows) {
  const open = ui[list].has(projectId);
  return `<button type="button" class="group-head fold" data-do="toggleList" data-list="${list}"><span>${name} · ${rows.length}</span>${icon(open ? 'chevronDown' : 'chevronRight', 10)}</button>`;
}

function threadsHtml(p) {
  const groups = taskGroups(p.id);
  const rows = boardRowsNow();
  const handed = rows.filter((r) => !r.task && r.column === 'next');
  const next = [...groups.next.map((task) => ({ task })), ...handed];
  const later = rows.filter((r) => r.column === 'later');
  const done = rows.filter((r) => r.column === 'done' && !isOld(r)).sort(newestDone);
  let html = '';
  for (const [name, list] of [['Needs you', groups.needsYou.map((task) => ({ task }))], ['Working', groups.working.map((task) => ({ task }))], ['Next', next]]) {
    if (list.length) html += groupHead(name, list.length) + list.map(rowOf).join('');
  }
  if (!html) {
    html = `<div class="threads-empty">${rows.length ? 'Nothing is going on right now.' : 'No threads yet. Tell Triage what you want done; each piece of work gets a thread here.'}</div>`;
  }
  if (later.length) {
    html += foldHtml('Later', 'showLater', p.id, later);
    if (ui.showLater.has(p.id)) html += later.map(rowOf).join('');
  }
  if (done.length) {
    html += foldHtml('Done', 'showDone', p.id, done);
    if (ui.showDone.has(p.id)) {
      const all = ui.showAllClosed.has(p.id);
      html += (all ? done : done.slice(0, 20)).map(rowOf).join('');
      if (!all && done.length > 20) html += '<button type="button" class="link-btn show-all" data-do="toggleList" data-list="showAllClosed">Show all</button>';
    }
  }
  return html;
}

// ---------- Conversations ----------

function sideBubble(sel) {
  const open = S.sideChatOpen && isSelected(sel);
  return `<button type="button" class="row-x bubble${open ? ' on' : ''}" data-do="sideOf" data-sel="${esc(JSON.stringify(sel))}" title="${open ? 'Close side chat (Ctrl+;)' : 'Side chat about this conversation (Ctrl+;)'}">${icon(open ? 'bubble' : 'chat', 12)}</button>`;
}

function sessionRowHtml(s, projectId) {
  const sel = sessionSelection(s, projectId);
  const id = s.fromClaude ? s.file : s.id;
  return `<div class="chat-row${isSelected(sel) ? ' selected' : ''}" role="button" data-do="openSession" data-menu="session" data-claude="${s.fromClaude ? 1 : ''}" data-id="${esc(id)}" draggable="true" data-drag="${esc(`session:${projectId}|${s.fromClaude ? 'c' : 's'}|${id}`)}">
    ${s.state ? dot(s.state, true) : ''}<span class="chat-title">${esc(s.title)}</span>${s.fromClaude ? '<span class="claude-badge" title="From Claude Code. Opens read-only until you continue it.">Claude</span>' : ''}${
      S.titling.includes(s.id) ? spin(true) : ''
    }<span class="spacer"></span>${s.fromClaude ? '' : sideBubble(sel)}<span class="chat-date">${esc(relativeTime(s.date))}</span></div>`;
}

function incognitoRowHtml(i) {
  const sel = { kind: 'incognito', projectId: GENERAL_ID, token: i.token };
  return `<div class="chat-row${isSelected(sel) ? ' selected' : ''}" role="button" data-do="openIncognito" data-menu="incognito" data-id="${esc(i.token)}">
    ${i.state ? dot(i.state, true) : ''}<span class="row-icon">${icon('eyeOff', 13)}</span><span class="chat-title">${esc(i.title)}</span><span class="spacer"></span>${sideBubble(sel)}
    <button type="button" class="row-x" data-do="endIncognito" data-id="${esc(i.token)}" title="End this session. Its messages cannot be brought back.">${icon('x', 12)}</button></div>`;
}

function chatsHtml(p) {
  const general = p.id === GENERAL_ID;
  const { open, history } = S.chats;
  const incognito = general ? S.incognito : [];
  const fresh = isFreshChat();
  let html = '';
  if (fresh || incognito.length || open.length) html += `<div class="group-head">${general ? 'Chats' : 'Separate chats'}</div>`;
  html += incognito.map(incognitoRowHtml).join('');
  if (fresh) html += `<div class="chat-row selected"><span class="chat-title">New session</span><span class="spacer"></span>${sideBubble(S.selection)}</div>`;
  html += open.map((s) => sessionRowHtml(s, p.id)).join('');
  const finished = general ? [] : boardRowsNow().filter((r) => isOld(r)).sort(newestDone);
  if (history.length || finished.length) {
    html += foldHtml('History', 'showHistory', p.id, [...finished, ...history]);
    if (ui.showHistory.has(p.id)) html += historyHtml(p, history, finished);
  }
  return html;
}

let looking = { projectId: null, text: '' }; // what is looked for in History

function historyHtml(p, history, finished) {
  const chats = (list) => list.map((s) => sessionRowHtml(s, p.id)).join('');
  if (!finished.length) return chats(history);
  const text = looking.projectId === p.id ? looking.text : '';
  const words = text.trim().toLowerCase();
  const rows = finished.filter((r) => matches(r, text)).map(rowOf).join('') + chats(history.filter((s) => s.title.toLowerCase().includes(words)));
  return `<input type="text" id="history-search" class="text-input" placeholder="Search what is done" aria-label="Search what is done" value="${esc(text)}" />${rows || '<div class="threads-empty">Nothing found</div>'}`;
}

const NEW_SESSION = () => `<button type="button" class="new-session-btn" data-do="newSession" title="A new conversation not tied to a project (runs in your home folder)">${icon('edit', 14)}<span>New Session</span></button>
  <div class="chat-row" role="button" data-do="newIncognito" title="A session that is not saved (Ctrl+Alt+N). Only in General."><span class="row-icon">${icon('eyeOff', 14)}</span><span class="chat-title">New Incognito Session</span></div>`;

// ---------- The panel ----------

// 'thread' has the panel for itself; the others sit under the tabs.
function panelContent() {
  if (isThread(S.selection)) return 'thread';
  return { board: 'board', home: 'page' }[(S.selection || {}).kind] || 'list';
}

function panelTabsHtml() {
  const at = panelContent();
  const draft = S.team && S.team.draft;
  const tab = (name, id, label, help, mark = '') => `<button type="button" class="panel-tab${at === id ? ' active' : ''}" data-do="${name}" title="${esc(help)}">${label}${mark}</button>`;
  return (
    tab('showThreads', 'list', 'Threads', 'What is going on, by what it needs') +
    tab('openBoard', 'board', 'Board', 'What is wanted now, soon and later. Drag cards to move them.') +
    tab('openHome', 'page', 'Project', draft ? 'A suggested setup waits for you' : 'How it is set up, and what every agent is told', draft ? dot('needsYou', true, 'A suggested setup waits for you') : '')
  );
}

let searchComposing = false;

function renderThreads() {
  if (!S || ui.dragId || searchComposing) return; // a new row would end the drag, or what is being typed
  const p = activeProject();
  const general = p.id === GENERAL_ID;
  const content = panelContent();
  $('panel-tabs').classList.toggle('hidden', general);
  setHtml($('panel-tabs'), general ? '' : panelTabsHtml());
  const box = $('threads');
  box.classList.toggle('hidden', content !== 'list');
  box.classList.toggle('general', general);
  if (content !== 'list') return;
  const field = document.activeElement;
  const at = field && field.id === 'history-search' ? [field.selectionStart, field.selectionEnd] : null;
  if (!setHtml(box, (general ? NEW_SESSION() : threadsHtml(p)) + chatsHtml(p)) || !at || !$('history-search')) return;
  $('history-search').focus({ preventScroll: true });
  $('history-search').setSelectionRange(...at);
}

function tickAges() {
  for (const el of document.querySelectorAll('.thread-age')) el.textContent = ago(Number(el.dataset.at));
}

// ---------- What rows do ----------

const select = (sel) => act('select', sel);

function openTask(id) {
  const t = taskOf(id);
  if (t) select({ kind: 'task', projectId: t.projectID, id });
}

// The keys go on working in the list of conversations.
function rowDo(fn) {
  return (data) => {
    fn(data, activeProject().id);
    if (inGeneral()) $('threads').focus({ preventScroll: true });
  };
}

async function endIncognito(token) {
  const i = S.incognito.find((x) => x.token === token);
  const key = `i:${GENERAL_ID}:${token}`;
  const view = Object.values(views).find((v) => v && v.state && v.key === key);
  // Only what is in view is known here; one with nothing in it just goes.
  if (i && (!view || view.state.items.length)) openModal({ type: 'endIncognito', token });
  else act('endIncognito', token);
}

Object.assign(DO, {
  openChat: () => act('openChat', { projectId: activeProject().id }),
  showThreads: () => act('showThreads', activeProject().id),
  openHome: () => select({ kind: 'home', projectId: activeProject().id }),
  openTask: ({ id }) => openTask(id),
  openSession: rowDo(({ id, claude }, projectId) => select(claude ? { kind: 'claude', projectId, file: id } : { kind: 'session', projectId, id })),
  openIncognito: rowDo(({ id }) => select({ kind: 'incognito', projectId: GENERAL_ID, token: id })),
  endIncognito: ({ id }) => endIncognito(id),
  endIncognitoNow: ({ id }) => {
    closeModal();
    act('endIncognito', id);
  },
  sideOf: ({ sel }) => act('toggleSideChat', JSON.parse(sel)),
  newSession: () => act('startNew', activeProject().id),
  newIncognito: () => act('newIncognito'),
  toggleList: ({ list }) => {
    const { id } = activeProject();
    if (!ui[list].delete(id)) ui[list].add(id);
    renderThreads();
  },
  startTask: ({ id }) => act('startTask', id),
  continueTask: ({ id }) => act('continueTask', id),
  setUpTask: ({ id, skip }) => act('setUpTask', { id, skipCommand: !!skip }),
  closeTask: ({ id }) => act('closeTask', id),
  proHold: ({ id, pro }) => act('answerProHold', { id, usePro: !!pro }),
  mergeTask: ({ id }) => act('mergeNow', id),
  seeChanges: ({ id }) => {
    ui.openChanges = id;
    openTask(id);
  },
  startLater: ({ id }) => act('moveOnBoard', { projectId: activeProject().id, id, place: 'now' }),
  answerThread: ({ id, req, option }) => {
    const t = taskOf(id);
    const r = t && t.pending.find((x) => x.id === req);
    if (!r) return;
    const q = pure.parseAskQuestions(r.input)[0];
    act('answerQuestion', { reqId: req, answers: { [q.text]: q.options[Number(option)].label } });
  },
});

function findSession(id, fromClaude) {
  return [...S.chats.open, ...S.chats.history].find((s) => (fromClaude ? s.file === id : !s.fromClaude && s.id === id)) || null;
}

Object.assign(MENU, {
  task: ({ id }) => {
    const t = taskOf(id);
    if (!t) return null;
    const items = [
      { label: 'Open', onClick: () => openTask(id) },
      { label: 'Rename…', onClick: () => openRename({ type: 'task', id }, t.title) },
    ];
    if (t.phase === 'active' && !t.missing) items.push({ label: 'Show in Explorer', onClick: () => act('showInFolder', t.worktree) });
    items.push({ separator: true });
    if (t.open) {
      if (t.state === 'ready' && t.changes && t.changes.files) items.push({ label: 'Merge with a message…', onClick: () => openMerge(id) });
      return [...items, { label: 'Discard…', danger: true, onClick: () => askDiscard(id) }];
    }
    if (t.phase === 'discarded') items.push({ label: 'Reopen', onClick: () => actOrSay('reopenTask', id) });
    return [...items, { label: 'Remove from list', danger: true, onClick: () => act('forgetTask', id) }];
  },
  boardItem: ({ id }) => {
    const row = boardRowsNow().find((r) => r.id === id);
    if (!row || row.column === 'next') return null;
    const projectId = activeProject().id;
    const move = (label, place) => ({ label, onClick: () => act('moveOnBoard', { projectId, id, place }) });
    return [row.column === 'later' ? move('Mark done', 'done') : move('Not done', 'later'), { label: 'Remove', danger: true, onClick: () => act('removeFromBoard', { projectId, id }) }];
  },
  incognito: ({ id }) => [{ label: 'End', danger: true, onClick: () => endIncognito(id) }],
  session: ({ id, claude }) => {
    const s = findSession(id, !!claude);
    if (!s) return null;
    const projectId = activeProject().id;
    return [
      {
        label: 'Move to',
        submenu: S.projects.filter((p) => p.id !== projectId).map((p) => ({ label: p.name, onClick: () => actOrSay('moveSession', { session: s, from: projectId, to: p.id }) })),
      },
      { label: 'Rename…', onClick: () => openRename({ type: 'session', session: s, projectId }, s.title) },
      { label: 'Summarize Title', onClick: () => act('summarizeTitle', { session: s, projectId }) },
      { label: s.fromClaude ? 'Hide' : 'Delete', danger: true, onClick: () => act('deleteSession', { session: s, projectId }) },
    ];
  },
});

// ---------- Keys, in General ----------

function visibleChats() {
  const p = activeProject();
  const out = S.incognito.map((i) => ({ kind: 'incognito', projectId: GENERAL_ID, token: i.token }));
  if (isFreshChat()) out.push(S.selection);
  out.push(...S.chats.open.map((s) => sessionSelection(s, p.id)));
  if (ui.showHistory.has(p.id)) out.push(...S.chats.history.map((s) => sessionSelection(s, p.id)));
  return out;
}

function stepChat(delta) {
  const all = visibleChats();
  if (!all.length) return;
  const now = all.findIndex(isSelected);
  const next = all[now < 0 ? (delta > 0 ? 0 : all.length - 1) : Math.min(Math.max(now + delta, 0), all.length - 1)];
  if (!isSelected(next)) select(next);
}

function wireThreads() {
  const look = (e) => {
    if (e.target.id !== 'history-search') return;
    searchComposing = e.type !== 'compositionend' && !!e.isComposing;
    looking = { projectId: activeProject().id, text: e.target.value };
    renderThreads();
  };
  $('threads').addEventListener('input', look);
  $('threads').addEventListener('compositionend', look);
  $('threads').addEventListener('focusout', () => (searchComposing = false));
  $('threads').addEventListener('keydown', (e) => {
    if (!inGeneral() || e.target.closest('input, textarea, select') || e.ctrlKey || e.altKey) return;
    if (e.key === 'ArrowUp' || e.key === 'ArrowDown') stepChat(e.key === 'ArrowUp' ? -1 : 1);
    else if (e.key === 'Delete' || e.key === 'Backspace') {
      if (S.selection.kind === 'incognito') endIncognito(S.selection.token);
      else if (S.info) act('deleteSession', { session: S.info, projectId: S.selection.projectId });
    } else return;
    e.preventDefault();
  });
  setInterval(tickAges, 30000);
}
