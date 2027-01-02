'use strict';
// Which model does the work, and how the owner keeps Triage's hands off: Pro waits for a yes, a task can
// be put on hold, and a block nobody can read is written again.
const test = require('node:test');
const assert = require('node:assert/strict');

const choice = require('../src/modelchoice');
const { open, waitFor, work, PROJECT } = require('./fixtures/workspace');

const price = (cacheHit, input, output) => ({ cacheHit, input, output });
const DS = { id: 'P', name: 'DS', baseURL: 'https://api.deepseek.com/anthropic', keychainService: '', mainModel: 'flash[1m]', proModel: 'pro', fastModel: 'flash', mainPrice: price(1, 2, 4), proPrice: price(3, 10, 32) };

test('model: Pro only where there is one, and what it costs', () => {
  assert.equal(choice.canUsePro(DS), true);
  assert.equal(choice.canUsePro({ ...DS, proModel: 'flash' }), false, 'the same model twice is no choice');
  assert.equal(choice.canUsePro({ ...DS, proModel: '' }), false);
  assert.equal(choice.canUsePro({ ...DS, baseURL: 'http://localhost:11434' }), false);
  assert.equal(choice.proCostRange(DS), '3–8×');
  assert.equal(choice.proCostRange({ ...DS, proPrice: price(1, 2, 4) }), null);
  assert.deepEqual(['Pro', 'opus', ' main ', 'auto', 'toString', null].map(choice.asModelChoice), ['pro', 'pro', 'main', 'auto', null, null]);
  assert.deepEqual(['auto', 'main', 'pro'].map((c) => choice.workerModel(DS, choice.tierOf(c, DS))), ['flash[1m]', 'flash[1m]', 'pro']);
});

test('model: the mark for a switch is read and never shown', () => {
  const said = `Done with that.\n${choice.mark('pro')}\nthen ${choice.mark('main')}`;
  assert.equal(choice.requestIn(said), 'main');
  assert.equal(choice.requestIn('nothing'), null);
  assert.equal(choice.withoutMarks(`Text ${choice.mark('pro')}`), 'Text');
  for (const cut of ['Text <backroom-model>pr', 'Text <backroom-mo', 'Text <b']) assert.equal(choice.withoutMarks(cut), 'Text');
  assert.equal(choice.withoutMarks('a < b'), 'a < b');
  assert.equal(choice.switchingRules({ ...DS, proModel: '' }, 'pro'), '');
  assert.match(choice.switchingRules(DS, 'pro'), /You are on the Pro model \(pro\)/);
});

test('model: a task Triage wants on Pro waits for the owner', async (t) => {
  const c = open(t, {
    replies: [
      { match: 'go', say: work({ tasks: ['One', 'Two'].map((title) => ({ title, request: 'DO ' + title, model: 'pro' })) }) },
      { match: 'later', say: work({ tasks: [{ title: 'Three', request: 'DO Three', model: 'pro' }] }) },
      { match: 'DO', say: 'Done.' },
    ],
  });
  const { store } = c;
  store.updateProvider({ ...store.activeProvider, ...DS });
  store.openChat(PROJECT, 'go');
  await waitFor(() => c.byTitle('Two'), 'the tasks');
  await new Promise((r) => setTimeout(r, 200));
  assert.deepEqual([c.state('One'), c.state('Two')], ['proHold', 'proHold']);
  assert.equal(store.boardRows(PROJECT).find((r) => r.title === 'One').column, 'needsYou');
  assert.match(store.taskView(c.byTitle('One')).line, /about 3–8× the cost of flash/);
  store.answerProHold(c.byTitle('One').id, false);
  store.answerProHold(c.byTitle('Two').id, true);
  await waitFor(() => c.state('One') === 'ready' && c.state('Two') === 'ready', 'both');
  const ran = (title) => c.sent().find((m) => m.text.includes('DO ' + title) && m.cwd.includes('worktrees')).args;
  const model = (title) => ran(title)[ran(title).indexOf('--model') + 1];
  assert.deepEqual([model('One'), model('Two')], ['flash[1m]', 'pro']);
  // The choice stays with the task.
  store.setTaskModel(c.byTitle('Two').id, 'main');
  assert.equal(c.byTitle('Two').model, 'main');

  store.setPref('askBeforePro', false);
  store.openChat(PROJECT, 'later');
  await waitFor(() => c.byTitle('Three'), 'the third');
  assert.equal(c.byTitle('Three').proHold, false);
});

test('Triage: a task is put on hold when the owner asks, and goes on when they say so', async (t) => {
  const c = open(t, {
    replies: [
      { match: 'start', say: work({ tasks: [{ title: 'Long', request: 'RUN it' }, { title: 'After', request: 'RUN too', after: 'Long' }] }) },
      { match: 'halt', say: work({ stop: ['Long', 'After', 'Nobody'] }) },
      { match: 'RUN', say: 'At it.', wait: true },
    ],
  });
  const { store } = c;
  store.openChat(PROJECT, 'start');
  await waitFor(() => c.state('Long') === 'working', 'work');
  store.openChat(PROJECT, 'halt');
  await waitFor(() => c.state('Long') !== 'working' && c.byTitle('After').paused, 'the stop');
  const notes = store.sessionFor(store.chatSelection(PROJECT)).items.filter((i) => i.type === 'note').map((i) => i.text);
  assert.ok(notes.includes('Stopped: “Long”. What it did so far stays.'), notes.join('\n'));
  assert.ok(notes.includes('Not stopped: there is no open task “Nobody”.'), notes.join('\n'));
  assert.match(store.taskView(c.byTitle('After')).line, /^On hold, as you asked/);
  // A merge before it does not start it; the owner does.
  store.startNow(c.byTitle('After').id);
  await waitFor(() => c.state('After') === 'working', 'its start');
});

test('Triage: a block that cannot be read is asked for again, and nothing is started twice', async (t) => {
  const c = open(t, {
    replies: [
      { match: '<backroom-again>', say: work({ tasks: [{ title: 'Good', request: 'MAKE it' }] }) },
      { match: 'please', say: 'On it.\n```backroom-work\n{"tasks":[{"title":"Good","request":"MAKE it"}' },
      { match: 'MAKE', say: 'Made.' },
    ],
  });
  c.store.openChat(PROJECT, 'please');
  await waitFor(() => c.state('Good') === 'ready' || c.state('Good') === 'done', 'the second try');
  assert.equal(c.store.tasks.length, 1);
  const notes = c.store.sessionFor(c.store.chatSelection(PROJECT)).items.filter((i) => i.type === 'note').map((i) => i.text);
  assert.ok(notes.some((n) => n.includes('Triage is writing it again')), notes.join('\n'));
});
