'use strict';
// Pictures on their way between the owner, Triage and a task: the owner's go to the task with the
// request, and the ones a task makes of its result go to Triage with the report. Mirrors
// TaskPictures.swift. A picture is an attachment: { name, isImage, mediaType, data (base64) }.

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { ENGLISH } = require('./say');
const { shortId, workdir } = require('./taskstore');

// In one message; more make every later step of a conversation dearer.
const MOST = 4;
// Claude Code takes no larger ones.
const MAX_BYTES = 3.5 * 1024 * 1024;

// Kept in `folder`, beside the project's setup, because a task may start much later. Returns the paths.
function savePictures(pictures, task, folder) {
  const out = [];
  for (const p of pictures.slice(0, MOST)) {
    if (!p || !p.data) continue;
    const file = path.join(folder, `${shortId(task)}-${crypto.randomUUID().slice(0, 8)}.${p.mediaType === 'image/jpeg' ? 'jpg' : 'png'}`);
    try {
      fs.mkdirSync(folder, { recursive: true });
      fs.writeFileSync(file, Buffer.from(p.data, 'base64'));
      out.push(file);
    } catch {}
  }
  return out;
}

function readPicture(file) {
  const data = fs.readFileSync(file);
  return data.length > MAX_BYTES ? null : { mediaType: data[0] === 0xff ? 'image/jpeg' : 'image/png', data: data.toString('base64') };
}

// `read` may make a large one smaller (see main.js).
function loadPictures(files, read = readPicture) {
  return (files || []).slice(0, MOST).flatMap((file) => {
    try {
      const p = read(file) || readPicture(file);
      return p ? [{ name: path.basename(file), isImage: true, ...p }] : [];
    } catch {
      return [];
    }
  });
}

function removePictures(files) {
  for (const f of files || []) fs.rmSync(f, { force: true });
}

// Models on this PC mostly read text only, and a picture would make the whole message fail.
function seesPictures(provider) {
  try {
    const host = new URL(provider.baseURL).hostname.toLowerCase();
    return !!host && !['localhost', '127.0.0.1', '::1', '[::1]'].includes(host) && !host.endsWith('.local');
  } catch {
    return false;
  }
}

// For the end of a request.
function mention(files, say = ENGLISH) {
  if (!files.length) return '';
  const about = say("The owner's pictures from the chat, newest message first, come with this; they are also here:", '用户在对话里发的图片随这条消息一起，最新的在前；文件也在这里：');
  return `\n\n${about}\n${files.map((f) => '- ' + f).join('\n')}`;
}

// In quotes or backticks a path may have spaces; without them it ends at the first one.
const NAMES = /[`"]([^`"\n]+\.(?:png|jpe?g))[`"]|([^\s`'"()[\]<>“”，。：；、（）]+\.(?:png|jpe?g))(?![\p{L}\p{N}_])/giu;

// Git Bash writes C:\x as /c/x and the temp folder as /tmp.
function nativePath(name) {
  const file = name.replace(/^file:\/{2,3}(?=[a-zA-Z]:|\/)/i, '');
  if (process.platform !== 'win32') return file;
  const drive = /^\/([a-zA-Z])\/(.*)$/.exec(file);
  if (drive) return `${drive[1]}:\\${drive[2]}`;
  return file.startsWith('/tmp/') ? path.join(os.tmpdir(), file.slice(5)) : file;
}

// The pictures of the result that an agent names in its last message. Only ones made since the task
// began, so a path it merely talks about sends nothing. The last ones named count.
function namedPictures(text, task, isBlocked = () => false) {
  const out = [];
  for (const m of String(text || '').matchAll(NAMES)) {
    const file = path.resolve(workdir(task), nativePath(m[1] || m[2]));
    if (out.includes(file) || isBlocked(file)) continue;
    try {
      const { mtimeMs } = fs.statSync(file);
      if (mtimeMs >= task.createdAt) out.push(file);
    } catch {}
  }
  return out.slice(-MOST);
}

module.exports = { MOST, savePictures, loadPictures, removePictures, seesPictures, mention, namedPictures };
