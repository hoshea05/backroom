'use strict';
// Providers, key storage, balance, one-shot provider calls, titles, hand-off notes, Auto mode.
// Mirrors Sources/Backroom/Providers.swift, ProviderCall.swift, AutoJudge.swift.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { EDIT_TOOLS, pricingCost, pricingMultiplier } = require('./models');
const { readSaved, readJson, writeJson } = require('./jsonfile');
const sessions = require('./sessions');
const { sharedRepoRisk } = require('./worktree');

function newId() {
  return crypto.randomUUID().toUpperCase();
}

function priceObj(cacheHit = 0, input = 0, output = 0) {
  return { cacheHit, input, output };
}

function deepSeek() {
  return {
    id: newId(),
    name: 'DeepSeek',
    baseURL: 'https://api.deepseek.com/anthropic',
    keychainService: 'deepseek-api-key',
    mainModel: 'deepseek-flash[1m]',
    proModel: 'deepseek-v4-pro',
    fastModel: 'deepseek-flash',
    mainPrice: priceObj(0.04, 2.0, 8.0),
    proPrice: priceObj(0.3, 9.0, 27.0),
    offPeakHalfPrice: true,
  };
}

function ollama() {
  return {
    id: newId(),
    name: 'Ollama (local)',
    baseURL: 'http://localhost:11434',
    keychainService: '',
    mainModel: 'qwen3-coder',
    proModel: 'qwen3-coder',
    fastModel: 'qwen3-coder',
    mainPrice: priceObj(),
    proPrice: priceObj(),
    offPeakHalfPrice: false,
  };
}

function custom() {
  const id = newId();
  return {
    id,
    name: 'Custom',
    baseURL: 'https://',
    keychainService: 'backroom-custom-' + id.slice(0, 8),
    mainModel: '',
    proModel: '',
    fastModel: '',
    mainPrice: priceObj(),
    proPrice: priceObj(),
    offPeakHalfPrice: false,
  };
}

function needsKey(provider) {
  return !!(provider && provider.keychainService);
}

// What `usage` (tokens per model, as Claude Code reports them) costs right now. Also goes into the
// log behind "how long the balance lasts", which is only about DeepSeek's, and into the record of
// every turn. `source` says who it belongs to: { kind, start, project, session }, see turnlog.js.
function charge(provider, usage, source, { usageLog, turnLog } = {}) {
  const now = Date.now();
  const rate = provider.offPeakHalfPrice ? pricingMultiplier(now) : 1;
  const use = Object.keys(usage)
    .sort()
    .map((model) => {
      const count = (k) => Number(usage[model][k]) || 0;
      return {
        model: model.replaceAll('[1m]', ''),
        miss: count('inputTokens'),
        hit: count('cacheReadInputTokens'),
        out: count('outputTokens'),
        cost: pricingCost(priceFor(provider, model), usage[model]) * rate,
      };
    })
    .filter((u) => u.miss + u.hit + u.out > 0);
  const cost = use.reduce((sum, u) => sum + u.cost, 0);
  const deepSeek = String(provider.baseURL || '').includes('api.deepseek.com');
  if (usageLog && deepSeek) usageLog.add(cost);
  if (turnLog) turnLog.add({ ...source, start: Math.min(source.start, now), end: now, provider: provider.name, deepSeek, use });
  return cost;
}

// Passed to `claude --settings`; overrides ~/.claude-ds/settings.json for this run only.
// (On Windows the API key is passed to the child process as ANTHROPIC_API_KEY instead of a
// Keychain helper command, so no apiKeyHelper is written here.)
function settingsJSON(provider) {
  const env = {
    ANTHROPIC_BASE_URL: provider.baseURL,
    ANTHROPIC_MODEL: provider.mainModel,
    ANTHROPIC_DEFAULT_SONNET_MODEL: provider.mainModel,
    ANTHROPIC_DEFAULT_OPUS_MODEL: provider.proModel,
    ANTHROPIC_DEFAULT_HAIKU_MODEL: provider.fastModel,
    CLAUDE_CODE_SUBAGENT_MODEL: provider.fastModel,
  };
  return JSON.stringify({ env });
}

function priceFor(provider, model) {
  const strip = (s) => String(s || '').replace(/\[1m\]/g, '');
  const m = strip(model);
  return provider.proModel && m === strip(provider.proModel) ? provider.proPrice : provider.mainPrice;
}

