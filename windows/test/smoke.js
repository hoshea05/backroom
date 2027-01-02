'use strict';
// End-to-end UI smoke test: starts the real Electron window against the fake claude and
// drives send -> approval -> tool card -> question card -> settings/FAQ, then screenshots.
// Run with: npm run smoke  (needs a desktop session; optional env SMOKE_OUT=file.png, SMOKE_APP=the built
// Backroom.exe to test instead of the source)

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const electron = require('electron');

const root = path.join(__dirname, '..');
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'backroom-smoke-'));
const configDir = path.join(home, '.claude-ds');
const projectDir = path.join(home, 'projects', 'demo');
fs.mkdirSync(configDir, { recursive: true });
fs.mkdirSync(projectDir, { recursive: true });
fs.mkdirSync(path.join(configDir, 'projects'), { recursive: true });

const projectId = '9BFA1C80-2054-4F2C-AA7B-790C8D2D789F';
fs.writeFileSync(path.join(configDir, 'backroom-projects.json'), JSON.stringify([{ id: projectId, name: 'Demo', path: projectDir }]));
fs.writeFileSync(
  path.join(configDir, 'backroom-providers.json'),
  JSON.stringify([
    {
      id: 'TESTPROV',
      name: 'TestProvider',
      baseURL: 'https://api.deepseek.com/anthropic',
      keychainService: '',
      mainModel: 'deepseek-flash[1m]',
      proModel: 'deepseek-v4-pro',
      fastModel: 'deepseek-flash',
      mainPrice: { cacheHit: 0.04, input: 2.0, output: 8.0 },
      proPrice: { cacheHit: 0.3, input: 9.0, output: 27.0 },
      offPeakHalfPrice: true,
    },
  ])
);

const flow = `
(async () => {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const waitFor = async (fn, label, timeout = 8000) => {
    const t0 = Date.now();
    while (Date.now() - t0 < timeout) { const v = fn(); if (v) return v; await sleep(40); }
    throw new Error('timeout: ' + label);
  };
  const out = {};
  await waitFor(() => document.querySelector('.tab.active') && panes.main.shown, 'the project');
  const { composer: ta, send } = panes.main.els;
  ta.value = 'hello USE_TOOL';
  ta.dispatchEvent(new Event('input', { bubbles: true }));
  send.click();
  const card = await waitFor(() => document.querySelector('.approval-card'), 'approval card');
  out.approvalTitle = card.querySelector('.bold').textContent;
  card.querySelector('[data-card="approval-allow"]').click();
  await waitFor(() => !document.querySelector('.approval-card') && !document.querySelector('.working-row'), 'turn end');
  await waitFor(() => [...document.querySelectorAll('.assistant-block .md')].some((n) => n.textContent.includes('Command ran.')), 'final text');
  const n = document.querySelectorAll('.tool-headline').length;
  for (let i = 0; i < n; i++) {
    const b = document.querySelectorAll('.tool-headline')[i];
    if (b) { b.click(); await sleep(60); }
  }
  await waitFor(() => document.querySelectorAll('.tool-card').length >= 2, 'tool cards');
  out.stepTexts = [...document.querySelectorAll('.step-text')].map((x) => x.textContent);
  const runLine = [...document.querySelectorAll('.step-line')].find((l) => l.querySelector('.step-text').textContent === 'run echo');
  if (runLine) { runLine.click(); await waitFor(() => document.querySelector('.step-detail'), 'step detail'); out.detail = document.querySelector('.step-detail').textContent; }
  ta.value = 'ASK_QUESTION';
  ta.dispatchEvent(new Event('input', { bubbles: true }));
  send.click();
  await waitFor(() => document.querySelector('.question-card'), 'question card');
  out.questionText = document.querySelector('.q-text').textContent;
  document.querySelector('.q-option[data-label="Alpha"]').click();
  const submit = () => document.querySelector('[data-card="question-submit"]');
  await waitFor(() => !submit().disabled, 'submit enabled');
  submit().click();
  await waitFor(() => [...document.querySelectorAll('.assistant-block .md')].some((x) => x.textContent.includes('Alpha')) && !document.querySelector('.working-row'), 'answer reply');
  await waitFor(() => !document.querySelector('.question-card'), 'question gone');
  openFAQ();
  await waitFor(() => document.querySelector('.faq-body table'), 'faq table');
  out.faqRows = document.querySelectorAll('.faq-body table tbody tr').length;
  document.querySelector('[data-modal="close"]').click();
  openSettings();
  await waitFor(() => document.querySelector('.settings-modal'), 'settings');
  document.querySelector('[data-settings-tab="providers"]').click();
  await waitFor(() => document.querySelector('.prov-editor'), 'provider editor');
  out.providerName = document.querySelector('[data-prov-field="name"]').value;
  document.querySelector('[data-modal="close"]').click();
  DO.openBoard({});
  await waitFor(() => $('board-new') && $('board-new').offsetParent, 'board');
  await act('addToBoard', { projectId: activeProject().id, title: 'Icons' });
  await waitFor(() => document.querySelector('.board-col[data-place="later"] .board-card'), 'board item');
  out.board = document.querySelector('.board-col[data-place="later"] .card-title').textContent;
  out.costs = (await act('costs')).records.length;
  await act('openCosts');
  await act('openWeek');
  out.title = document.title;
  return out;
})();
`;
const flowFile = path.join(home, 'flow.js');
fs.writeFileSync(flowFile, flow);
const shot = process.env.SMOKE_OUT || path.join(home, 'smoke.png');

