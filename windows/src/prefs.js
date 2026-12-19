'use strict';
// Small JSON-backed preference store (the Windows counterpart of UserDefaults / @AppStorage).

const { readJson, writeJson } = require('./jsonfile');

const DEFAULTS = {
  effort: 'standard',
  permMode: 'backroom-auto',
  activeProvider: '',
  allowBypass: false,
  allowRemote: false,
  autoCompact: 'auto',
  textZoom: 1.0,
  showInspector: true,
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
