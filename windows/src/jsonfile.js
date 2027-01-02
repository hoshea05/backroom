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

// The same for files that are written back as a whole: one that cannot be read is kept aside first,
// or the next save would replace it.
function readSaved(file, fallback) {
  return readChecked(file, (d) => Array.isArray(d) === Array.isArray(fallback)).data || fallback;
}

// { data }, or { data: null, unreadable: { path: where the file is now, moved } } when there is one
// that cannot be read; { data: null } without a file. `fits` says whether the data can be used.
function readChecked(file, fits = () => true) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (err) {
    return err.code === 'ENOENT' ? { data: null } : { data: null, unreadable: setAside(file) };
  }
  try {
    const data = JSON.parse(text.replace(/^\uFEFF/, ''));
    if (data && typeof data === 'object' && fits(data)) return { data };
  } catch {}
  return { data: null, unreadable: setAside(file) };
}

// Moves a file out of the way, under a name that is not taken yet.
function setAside(file) {
  const stem = `${file}.unreadable-${Math.floor(Date.now() / 1000)}`;
  let backup = stem;
  for (let n = 1; fs.existsSync(backup); n += 1) backup = `${stem}-${n}`;
  try {
    fs.renameSync(file, backup);
    return { path: backup, moved: true };
  } catch {
    return { path: file, moved: false };
  }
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

module.exports = { readSaved, readChecked, readJson, writeJson };
