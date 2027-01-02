'use strict';
// What a task changed: the files on the left, one file's changes on the right. A click on a line
// leaves a comment for the agent. Mirrors ChangesView.swift.

// `data`: all files of task `id` with their lines, or null while they are read.
let changes = { id: null, data: null, picked: null, line: null, text: '' };
let changesTimer = null;
let changesKey = '';

const LINE_MARK = { added: '+', removed: '−', same: ' ' };

// Only a task has them, and it is always in the panel.
function showChanges(open) {
  if (!shownTask()) return;
  panes.panel.showChanges = open;
  renderAll();
}

async function loadChanges(id) {
  const data = await action('loadChanges', id).catch(() => null);
  if (changes.id !== id || !data) return;
  const same = changes.data && JSON.stringify(changes.data) === JSON.stringify(data);
  changes.data = data;
  if (!same) renderChanges(panes.panel);
}

// Reads the changes of the task that is shown, and of those that are ready in the list, when they get into another state; while an agent
// works the numbers follow it.
function watchChanges() {
  const t = shownTask();
  if (changes.id !== (t ? t.id : null)) changes = { id: t ? t.id : null, data: null, picked: null, line: null, text: '' };
  const shown = [...(t ? [t] : []), ...tasksIn(activeProject().id, true).filter((x) => x.state === 'ready' && x !== t)];
  const key = shown.map((x) => x.id + x.state).join();
  if (key === changesKey) return;
  changesKey = key;
  clearInterval(changesTimer);
  for (const x of shown) loadChanges(x.id);
  if (t && t.state === 'working') changesTimer = setInterval(() => loadChanges(t.id), 5000);
}

function pickedFile() {
  const files = (changes.data && changes.data.files) || [];
  return files.find((f) => f.path === changes.picked) || files[0] || null;
}

const fileTitle = (f) => (f.oldPath ? `${f.oldPath} → ${f.path}` : f.path);

function fileRowHtml(f, current, comments) {
  const at = f.path.lastIndexOf('/');
  const folder = at > 0 ? f.path.slice(0, at) : '';
  const n = comments.filter((c) => c.path === f.path).length;
  return `<div class="file-row${f.path === current ? ' selected' : ''}" data-do="pickFile" data-path="${esc(f.path)}" title="${esc(fileTitle(f))}">
    <span class="file-status mono status-${esc(f.status)}">${esc(f.status)}</span>
    <span class="file-name"><span class="ellipsis">${esc(f.path.slice(at + 1))}</span>${folder ? `<span class="file-folder">${esc(folder)}</span>` : ''}</span>
    ${n ? `<span class="accent small">${icon('comment', 12)}${n}</span>` : ''}${diffHtml(f.added, f.deleted)}</div>`;
}

const covers = (c, f, line) => c.path === f.path && (c.removed ? line.kind === 'removed' && line.old === c.line : line.new === c.line);

function commentHtml(c) {
  return `<div class="comment-box"><span class="accent">${icon('comment', 13)}</span><span class="comment-text">${esc(c.text)}</span>
    <button type="button" class="row-x on" data-do="removeComment" data-id="${esc(c.id)}" title="Remove this comment">${icon('x', 11)}</button></div>`;
}

const EDITOR_HTML = `<div class="comment-box editor"><textarea id="comment-text" rows="2" placeholder="What should change here?"></textarea>
  <div class="comment-buttons"><button type="button" class="plain-btn" data-do="cancelComment">Cancel</button><button type="button" class="plain-btn bordered" data-do="addComment">Add comment</button></div></div>`;

function diffLinesHtml(f, comments) {
  const mine = comments.filter((c) => c.path === f.path);
  return f.lines
    .map((line, i) => {
      if (line.kind === 'gap') return '<div class="diff-gap">⋯</div>';
      const row = `<div class="diff-line ${line.kind}" data-do="commentLine" data-line="${i}"><span class="diff-no">${line.old || ''}</span><span class="diff-no">${line.new || ''}</span><span class="diff-mark">${LINE_MARK[line.kind]}</span><span class="diff-text">${esc(line.text) || ' '}</span></div>`;
      return row + mine.filter((c) => covers(c, f, line)).map(commentHtml).join('') + (changes.line === i ? EDITOR_HTML : '');
    })
    .join('');
}

