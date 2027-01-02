'use strict';
// What Backroom itself adds to a message for an agent is in the language the owner writes in, so that a
// message is not half Chinese and half English. Names of files, commands and buttons stay as they are.
// Mirrors Say.swift. A "say" is a function (english, chinese) => the one that is wanted.

const ENGLISH = Object.assign((english) => english, { chinese: false });
const CHINESE = Object.assign((_english, chinese) => chinese, { chinese: true });

const pick = (chinese) => (chinese ? CHINESE : ENGLISH);

// For when there are no words of the owner yet: the system's language.
const sayIn = (locale) => pick(String(locale || '').toLowerCase().startsWith('zh'));
const systemSay = () => sayIn(Intl.DateTimeFormat().resolvedOptions().locale);

// Chinese with names of code in it counts; English with a Chinese name, or Japanese, does not.
function isChinese(text) {
  let han = 0;
  let latin = 0;
  let left = 4000;
  for (const ch of String(text || '')) {
    if (left-- === 0) break;
    const c = ch.codePointAt(0);
    if ((c >= 0x4e00 && c <= 0x9fff) || (c >= 0x3400 && c <= 0x4dbf)) han += 1;
    else if (c >= 0x3040 && c <= 0x30ff) return false;
    else if ((c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)) latin += 1;
  }
  return han > 0 && han * 10 >= latin;
}

// As the owner wrote lately: one message in Chinese is enough, the others can be a log or an "ok".
const sayFor = (...texts) => pick(texts.flat().some(isChinese));

// The language of a conversation, by what the owner wrote last in it. `otherwise`: without any words.
function sayOf(items, otherwise = systemSay()) {
  const words = items.filter((i) => i.type === 'user' && i.text).slice(-5).map((i) => i.text);
  return words.length ? sayFor(words) : otherwise;
}

module.exports = { ENGLISH, CHINESE, sayIn, systemSay, isChinese, sayFor, sayOf };
