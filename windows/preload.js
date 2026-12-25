'use strict';
// Safe bridge between the window and the main process.

const { contextBridge, ipcRenderer, webUtils } = require('electron');
const models = require('./src/models');
const usage = require('./src/usage');

contextBridge.exposeInMainWorld('backroom', {
  action: (name, payload) => ipcRenderer.invoke('action', name, payload),
  reportError: (message) => {
    try {
      ipcRenderer.send('renderer-error', String(message || ''));
    } catch {}
  },
  onState: (cb) => {
    const listener = (_e, s) => cb(s);
    ipcRenderer.on('state', listener);
    return () => ipcRenderer.removeListener('state', listener);
  },
  onSession: (cb) => {
    const listener = (_e, s) => cb(s);
    ipcRenderer.on('session', listener);
    return () => ipcRenderer.removeListener('session', listener);
  },
  resendSession: () => ipcRenderer.send('session-resend'),
  onCommand: (cb) => {
    const listener = (_e, c) => cb(c);
    ipcRenderer.on('command', listener);
    return () => ipcRenderer.removeListener('command', listener);
  },
  getPathForFile: (file) => {
    try {
      return webUtils.getPathForFile(file) || '';
    } catch {
      return '';
    }
  },
  copyText: (text) => ipcRenderer.invoke('action', 'copyText', String(text || '')).catch(() => {}),
  config: {
    efforts: models.EFFORT_ORDER.map((k) => ({ raw: k, ...models.EFFORTS[k] })),
    permModes: models.PERMISSION_ORDER.map((k) => ({ ...models.PERMISSION_MODES[k] })),
    autoCompactChoices: models.AUTO_COMPACT_CHOICES,
    textZoomSteps: models.TEXT_ZOOM_STEPS,
    slashDescriptions: models.SLASH_DESCRIPTIONS,
    editTools: [...models.EDIT_TOOLS],
  },
  pure: {
    pricingMultiplier: (ms) => models.pricingMultiplier(ms),
    pricingNextChange: (ms) => models.pricingNextChange(ms),
    autoCompactAutoLimit: (window, stepsPerTurn, price) => models.autoCompactAutoLimit(window, stepsPerTurn, price),
    autoCompactLimit: (setting, window, stepsPerTurn, price) => models.autoCompactLimit(setting, window, stepsPerTurn, price),
    usageEta: (balance, sessionCost, activeSeconds, pace) => usage.eta(balance, sessionCost, activeSeconds, pace),
    money: (v) => usage.money(v),
    countText: (n) => usage.countText(n),
    formatETA: (days) => usage.formatETA(days),
    parseAskQuestions: (input) => models.parseAskQuestions(input),
    slashSuggestions: (known, draft) => models.slashSuggestions(known, draft),
    nextListLine: (text, start, end) => models.nextListLine(text, start, end),
  },
});
