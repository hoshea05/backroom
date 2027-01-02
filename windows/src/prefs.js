'use strict';
// Small JSON-backed preference store (the Windows counterpart of UserDefaults / @AppStorage).

const { readJson, writeJson } = require('./jsonfile');

const DEFAULTS = {
  effort: 'natural',
  permMode: 'backroom-auto',
  activeProvider: '',
  allowBypass: false,
  autoCompact: 'auto',
  textZoom: 1.0,
  timelineSpan: 'fit', // how much of a board's timeline is shown (see board.js)
  timelineOpen: true,
  panelFolded: false, // the list of threads beside the project's chat
  panelWidth: 0, // 0 = as wide as fits
  askBeforePro: true, // Triage's tasks on the Pro model wait for the owner's yes
  // How far Claude goes before it checks itself, and how long without the owner.
  partMinutes: 8,
  partLines: 400,
  partAgents: 1,
  aloneMinutes: 30,
  lastProject: '',
  lastGeneral: null, // the conversation last used in General: { kind, id or file }
  slashCommands: ['compact', 'clear', 'context', 'init'],
};

// Every setting is saved with the first change, so an old default looks like the owner's choice. Up to
// 0.5.0 a part had 150 lines.
const VERSION = 2;

class Prefs {
  constructor(file, overrides = {}) {
    this.file = file;
    const saved = readJson(file, {});
    if ((saved.version || 1) < 2 && saved.partLines === 150) delete saved.partLines;
    delete saved.showDetails;
    this.data = { ...DEFAULTS, ...overrides, ...saved, version: VERSION };
  }

  get(key) {
    return this.data[key];
  }

  set(key, value) {
    if (JSON.stringify(this.data[key]) === JSON.stringify(value)) return;
    this.data[key] = value;
    writeJson(this.file, this.data, { indent: 2 });
  }
}

module.exports = { Prefs, DEFAULTS };
