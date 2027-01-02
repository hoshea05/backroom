'use strict';
// What runs in the background of a conversation, behind a button in its input, and the side chat
// beside it. Mirrors Processes.swift and SideChat.swift.

// ---------- What runs ----------

const isAgent = (p) => p.kind === 'background' && p.name !== 'Bash';
const processKind = (p) => (p.kind === 'background' && !isAgent(p) ? 'Background' : p.name);
const background = (s) => (s ? s.processes.filter((p) => p.kind === 'background') : []);
const procElapsed = (startedAt) => durationStr(Math.max(0, Math.floor((Date.now() - Number(startedAt || 0)) / 1000)));

// { pane, id, output, timer }: whose list is open, and which one of it is shown in full.
let running = null;

function renderRunning(p) {
  const n = background(p.shown).length;
  setHtml(p.els.running, n ? `<button type="button" class="running-btn" data-do="running" title="What goes on in the background">${spin(true)}<span>${n} running</span></button>` : '');
}

function processHtml(p) {
  const steps = p.steps.length ? ` · ${count(p.steps.length, 'step')}` : '';
  return `<div class="proc-row" role="button" data-do="showProcess" data-id="${esc(p.id)}" title="Click for details">${spin(true)}
    <div class="proc-text"><div class="proc-sum">${esc(p.summary || processKind(p))}</div>
      <div class="proc-meta">${esc(processKind(p))} · <span class="proc-time" data-start="${Number(p.startedAt) || 0}">${procElapsed(p.startedAt)}</span>${steps}</div>
      ${p.detail ? `<div class="proc-meta two">${esc(p.detail)}</div>` : ''}</div>
    <button type="button" class="proc-stop" data-do="stopProcess" data-id="${esc(p.id)}" title="Stop it; the rest goes on">${icon('stopSquare', 9)}</button></div>`;
}

// The command or request in full, with its steps or the end of its output.
function processDetailHtml(p) {
  const block = (title, text, size) => (text ? `${title ? `<div class="secondary small">${title}</div>` : ''}<pre class="page-log mono ${size}">${esc(text)}</pre>` : '');
  return `<div class="process-detail"><div class="proc-head"><button type="button" class="icon-btn tiny" data-do="allRunning" title="Everything that runs">${icon('chevronLeft', 13)}</button><span class="bold">${esc(p.summary || p.name)}</span></div>
    ${block('', p.request, 'short')}${block('Steps', p.steps.join('\n'), 'end')}${block('Output', running.output, 'end')}</div>`;
}

function runningHtml() {
  const list = background(running.pane.shown);
  const one = list.find((p) => p.id === running.id);
  return one ? processDetailHtml(one) : list.map(processHtml).join('');
}

function renderRunningList() {
  if (!running) return;
  if (!background(running.pane.shown).length) {
    closePopover();
    return;
  }
  if (running.id && !background(running.pane.shown).some((p) => p.id === running.id)) showProcess(null);
  if (drawPopover()) for (const pre of $('popover').querySelectorAll('.page-log.end')) pre.scrollTop = pre.scrollHeight;
}

function showProcess(id) {
  clearInterval(running.timer);
  Object.assign(running, { id, output: '', timer: null });
  $('popover').style.width = id ? '460px' : '320px';
  placePopover();
  if (!id) return;
  const { pane } = running;
  const read = async () => {
    const output = await action('processOutput', { id, key: pane.key }).catch(() => '');
    if (!running || running.id !== id) return;
    running.output = output;
    renderRunningList();
  };
  running.timer = setInterval(read, 1000);
  read();
}

function tickProcesses() {
  for (const el of document.querySelectorAll('.proc-time')) el.textContent = procElapsed(el.dataset.start);
}

Object.assign(DO, {
  running: (_d, el) => {
    const pane = paneOf(el);
    const closed = () => {
      clearInterval(running && running.timer);
      running = null;
    };
    const before = running;
    running = { pane, id: null, output: '', timer: null };
    if (!openPopover('running', el, { width: 320, draw: runningHtml, closed, above: true })) running = null;
    else if (before) clearInterval(before.timer);
  },
  showProcess: ({ id }) => {
    showProcess(id);
    renderRunningList();
  },
  allRunning: () => {
    showProcess(null);
    renderRunningList();
  },
  stopProcess: ({ id }) => running && running.pane.act('stopProcess', { id }),
});