class ProviderStore {
  constructor(configDir) {
    this.file = path.join(configDir, 'backroom-providers.json');
  }

  load() {
    const saved = readSaved(this.file, []);
    const list = Array.isArray(saved) ? saved.filter((p) => p && typeof p === 'object') : [];
    if (!list.length) return [deepSeek(), ollama()];
    return list.map((p) => ({
      ...p,
      mainPrice: { ...priceObj(), ...(p.mainPrice || {}) },
      proPrice: { ...priceObj(), ...(p.proPrice || {}) },
      offPeakHalfPrice: !!p.offPeakHalfPrice,
    }));
  }

  save(list) {
    writeJson(this.file, list, { indent: 2 });
  }
}

// Keys are kept encrypted by the main process (Electron safeStorage / DPAPI on Windows).
class KeyStore {
  constructor(configDir, cipher) {
    this.file = path.join(configDir, 'backroom-keys.json');
    this.keys = new Map(); // service -> key, as read by open()
    this.cipher = cipher || {
      encrypt: (s) => 'plain:' + Buffer.from(s, 'utf8').toString('base64'),
      decrypt: (s) => {
        if (typeof s === 'string' && s.startsWith('plain:')) return Buffer.from(s.slice(6), 'base64').toString('utf8');
        return null;
      },
    };
  }

  load() {
    return readJson(this.file, {});
  }

  save(d) {
    return writeJson(this.file, d, { indent: 2, mode: 0o600 });
  }

  // Decrypting takes a moment, so it is done once, before the window opens.
  async open(onProblem = () => {}) {
    for (const [service, value] of Object.entries(this.load())) {
      try {
        const key = String((await this.cipher.decrypt(value)) || '').trim();
        if (key) this.keys.set(service, key);
      } catch (err) {
        onProblem(service, err);
      }
    }
    return this;
  }

  readKey(service) {
    return this.keys.get(service) || null;
  }

  hasKey(service) {
    return this.keys.has(service);
  }

  // Returns whether it was saved.
  async saveKey(service, key) {
    const text = String(key || '').trim();
    if (!service || !text) return false;
    try {
      const value = await this.cipher.encrypt(text);
      if (!this.save({ ...this.load(), [service]: value })) return false;
      this.keys.set(service, text);
      return true;
    } catch {
      return false;
    }
  }
}

async function fetchWithTimeout(fetchImpl, url, opts, ms) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), ms);
  try {
    return await fetchImpl(url, { ...opts, signal: ctrl.signal });
  } finally {
    clearTimeout(timer);
  }
}

function withDefaults(deps = {}) {
  return {
    fetchImpl: deps.fetchImpl || globalThis.fetch,
    keyStore: deps.keyStore || null,
  };
}

async function fetchBalance(provider, deps = {}) {
  const { fetchImpl, keyStore } = withDefaults(deps);
  if (!provider || !String(provider.baseURL || '').includes('api.deepseek.com') || !needsKey(provider)) return null;
  const key = keyStore ? keyStore.readKey(provider.keychainService) : null;
  if (!key) return null;
  try {
    const res = await fetchWithTimeout(
      fetchImpl,
      'https://api.deepseek.com/user/balance',
      { headers: { Authorization: 'Bearer ' + key } },
      10000
    );
    const o = await res.json();
    const infos = Array.isArray(o && o.balance_infos) ? o.balance_infos : null;
    if (!infos) return null;
    const parts = [];
    let cny = null;
    for (const b of infos) {
      const cur = b && b.currency;
      const total = b && b.total_balance;
      if (typeof cur !== 'string' || typeof total !== 'string') continue;
      const v = Number(total);
      if (!(v > 0)) continue;
      if (cur === 'CNY') cny = (cny || 0) + v;
      const prefix = cur === 'CNY' ? '¥' : cur === 'USD' ? '$' : cur + ' ';
      parts.push(prefix + total);
    }
    return { text: parts.length ? parts.join(' · ') : '0', cny };
  } catch {
    return null;
  }
}

