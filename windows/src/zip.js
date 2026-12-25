'use strict';
// Reads the files in a ZIP archive, as far as an export needs it: stored or deflated, no password.

const zlib = require('zlib');

const MOST = 200 * 1024 * 1024; // one file, unpacked

// [{ name, data }]; throws when the archive cannot be read. `wanted` picks by name.
function unzip(buf, wanted = () => true) {
  // The list of files is found from the end, where a comment may follow it.
  const end = buf.lastIndexOf('PK\x05\x06', undefined, 'latin1');
  if (end < 0) throw new Error('no end of the archive');
  const out = [];
  let at = buf.readUInt32LE(end + 16);
  for (let left = buf.readUInt16LE(end + 10); left > 0; left--) {
    if (buf.readUInt32LE(at) !== 0x02014b50) throw new Error('broken list of files');
    const [flags, method] = [buf.readUInt16LE(at + 8), buf.readUInt16LE(at + 10)];
    const size = buf.readUInt32LE(at + 20);
    const [nameLength, extra, comment] = [28, 30, 32].map((o) => buf.readUInt16LE(at + o));
    const local = buf.readUInt32LE(at + 42);
    const name = buf.toString('utf8', at + 46, at + 46 + nameLength);
    at += 46 + nameLength + extra + comment;
    if (!wanted(name)) continue;
    if (flags & 1) throw new Error('it has a password');
    const from = local + 30 + buf.readUInt16LE(local + 26) + buf.readUInt16LE(local + 28);
    const packed = buf.subarray(from, from + size);
    if (method !== 0 && method !== 8) throw new Error('unknown compression');
    out.push({ name, data: method === 8 ? zlib.inflateRawSync(packed, { maxOutputLength: MOST }) : packed });
  }
  return out;
}

module.exports = { unzip };
