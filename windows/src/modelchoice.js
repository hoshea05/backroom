'use strict';
// Which model of the provider a conversation runs on: the main one for ordinary work, or Pro where
// the owner chose it. Mirrors ModelTier, ModelSwitch and ModelChoice in Models.swift.

const plainName = (model) => String(model || '').replaceAll('[1m]', '');
const mainName = (provider) => plainName(provider.mainModel);
const proName = (provider) => plainName(provider.proModel);

// Pro can be used only on DeepSeek, and only when a Pro model is set that differs from the main one.
function canUsePro(provider) {
  return !!provider && String(provider.baseURL || '').includes('api.deepseek.com') && !!provider.proModel && proName(provider) !== mainName(provider);
}

// How much dearer Pro is per token, from the prices set for the provider, e.g. "3–8×". null when it
// cannot be used or is not dearer.
function proCostRange(provider) {
  if (!canUsePro(provider)) return null;
  const { mainPrice, proPrice } = provider;
  const ratios = ['cacheHit', 'input', 'output'].filter((k) => mainPrice[k] > 0 && proPrice[k] > 0).map((k) => proPrice[k] / mainPrice[k]);
  if (!ratios.length || Math.max(...ratios) <= 1.05) return null;
  const [low, high] = [Math.min(...ratios), Math.max(...ratios)].map((r) => Math.max(1, Math.round(r)));
  return low === high ? `${low}×` : `${low}–${high}×`;
}

// MARK: Switching

// Where the owner chose Pro, an agent asks for the other model by ending its message with a mark on
// a line of its own. Backroom hides the mark and goes on with the same conversation on that model.
const OPEN = '<backroom-model>';
const mark = (tier) => `${OPEN}${tier}</backroom-model>`;
const MARK = /<backroom-model>\s*(main|pro)\s*<\/backroom-model>/gi;

// The model a message asks for (its last complete mark), or null.
function requestIn(text) {
  const last = [...String(text || '').matchAll(MARK)].pop();
  return last ? last[1].toLowerCase() : null;
}

// Text as shown in the chat: without complete marks, an unfinished one, and the first characters of
// one that is still being written.
function withoutMarks(text) {
  let s = String(text || '').replace(MARK, '').replace(/<backroom-model>[\s\S]*$/i, '');
  for (let k = Math.min(OPEN.length - 1, s.length); k >= 2; k -= 1) {
    if (!OPEN.startsWith(s.slice(-k).toLowerCase())) continue;
    s = s.slice(0, -k);
    break;
  }
  return s.trim();
}

// MARK: The owner's choice

// Auto is the main model, also for hard work, which gets more thought instead: DeepSeek's Pro model
// is older than its main one, weaker at most coding and several times dearer (checked 2027-01-01),
// and a switch makes it read everything again. Look at this again when a newer Pro model comes out.
const MODEL_CHOICES = {
  auto: { label: 'Auto', help: 'Uses the main model, and thinks more about hard work.' },
  main: { label: 'Main', help: 'Always starts on the main model.' },
  pro: { label: 'Pro', help: 'Starts on the Pro model when the provider has one.' },
};

// Also reads what Triage writes in a task; null = no known choice.
function asModelChoice(value) {
  const v = String(value || '').trim().toLowerCase();
  if (v === 'opus') return 'pro';
  return Object.hasOwn(MODEL_CHOICES, v) ? v : null;
}

const tierOf = (choice, provider) => (choice === 'pro' && canUsePro(provider) ? 'pro' : 'main');
const workerModel = (provider, tier) => (tier === 'pro' && canUsePro(provider) ? provider.proModel : provider.mainModel);

// Part of the system prompt, only where the owner chose Pro.
function switchingRules(provider, tier) {
  if (!canUsePro(provider)) return '';
  const pro = mark('pro');
  const main = mark('main');
  const cost = proCostRange(provider) || 'several times';
  const agents = `- A genuinely hard, self-contained sub-agent may run on Pro by passing model: "opus" to the Agent/Task tool
  (that is the provider's Pro model). Ordinary reviewer and search sub-agents stay on the default fast model;
  do not pass opus to them.`;
  if (tier === 'pro') {
    return `MODEL SWITCHING (set by the owner in the Backroom app):
- You are on the Pro model (${proName(provider)}) for this complex work, and it is the right model for the hard steps. Stay on it while the work is genuinely hard.
- Pro costs about ${cost} the main model (${mainName(provider)}) per token (half price off-peak). When a step is ordinary — simple edits, reading, searches, commands, tests or simple questions — return to the main model:
  end your message with ${main} on a line of its own and make no tool call in that message.
  Backroom restarts the same conversation on the main model and tells you to continue from where you stopped.
- For a later genuinely hard step, switch back to the Pro model the same way with ${pro}.
- Never switch for ordinary edits while already on the main model; when unsure, stay on the model you are on.
${agents}`;
  }
  return `MODEL SWITCHING (set by the owner in the Backroom app):
- You start on the main model (${mainName(provider)}), and it is the right model for ordinary steps. Stay on it unless a step is genuinely hard.
- Pro costs about ${cost} the main model per token (half price off-peak); switch only for a step that genuinely needs it.
- For a genuinely hard step only — a tricky bug, a subtle concurrency or performance problem, a deep design choice,
  an unclear failure you cannot explain — switch to the Pro model (${proName(provider)}) for that step:
  end your message with ${pro} on a line of its own and make no tool call in that message.
  Backroom restarts the same conversation on Pro and tells you to continue from where you stopped.
- As soon as the hard step is done, end your message the same way with ${main}.
  Backroom returns the conversation to the main model and tells you to continue.
- Never switch for ordinary edits, reading, searches, commands, tests or simple questions. When unsure, stay on the main model.
${agents}`;
}

// What the conversation is told after a switch. Starts with the mark, so it is not shown.
function switchedMessage(provider, tier) {
  return tier === 'pro'
    ? `${mark('pro')}
Backroom switched this conversation to the Pro model (${proName(provider)}) for the hard step you marked. Continue from where you stopped and do not repeat work already done. As soon as the hard step is done, end your message with ${mark('main')} on a line of its own and make no tool call in that message to return to the main model.`
    : `${mark('main')}
Backroom switched this conversation back to the main model (${mainName(provider)}). Continue from where you stopped. Stay on the main model unless another step is genuinely hard.`;
}

module.exports = {
  mainName,
  proName,
  canUsePro,
  proCostRange,
  mark,
  requestIn,
  withoutMarks,
  MODEL_CHOICES,
  asModelChoice,
  tierOf,
  workerModel,
  switchingRules,
  switchedMessage,
};
