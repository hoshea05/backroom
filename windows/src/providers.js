'use strict';
// Providers, key storage, balance, one-shot provider calls, titles, hand-off notes, Auto mode.
// Mirrors Sources/Backroom/Providers.swift, ProviderCall.swift, AutoJudge.swift.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { pricingCost } = require('./models');
const sessions = require('./sessions');

const EDIT_TOOLS = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit']);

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
    try {
      const list = JSON.parse(fs.readFileSync(this.file, 'utf8'));
      if (Array.isArray(list) && list.length > 0) {
        return list.map((p) => ({
          ...p,
          mainPrice: { ...priceObj(), ...(p.mainPrice || {}) },
          proPrice: { ...priceObj(), ...(p.proPrice || {}) },
          offPeakHalfPrice: !!p.offPeakHalfPrice,
        }));
      }
    } catch {
      // fall through to defaults
    }
    return [deepSeek(), ollama()];
  }

  save(list) {
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      fs.writeFileSync(this.file, JSON.stringify(list, null, 2));
    } catch {
      // ignore
    }
  }
}

// Keys are kept encrypted by the main process (Electron safeStorage / DPAPI on Windows).
class KeyStore {
  constructor(configDir, cipher) {
    this.file = path.join(configDir, 'backroom-keys.json');
    this.cipher = cipher || {
      encrypt: (s) => 'plain:' + Buffer.from(s, 'utf8').toString('base64'),
      decrypt: (s) => {
        if (typeof s === 'string' && s.startsWith('plain:')) return Buffer.from(s.slice(6), 'base64').toString('utf8');
        return null;
      },
    };
  }

  load() {
    try {
      const d = JSON.parse(fs.readFileSync(this.file, 'utf8'));
      return d && typeof d === 'object' ? d : {};
    } catch {
      return {};
    }
  }

  save(d) {
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      fs.writeFileSync(this.file, JSON.stringify(d, null, 2), { mode: 0o600 });
    } catch {
      // ignore
    }
  }

  readKey(service) {
    const d = this.load();
    if (!Object.prototype.hasOwnProperty.call(d, service)) return null;
    let s = null;
    try {
      s = this.cipher.decrypt(d[service]);
    } catch {
      return null;
    }
    const t = typeof s === 'string' ? s.trim() : '';
    return t ? t : null;
  }

  hasKey(service) {
    return !!this.readKey(service);
  }

  saveKey(service, key) {
    if (!service || !key) return false;
    try {
      const d = this.load();
      d[service] = this.cipher.encrypt(key);
      this.save(d);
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

// One short, non-streaming request to the provider's Anthropic-compatible endpoint.
async function providerCall(provider, keyStore, { system, user, maxTokens = 120, timeout = 15 }, deps = {}) {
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
    { system, user: `Start of the conversation:\n${first}\n\nLatest part:\n${last}`, maxTokens: 700, timeout: 60 },
    deps
  );
}

async function makeTitle(file, provider, keyStore, deps = {}) {
  const excerpt = sessions.excerpt(file);
  if (!excerpt) return null;
  const system = `Write a short title for this conversation, in the same language as the user's messages.
Chinese: at most 12 characters. Other languages: at most 6 words. Name the topic or task,
not the people. No quotes, no trailing punctuation, no emoji. Reply with the title only.`;
  let t = await providerCall(provider, keyStore, { system, user: excerpt, maxTokens: 40 }, deps);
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

async function autoJudge({ tool, input, project, provider, home, keyStore }, deps = {}) {
  if (READ_ONLY_TOOLS.has(tool)) return { allow: true, reason: 'read-only' };
  if (EDIT_TOOLS.has(tool)) {
    const f = (input && (input.file_path || input.notebook_path)) || '';
    return insideProject(f, project, home)
      ? { allow: true, reason: 'edit inside the project' }
      : { allow: false, reason: 'edits a file outside the project' };
  }
  if (tool === 'ExitPlanMode') return { allow: false, reason: 'plan needs your approval' };
  return askJudge({ tool, input, project, provider, keyStore }, deps);
}

async function askJudge({ tool, input, project, provider, keyStore }, deps) {
  const fail = { allow: false, reason: 'safety check unavailable' };
  let action = '{}';
  try {
    action = JSON.stringify(input || {});
  } catch {
    action = '{}';
  }
  const where = process.platform === 'win32' ? "owner's Windows PC" : "owner's Mac";
  const system = `You are a strict safety gate for a coding agent on the ${where}. Project folder: ${project}
ALLOW only clearly low-risk, reversible, local actions: reading or listing files; builds, tests,
linters and formatters; git status/diff/log/add/commit/branch/checkout/stash; running the project's
own local scripts that do not upload; creating or editing files inside the project folder.
ASK for anything else, including: git push or any remote change; network uploads or sending data out
(curl/wget POST, scp, rsync to remote); deleting or moving files outside the project or recursively
with wildcards; sudo; installing global packages; touching keychains, ~/.ssh, credentials, tokens or
.env files; App Store / TestFlight / release scripts; changing system settings; killing processes
that are not the agent's own; anything you are unsure about.
Reply with JSON only: {"decision":"allow"|"ask","reason":"<max 12 words>"}`;
  const text = await providerCall(
    provider,
    keyStore,
    { system, user: `Tool: ${tool}\nInput: ${action}` },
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
  ProviderStore,
  KeyStore,
  fetchBalance,
  providerCall,
  makeHandOff,
  makeTitle,
  autoJudge,
  insideProject,
  EDIT_TOOLS,
  pricingCost,
};
