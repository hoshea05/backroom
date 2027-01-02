'use strict';
// Effort levels, permission modes, pricing, auto-compact, AskUserQuestion, list continuation,
// slash commands. Mirrors Sources/Backroom/Models.swift, AutoCompact.swift, Composer.swift.

const { planRules } = require('./blocks');
const { switchingRules } = require('./modelchoice');

// How deep the model thinks. DeepSeek knows these three; it takes "medium" for "high".
const THINKING = ['low', 'high', 'max'];
// What work gets unless it is judged hard, which gets "max". High is only for who picks it: in a small
// test (2027-01-01) it cost more than Low and solved no more.
const USUAL = 'low';

function asThinking(v) {
  return THINKING.includes(v) ? v : null;
}

// When Claude hands back to the owner. How deep it thinks is a separate choice, automatic by default.
const EFFORTS = {
  natural: {
    raw: 'natural',
    label: 'When it matters',
    help: 'Just works, and asks only about real choices or when it is not sure. After each stretch it checks itself, and stops when something is wrong.',
  },
  steps: {
    raw: 'steps',
    label: 'After every part',
    help: 'Shows a plan for larger work, and waits for you before every part.',
  },
};
const EFFORT_ORDER = ['natural', 'steps'];

// Versions before 0.5.0 saved Quick, Standard or Thorough. null = unknown.
function asEffort(raw) {
  if (EFFORT_ORDER.includes(raw)) return raw;
  if (raw === 'quick' || raw === 'standard') return 'natural';
  return raw === 'thorough' ? 'steps' : null;
}

function getEffort(raw) {
  return EFFORTS[asEffort(raw) || 'natural'];
}

// How long one stretch of work may get before Claude has to hand back.
class WorkLimit {
  constructor({ minutes = 8, lines = 400, quietMinutes = 30, agents = 1, wrapUp } = {}) {
    this.minutes = minutes;
    this.lines = lines;
    // How long it may read, build or test without changing a file: there is nothing to check yet.
    this.quietMinutes = quietMinutes;
    // Sub-agents it may start; each one reads the files again and costs accordingly.
    this.agents = agents;
    // What Claude is told shortly before the limit.
    this.wrapUp =
      wrapUp ||
      'Time for a stop, set by Backroom. Finish the step you are in, leave the code in a working state, and end your turn with at most 4 lines: what you did, what is left, what you are unsure about. Do not start anything new.';
  }

  time(lines) {
    return lines === 0 ? Math.max(this.minutes, this.quietMinutes) : this.minutes;
  }

  // Time or lines used, as a share of what is allowed.
  used(seconds, lines) {
    return Math.max(seconds / (this.time(lines) * 60), lines / this.lines);
  }

  reason(seconds, lines) {
    return seconds >= this.time(lines) * 60 ? `it took longer than ${this.time(lines)} minutes` : `it changed more than ${this.lines} lines`;
  }
}

// Appended to Claude Code's system prompt. Subagents default to the fast model. With `provider`
// (only when the owner chose Pro) the agent also learns how to move between the two models.
function protocolText(effort, { inTask = false, limit = new WorkLimit(), provider = null, tier = 'main' } = {}) {
  const natural = getEffort(effort).raw === 'natural';
  const asking = natural
    ? `HOW YOU WORK (set by the owner in the Backroom app). Be like a capable colleague:
- Do the obvious thing without asking, and never ask for permission to go on. Small decisions are yours: take the usual
  choice and mention it in half a line.
- Ask when the answer changes the result and you cannot find it yourself: approaches with really different outcomes, an
  unclear goal, or something very complex or hard to take back. Ask once, with the AskUserQuestion tool: 2-4 concrete
  options, recommended first, each with its trade-off.
- Do not run in the wrong direction for long. After about ${limit.minutes} minutes of changing files, or ${limit.lines} changed lines, Backroom asks you
  to stop and check yourself. If you notice earlier that something does not fit, stop and say so.`
    : `HOW YOU WORK (set by the owner in the Backroom app). The owner wants to see every part before the next one:
- Work in small parts of at most ${limit.minutes} minutes and ${limit.lines} changed lines. After a part, stop and hand back.
- If the request is unclear, or there is more than one reasonable approach, ask with the AskUserQuestion tool
  (2-4 concrete options, recommended first, each with its trade-off) before you change anything.`;
  const common =
    asking +
    `
- After each meaningful step write ONE short line of plain text about what you did and what is next. If you take a
  detour or something unexpected happens, say so before you go on.
- State only what you checked: name the file and line, or the command and its real output. If you are not sure, say so.
  Never guess names, versions, options or results.
- Before the first change read the project's CLAUDE.md, CLAUDE.local.md and the docs they point to. Follow documented
  scripts step by step.
- Before git push, app uploads or any other outward action, stop and ask the owner, unless the owner's
  own global CLAUDE.md allows that exact action without asking.
- Start at most ${limit.agents} subagent${limit.agents === 1 ? '' : 's'} (Agent/Task tool) per part; Backroom stops any more. Subagents are expensive, so do
  reading and searching yourself. They default to the fast model. The owner asks you to start one with effort "high" for a
  single hard question, such as a bug whose cause is unclear. Reviewer subagents get the diff and the relevant rules
  and report only concrete problems, each with file and line.`;
  const switching = provider ? switchingRules(provider, tier) : '';
  const full = switching ? common + '\n\n' + switching : common;
  if (inTask) return full + '\n\n' + planRules(!natural);
  return natural
    ? full
    : full +
        `

- For work that needs more than one part, first list the parts and wait for the owner's go. Then do one part at a time.
  After each part run the project's build or test command and report the real output.`;
}

