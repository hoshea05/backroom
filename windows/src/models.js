'use strict';
// Effort levels, permission modes, pricing, auto-compact, AskUserQuestion, list continuation,
// slash commands. Mirrors Sources/Backroom/Models.swift, AutoCompact.swift, Composer.swift.

const REPORTING = `WORKING STYLE (set by the owner in the Backroom app):
- Keep the owner posted while you work: after each meaningful step write ONE short line of plain text,
  e.g. "Step 2/4 done: ETA math in UsageLog.swift. Next: info panel." No long prose between steps.
- If the plan changes, you take a detour, or something unexpected happens, say so in one line before continuing.`;

const COMMON = REPORTING + "\n" + `REVIEW MODE (set by the owner in the Backroom app). For any task that changes files:
- First read the project's CLAUDE.md, CLAUDE.local.md and the docs they point to. Follow documented scripts step by step.
- Run the project's own build/test command after changes and report the real output.
- Before git push, app uploads or any other outward action, stop and ask the owner.
- Reviewer subagents get the plan or diff plus the relevant rules, review independently, and report only concrete problems.
- Finish with a short table: each review finding, verdict (fixed / rejected with reason).
Run every step of this mode for ANY task that writes or edits files, however small it looks.
Skip the steps only for pure questions, or when the owner's message says "quick".
Use the Agent/Task tool for subagents. Subagents default to the fast model; pass model "opus" (pro) ONLY where a step explicitly says pro.`;

const EFFORTS = {
  quick: {
    raw: 'quick',
    label: 'Quick',
    help: 'Just do it, with a one-line progress note after each step. Low thinking. Questions, one-line fixes, running a script.',
    thinking: 'low',
    protocolText: REPORTING,
  },
  standard: {
    raw: 'standard',
    label: 'Standard',
    help: 'Asks a direction card when the task is unclear; short plan, build; one fast reviewer when the diff is over ~20 lines. Progress notes as it goes. Everyday changes.',
    thinking: 'medium',
    protocolText:
      COMMON +
      `

Mode STANDARD:
0. Direction: restate the task in 1-2 lines. If the request is unclear, or there is more than one reasonable approach,
   ask with the AskUserQuestion tool (2-4 concrete options, recommended first, each with its trade-off) and wait.
   Otherwise start right away.
1. Write a short plan yourself (3-6 lines), then implement. Run tests.
2. Check the size of your change (git diff --stat, or count the lines you wrote).
   Over ~20 changed lines: one reviewer subagent (default fast model — do NOT pass opus) reviews the diff against the request and project rules.
   20 lines or fewer: skip the subagent; re-read your own diff once against the request.
3. Fix real issues once.
`,
  },
  thorough: {
    raw: 'thorough',
    label: 'Thorough',
    help: 'Always asks a direction card first; plan + 2 fast critics, you approve it; build and test; 2 fast reviewers; one pro verdict; 1 fix round. Features, hard bugs, data, releases.',
    thinking: 'high',
    protocolText:
      COMMON +
      `

Mode THOROUGH:
0. Direction: restate the task in 1-2 lines, then ALWAYS ask with the AskUserQuestion tool: 2-4 concrete approaches
   (recommended first, each with its trade-off). Wait for the answer before planning.
1. Plan: write the plan yourself from the requirements and docs; 2 subagents (default fast model) critique it in parallel; revise it.
2. Show the final plan to the owner (use ExitPlanMode if available, else ask) and WAIT for approval before changing any file. If the owner redirects, re-plan.
3. Implement. Run tests.
4. Code review: 2 subagents in parallel (default fast model), focused on (a) correctness and edge cases, (b) project rules, docs, security and data safety.
5. Verdict: one subagent with model "opus" (pro) weighs the findings and decides what must be fixed. This is the only pro call.
6. Fix and re-test. At most 1 fix round.
`,
  },
};

const EFFORT_ORDER = ['quick', 'standard', 'thorough'];

function getEffort(raw) {
  return EFFORTS[raw] || EFFORTS.standard;
}

function effortWorker(effort, provider) {
  return provider.mainModel || '';
}

const PERMISSION_MODES = {
  auto: { raw: 'backroom-auto', cliMode: 'default', label: 'Auto', help: 'Runs what it judges lower-risk, asks for the rest' },
  manual: { raw: 'default', cliMode: 'default', label: 'Manual', help: 'Asks before edits and most commands' },
  acceptEdits: { raw: 'acceptEdits', cliMode: 'acceptEdits', label: 'Accept edits', help: 'Edits project files without asking' },
  plan: { raw: 'plan', cliMode: 'plan', label: 'Plan', help: 'Explores and presents a plan before editing' },
  bypass: { raw: 'bypassPermissions', cliMode: 'bypassPermissions', label: 'Bypass permissions', help: 'Runs everything without asking' },
};

const PERMISSION_ORDER = ['auto', 'manual', 'acceptEdits', 'plan', 'bypass'];

function getPermissionMode(raw) {
  for (const k of PERMISSION_ORDER) if (PERMISSION_MODES[k].raw === raw) return PERMISSION_MODES[k];
  return PERMISSION_MODES.auto;
}

function modeByKey(key) {
  return PERMISSION_MODES[key] || PERMISSION_MODES.auto;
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

const SLASH_HIDDEN = new Set([
  'config', 'color', 'agents', 'mcp', 'heapdump', 'doctor', 'output-style', 'fast', 'focus',
  'auto-mode-setup', '__remote-workflow', 'workflow-launch-exec', 'model', 'effort', 'rename',
  'autocompact', 'reload-plugins', 'reload-skills', 'usage', 'loop',
]);

const SLASH_DESCRIPTIONS = {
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
  const all = [...(known || ['compact', 'clear', 'context', 'init']), 'clear'].filter((c) => !SLASH_HIDDEN.has(c));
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
  REPORTING,
  COMMON,
  EFFORTS,
  EFFORT_ORDER,
  getEffort,
  effortWorker,
  PERMISSION_MODES,
  PERMISSION_ORDER,
  getPermissionMode,
  modeByKey,
  pricingMultiplier,
  pricingNextChange,
  pricingCost,
  AUTO_COMPACT_CHOICES,
  autoCompactAutoLimit,
  autoCompactLimit,
  parseAskQuestions,
  updatedAskInput,
  nextListLine,
  SLASH_HIDDEN,
  SLASH_DESCRIPTIONS,
  slashSuggestions,
  EDIT_TOOLS,
};