// One short, non-streaming request to the provider's Anthropic-compatible endpoint. `job` is what it is
// for in the record of costs (see turnlog.js).
async function providerCall(provider, keyStore, { job, system, user, maxTokens = 120, timeout = 15 }, deps = {}) {
  const fetchImpl = deps.fetchImpl || globalThis.fetch;
  try {
    const base = String(provider.baseURL || '').replace(/\/+$/, '');
    const url = base + '/v1/messages';
    const key = needsKey(provider) ? (keyStore ? keyStore.readKey(provider.keychainService) || '' : '') : 'local';
    const body = {
      model: provider.fastModel ? provider.fastModel : provider.mainModel,
      max_tokens: maxTokens,
      thinking: { type: 'disabled' },
      system,
      messages: [{ role: 'user', content: user }],
    };
    const start = Date.now();
    const res = await fetchWithTimeout(
      fetchImpl,
      url,
      {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-api-key': key,
          'anthropic-version': '2023-06-01',
        },
        body: JSON.stringify(body),
      },
      timeout * 1000
    );
    if (!res || res.status !== 200) return null;
    const o = await res.json();
    const u = o && o.usage;
    if (u && typeof u === 'object') {
      const count = (k) => Number(u[k]) || 0;
      const use = {
        inputTokens: count('input_tokens') + count('cache_creation_input_tokens'),
        cacheReadInputTokens: count('cache_read_input_tokens'),
        outputTokens: count('output_tokens'),
      };
      charge(provider, { [body.model]: use }, { kind: job, start }, deps);
    }
    const content = Array.isArray(o && o.content) ? o.content : null;
    if (!content) return null;
    const text = content
      .map((c) => (c && typeof c.text === 'string' ? c.text : ''))
      .join('')
      .trim();
    return text || null;
  } catch {
    return null;
  }
}

async function makeHandOff(file, provider, keyStore, deps = {}) {
  const first = sessions.excerpt(file, 1500);
  const last = sessions.tail(file);
  if (!last) return null;
  const system = `You write a hand-off note so a new coding session can continue this conversation without its history.
Use the same language as the user's messages. At most 180 words, plain bullet points:
goal; decisions and owner preferences; what is done (with file names); what is next or still open.
No greetings, no commentary.`;
  return providerCall(
    provider,
    keyStore,
    { job: 'handOff', system, user: `Start of the conversation:\n${first}\n\nLatest part:\n${last}`, maxTokens: 700, timeout: 60 },
    deps
  );
}

async function makeTitle(file, provider, keyStore, deps = {}) {
  const excerpt = sessions.excerpt(file);
  if (!excerpt) return null;
  const system = `Write a short title for this conversation, in the same language as the user's messages.
Chinese: at most 12 characters. Other languages: at most 6 words. Name the topic or task,
not the people. No quotes, no trailing punctuation, no emoji. Reply with the title only.`;
  let t = await providerCall(provider, keyStore, { job: 'title', system, user: excerpt, maxTokens: 40 }, deps);
  if (!t) return null;
  t = t.split(/\r?\n/)[0] || t;
  const trimChars = ' "\'“”‘’「」《》。.:：#*';
  while (t.length && trimChars.includes(t[0])) t = t.slice(1);
  while (t.length && trimChars.includes(t[t.length - 1])) t = t.slice(0, -1);
  if (!t) return null;
  return [...t].slice(0, 40).join('');
}

// Backroom's Auto mode: ask the provider's fast model whether a tool request is low-risk.
const READ_ONLY_TOOLS = new Set([
  'Read', 'Glob', 'Grep', 'LS', 'TodoWrite', 'TaskCreate', 'TaskUpdate', 'TaskList', 'ToolSearch', 'Skill', 'Agent', 'Task',
]);

function realOrResolved(p) {
  const abs = path.resolve(p);
  let cur = abs;
  const tail = [];
  for (let i = 0; i < 64; i++) {
    try {
      const real = fs.realpathSync.native(cur);
      return tail.length ? path.join(real, ...tail.reverse()) : real;
    } catch {
      const parent = path.dirname(cur);
      if (parent === cur) return abs;
      tail.push(path.basename(cur));
      cur = parent;
    }
  }
  return abs;
}

function insideProject(file, project, home) {
  if (!file || !project) return false;
  const norm = (x) => String(x || '').replace(/\\/g, '/').replace(/\/+$/, '');
  let f = norm(realOrResolved(file));
  let p = norm(realOrResolved(project));
  let h = norm(realOrResolved(home));
  if (process.platform === 'win32') {
    f = f.toLowerCase();
    p = p.toLowerCase();
    h = h.toLowerCase();
  }
  if (p === h) return false;
  return f.startsWith(p + '/');
}

