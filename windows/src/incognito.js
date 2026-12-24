'use strict';
// Files an incognito session needs while it is open: Claude Code's temporary folder and long
// command outputs. They go when it ends; what a crash leaves goes at the next launch.
// Mirrors IncognitoFiles in Incognito.swift.

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const PREFIX = 'backroom-incognito-';
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

function removeFolder(dir) {
  try {
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 3, retryDelay: 50 });
  } catch {}
}

class IncognitoFiles {
  constructor(configDir) {
    this.projects = path.join(configDir, 'projects');
    // Short, because Claude Code can put a socket in it.
    this.folder = path.join(os.tmpdir(), PREFIX + crypto.randomBytes(4).toString('hex'));
    this.outputs = new Set();
  }

  create() {
    fs.mkdirSync(this.folder, { recursive: true, mode: 0o700 });
  }

  // Claude Code keeps long outputs next to its transcripts and says where. It removes them when
  // it ends, but not when it is killed.
  noteOutput(result) {
    const start = String(result || '').indexOf(this.projects + path.sep);
    if (start < 0) return;
    const parts = result.slice(start + this.projects.length + 1).split(/[\r\n]/)[0].split(path.sep);
    // <project>/<id>/tool-results/<file>
    if (parts.length !== 4 || parts[2] !== 'tool-results' || !UUID.test(parts[1]) || parts[0] === '..') return;
    this.outputs.add(path.join(this.projects, parts[0], parts[1]));
  }

  remove() {
    for (const o of this.outputs) {
      // A folder with a transcript beside it belongs to a saved conversation.
      if (!fs.existsSync(o + '.jsonl')) removeFolder(o);
    }
    this.outputs.clear();
    removeFolder(this.folder);
  }
}

// Pictures opened in another app need a file.
function pictureFolder() {
  const dir = path.join(os.tmpdir(), PREFIX + 'pictures');
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  return dir;
}

const removePictures = () => removeFolder(path.join(os.tmpdir(), PREFIX + 'pictures'));

// At launch and when Backroom quits: no incognito session is open.
function removeAll() {
  try {
    for (const n of fs.readdirSync(os.tmpdir())) if (n.startsWith(PREFIX)) removeFolder(path.join(os.tmpdir(), n));
  } catch {}
}

module.exports = { IncognitoFiles, pictureFolder, removePictures, removeAll };
