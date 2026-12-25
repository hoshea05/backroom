'use strict';
// The input: text, attachments, commands, and messages that wait for their turn.
// Mirrors Composer.swift and the composer in ChatView.swift.

function resizeTextarea() {
  const ta = $('composer');
  if (!ta || !ta.offsetParent) return; // it has no size while hidden
  ta.style.height = 'auto';
  const cs = getComputedStyle(ta);
  const line = parseFloat(cs.lineHeight) || 20;
  const maxH = line * 8 + 12;
  const h = Math.min(Math.max(ta.scrollHeight, line + 12), maxH);
  ta.style.height = h + 'px';
  ta.style.overflowY = ta.scrollHeight > maxH ? 'auto' : 'hidden';
}

function slashSuggestionsNow() {
  if (!S) return [];
  try {
    return pure.slashSuggestions(S.prefs.slashCommands || [], composerDraft);
  } catch {
    return [];
  }
}

function renderSlashMenu() {
  const list = slashSuggestionsNow();
  $('slash-menu').classList.toggle('hidden', !list.length);
  setHtml(
    $('slash-menu'),
    list
      .map(
        (cmd, i) =>
          `<button type="button" class="slash-row ${i === 0 ? 'active' : ''}" data-slash="${esc(cmd)}"><span class="slash-cmd mono">/${esc(cmd)}</span><span class="slash-desc">${esc(config.slashDescriptions[cmd] || '')}</span></button>`
      )
      .join('')
  );
}

