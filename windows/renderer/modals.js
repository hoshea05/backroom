'use strict';
// Windows over the window: messages, renaming, the API key, the FAQ, merging and settings.

function openModal(modal) {
  const fresh = !$('modal-root').firstElementChild;
  ui.modal = modal;
  renderModal();
  if (fresh) $('modal-root').firstElementChild.classList.add('appear');
}

function closeModal() {
  const m = ui.modal;
  if (m && m.type === 'key' && m.fromSettings && ui.settingsOpen) {
    ui.modal = { type: 'settings' };
    renderSettingsModal();
    return;
  }
  ui.modal = null;
  ui.settingsOpen = false;
  $('modal-root').innerHTML = '';
}

function showAlert(message) {
  openModal({ type: 'alert', message: String(message || '') });
}

function openRename(target, value) {
  openModal({ type: 'rename', target, value: value || '' });
}

function openKeyPrompt(provider) {
  openModal({ type: 'key', providerId: provider.id, providerName: provider.name, fromSettings: ui.settingsOpen });
}

function renderModal() {
  const root = $('modal-root');
  const m = ui.modal;
  if (!m) {
    root.innerHTML = '';
    return;
  }
  if (m.type === 'alert') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-body"><div class="alert-text">${esc(m.message)}</div></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="primary-btn" data-modal="close">OK</button></div>
    </div></div>`;
  } else if (m.type === 'rename') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-head"><span class="bold">Rename</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body"><input type="text" id="rename-input" class="text-input" placeholder="Name" value="${esc(m.value)}" /></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-modal="rename-save">Save</button></div>
    </div></div>`;
    setTimeout(() => {
      const inp = $('rename-input');
      if (inp) {
        inp.focus();
        inp.select();
      }
    }, 0);
  } else if (m.type === 'key') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal small-modal">
      <div class="modal-head"><span class="bold">API key for ${esc(m.providerName)}</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body"><div class="secondary small" style="margin-bottom:8px">Paste the key. It is stored encrypted on this PC.</div><input type="password" id="key-input" class="text-input" placeholder="API key" autocomplete="off" /></div>
      <div class="modal-footer"><span class="spacer"></span><button type="button" class="plain-btn" data-modal="close">Cancel</button><button type="button" class="primary-btn" data-modal="key-save">Save</button></div>
    </div></div>`;
    setTimeout(() => {
      const inp = $('key-input');
      if (inp) inp.focus();
    }, 0);
  } else if (m.type === 'faq') {
    root.innerHTML = `<div class="modal-overlay"><div class="modal faq-modal">
      <div class="modal-head"><span class="bold">Backroom FAQ</span><button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button></div>
      <div class="modal-body faq-body md">${renderMarkdown(faqText(activeProvider()))}</div>
    </div></div>`;
  } else if (m.type === 'projects') {
    root.innerHTML = `<div class="modal-overlay top">${pickerHtml()}</div>`;
    renderPicker();
    $('project-query').focus();
  } else if (m.type === 'tell') {
    root.innerHTML = `<div class="modal-overlay">${tellHtml(m)}</div>`;
    $('tell-text').focus();
  } else if (['discard', 'merge', 'endIncognito'].includes(m.type)) {
    root.innerHTML = `<div class="modal-overlay">${{ merge: mergeHtml, discard: discardHtml, endIncognito: endIncognitoHtml }[m.type](m)}</div>`;
    const field = $('merge-message');
    if (field && !field.disabled) field.focus();
  } else if (m.type === 'settings') {
    renderSettingsModal();
  }
}

function wireModals() {
  const root = $('modal-root');
  root.addEventListener('click', (e) => {
    if (e.target.classList && e.target.classList.contains('modal-overlay')) {
      if (!(ui.modal && ui.modal.working)) closeModal();
      return;
    }
    const m = ui.modal;
    const btn = e.target.closest('[data-modal]');
    if (btn && m) {
      const a = btn.getAttribute('data-modal');
      if (a === 'close') {
        closeModal();
        return;
      }
      if (a === 'rename-save') {
        const val = ($('rename-input') || {}).value || '';
        if (m.target.type === 'project') action('renameProject', { id: m.target.id, name: val }).catch(apiError);
        else if (m.target.type === 'task') act('renameTask', { id: m.target.id, title: val });
        else action('renameSession', { session: m.target.session, projectId: m.target.projectId, title: val }).catch(apiError);
        closeModal();
        return;
      }
      if (a === 'key-save') {
        const val = ($('key-input') || {}).value || '';
        const pid = m.providerId;
        action('saveKey', { providerId: pid, key: val })
          .then((res) => {
            ui.keyStatus[pid] = !!(res && res.ok);
            ui.keySavedText[pid] = res && res.ok ? `Saved (${res.length} characters)` : 'Could not save the key';
            if (ui.settingsOpen) {
              ui.modal = { type: 'settings' };
              renderSettingsModal();
            } else {
              closeModal();
            }
          })
          .catch(apiError);
        return;
      }
    }
    // Settings interactions
    if (m && m.type === 'settings') {
      const tab = e.target.closest('[data-settings-tab]');
      if (tab) {
        ui.settingsTab = tab.getAttribute('data-settings-tab');
        ui.settingsAddOpen = false;
        renderSettingsModal();
        return;
      }
      const step = e.target.closest('[data-step]');
      if (step) {
        const { key, step: by } = step.dataset;
        act('setPref', { key, value: S.prefs[key] + Number(by) });
        return;
      }
      if (e.target.closest('#settings-import')) {
        action('importClaudeConfig')
          .then((report) => {
            ui.importReport = (report || []).join('\n');
            renderSettingsModal();
          })
          .catch(apiError);
        return;
      }
      if (e.target.closest('#open-config-folder')) {
        action('openConfigFolder').catch(apiError);
        return;
      }
      if (e.target.closest('#edit-blocked')) {
        action('editBlocked').catch(apiError);
        return;
      }
      const pidBtn = e.target.closest('[data-provider-select]');
      if (pidBtn) {
        ui.settingsSelected = pidBtn.getAttribute('data-provider-select');
        ui.settingsAddOpen = false;
        renderSettingsModal();
        return;
      }
      if (e.target.closest('#provider-add-toggle')) {
        ui.settingsAddOpen = !ui.settingsAddOpen;
        renderSettingsModal();
        return;
      }
      const addBtn = e.target.closest('[data-provider-add]');
      if (addBtn) {
        const kind = addBtn.getAttribute('data-provider-add');
        action('addProvider', kind)
          .then((id) => {
            ui.settingsSelected = id;
            ui.settingsAddOpen = false;
            syncSettingsProviders();
            renderSettingsModal();
          })
          .catch(apiError);
        return;
      }
      if (e.target.closest('#provider-remove')) {
        const id = ui.settingsSelected;
        if (!id || ui.settingsProviders.length <= 1) return;
        action('removeProvider', id)
          .then(() => {
            ui.settingsProviders = ui.settingsProviders.filter((p) => p.id !== id);
            ui.settingsSelected = ui.settingsProviders[0] ? ui.settingsProviders[0].id : null;
            renderSettingsModal();
          })
          .catch(apiError);
        return;
      }
      if (e.target.closest('#provider-use')) {
        const id = ui.settingsSelected;
        if (!id) return;
        action('useProvider', id).catch(apiError);
        return;
      }
      if (e.target.closest('#provider-key-btn')) {
        const p = ui.settingsProviders.find((x) => x.id === ui.settingsSelected);
        if (p) openKeyPrompt(p);
        return;
      }
    }
  });

  root.addEventListener('input', (e) => {
    const m = ui.modal;
    if (m && m.type === 'merge' && e.target.id === 'merge-message') {
      m.message = e.target.value;
      $('merge-now').disabled = !m.message.trim();
    }
    if (!m || m.type !== 'settings') return;
    const t = e.target;
    if (t.hasAttribute('data-prov-field')) updateSettingsProviderFromDom();
  });

  root.addEventListener('change', (e) => {
    const m = ui.modal;
    if (!m || m.type !== 'settings') return;
    const t = e.target;
    if (t.id === 'set-effort') action('setDefaultEffort', t.value).catch(apiError);
    else if (t.id === 'set-zoom') action('setPref', { key: 'textZoom', value: parseFloat(t.value) }).catch(apiError);
    else if (t.id === 'set-compact') action('setPref', { key: 'autoCompact', value: t.value }).catch(apiError);
    else if (t.id === 'set-ask-pro') action('setPref', { key: 'askBeforePro', value: !!t.checked }).catch(apiError);
    else if (t.id === 'set-bypass') action('setPref', { key: 'allowBypass', value: !!t.checked }).catch(apiError);
    else if (t.hasAttribute('data-prov-field')) {
      updateSettingsProviderFromDom();
    }
  });

  root.addEventListener('keydown', (e) => {
    const m = ui.modal;
    if (!m) return;
    if (e.key === 'Enter') {
      if (m.type === 'rename' && e.target.id === 'rename-input') {
        e.preventDefault();
        const btn = root.querySelector('[data-modal="rename-save"]');
        if (btn) btn.click();
      } else if (m.type === 'key' && e.target.id === 'key-input') {
        e.preventDefault();
        const btn = root.querySelector('[data-modal="key-save"]');
        if (btn) btn.click();
      } else if (m.type === 'merge' && e.target.id === 'merge-message' && !e.shiftKey && !e.isComposing) {
        e.preventDefault();
        DO.mergeNow();
      }
    }
  });
}
