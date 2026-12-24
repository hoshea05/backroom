'use strict';
// The user manual that ships with the app: Markdown pages, in the order of the list in README.md.

const fs = require('fs');
const path = require('path');

// { pages: [{ file, title, text }] }, the README first, or null when the app has no manual.
function readManual(dir) {
  const read = (file) => {
    try {
      return fs.readFileSync(path.join(dir, file), 'utf8');
    } catch {
      return null;
    }
  };
  const text = read('README.md');
  if (text === null) return null;
  const titleOf = (t) => (/^# +(.+)$/m.exec(t) || [])[1];
  const pages = [{ file: 'README.md', title: titleOf(text) || 'Manual', text }];
  for (const [, title, file] of text.matchAll(/^\d+\. \[([^\]]+)\]\(([\w-]+\.md)\)/gm)) {
    const page = read(file);
    if (page !== null) pages.push({ file, title, text: page });
  }
  return { pages };
}

module.exports = { readManual };
