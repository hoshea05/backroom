'use strict';
// Providers, key storage, balance, one-shot provider calls, titles, hand-off notes, Auto mode.
// Mirrors Providers.swift and ProviderCall.swift; the rules of Auto mode are in autojudge.js.

const path = require('path');
const crypto = require('crypto');
const { USUAL, pricingCost, pricingMultiplier } = require('./models');
const { readSaved, readJson, writeJson } = require('./jsonfile');
const sessions = require('./sessions');
const { autoJudge: judge } = require('./autojudge');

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
// record of every turn, from which outlook.js tells how long the balance lasts. `source` says who it
// belongs to: { kind, start, project, session, worked }, see turnlog.js.
function charge(provider, usage, source, { turnLog } = {}) {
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

// Whether a request needs the most thought there is. Costs a tiny call; without a clear answer it
// gets the usual depth.
async function judgeDepth(text, provider, keyStore, deps = {}) {
  if ([...text].length < 6 || text.startsWith('/')) return USUAL;
  const system = `You rate one message an owner sends to a coding agent. Reply with one word only.
high = hard to get right: a bug with an unclear cause, a design with real trade-offs, concurrency, security, data
migration, or a change across many files. low = everything else: questions, small or ordinary changes, running something.`;
  const answer = await providerCall(provider, keyStore, { job: 'depth', system, user: text.slice(0, 4000), maxTokens: 5, timeout: 8 }, deps);
  return answer && answer.toLowerCase().startsWith('high') ? 'max' : USUAL;
}

const autoJudge = (ask, deps) => judge(ask, providerCall, deps);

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
};
