'use strict';
// How the window divides its room, where a dragged tab lands, and what a suggested setup changes.
const test = require('node:test');
const assert = require('node:assert/strict');

const { SIZES, split, clampPanel, dropSlot } = require('../src/layout');
const { rulesOf, setupDiff, isEmpty } = require('../src/setupdiff');

test('layout: the chat and the panel share the window and keep their smallest width', () => {
  for (const content of ['list', 'thread', 'board', 'page']) {
    for (let width = 900; width <= 2600; width += 50) {
      const s = split({ width, content });
      assert.equal(s.chat + s.panel + SIZES.handle, width, `${content} ${width}`);
      assert.ok(s.chat >= SIZES.minChat && s.panel >= SIZES.minPanel, `${content} ${width}: ${JSON.stringify(s)}`);
    }
  }
  assert.deepEqual(split({ width: 1440, content: 'list' }), { chat: 914, panel: 518, drag: true });
  assert.deepEqual(split({ width: 1440, content: 'list', wanted: 400 }), { chat: 1032, panel: 400, drag: true });
  assert.equal(split({ width: 1440, content: 'board' }).chat, 460);
  assert.equal(split({ width: 1000, content: 'board' }).chat, SIZES.minChat);
  assert.equal(split({ width: 2400, content: 'page' }).panel, 760);
});

test('layout: folded, a thread on all of the window, and the side chat', () => {
  assert.deepEqual(split({ width: 1200, content: 'list', folded: true }), { chat: 1200, panel: 0, drag: false });
  assert.deepEqual(split({ width: 1200, content: 'thread', full: true }), { chat: 0, panel: 1200, drag: false });
  const plain = split({ width: 1440, content: 'thread' });
  const side = split({ width: 1440, content: 'thread', side: true });
  assert.equal(side.panel - plain.panel, SIZES.sideChat + 1);
  // No room for the chat, the thread and its side chat: the chat makes way.
  assert.deepEqual(split({ width: 1000, content: 'thread', side: true }), { chat: 0, panel: 1000, drag: false });
  assert.equal(clampPanel(5000, 1440), 1440 - SIZES.handle - SIZES.minChat);
  assert.equal(clampPanel(10, 1440), SIZES.minPanel);
});

test('layout: a dragged tab lands where its middle is', () => {
  const tabs = [0, 100, 200, 300].map((left) => ({ left, width: 90 }));
  assert.deepEqual([-50, 46, 144, 146, 245, 246, 900].map((x) => dropSlot(tabs, 1, x)), [0, 1, 1, 1, 1, 2, 3]);
});

test('setup: what a suggestion changes', () => {
  assert.deepEqual(rulesOf('- One\n\n* Two\n3. Three\r\nfour\n-5 degrees'), ['One', 'Two', 'Three', 'four', '-5 degrees']);
  const role = (name, more) => ({ name, description: 'd', prompt: 'p', tools: null, ...more });
  const now = { summary: 'A shop.', check: 'npm test', notes: '- A\n- B\n- B', roles: [role('tester'), role('old'), role('writer')] };
  const draft = { summary: 'A web shop.', check: 'npm test', baseBranch: 'dev', notes: 'B\nA\nC', roles: [role('tester'), role('writer', { prompt: 'new' }), role('artist')] };
  const d = setupDiff(now, draft);
  assert.deepEqual(d.fields, [{ key: 'summary', old: 'A shop.', new: 'A web shop.' }, { key: 'baseBranch', old: '', new: 'dev' }]);
  assert.deepEqual([d.added, d.removed], [['C'], ['B']], 'one that is there twice has to be there twice');
  assert.deepEqual(d.roles.map((r) => [r.role.name, !!r.before]), [['writer', true], ['artist', false]]);
  assert.deepEqual([d.gone, d.same, d.none], [['old'], { fields: ['check'], rules: 2, roles: ['tester'] }, false]);
  assert.equal(setupDiff(now, now).none, true);
  assert.deepEqual([isEmpty({ summary: ' ', roles: [] }), isEmpty(now)], [true, false]);
});
