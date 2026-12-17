'use strict';
// Small JSON-backed preference store (the Windows counterpart of UserDefaults / @AppStorage).

const fs = require('fs');
const path = require('path');

const DEFAULTS = {
  effort: 'standard',
  permMode: 'backroom-auto',
  activeProvider: '',
  allowBypass: false,
  autoCompact: 'auto',
  checkpointSteps: 25,
  textZoom: 1.0,
  showInspector: true,
  slashCommands: ['compact', 'clear', 'context', 'init'],
};

class Prefs {
  constructor(file, overrides = {}) {
    this.file = file;
    this.data = { ...DEFAULTS, ...overrides };
    try {
      const loaded = JSON.parse(fs.readFileSync(file, 'utf8'));
      if (loaded && typeof loaded === 'object') Object.assign(this.data, loaded);
    } catch {
      // first run
    }
  }

  get(key) {
    return this.data[key];
  }

  set(key, value) {
    this.data[key] = value;
    this.save();
  }

  save() {
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      fs.writeFileSync(this.file, JSON.stringify(this.data, null, 2));
    } catch {
      // ignore write errors like UserDefaults does
    }
  }
}

module.exports = { Prefs, DEFAULTS };
