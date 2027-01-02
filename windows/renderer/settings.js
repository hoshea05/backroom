'use strict';
// Settings. Mirrors SettingsView.swift.

// [key, step, text]; the main process keeps them within their range.
const LIMITS = [
  ['partMinutes', 1, (n) => `One stretch of work takes at most ${n} minutes`],
  ['partLines', 25, (n) => `and changes at most ${n} lines`],
  ['partAgents', 1, (n) => `and starts at most ${count(n, 'sub-agent')}`],
  ['aloneMinutes', 5, (n) => `Wait for me after ${n} minutes on its own`],
];

const limitText = (key) => LIMITS.find((l) => l[0] === key)[2](S.prefs[key]);

function stepperHtml([key, step]) {
  const b = (by, name) => `<button type="button" class="step-btn" data-step="${by}" data-key="${key}" aria-label="${by > 0 ? 'More' : 'Less'}">${icon(name, 12)}</button>`;
  return `<div class="form-row"><span class="limit-text" data-limit="${key}">${esc(limitText(key))}</span><span class="stepper">${b(-step, 'minus')}${b(step, 'plus')}</span></div>`;
}

// The name of a provider's key before "Needs an API key" was turned off, so a saved key is found again.
const formerKeys = new Map();

function keyNameFor(p) {
  if (formerKeys.get(p.id)) return formerKeys.get(p.id);
  const deepSeek = /^https:\/\/api\.deepseek\.com\//.test(p.baseURL || '');
  return deepSeek ? 'deepseek-api-key' : 'backroom-' + String(p.id).slice(0, 8).toLowerCase();
}

function settingsProviderField(field) {
  return `data-prov-field="${field}"`;
}

function updateSettingsProviderFromDom() {
  const root = $('modal-root');
  const id = ui.settingsSelected;
  const p = ui.settingsProviders.find((x) => x.id === id);
  if (!p) return;
  const get = (field) => {
    const el = root.querySelector(`[data-prov-field="${field}"]`);
    return el ? el.value : undefined;
  };
  const getChk = (field) => {
    const el = root.querySelector(`[data-prov-field="${field}"]`);
    return el ? el.checked : undefined;
  };
  const fields = ['name', 'baseURL', 'mainModel', 'proModel', 'fastModel', 'mainPrice.input', 'mainPrice.cacheHit', 'mainPrice.output', 'proPrice.input', 'proPrice.cacheHit', 'proPrice.output'];
  for (const f of fields) {
    const v = get(f);
    if (v === undefined) continue;
    if (f.startsWith('mainPrice.') || f.startsWith('proPrice.')) {
      const [grp, key] = f.split('.');
      p[grp] = p[grp] || {};
      p[grp][key] = parseFloat(v) || 0;
    } else p[f] = v;
  }
  const off = getChk('offPeakHalfPrice');
  if (off !== undefined) p.offPeakHalfPrice = !!off;
  // Persist (debounced lightly so typing does not flood IPC).
  if (updateSettingsProviderFromDom.timer) clearTimeout(updateSettingsProviderFromDom.timer);
  updateSettingsProviderFromDom.timer = setTimeout(() => {
    const latest = ui.settingsProviders.find((x) => x.id === id);
    if (latest) action('saveProvider', latest).catch(() => {});
  }, 180);
}

function syncSettingsProviders() {
  if (!S) return;
  ui.settingsProviders = JSON.parse(JSON.stringify(S.providers || []));
  if (!ui.settingsSelected || !ui.settingsProviders.some((p) => p.id === ui.settingsSelected)) {
    ui.settingsSelected = ui.settingsProviders.some((p) => p.id === S.activeProviderId)
      ? S.activeProviderId
      : ui.settingsProviders[0]
      ? ui.settingsProviders[0].id
      : null;
  }
}