function renderChanges(p = panes.panel) {
  const box = p.els.changes;
  const t = p.showChanges ? p.task : null;
  box.classList.toggle('hidden', !t);
  if (!t) {
    setHtml(box, '');
    return;
  }
  const f = pickedFile();
  if (!f) {
    setHtml(box, `<div class="changes-empty">${changes.data ? 'Nothing changed yet' : 'Reading the changes…'}</div>`);
    return;
  }
  const old = $('diff-scroll');
  const spot = old && old.dataset.path === f.path ? old.scrollTop : 0;
  const listSpot = $('file-list') ? $('file-list').scrollTop : 0;
  const none = f.binary ? 'Not a text file' : f.status === 'R' ? 'Only the name changed' : 'No changed lines';
  const body = f.lines.length
    ? `<div id="diff-scroll" class="mono" data-path="${esc(f.path)}">${diffLinesHtml(f, t.comments)}${f.cut ? `<div class="secondary small diff-cut">Only the first ${changes.data.limit || 3000} lines are shown.</div>` : ''}</div>`
    : `<div class="changes-empty">${none}</div>`;
  const drawn = setHtml(
    box,
    `<div class="changes-main"><div id="file-list"><div class="file-count">${count(changes.data.files.length, 'file')} changed</div>${changes.data.files.map((x) => fileRowHtml(x, f.path, t.comments)).join('')}</div>
      <div class="diff-side"><div class="diff-head"><span class="mono ellipsis">${esc(fileTitle(f))}</span><span class="spacer"></span><span class="secondary small">Click a line to comment</span></div>${body}</div></div>
     ${
       t.comments.length
         ? `<div class="comment-bar"><span>${count(t.comments.length, 'comment')} not sent yet</span><span class="spacer"></span><button type="button" class="plain-btn" data-do="dropComments">Discard comments</button><button type="button" class="primary-btn" data-do="sendComments" title="Send all comments as one message (Ctrl+Enter)">Send to agent</button></div>`
         : ''
     }`
  );
  if (!drawn) return;
  $('file-list').scrollTop = listSpot;
  if ($('diff-scroll')) $('diff-scroll').scrollTop = spot;
  const field = $('comment-text');
  if (!field) return;
  field.value = changes.text;
  field.focus({ preventScroll: true });
}

function setComments(comments) {
  const t = shownTask();
  t.comments = comments; // shown at once; the state follows
  renderChanges();
  act('setComments', { id: t.id, comments });
}

Object.assign(DO, {
  pickFile: ({ path }) => {
    Object.assign(changes, { picked: path, line: null, text: '' });
    renderChanges();
  },
  commentLine: ({ line }) => {
    if (String(window.getSelection())) return; // text was being selected
    Object.assign(changes, { line: changes.line === Number(line) ? null : Number(line), text: '' });
    renderChanges();
  },
  cancelComment: () => {
    changes.line = null;
    renderChanges();
  },
  addComment: () => {
    const f = pickedFile();
    const line = f.lines[changes.line];
    const text = changes.text.trim();
    changes.line = null;
    if (!text) renderChanges();
    else setComments([...shownTask().comments, { id: uid(), path: f.path, line: line.new || line.old, removed: !line.new, code: line.text, text }]);
  },
  removeComment: ({ id }) => setComments(shownTask().comments.filter((c) => c.id !== id)),
  dropComments: () => setComments([]),
  sendComments: () => {
    act('sendComments', shownTask().id).then((sent) => {
      if (sent) showChanges(false); // the answer is in the conversation
    });
  },
});

function wireChanges() {
  const box = panes.panel.els.changes;
  box.addEventListener('input', (e) => {
    if (e.target.id === 'comment-text') changes.text = e.target.value;
  });
  box.addEventListener('keydown', (e) => {
    if (e.target.id !== 'comment-text' || e.isComposing) return;
    if (e.key === 'Escape') DO.cancelComment();
    else if (e.key === 'Enter' && !e.shiftKey && !e.ctrlKey) DO.addComment();
    else return;
    e.preventDefault();
    e.stopPropagation();
  });
}