const PERMISSION_MODES = {
  auto: { raw: 'backroom-auto', cliMode: 'default', label: 'Auto', help: 'Runs what it judges lower-risk, asks for the rest' },
  plan: { raw: 'plan', cliMode: 'plan', label: 'Plan', help: 'Explores and presents a plan before editing' },
  bypass: { raw: 'bypassPermissions', cliMode: 'bypassPermissions', label: 'Bypass permissions', help: 'Runs everything without asking' },
};

const PERMISSION_ORDER = ['auto', 'plan', 'bypass'];

function getPermissionMode(raw) {
  for (const k of PERMISSION_ORDER) if (PERMISSION_MODES[k].raw === raw) return PERMISSION_MODES[k];
  return PERMISSION_MODES.auto;
}

// DeepSeek peak = Mon-Fri 01-04 and 06-10 UTC; off-peak is half price.
function pricingMultiplier(ms = Date.now()) {
  const d = new Date(ms);
  const wd = d.getUTCDay(); // 0 = Sunday
  const h = d.getUTCHours();
  const weekday = wd >= 1 && wd <= 5;
  const peak = weekday && ((h >= 1 && h < 4) || (h >= 6 && h < 10));
  return peak ? 1.0 : 0.5;
}

function pricingNextChange(ms = Date.now()) {
  const now = pricingMultiplier(ms);
  let t = Math.floor(ms / 3600000) * 3600000;
  for (let i = 0; i < 24 * 7; i++) {
    t += 3600000;
    if (pricingMultiplier(t) !== now) return t;
  }
  return null;
}

function pricingCost(price, usage) {
  const input = Number(usage.inputTokens) || 0;
  const cached = Number(usage.cacheReadInputTokens) || 0;
  const output = Number(usage.outputTokens) || 0;
  const p = price || { cacheHit: 0, input: 0, output: 0 };
  return (input * (p.input || 0) + cached * (p.cacheHit || 0) + output * (p.output || 0)) / 1000000;
}

const AUTO_COMPACT_CHOICES = [
  ['auto', 'Auto'],
  ['off', 'Off'],
  ['250000', '250K'],
  ['400000', '400K'],
  ['600000', '600K'],
  ['800000', '800K'],
];

function autoCompactAutoLimit(window, stepsPerTurn, price) {
  const s = 25000.0;
  const o = 10000.0;
  const n = Math.max(Number(stepsPerTurn) || 0, 3);
  const cached = Math.max(Number(price && price.cacheHit) || 0, 0.0001);
  const outputPrice = Number(price && price.output) || 0;
  const breakEven = (n * s * cached + o * outputPrice) / ((n - 1) * cached);
  const upper = Math.min(400000.0, (window > 0 ? window : 1000000) * 0.6);
  return Math.floor(Math.min(Math.max(breakEven, 250000), upper));
}

function autoCompactLimit(setting, window, stepsPerTurn, price) {
  if (setting === 'off') return null;
  if (setting === 'auto' || setting == null || setting === '') return autoCompactAutoLimit(window, stepsPerTurn, price);
  const n = parseInt(setting, 10);
  return Number.isFinite(n) ? n : autoCompactAutoLimit(window, stepsPerTurn, price);
}

function parseAskQuestions(input) {
  if (!input || typeof input !== 'object' || !Array.isArray(input.questions)) return [];
  const out = [];
  input.questions.forEach((q, i) => {
    if (!q || typeof q !== 'object' || typeof q.question !== 'string') return;
    const options = [];
    (Array.isArray(q.options) ? q.options : []).forEach((o, j) => {
      if (!o || typeof o.label !== 'string') return;
      options.push({ id: j, label: o.label, detail: typeof o.description === 'string' ? o.description : '' });
    });
    out.push({
      id: i,
      text: q.question,
      header: typeof q.header === 'string' ? q.header : '',
      multiSelect: !!q.multiSelect,
      options,
    });
  });
  return out;
}