function renderAttachments() {
  $('attachments').classList.toggle('hidden', !composerAttachments.length);
  setHtml(
    $('attachments'),
    composerAttachments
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

function renderQueue() {
  const s = shownSession();
  const some = !!s && (s.queue || []).length > 0;
  $('queue').classList.toggle('hidden', !some);
  setHtml($('queue'), some ? queueHtml(s) : '');
}

function renderComposerState() {
  if (!S) return;
  const s = shownSession();
  const busy = !!(s && s.busy);
  const placeholder = $('placeholder');
  placeholder.classList.toggle('hidden', ui.composing || $('composer').value !== '');
  setHtml(placeholder, S.isTriage ? 'Tell Triage what you want done' : 'Message…   Shift+Enter new line · / commands');
  const mode = modeInfo(currentMode());
  const note = $('mode-note');
  note.classList.toggle('hidden', mode.raw !== 'plan');
  setHtml(note, 'Plan only');
  note.title = `${mode.help}\nChange it in the … menu.`;
  const send = $('send-btn');
  send.title = busy ? 'Send while it works (Enter), or without waiting for the current step (Ctrl+Enter)' : 'Send (Enter)';
  send.disabled = composerDraft.trim() === '' && composerAttachments.length === 0;
  send.classList.toggle('disabled', send.disabled);
  $('stop-btn').classList.toggle('hidden', !busy);
  renderQueue();
  renderAttachments();
  renderSlashMenu();
}

function wireComposer() {
  const ta = $('composer');
  setHtml($('send-btn'), icon('arrowUp', 22));
  setHtml($('stop-btn'), icon('stop', 24));
  setHtml($('attach-btn'), icon('paperclip', 16));

  function handleInput() {
    composerDraft = ta.value;
    if (activeKey) ui.drafts.set(activeKey, composerDraft);
    resizeTextarea();
    renderComposerState();
    if (ui.saveDraftTimer) clearTimeout(ui.saveDraftTimer);
    ui.saveDraftTimer = setTimeout(() => {
      if (activeKey) action('setDraft', { key: activeKey, text: composerDraft }).catch(() => {});
    }, 150);
  }

  ta.addEventListener('input', handleInput);
  // Chinese/Japanese IME composition: the placeholder must stay hidden while composed text is
  // on screen, even before the input event carries a committed value.
  ta.addEventListener('compositionstart', () => {
    ui.composing = true;
    renderComposerState();
  });
  ta.addEventListener('compositionupdate', () => {
    ui.composing = true;
    renderComposerState();
  });
  ta.addEventListener('compositionend', () => {
    ui.composing = false;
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
      sendMessage(e.ctrlKey);
    } else if (e.key === 'Escape') {
      e.preventDefault();
      if (session && session.busy && (session.pending || []).length === 0) {
        action('interrupt').catch(apiError);
      }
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
        addAttachment(att);
      } catch {}
    }
  });

  $('attach-btn').addEventListener('click', async () => {
    try {
      const list = await action('pickFiles', { projectPath: activeProject() ? activeProject().path : '' });
      for (const a of list || []) {
        if (a.isImage) addAttachment(await normalizeImageAttachment(a));
        else addAttachment(a);
        renderComposerState();
      }
    } catch (err) {
      apiError(err);
    }
  });

  $('attachments').addEventListener('click', (e) => {
    const btn = e.target.closest('[data-att-remove]');
    if (!btn) return;
    const i = Number(btn.getAttribute('data-att-remove'));
    composerAttachments.splice(i, 1);
    if (activeKey) ui.attachments.set(activeKey, composerAttachments.slice());
    renderComposerState();
  });

  $('slash-menu').addEventListener('click', (e) => {
    const btn = e.target.closest('[data-slash]');
    if (!btn) return;
    const cmd = btn.getAttribute('data-slash');
    setDraft('/' + cmd + ' ');
    ta.focus();
  });

  const sendBtn = $('send-btn');
  sendBtn.addEventListener('click', () => {
    sendMessage();
  });
  $('stop-btn').addEventListener('click', () => {
    action('interrupt').catch(apiError);
  });
  $('queue').addEventListener('click', (e) => {
    const el = e.target.closest('[data-queue]');
    if (!el) return;
    const a = el.getAttribute('data-queue');
    if (a === 'remove') action('removeQueued', { id: el.getAttribute('data-queue-remove') }).catch(apiError);
    else if (a === 'resume') action('resumeQueue').catch(apiError);
    else if (a === 'clear') action('clearQueue').catch(apiError);
    else if (a === 'now') act('sendQueuedNow');
  });

  // Drop files / images anywhere on the chat column or composer.
  const chatCol = $('chat-col');
  chatCol.addEventListener('dragover', (e) => {
    if (ui.dragId) return; // sidebar drag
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
          addAttachment(att);
        } catch {}
      } else {
        let p = '';
        try {
          p = api.getPathForFile(f);
        } catch {}
        if (p) {
          addAttachment({ name: basenameAny(p), isImage: false, path: p });
        }
      }
      renderComposerState();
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

function addAttachment(att) {
  const a = { id: uid(), ...att };
  composerAttachments.push(a);
  if (activeKey) ui.attachments.set(activeKey, composerAttachments.slice());
  renderComposerState();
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
function runCommand(text) {
  if (text === '/clear') {
    setDraft('');
    act('clearConversation');
    return true;
  }
  if (text === '/btw' || text.startsWith('/btw ')) {
    setDraft('');
    openSide(true);
    if (text.slice(4).trim()) act('askSide', text.slice(4).trim());
    return true;
  }
  return false;
}

// `now`: also what is queued is read without waiting for the current step.
async function sendMessage(now = false) {
  const s = shownSession();
  if (!s) return;
  // Return with the command list open picks the first one.
  const first = slashSuggestionsNow()[0];
  if (first && composerDraft !== '/' + first && first.toLowerCase().startsWith(composerDraft.slice(1).toLowerCase())) {
    setDraft('/' + first + ' ');
    return;
  }
  const text = composerDraft.trim();
  if (runCommand(text)) return;
  if (!text && !composerAttachments.length) {
    if (now && s.busy && s.queue.length) act('sendQueuedNow');
    return;
  }
  if (s.loading) return;
  const attachments = composerAttachments.map((a) =>
    a.isImage ? { name: a.name, isImage: true, mediaType: a.mediaType, data: a.data } : { name: a.name, isImage: false, path: a.path }
  );
  const from = { key: activeKey, draft: composerDraft, attachments: composerAttachments };
  clearTimeout(ui.saveDraftTimer);
  composerAttachments = [];
  ui.attachments.set(activeKey, []);
  setDraft('', false);
  $('composer').focus();
  if (!s.busy) {
    ui.scrollToBottomPending = true;
    ui.followBottom = true;
  }
  let sent = false;
  try {
    sent = await action('send', { text, attachments });
  } catch (err) {
    apiError(err);
  }
  if (sent) {
    if (now && s.busy) act('sendQueuedNow');
    return;
  }
  // A message that did not go out goes back into the input.
  if (activeKey === from.key && composerDraft === '' && !composerAttachments.length) {
    composerAttachments = from.attachments;
    ui.attachments.set(from.key, from.attachments.slice());
    setDraft(from.draft);
  } else {
    ui.drafts.set(from.key, from.draft);
    ui.attachments.set(from.key, from.attachments);
  }
}
