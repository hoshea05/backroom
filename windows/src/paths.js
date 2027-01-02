'use strict';
// Paths and local config, mirroring Sources/Backroom/Models.swift (Paths).

const os = require('os');
const fs = require('fs');
const path = require('path');

function createPaths({ home = os.homedir(), configDir } = {}) {
  const cfg = configDir || path.join(home, '.claude-ds');
  const isWin = process.platform === 'win32';

  function expand(p) {
    if (!p) return p;
    if (p === '~') return home;
    if (p.startsWith('~/') || p.startsWith('~\\')) return path.join(home, p.slice(2));
    return p;
  }

  // Resolve symlinks when possible (Swift resolvingSymlinksInPath), else standardize.
  function resolvePath(p) {
    try {
      return fs.realpathSync.native(expand(p));
    } catch {
      return path.resolve(expand(p));
    }
  }

  function sameOrInside(child, root) {
    let c = child;
    let r = root;
    if (isWin) {
      c = c.toLowerCase();
      r = r.toLowerCase();
    }
    const rs = r.endsWith(path.sep) ? r : r + path.sep;
    return c === r || c.startsWith(rs) || c.startsWith(r + '/');
  }

  const blockedFile = path.join(cfg, 'blocked-paths.txt');

  // The folders in the blocked list, without `~`.
  function blockedFolders() {
    let text;
    try {
      text = fs.readFileSync(blockedFile, 'utf8');
    } catch {
      return [];
    }
    return text
      .split(/\r?\n/)
      .map((s) => s.trim())
      .filter((s) => s && !s.startsWith('#'))
      .map((s) => {
        try {
          return path.resolve(expand(s));
        } catch {
          return expand(s);
        }
      });
  }

  function isBlocked(p) {
    if (!p) return false;
    const rp = resolvePath(p);
    const plain = path.resolve(expand(p));
    return blockedFolders().some((root) => {
      if (sameOrInside(rp, root) || sameOrInside(plain, root)) return true;
      try {
        return sameOrInside(rp, fs.realpathSync.native(root));
      } catch {
        return false;
      }
    });
  }

  return {
    home,
    configDir: cfg,
    isWin,
    blockedFile,
    projectsFile: path.join(cfg, 'backroom-projects.json'),
    expand,
    resolvePath,
    sameOrInside,
    blockedFolders,
    isBlocked,
  };
}

module.exports = { createPaths };
