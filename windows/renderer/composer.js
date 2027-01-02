'use strict';
// The input: text, attachments, commands, and messages that wait for their turn.
// `p` is the pane it belongs to (pane.js). Mirrors Composer.swift and the composer in ChatView.swift.

function resizeTextarea(p) {
  const ta = p.els.composer;
  if (!ta.offsetParent) return; // it has no size while hidden
  ta.style.height = 'auto';
  const cs = getComputedStyle(ta);
  const line = parseFloat(cs.lineHeight) || 20;
  const maxH = line * 8 + 12;
  const h = Math.min(Math.max(ta.scrollHeight, line + 12), maxH);
  ta.style.height = h + 'px';
  ta.style.overflowY = ta.scrollHeight > maxH ? 'auto' : 'hidden';
}

function slashSuggestionsNow(p) {
  if (!S) return [];
  try {
    return pure.slashSuggestions(S.prefs.slashCommands || [], p.draft);
  } catch {
    return [];
  }
}

function renderSlashMenu(p) {
  const list = slashSuggestionsNow(p);
  p.els.slash.classList.toggle('hidden', !list.length);
  setHtml(
    p.els.slash,
    list
      .map(
        (cmd, i) =>
          `<button type="button" class="slash-row ${i === 0 ? 'active' : ''}" data-slash="${esc(cmd)}"><span class="slash-cmd mono">/${esc(cmd)}</span><span class="slash-desc">${esc(config.slashDescriptions[cmd] || '')}</span></button>`
      )
      .join('')
  );
}

function renderAttachments(p) {
  p.els.attachments.classList.toggle('hidden', !p.attachments.length);
  setHtml(
    p.els.attachments,
    p.attachments
      .map((a, i) => {
        const inner = a.isImage
          ? `<img class="att-thumb" src="${userImageUrl(a)}" alt="" />`
          : `<div class="att-file">${icon('doc', 28)}<span class="att-name">${esc(a.name)}</span></div>`;
        return `<div class="att-item" title="${esc(a.name)}">${inner}<button type="button" class="att-remove" data-att-remove="${i}" title="Remove">${icon('xCircle', 16)}</button></div>`;
      })
      .join('')
  );
}

// Messages written while a reply is running; they sit above the input and go out in order.
function queueHtml(s) {
  const q = s.queue;
  let head;
  if (s.busy) {
    const read = q.some((x) => x.handedOver);
    head = `<span class="queue-title">${read ? 'Queued · read after the current step' : 'Queued · sends after this turn'}</span>`;
    if (read) {
      head += '<button type="button" class="link-btn" data-queue="now" title="Do not wait (Ctrl+Enter). A running command goes on in the background; a reply being written is cut short.">Send now</button>';
    }
  } else {
    head = `<span class="queue-title">${q.length} queued · paused</span><button type="button" class="link-btn" data-queue="resume">Resume</button><button type="button" class="link-btn" data-queue="clear">Clear</button>`;
  }
  const rows = q.map((it) => {
    const att = it.attachments.length;
    const label = it.text || 'Attachment';
    return `<div class="queue-row" title="${esc(label)}">
      <span class="queue-icon">${icon('arrowUp', 12)}</span><span class="queue-text">${esc(label)}</span>
      ${att ? `<span class="queue-att">${count(att, 'file')}</span>` : ''}
      <button type="button" class="queue-x" data-queue="remove" data-queue-remove="${esc(it.id)}" title="Remove from queue">${icon('x', 12)}</button></div>`;
  });
  return `<div class="queue-head">${head}</div>${rows.join('')}`;
}

function renderQueue(p) {
  const s = p.shown;
  const some = !!s && (s.queue || []).length > 0;
  p.els.queue.classList.toggle('hidden', !some);
  setHtml(p.els.queue, some ? queueHtml(s) : '');
}

function renderComposerState(p) {
  if (!S) return;
  const s = p.shown;
  const busy = !!(s && s.busy);
  const { placeholder } = p.els;
  placeholder.classList.toggle('hidden', p.composing || p.els.composer.value !== '');
  setHtml(placeholder, p.isTriage ? 'Tell Triage what you want done' : p.kind === 'task' ? 'Message this thread' : 'Message…   Shift+Enter new line · / commands');
  const mode = modeInfo((s && s.mode) || S.prefs.permMode);
  const note = p.els.mode;
  note.classList.toggle('hidden', mode.raw !== 'plan');
  setHtml(note, 'Plan only');
  note.title = `${mode.help}\nChange it in the … menu.`;
  const { send } = p.els;
  send.title = busy ? 'Send while it works (Enter), or without waiting for the current step (Ctrl+Enter)' : 'Send (Enter)';
  send.disabled = p.draft.trim() === '' && !p.attachments.length;
  send.classList.toggle('disabled', send.disabled);
  p.els.stop.classList.toggle('hidden', !busy);
  renderRunning(p);
  renderQueue(p);
  renderAttachments(p);
  renderSlashMenu(p);
}