function updatedAskInput(input, answers) {
  return { ...(input && typeof input === 'object' ? input : {}), answers };
}

// Markdown list continuation for Shift/Option+Return.
const ORDERED_RE = /^([ \t]*)(\d+)([.)])([ \t]+)(.*)$/;
const TASK_RE = /^([ \t]*)([-*+])([ \t]+)\[([ xX])\]([ \t]+)(.*)$/;
const BULLET_RE = /^([ \t]*)([-*+])([ \t]+)(.*)$/;

function nextListLine(text, selStart, selEnd = selStart) {
  if (selStart !== selEnd || selStart < 0 || selStart > text.length) return null;
  const head = text.slice(0, selStart);
  const nl = head.lastIndexOf('\n');
  const start = nl < 0 ? 0 : nl + 1;
  const line = head.slice(start);
  const whole = { start, end: selStart };

  let m = ORDERED_RE.exec(line);
  if (m) {
    const indent = m[1], num = m[2], delim = m[3], space = m[4], body = m[5];
    if (body.trim() === '') return { ...whole, insert: '' };
    const n = (parseInt(num, 10) || 1) + 1;
    return { start: selStart, end: selStart, insert: `\n${indent}${n}${delim}${space}` };
  }
  m = TASK_RE.exec(line);
  if (m) {
    const indent = m[1], mark = m[2], space = m[3], body = m[6];
    if (body.trim() === '') return { ...whole, insert: '' };
    return { start: selStart, end: selStart, insert: `\n${indent}${mark}${space}[ ]${space}` };
  }
  m = BULLET_RE.exec(line);
  if (m) {
    const indent = m[1], mark = m[2], space = m[3], body = m[4];
    if (body.trim() === '') return { ...whole, insert: '' };
    return { start: selStart, end: selStart, insert: `\n${indent}${mark}${space}` };
  }
  return null;
}

const TEXT_ZOOM_STEPS = [0.8, 0.9, 1.0, 1.1, 1.2, 1.35, 1.5];

const SLASH_HIDDEN = new Set([
  'config', 'color', 'agents', 'mcp', 'heapdump', 'doctor', 'output-style', 'fast', 'focus',
  'auto-mode-setup', '__remote-workflow', 'workflow-launch-exec', 'model', 'effort', 'rename',
  'autocompact', 'reload-plugins', 'reload-skills', 'usage', 'loop',
]);

const SLASH_DESCRIPTIONS = {
  btw: 'Ask in the side chat, next to the conversation',
  compact: 'Summarize the conversation to free context',
  clear: 'Start a new task',
  context: 'Show what fills the context',
  init: 'Create a CLAUDE.md for this project',
  'code-review': 'Review the current changes',
  'security-review': 'Security review of pending changes',
  simplify: 'Clean up the changed code',
  roundtable: 'Expert panel discussion',
  pm: 'Project manager check',
};

function slashSuggestions(known, draft) {
  if (typeof draft !== 'string' || !draft.startsWith('/') || draft.includes(' ') || draft.includes('\n')) return [];
  const q = draft.slice(1).toLowerCase();
  const all = [...(known || ['compact', 'clear', 'context', 'init']), 'clear', 'btw'].filter((c) => !SLASH_HIDDEN.has(c));
  const seen = new Set();
  const out = [];
  for (const c of all) {
    if (seen.has(c)) continue;
    seen.add(c);
    const lc = c.toLowerCase();
    if (q === '' || lc.startsWith(q) || lc.includes(q)) out.push(c);
    if (out.length >= 8) break;
  }
  return out;
}

const EDIT_TOOLS = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit']);

module.exports = {
  THINKING,
  USUAL,
  asThinking,
  WorkLimit,
  protocolText,
  asEffort,
  EFFORTS,
  EFFORT_ORDER,
  getEffort,
  PERMISSION_MODES,
  PERMISSION_ORDER,
  getPermissionMode,
  pricingMultiplier,
  pricingNextChange,
  pricingCost,
  AUTO_COMPACT_CHOICES,
  autoCompactAutoLimit,
  autoCompactLimit,
  parseAskQuestions,
  updatedAskInput,
  nextListLine,
  TEXT_ZOOM_STEPS,
  SLASH_HIDDEN,
  SLASH_DESCRIPTIONS,
  slashSuggestions,
  EDIT_TOOLS,
};