function refreshSettingsDynamic() {
  if (!S || !ui.settingsOpen) return;
  const ids = (S.providers || []).map((p) => p.id).join(',');
  const mine = ui.settingsProviders.map((p) => p.id).join(',');
  if (ids !== mine) {
    syncSettingsProviders();
    renderSettingsModal();
    return;
  }
  // Update active indicator in the provider list without disturbing focused inputs.
  const root = $('modal-root');
  root.querySelectorAll('[data-provider-select]').forEach((btn) => {
    const id = btn.getAttribute('data-provider-select');
    const active = id === S.activeProviderId;
    const badge = btn.querySelector('.active-badge');
    const selected = id === ui.settingsSelected;
    btn.classList.toggle('selected', selected);
    if (badge) badge.style.visibility = active ? 'visible' : 'hidden';
  });
  // Sync general-tab selects if changed from menu shortcuts.
  const effortSel = root.querySelector('#set-effort');
  if (effortSel && effortSel.value !== S.prefs.effort) effortSel.value = S.prefs.effort;
  const zoomSel = root.querySelector('#set-zoom');
  if (zoomSel && Math.abs(parseFloat(zoomSel.value) - (Number(S.prefs.textZoom) || 1)) > 0.001) zoomSel.value = String(S.prefs.textZoom);
  for (const el of root.querySelectorAll('[data-limit]')) el.textContent = limitText(el.dataset.limit);
}

function providerEditorHtml(p) {
  const hasKey = ui.keyStatus[p.id];
  const keyService = p.keychainService || '';
  const keyText = hasKey ? 'Key saved' : 'No key yet';
  const btnText = hasKey ? 'Replace Key…' : 'Add Key…';
  const priceRow = (label, grp) => `
    <div class="price-row"><div class="price-label">${label}</div>
      <input type="number" step="any" ${settingsProviderField(grp + '.input')} value="${esc((p[grp] || {}).input ?? '')}" placeholder="Input" class="price-input" />
      <input type="number" step="any" ${settingsProviderField(grp + '.cacheHit')} value="${esc((p[grp] || {}).cacheHit ?? '')}" placeholder="Cached" class="price-input" />
      <input type="number" step="any" ${settingsProviderField(grp + '.output')} value="${esc((p[grp] || {}).output ?? '')}" placeholder="Output" class="price-input" />
    </div>`;
  return `
    <div class="prov-editor">
      <div class="form-section">
        <label class="form-row"><span class="form-label">Name</span><input type="text" class="text-input" ${settingsProviderField('name')} value="${esc(p.name || '')}" /></label>
        <label class="form-row"><span class="form-label">Base URL</span><input type="text" class="text-input" ${settingsProviderField('baseURL')} value="${esc(p.baseURL || '')}" title="Anthropic-compatible endpoint. DeepSeek: https://api.deepseek.com/anthropic · Ollama: http://localhost:11434" /></label>
      </div>
      <div class="form-section">
        <div class="form-section-title">Models</div>
        <label class="form-row"><span class="form-label">Main</span><input type="text" class="text-input" ${settingsProviderField('mainModel')} value="${esc(p.mainModel || '')}" /></label>
        <label class="form-row" title="Used only for genuinely hard work and hard steps on DeepSeek when set to a different model than Main. Triage's Pro tasks wait for your OK in General."><span class="form-label">Pro (optional)</span><input type="text" class="text-input" ${settingsProviderField('proModel')} value="${esc(p.proModel || '')}" /></label>
        <label class="form-row"><span class="form-label">Fast (subagents)</span><input type="text" class="text-input" ${settingsProviderField('fastModel')} value="${esc(p.fastModel || '')}" /></label>
      </div>
      <div class="form-section">
        <div class="form-section-title">API key</div>
        <label class="check-row"><input type="checkbox" id="prov-needs-key" ${keyService ? 'checked' : ''} /><span>Needs an API key</span></label>
        ${
          keyService
            ? `<div class="form-row"><span class="form-label">Key name</span><span class="secondary mono">${esc(keyService)}</span></div>
               <div class="key-row"><span class="secondary">${esc(keyText)}</span><span class="spacer"></span><button type="button" class="plain-btn bordered" id="provider-key-btn">${btnText}</button></div>
               ${ui.keySavedText[p.id] ? `<div class="caption">${esc(ui.keySavedText[p.id])}</div>` : ''}`
            : ''
        }
      </div>
      <div class="form-section">
        <div class="form-section-title">Prices per 1M tokens (for the cost estimate)</div>
        <div class="price-head"><div class="price-label"></div><span>Input</span><span>Cached</span><span>Output</span></div>
        ${priceRow('Main', 'mainPrice')}
        ${priceRow('Pro', 'proPrice')}
        <label class="check-row"><input type="checkbox" ${settingsProviderField('offPeakHalfPrice')} ${p.offPeakHalfPrice ? 'checked' : ''} /><span>Half price off-peak (DeepSeek hours)</span></label>
      </div>
      <div class="form-actions"><span class="spacer"></span><button type="button" class="primary-btn" id="provider-use" ${p.id === S.activeProviderId ? 'disabled' : ''}>Use this provider</button></div>
    </div>`;
}