function samePath(a, b) {
  const x = path.resolve(a);
  const y = path.resolve(b);
  return process.platform === 'win32' ? x.toLowerCase() === y.toLowerCase() : x === y;
}

// `task`: the conversation works in a task's worktree (see taskstore.js).
// `allowedFile`: the one file the project's chat may write; changes are for tasks.
async function autoJudge({ tool, input, project, provider, home, keyStore, task = null, allowedFile = null }, deps = {}) {
  if (READ_ONLY_TOOLS.has(tool)) return { allow: true, reason: 'read-only' };
  if (EDIT_TOOLS.has(tool)) {
    const f = (input && (input.file_path || input.notebook_path)) || '';
    if (allowedFile) {
      return f && samePath(f, allowedFile)
        ? { allow: true, reason: "the project's setup" }
        : { allow: false, reason: 'changes to files belong in a task' };
    }
    return insideProject(f, project, home)
      ? { allow: true, reason: 'edit inside the project' }
      : { allow: false, reason: 'edits a file outside the project' };
  }
  if (tool === 'ExitPlanMode') return { allow: false, reason: 'plan needs your approval' };
  const risk = task && input && typeof input.command === 'string' ? sharedRepoRisk(input.command) : null;
  if (risk) return { allow: false, reason: risk };
  return askJudge({ tool, input, project, provider, keyStore, task }, deps);
}

// How much thought a request needs. Costs a tiny call; without a clear answer it is "low".
async function judgeDepth(text, provider, keyStore, deps = {}) {
  if ([...text].length < 6 || text.startsWith('/')) return 'low';
  const system = `You rate one message an owner sends to a coding agent. Reply with one word only.
high = hard to get right: a bug with an unclear cause, a design with real trade-offs, concurrency, security, data
migration, or a change across many files. low = everything else: questions, small or ordinary changes, running something.`;
  const answer = await providerCall(provider, keyStore, { job: 'depth', system, user: text.slice(0, 4000), maxTokens: 5, timeout: 8 }, deps);
  return answer && answer.toLowerCase().startsWith('high') ? 'high' : 'low';
}

async function askJudge({ tool, input, project, provider, keyStore, task }, deps) {
  const fail = { allow: false, reason: 'safety check unavailable' };
  let action = '{}';
  try {
    action = JSON.stringify(input || {});
  } catch {
    action = '{}';
  }
  const where = process.platform === 'win32' ? "owner's Windows PC" : "owner's Mac";
  // A task's agent works beside the owner's checkout and other tasks, in one repository.
  const taskRule = task
    ? `

The project folder is a git worktree for one task, on branch ${task.branch}. Also ASK for any command that
writes to, deletes in, or runs git changes in the owner's checkout ${task.repo}, or that switches to,
changes or merges into another branch. Reading there is allowed.
`
    : '';
  const system = `You are a strict safety gate for a coding agent on the ${where}. Project folder: ${project}
ALLOW only clearly low-risk, reversible, local actions: reading or listing files; builds, tests,
linters and formatters; git status/diff/log/add/commit/branch/checkout/stash; running the project's
own local scripts that do not upload; creating or editing files inside the project folder.
ASK for anything else, including: git push or any remote change; network uploads or sending data out
(curl/wget POST, scp, rsync to remote); deleting or moving files outside the project or recursively
with wildcards; sudo; installing global packages; touching keychains, ~/.ssh, credentials, tokens or
.env files; App Store / TestFlight / release scripts; changing system settings; killing processes
that are not the agent's own; anything you are unsure about.${taskRule}
Reply with JSON only: {"decision":"allow"|"ask","reason":"<max 12 words>"}`;
  const text = await providerCall(
    provider,
    keyStore,
    { job: 'check', system, user: `Tool: ${tool}\nInput: ${action}` },
    deps
  );
  if (!text) return fail;
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start < 0 || end < start) return fail;
  try {
    const j = JSON.parse(text.slice(start, end + 1));
    if (typeof j.decision !== 'string') return fail;
    return { allow: j.decision === 'allow', reason: typeof j.reason === 'string' ? j.reason : '' };
  } catch {
    return fail;
  }
}

module.exports = {
  deepSeek,
  ollama,
  custom,
  needsKey,
  settingsJSON,
  priceFor,
  charge,
  ProviderStore,
  KeyStore,
  fetchBalance,
  providerCall,
  makeHandOff,
  makeTitle,
  autoJudge,
  judgeDepth,
  insideProject,
};