// ---------- The side chat ----------

// A second, small conversation about the first one. Claude sees everything said so far, and
// nothing asked here goes into the main conversation.
const sideOpen = (p) => S.sideChatOpen && S.hasSideChat && p.selected;

// /btw: opens it for this conversation and asks.
async function askAside(p, text) {
  if (!sideOpen(p)) await act('toggleSideChat', selectionOf(p.wanted));
  if (text) p.act('askSide', { text });
}

// The selection a key stands for; see selKeyOf.
function selectionOf(key) {
  const [kind, projectId, ...rest] = key.split(':');
  const id = rest.join(':');
  return { new: { kind: 'newTask', projectId, token: id }, s: { kind: 'session', projectId, id }, t: { kind: 'task', projectId, id }, i: { kind: 'incognito', projectId, token: id } }[kind];
}

function fitSideText(el) {
  el.style.height = 'auto';
  const border = el.offsetHeight - el.clientHeight;
  el.style.height = Math.min(el.scrollHeight + border, 140) + 'px';
}

function sideEntry(q) {
  let answer = `<div class="side-wait">${spin(true)}<span>Thinking…</span><button type="button" class="link-btn" data-do="cancelSide" data-id="${esc(q.id)}">Cancel</button></div>`;
  if (q.answer != null) answer = `<div class="md">${renderMarkdown(q.answer)}</div>`;
  else if (q.error != null) answer = `<div class="problem">${esc(q.error)}</div>`;
  return { key: q.id, html: `<div class="side-exchange"><div class="side-question">${esc(q.question)}</div>${answer}</div>` };
}

function renderSide(p) {
  const open = sideOpen(p);
  const opening = open && p.els.side.classList.contains('hidden');
  p.els.side.classList.toggle('hidden', !open);
  if (!open) return;
  const s = p.shown;
  const list = (s && s.side) || [];
  const done = list.some((q) => q.answer != null || q.error != null);
  setHtml(
    p.els.sideHead,
    `<span class="bold">Side chat</span><span class="spacer"></span>${done ? '<button type="button" class="link-btn" data-do="clearSide">Clear</button>' : ''}<button type="button" class="icon-btn tiny" data-do="closeSide" title="Close (Ctrl+;)">${icon('x', 13)}</button>`
  );
  const started = !!(s && s.sessionID);
  const empty = started
    ? 'Ask about this conversation. Claude answers from what it already knows, also while it works, and nothing here is added to the conversation.'
    : 'Send a first message, then ask about it here.';
  const box = p.els.sideList;
  const atEnd = box.scrollHeight - box.scrollTop - box.clientHeight < 60;
  p.sideBlocks = patchBlocks(box, list.length ? list.map(sideEntry) : [{ key: 'empty', html: `<div class="secondary small">${empty}</div>` }], p.sideBlocks, false);
  if (atEnd) box.scrollTop = box.scrollHeight;
  p.els.sideText.disabled = !started || s.loading;
  if (opening) p.els.sideText.focus();
}

Object.assign(DO, {
  closeSide: () => act('toggleSideChat'),
  clearSide: (_d, el) => paneOf(el).act('clearSide'),
  cancelSide: ({ id }, el) => paneOf(el).act('cancelSide', { id }),
});

function wireSide(p) {
  const field = p.els.sideText;
  field.addEventListener('input', () => fitSideText(field));
  field.addEventListener('keydown', (e) => {
    if (e.isComposing || e.keyCode === 229 || e.key !== 'Enter' || e.shiftKey) return;
    e.preventDefault();
    const text = field.value.trim();
    if (!text) return;
    p.act('askSide', { text }); // says it when the key is missing
    if (!S.activeProviderHasKey) return;
    field.value = '';
    fitSideText(field);
  });
}