function renderSettingsModal() {
  const root = $('modal-root');
  if (!S) return;
  const tab = ui.settingsTab;
  let body = '';
  if (tab === 'general') {
    const effortOpts = EFFORTS.map((e) => `<option value="${e.raw}" ${S.prefs.effort === e.raw ? 'selected' : ''}>${esc(e.label)}</option>`).join('');
    const zoomOpts = config.textZoomSteps.map((z) => `<option value="${z}" ${Math.abs(z - (Number(S.prefs.textZoom) || 1)) < 0.001 ? 'selected' : ''}>${Math.round(z * 100)}%</option>`).join('');
    const compactOpts = config.autoCompactChoices.map(([value, label]) => `<option value="${value}" ${String(S.prefs.autoCompact) === value ? 'selected' : ''}>${esc(label)}</option>`).join('');
    const askPro = pure.canUsePro(activeProvider())
      ? `<label class="check-row"><input type="checkbox" id="set-ask-pro" ${S.prefs.askBeforePro ? 'checked' : ''} /><span>Ask before Triage starts a task on Pro</span></label>
      <div class="caption">A task Triage assigns the Pro model to waits on its card until you pick Start on Main or Start on Pro. Off: it starts on Pro at once.</div>`
      : '';
    body = `<div class="settings-general">
      <div class="form-row"><span class="form-label">Stops</span><select id="set-effort">${effortOpts}</select></div>
      <div class="caption">${esc((EFFORTS.find((e) => e.raw === S.prefs.effort) || EFFORTS[0]).help)} Default for new conversations; each conversation remembers its own.</div>
      ${LIMITS.map(stepperHtml).join('')}
      <div class="caption">After each stretch Claude checks its own work before it goes on. Time without a changed file counts only towards the last limit. If it does not stop by itself, Backroom stops it. Waiting for you does not count.</div>
      <div class="form-row"><span class="form-label">Compact long conversations at</span><select id="set-compact" title="After a turn, when the conversation is longer than this. Auto weighs the cost of compacting against what it saves on later steps, between 250K and 400K tokens.">${compactOpts}</select></div>
      <div class="form-row"><span class="form-label">Text size</span><select id="set-zoom" title="Same as View → Zoom In (Ctrl+=), Zoom Out (Ctrl+-) and Actual Size (Ctrl+0)">${zoomOpts}</select></div>
      <label class="check-row"><input type="checkbox" id="set-bypass" ${S.prefs.allowBypass ? 'checked' : ''} /><span>Allow bypass permissions</span></label>
      <div class="caption">Adds “Bypass permissions” to the mode menu: everything runs without asking. Blocked folders and deny rules still apply.</div>
      ${askPro}
      <div class="kv-row"><span class="secondary">Config folder</span><span class="mono">${esc(tilde(S.configDir))}</span></div>
      <div class="kv-row"><span class="secondary">Blocked folders</span><span>${S.blockedCount} in blocked-paths.txt</span></div>
      <div class="form-section-title" style="margin-top:12px">Claude Code</div>
      <div><button type="button" class="plain-btn bordered" id="settings-import" title="Links ~/.claude instructions, subagents, skills and memory. ~/.claude is not changed.">Import from Claude Code</button></div>
      ${ui.importReport ? `<pre class="import-report">${esc(ui.importReport)}</pre>` : ''}
      <div class="form-actions"><button type="button" class="plain-btn bordered" id="open-config-folder">Open config folder</button><button type="button" class="plain-btn bordered" id="edit-blocked">Edit blocked folders</button></div>
    </div>`;
  } else {
    if (!ui.settingsProviders.length) syncSettingsProviders();
    const selected = ui.settingsProviders.find((p) => p.id === ui.settingsSelected) || ui.settingsProviders[0];
    const list = ui.settingsProviders
      .map((p) => {
        const active = p.id === S.activeProviderId;
        return `<button type="button" class="prov-item ${p.id === ui.settingsSelected ? 'selected' : ''}" data-provider-select="${esc(p.id)}">
          <span class="ellipsis">${esc(p.name)}</span><span class="active-badge" style="visibility:${active ? 'visible' : 'hidden'}">Active</span>
        </button>`;
      })
      .join('');
    body = `<div class="providers-pane">
      <div class="providers-list">
        <div class="prov-items">${list}</div>
        <div class="prov-footer">
          <button type="button" class="icon-btn" id="provider-add-toggle" title="Add provider">${icon('plus', 15)}</button>
          <button type="button" class="icon-btn" id="provider-remove" title="Remove selected provider" ${ui.settingsProviders.length <= 1 ? 'disabled' : ''}>${icon('minus', 15)}</button>
          <span class="spacer"></span>
        </div>
        ${
          ui.settingsAddOpen
            ? `<div class="add-menu">
                <button type="button" class="menu-item" data-provider-add="deepseek">DeepSeek</button>
                <button type="button" class="menu-item" data-provider-add="ollama">Ollama (local)</button>
                <button type="button" class="menu-item" data-provider-add="custom">Custom (Anthropic-compatible)</button>
              </div>`
            : ''
        }
      </div>
      <div class="providers-editor">${selected ? providerEditorHtml(selected) : '<div class="secondary" style="padding:16px">Select a provider</div>'}</div>
    </div>`;
  }
  root.innerHTML = `<div class="modal-overlay"><div class="modal settings-modal">
    <div class="modal-head settings-head">
      <div class="settings-tabs">
        <button type="button" class="settings-tab ${tab === 'general' ? 'selected' : ''}" data-settings-tab="general">General</button>
        <button type="button" class="settings-tab ${tab === 'providers' ? 'selected' : ''}" data-settings-tab="providers">Providers</button>
      </div>
      <button type="button" class="icon-btn tiny" data-modal="close">${icon('x', 15)}</button>
    </div>
    <div class="modal-body settings-body">${body}</div>
  </div></div>`;
  if (tab === 'providers') wireProviderEditor();
}