function wireComposer(p) {
  const ta = p.els.composer;
  setHtml(p.els.send, icon('arrowUp', 22));
  setHtml(p.els.stop, icon('stop', 24));
  setHtml(p.els.attach, icon('paperclip', 16));

  function handleInput() {
    p.draft = ta.value;
    if (p.key) ui.drafts.set(p.key, p.draft);
    resizeTextarea(p);
    renderComposerState(p);
    p.sendDraftSoon(150);
  }

  ta.addEventListener('input', handleInput);
  // Chinese/Japanese IME composition: the placeholder must stay hidden while composed text is
  // on screen, even before the input event carries a committed value.
  ta.addEventListener('compositionstart', () => {
    p.composing = true;
    renderComposerState(p);
  });
  ta.addEventListener('compositionupdate', () => {
    p.composing = true;
    renderComposerState(p);
  });
  ta.addEventListener('compositionend', () => {
    p.composing = false;
    handleInput();
  });

  ta.addEventListener('keydown', (e) => {
    if (e.isComposing || e.keyCode === 229) return;
    if (e.key === 'Enter') {
      if (e.shiftKey || e.altKey) {
        e.preventDefault();
        let cont = null;
        try {
          cont = pure.nextListLine(ta.value, ta.selectionStart, ta.selectionEnd);
        } catch {}
        if (cont) {
          const focused = document.activeElement === ta;
          ta.setRangeText(cont.insert, cont.start, cont.end, 'end');
          if (focused) ta.focus();
          handleInput();
        } else {
          ta.setRangeText('\n', ta.selectionStart, ta.selectionEnd, 'end');
          handleInput();
        }
        return;
      }
      e.preventDefault();
      sendMessage(p, e.ctrlKey);
    } else if (e.key === 'Escape') {
      e.preventDefault();
      const s = p.shown;
      if (s && s.busy && !s.pending.length) p.act('interrupt');
    }
  });

  ta.addEventListener('paste', async (e) => {
    const items = e.clipboardData && e.clipboardData.items ? Array.from(e.clipboardData.items) : [];
    const files = items.filter((it) => it.kind === 'file' && it.type && it.type.startsWith('image/')).map((it) => it.getAsFile()).filter(Boolean);
    // Text copied from a document or a web page often brings a picture of itself along: the text wins.
    if (!files.length || e.clipboardData.getData('text/plain')) return;
    e.preventDefault();
    for (const f of files) {
      try {
        const buf = new Uint8Array(await f.arrayBuffer());
        const b64 = bytesToBase64(buf);
        const att = await normalizeImageAttachment({ name: 'Pasted image', mediaType: f.type || 'image/png', data: b64 });
        addAttachment(p, att);
      } catch {}
    }
  });

  p.els.attach.addEventListener('click', async () => {
    try {
      const list = await action('pickFiles', { projectPath: activeProject() ? activeProject().path : '' });
      for (const a of list || []) {
        if (a.isImage) addAttachment(p, await normalizeImageAttachment(a));
        else addAttachment(p, a);
        renderComposerState(p);
      }
    } catch (err) {
      apiError(err);
    }
  });

  p.els.attachments.addEventListener('click', (e) => {
    const btn = e.target.closest('[data-att-remove]');
    if (!btn) return;
    const i = Number(btn.getAttribute('data-att-remove'));
    p.setAttachments(p.attachments.filter((_a, k) => k !== i));
    renderComposerState(p);
  });

  p.els.slash.addEventListener('click', (e) => {
    const btn = e.target.closest('[data-slash]');
    if (!btn) return;
    const cmd = btn.getAttribute('data-slash');
    p.setDraft('/' + cmd + ' ');
    ta.focus();
  });

  p.els.send.addEventListener('click', () => sendMessage(p));
  p.els.stop.addEventListener('click', () => p.act('interrupt'));
  p.els.queue.addEventListener('click', (e) => {
    const el = e.target.closest('[data-queue]');
    if (!el) return;
    const a = el.getAttribute('data-queue');
    if (a === 'remove') p.act('removeQueued', { id: el.getAttribute('data-queue-remove') });
    else if (a === 'resume') p.act('resumeQueue');
    else if (a === 'clear') p.act('clearQueue');
    else if (a === 'now') p.act('sendQueuedNow');
  });

  // Drop files / images anywhere on the chat column or composer.
  const chatCol = p.els.col;
  chatCol.addEventListener('dragover', (e) => {
    if (ui.dragId) return; // a conversation being moved
    if (e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files')) {
      e.preventDefault();
      e.dataTransfer.dropEffect = 'copy';
    }
  });
  chatCol.addEventListener('drop', async (e) => {
    if (ui.dragId) return;
    if (!e.dataTransfer || !e.dataTransfer.files || !e.dataTransfer.files.length) return;
    e.preventDefault();
    const files = Array.from(e.dataTransfer.files);
    for (const f of files) {
      if (f.type && f.type.startsWith('image/')) {
        try {
          const buf = new Uint8Array(await f.arrayBuffer());
          const att = await normalizeImageAttachment({ name: f.name || 'Dropped image', mediaType: f.type, data: bytesToBase64(buf) });
          addAttachment(p, att);
        } catch {}
      } else {
        const file = api.getPathForFile(f);
        if (file) addAttachment(p, { name: basenameAny(file), isImage: false, path: file });
      }
      renderComposerState(p);
    }
  });
}

