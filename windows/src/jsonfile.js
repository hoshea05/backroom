'use strict';
// Small JSON files in the config folder: read with a fallback, write through a temp file so a
// crash or power loss in the middle of a save cannot leave a truncated file behind.

const fs = require('fs');
const path = require('path');

// The parsed object (or array), or `fallback` when the file is missing, broken or not an object.
function readJson(file, fallback) {
  try {
    const d = JSON.parse(fs.readFileSync(file, 'utf8'));
    return d && typeof d === 'object' ? d : fallback;
  } catch {
    return fallback;
  }
}

// The same for lists that are written back as a whole: a file that cannot be read is kept aside
// first, or the next save would replace it.
function readSaved(file, fallback) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (err) {
    if (err.code !== 'ENOENT') setAside(file);
    return fallback;
  }
  try {
    const d = JSON.parse(text);
    if (d && typeof d === 'object' && Array.isArray(d) === Array.isArray(fallback)) return d;
  } catch {}
  setAside(file);
  return fallback;
}

function setAside(file) {
  try {
    fs.renameSync(file, `${file}.unreadable-${Math.floor(Date.now() / 1000)}`);
  } catch {}
}

// True when the file was written.
function writeJson(file, data, { indent, mode } = {}) {
  const text = JSON.stringify(data, null, indent);
  const tmp = `${file}.${process.pid}.tmp`;
  try {
    fs.mkdirSync(path.dirname(file), { recursive: true });
  } catch {}
  try {
    fs.writeFileSync(tmp, text, { mode });
    fs.renameSync(tmp, file);
    return true;
  } catch {
    try {
      fs.unlinkSync(tmp);
    } catch {}
  }
  // Windows refuses to replace a file another program holds open; write it in place instead.
  try {
    fs.writeFileSync(file, text, { mode });
    return true;
  } catch {
    return false;
  }
}

module.exports = { readSaved, readJson, writeJson };
