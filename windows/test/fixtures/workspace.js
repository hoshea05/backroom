'use strict';
// A project with a real git repository, a store and the fake `claude`, for tests of whole flows.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');

const { createPaths } = require('../../src/paths');
const { Prefs } = require('../../src/prefs');
const { AppStore } = require('../../src/store');
const { ClaudeFlags } = require('../../src/proc');
const { WORK_FENCE, PLAN_FENCE } = require('../../src/blocks');

const FAKE = path.join(__dirname, 'fake-claude.js');
const PROJECT = 'AAAAAAAA-0000-0000-0000-000000000001';
const sh = (dir, ...args) => execFileSync('git', args, { cwd: dir, encoding: 'utf8' }).trim();
const work = (o) => `I will hand it out.\n${WORK_FENCE}\n${JSON.stringify(o)}\n\`\`\``;
const plan = (parts) => `This is larger.\n${PLAN_FENCE}\n${JSON.stringify({ parts })}\n\`\`\``;

async function waitFor(cond, label, timeout = 10000) {
  const start = Date.now();
  while (!cond()) {
    if (Date.now() - start > timeout) throw new Error('timeout waiting for ' + label);
    await new Promise((r) => setTimeout(r, 15));
  }
}

function open(t, { replies = [], prefs = {}, project = {}, git = true } = {}) {
  const home = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-work-')));
  const configDir = path.join(home, '.claude-ds');
  const dir = path.join(home, 'my project');
  fs.mkdirSync(configDir, { recursive: true });
  fs.mkdirSync(dir);
  if (git) {
    sh(dir, 'init', '-q', '-b', 'main');
    for (const [k, v] of [['user.email', 't@example.com'], ['user.name', 'T'], ['core.autocrlf', 'false']]) sh(dir, 'config', k, v);
    fs.writeFileSync(path.join(dir, 'a.txt'), 'one\n');
    fs.writeFileSync(path.join(dir, '.gitignore'), '.env\n');
    sh(dir, 'add', '-A');
    sh(dir, 'commit', '-qm', 'first');
    fs.writeFileSync(path.join(dir, '.env'), 'LOCAL=1\n');
  }
  const save = (name, value) => fs.writeFileSync(path.join(configDir, name), JSON.stringify(value));
  save('backroom-projects.json', [{ id: PROJECT, name: 'mine', path: dir, ...project }]);
  save('backroom-providers.json', [{ id: 'P', name: 'P', baseURL: 'http://127.0.0.1:9', keychainService: '', mainModel: 'm', proModel: 'm', fastModel: 'm' }]);
  const rules = path.join(home, 'replies.json');
  const args = path.join(home, 'args.jsonl');
  fs.writeFileSync(rules, JSON.stringify(replies));
  Object.assign(process.env, { FAKE_REPLIES: rules, FAKE_SESSION_ID: 'random', FAKE_ARGS_FILE: args });
  const flags = new ClaudeFlags();
  flags.probeNow(FAKE);
  const store = new AppStore({
    paths: createPaths({ home, configDir }),
    prefs: new Prefs(path.join(home, 'prefs.json'), { activeProvider: 'P', ...prefs }),
    keyStore: { hasKey: () => true, readKey: () => 'k' },
    deps: { claudePath: FAKE, flags, fetchImpl: async () => ({ status: 200, json: async () => ({ content: [{ text: 'low' }] }) }) },
  });
  store.reportDelay = 30;
  const notices = [];
  store.on('notice', (n) => notices.push(n));
  t.after(() => {
    store.stopAll();
    store.destroy();
    for (const k of ['FAKE_REPLIES', 'FAKE_SESSION_ID', 'FAKE_ARGS_FILE']) delete process.env[k];
  });
  const sent = () => (fs.existsSync(args) ? fs.readFileSync(args, 'utf8').trim().split('\n').map(JSON.parse).filter((x) => x.text) : []);
  const byTitle = (title) => store.tasks.find((x) => x.title === title);
  const state = (title) => byTitle(title) && store.stateOf(byTitle(title));
  return { home, dir, store, notices, sent, byTitle, state };
}

module.exports = { open, waitFor, sh, work, plan, PROJECT, FAKE };