function wireProviderEditor() {
  const root = $('modal-root');
  const needs = root.querySelector('#prov-needs-key');
  if (needs) {
    needs.addEventListener('change', () => {
      const p = ui.settingsProviders.find((x) => x.id === ui.settingsSelected);
      if (!p) return;
      if (!needs.checked) formerKeys.set(p.id, p.keychainService);
      p.keychainService = needs.checked ? keyNameFor(p) : '';
      delete ui.keyStatus[p.id];
      action('saveProvider', p).then(() => renderSettingsModal()).catch(apiError);
    });
  }
  const pid = ui.settingsSelected;
  if (pid && ui.keyStatus[pid] === undefined) {
    action('hasKey', pid)
      .then((has) => {
        ui.keyStatus[pid] = !!has;
        if (ui.modal && ui.modal.type === 'settings' && ui.settingsTab === 'providers' && ui.settingsSelected === pid) {
          // Update the key status text in place to avoid disturbing focus.
          const row = root.querySelector('.key-row');
          if (row) {
            const span = row.querySelector('span');
            if (span) span.textContent = has ? 'Key saved' : 'No key yet';
            const b = row.querySelector('#provider-key-btn');
            if (b) b.textContent = has ? 'Replace Key…' : 'Add Key…';
          }
        }
      })
      .catch(() => {});
  }
}

function openSettings(tab = 'general') {
  if (!S) return;
  ui.settingsOpen = true;
  ui.settingsTab = tab;
  ui.settingsAddOpen = false;
  syncSettingsProviders();
  openModal({ type: 'settings' });
}
