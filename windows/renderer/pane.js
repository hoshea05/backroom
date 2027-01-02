'use strict';
// A conversation on screen: what it shows, its draft, and how far it is scrolled. There are two: the
// project's chat (or the one selected in General) and, in the panel beside it, a thread.

class Pane {
  constructor(name, host) {
    this.name = name;
    this.root = $('pane-template').content.firstElementChild.cloneNode(true);
    this.root.pane = this;
    this.root.classList.add(name);
    host.append(this.root);
    this.els = {};
    for (const el of this.root.querySelectorAll('[data-el]')) this.els[el.dataset.el] = el;
    this.key = null; // the conversation it holds; see `shown`
    this.session = null;
    this.draft = '';
    this.attachments = [];
    this.draftTimer = null;
    this.composing = false;
    this.showChanges = false;
    this.firstBlock = null;
    this.followBottom = true;
    this.scrollToBottomPending = false;
    this.keepScroll = false;
    this.ignoreScrollUntil = 0;
    this.chatBlocks = new Map();
    this.cardBlocks = new Map();
    this.sideBlocks = new Map();
    this.groupCache = new Map();
    this.lastChatKey = null;
    this.loadingTimer = null;
    this.guardWorking = false;
    this.guardFailed = false;
  }

  // The key of the conversation it should show, or null when it has none.
  get wanted() {
    if (!S) return null;
    if (this === panes.panel) return isThread(S.selection) ? S.selectionKey : null;
    return S.chatKey || (isThread(S.selection) ? null : S.selectionKey);
  }

  // Whether that is what is selected; the project's chat also shows beside what is.
  get selected() {
    return this.wanted === S.selectionKey;
  }

  get kind() {
    return { new: 'newTask', s: 'session', c: 'claude', t: 'task', i: 'incognito' }[(this.wanted || '').split(':')[0]] || '';
  }

  get isTriage() {
    return this === panes.main && !inGeneral();
  }

  get task() {
    return this.kind === 'task' ? taskOf(S.selection.id) : null;
  }

  // The conversation, once it has arrived.
  get shown() {
    return this.session && this.key === this.wanted ? this.session : null;
  }

  get visible() {
    return !!this.wanted && !this.root.classList.contains('hidden');
  }

  act(name, payload) {
    return act(name, { ...payload, key: this.wanted });
  }

  // MARK: Drafts

  saveDraft() {
    if (!this.key) return;
    ui.drafts.set(this.key, this.draft);
    ui.attachments.set(this.key, this.attachments.slice());
  }

  loadDraft() {
    this.draft = ui.drafts.has(this.key) ? ui.drafts.get(this.key) : this.session.draft || '';
    this.attachments = ui.attachments.get(this.key) || [];
    this.els.composer.value = this.draft;
    resizeTextarea(this);
  }

  sendDraftSoon(ms) {
    clearTimeout(this.draftTimer);
    const { key, draft } = this;
    this.draftTimer = setTimeout(() => key && action('setDraft', { key, text: draft }).catch(() => {}), ms);
  }

  setDraft(text, tell = true) {
    this.draft = text;
    if (this.els.composer.value !== text) this.els.composer.value = text;
    if (this.key) ui.drafts.set(this.key, text);
    resizeTextarea(this);
    renderComposerState(this);
    if (tell) this.sendDraftSoon(120);
  }

  setAttachments(list) {
    this.attachments = list;
    if (this.key) ui.attachments.set(this.key, list.slice());
  }

  // MARK: The conversation

  take(view) {
    const before = this.key;
    this.session = { ...view.state, key: view.key };
    if (before === view.key) return;
    this.saveDraft();
    this.key = view.key;
    if (isSameConversation(before, view.key)) {
      if (!ui.drafts.has(this.key)) ui.drafts.set(this.key, this.draft);
      if (!ui.attachments.has(this.key)) ui.attachments.set(this.key, this.attachments.slice());
    }
    this.loadDraft();
    this.followBottom = true;
    this.scrollToBottomPending = true;
    this.guardWorking = false;
    this.guardFailed = false;
    // The input is ready; browsing in General with the keys stays in the list.
    if (document.activeElement === document.body && (this === panes.panel || !this.session.sessionID)) this.els.composer.focus();
  }

  render() {
    if (!this.visible) return;
    // Instead of a conversation, what is in the way of the task.
    const message = this.task && taskMessage(this.task);
    this.els.message.classList.toggle('hidden', !message);
    this.els.cards.classList.toggle('hidden', !!message);
    if (setHtml(this.els.message, message ? messageHtml(message) : '')) {
      for (const log of this.els.message.querySelectorAll('.page-log')) log.scrollTop = log.scrollHeight;
    }
    if (message) this.showChanges = false;
    const hidden = this.kind === 'claude' || this.showChanges || !!message;
    if (this.els.area.classList.contains('hidden') !== hidden) {
      this.els.area.classList.toggle('hidden', hidden);
      resizeTextarea(this);
    }
    renderChatHead(this);
    renderChanges(this);
    this.els.wrap.classList.toggle('hidden', this.showChanges || !!message);
    if (message) return;
    if (!this.showChanges) renderChat(this);
    renderCards(this);
    renderComposerState(this);
    renderSide(this);
  }
}

const panes = {};
const allPanes = () => Object.values(panes);
const paneOf = (el) => el.closest('.pane').pane;

// A new conversation gets its real key with the first answer.
function isSameConversation(before, after) {
  if (!before || !after) return false;
  const a = before.split(':');
  const b = after.split(':');
  return a[0] === 'new' && b[0] === 's' && a[1] === b[1];
}

// ---------- What the main process sends of them ----------

// The last of each channel: 'session' is what is selected, 'chat' the project's chat beside it.
const views = { session: null, chat: null };

function onView(channel, payload) {
  const old = views[channel];
  if (payload.itemsFrom !== undefined) {
    // Only the changed tail arrived (src/sessionview.js); without its base, ask for everything.
    if (!old || !old.state || old.key !== payload.key || payload.itemsFrom > old.state.items.length) {
      if (channel === 'chat') api.resendChat();
      else api.resendSession();
      return;
    }
    payload = { key: payload.key, state: { ...payload.state, items: old.state.items.slice(0, payload.itemsFrom).concat(payload.items) } };
  }
  views[channel] = { ...payload, at: performance.now() };
  // The main process paces updates; here only merge the ones that arrive back to back.
  // (A timer, not requestAnimationFrame: that one stops while the window is hidden.)
  if (ui.viewTimer) return;
  ui.viewTimer = setTimeout(() => {
    ui.viewTimer = null;
    if (S) renderPanes();
  }, 0);
}

// Gives each pane its conversation. One can come by either channel, when the selection just moved.
function takeViews() {
  for (const p of allPanes()) {
    const view = Object.values(views)
      .filter((v) => v && v.state && v.key === p.wanted)
      .sort((a, b) => b.at - a.at)[0];
    if (view) p.take(view);
  }
}

function renderPanes() {
  takeViews();
  for (const p of allPanes()) p.render();
  renderUsage();
  renderRunningList();
}
