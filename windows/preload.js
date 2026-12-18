'use strict';
// Safe bridge between the window and the main process.

const { contextBridge, ipcRenderer, webUtils, clipboard } = require('electron');
const models = require('./src/models');
const usage = require('./src/usage');
const tools = require('./src/tools');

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
  copyText: (text) => {
    try {
      clipboard.writeText(String(text || ''));
    } catch {}
  },
  pure: {
    pricingMultiplier: (ms) => models.pricingMultiplier(ms),
    pricingNextChange: (ms) => models.pricingNextChange(ms),
    autoCompactAutoLimit: (window, stepsPerTurn, price) => models.autoCompactAutoLimit(window, stepsPerTurn, price),
    autoCompactLimit: (setting, window, stepsPerTurn, price) => models.autoCompactLimit(setting, window, stepsPerTurn, price),
    usageEta: (balance, sessionCost, activeSeconds, pace) => usage.eta(balance, sessionCost, activeSeconds, pace),
    formatETA: (days) => usage.formatETA(days),
    stepRows: (items, home) => tools.stepRows(items, home),
    stepHeadline: (items) => tools.headline(items),
    stepLiveLine: (items) => tools.liveLine(items),
    groupBlocks: (items) => tools.groupBlocks(items),
    parseAskQuestions: (input) => models.parseAskQuestions(input),
    slashSuggestions: (known, draft) => models.slashSuggestions(known, draft),
    nextListLine: (text, start, end) => models.nextListLine(text, start, end),
  },
});