const env = {
  ...process.env,
  BACKROOM_HOME: home,
  BACKROOM_PREFS: JSON.stringify({ permMode: 'plan', activeProvider: 'TESTPROV' }),
  BACKROOM_CLAUDE_PATH: path.join(__dirname, 'fixtures', 'fake-claude.js'),
  FAKE_SESSION_ID: 'aaaaaaaa-2222-3333-4444-555555555555',
  BACKROOM_CAPTURE: shot,
  BACKROOM_CAPTURE_JS: flowFile,
};

// Own user-data dir: the single-instance lock and prefs do not collide with a running Backroom.
const child = spawn(process.env.SMOKE_APP || electron, [...(process.env.SMOKE_APP ? [] : ['.']), ...(process.getuid && process.getuid() === 0 ? ['--no-sandbox'] : []), `--user-data-dir=${path.join(home, 'user-data')}`], { cwd: root, env, stdio: ['ignore', 'pipe', 'pipe'] });
let log = '';
child.stdout.on('data', (d) => (log += d));
child.stderr.on('data', (d) => (log += d));
const timer = setTimeout(() => {
  child.kill();
}, 40000);

child.on('exit', (code) => {
  clearTimeout(timer);
  const scriptLine = log.split('\n').find((l) => l.startsWith('SCRIPT '));
  let ok = code === 0 && scriptLine && fs.existsSync(shot);
  let result = null;
  if (scriptLine) {
    try {
      result = JSON.parse(scriptLine.slice(7));
      if (result.approvalTitle !== 'Allow Bash?') ok = false;
      if (!result.stepTexts || !result.stepTexts.includes('run echo')) ok = false;
      if (!result.detail || !result.detail.includes('$ echo hi') || !result.detail.includes('hi')) ok = false;
      if (result.questionText !== 'Which direction?') ok = false;
      if (result.faqRows !== 3) ok = false;
      if (result.providerName !== 'TestProvider') ok = false;
      if (!(result.costs > 0)) ok = false;
      if (result.title !== 'Demo — Backroom') ok = false;
    } catch {
      ok = false;
    }
  }
  if (!ok) {
    console.error(log);
    console.error('SMOKE FAILED');
    process.exit(1);
  }
  console.log('SMOKE OK', JSON.stringify(result));
  console.log('screenshot:', shot);
  try {
    if (!process.env.SMOKE_KEEP) fs.rmSync(home, { recursive: true, force: true });
  } catch {}
  process.exit(0);
});