function bytesToBase64(bytes) {
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

function addAttachment(p, att) {
  p.setAttachments([...p.attachments, { id: uid(), ...att }]);
  renderComposerState(p);
}

function normalizeImageAttachment({ name, mediaType, data }) {
  return new Promise((resolve) => {
    const img = new Image();
    img.onload = () => {
      try {
        const maxSide = 2000;
        const w = img.naturalWidth || img.width;
        const h = img.naturalHeight || img.height;
        const scale = Math.min(1, maxSide / Math.max(w, h));
        const sw = Math.max(1, Math.round(w * scale));
        const sh = Math.max(1, Math.round(h * scale));
        const canvas = document.createElement('canvas');
        canvas.width = sw;
        canvas.height = sh;
        const ctx = canvas.getContext('2d');
        ctx.drawImage(img, 0, 0, sw, sh);
        const png = canvas.toDataURL('image/png');
        const pngB64 = png.split(',')[1] || '';
        if (pngB64.length < 4000000) {
          resolve({ name, isImage: true, mediaType: 'image/png', data: pngB64 });
          return;
        }
        const jpg = canvas.toDataURL('image/jpeg', 0.8);
        resolve({ name, isImage: true, mediaType: 'image/jpeg', data: jpg.split(',')[1] || data });
      } catch {
        resolve({ name, isImage: true, mediaType, data });
      }
    };
    img.onerror = () => resolve({ name, isImage: true, mediaType, data });
    img.src = `data:${mediaType};base64,${data}`;
  });
}

// Text that names a command of the window. True when it was one.
function runCommand(p, text) {
  if (text === '/clear') {
    p.setDraft('');
    p.act('clearConversation');
    return true;
  }
  if (text === '/btw' || text.startsWith('/btw ')) {
    p.setDraft('');
    askAside(p, text.slice(4).trim());
    return true;
  }
  return false;
}

// `now`: also what is queued is read without waiting for the current step.
async function sendMessage(p, now = false) {
  const s = p.shown;
  if (!s) return;
  // Return with the command list open picks the first one.
  const first = slashSuggestionsNow(p)[0];
  if (first && p.draft !== '/' + first && first.toLowerCase().startsWith(p.draft.slice(1).toLowerCase())) {
    p.setDraft('/' + first + ' ');
    return;
  }
  const text = p.draft.trim();
  if (runCommand(p, text)) return;
  if (!text && !p.attachments.length) {
    if (now && s.busy && s.queue.length) p.act('sendQueuedNow');
    return;
  }
  if (s.loading) return;
  const attachments = p.attachments.map((a) =>
    a.isImage ? { name: a.name, isImage: true, mediaType: a.mediaType, data: a.data } : { name: a.name, isImage: false, path: a.path }
  );
  const from = { key: p.key, draft: p.draft, attachments: p.attachments };
  clearTimeout(p.draftTimer);
  p.setAttachments([]);
  p.setDraft('', false);
  p.els.composer.focus();
  if (!s.busy) {
    p.scrollToBottomPending = true;
    p.followBottom = true;
  }
  let sent = false;
  try {
    sent = await action('send', { text, attachments, key: from.key });
  } catch (err) {
    apiError(err);
  }
  if (sent) {
    if (now && s.busy) act('sendQueuedNow', { key: from.key });
    return;
  }
  // A message that did not go out goes back into the input.
  if (p.key === from.key && p.draft === '' && !p.attachments.length) {
    p.setAttachments(from.attachments);
    p.setDraft(from.draft);
  } else {
    ui.drafts.set(from.key, from.draft);
    ui.attachments.set(from.key, from.attachments);
  }
}
