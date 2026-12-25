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
  showDetails: false,
  timelineSpan: 'fit', // how much of a board's timeline is shown (see board.js)
  // How far Claude goes before it checks itself, and how long without the owner.
  partMinutes: 8,
  partLines: 150,
  partAgents: 1,
  aloneMinutes: 30,
  lastProject: '',
  slashCommands: ['compact', 'clear', 'context', 'init'],
};

class Prefs {
  constructor(file, overrides = {}) {
    this.file = file;
    this.data = { ...DEFAULTS, ...overrides, ...readJson(file, {}) };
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
