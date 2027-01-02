'use strict';
// What a click on the balance shows: what is left, how full the conversation is and what it cost, and
// the threads that cost the most. Mirrors UsagePopover.swift and RateBadge.swift.

let usageWeek = null; // { total, top }, read when it opens

function timeLabel(ms, now) {
  const d = new Date(ms);
  const pad = (x) => String(x).padStart(2, '0');
  const hm = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  return d.toDateString() === new Date(now).toDateString() ? hm : `${d.toLocaleDateString('en-US', { weekday: 'short' })} ${hm}`;
}

const RATE_HELP = 'DeepSeek costs half outside Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Chinese public holidays are half price all day, which is not detected here.';

function rateHtml() {
  const now = Date.now();
  const full = pure.pricingMultiplier(now) === 1;
  const until = pure.pricingNextChange(now);
  return `<span class="rate-badge" title="${esc(RATE_HELP)}"><span class="state-dot ${full ? 'orange' : 'green'}"></span>${full ? 'Full price' : 'Half price'}${until ? ` until ${timeLabel(until, now)}` : ''}</span>`;
}

function conversationHtml(p, s) {
  const used = Number(s.contextUsed) || 0;
  const limit = Math.max(Number(s.contextWindow) || 1, 1);
  const pct = Math.min(100, (used / limit) * 100);
  const read = s.tokensIn + s.tokensCached;
  const tokens = read + s.tokensOut;
  const provider = activeProvider();
  const model = s.tier === 'pro' ? pure.proName(provider) : pure.mainName(provider);
  const cost = `${pure.money(Number(s.costCNY) || 0)}, ${pure.countText(tokens)} tokens${read ? `, ${Math.round((s.tokensCached / read) * 100)}% cached` : ''}`;
  return `<div class="usage-part"><div class="usage-line"><span class="bold">This conversation</span><span class="spacer"></span><span class="secondary mono-num">${pure.countText(used)} of ${pure.countText(limit)}</span><span class="mono-num">${Math.round(pct)}%</span></div>
    <div class="ctx-bar"><div class="ctx-fill${pct > 70 ? ' danger' : ''}" style="width:${pct}%"></div></div>
    <div class="usage-line"><div class="usage-text"><div>${esc(model)}</div><div class="secondary" title="An estimate from the prices in Settings. Cached tokens cost far less.">${esc(cost)}</div></div><span class="spacer"></span>
      <button type="button" class="plain-btn bordered" data-do="compactNow" data-pane="${p.name}" title="Summarize the conversation so far, so each step costs less (same as /compact)" ${s.busy || !s.sessionID ? 'disabled' : ''}>${s.compacting ? 'Compacting…' : 'Compact'}</button></div></div>`;
}

function costRow(i, k) {
  const share = usageWeek.total > 0 ? Math.round((i.cost / usageWeek.total) * 100) : 0;
  const inner = `<span class="ellipsis">${esc(i.title)}</span><span class="spacer"></span><span class="secondary mono-num">${pure.money(i.cost)} · ${share}%</span>`;
  const title = esc((i.project ? i.project + ': ' : '') + i.title);
  return i.place ? `<button type="button" class="usage-line usage-row" data-do="openCost" data-index="${k}" title="${title}">${inner}</button>` : `<div class="usage-line usage-row" title="${title}">${inner}</div>`;
}

function usageHtml() {
  const provider = activeProvider();
  const balance = S.balances[provider.id];
  const outlook = S.outlook;
  const p = menuPane();
  const s = p.visible && p.kind !== 'claude' ? p.shown : null;
  let html = `<div class="usage-part"><div class="usage-line"><span class="bold">${esc(provider.name || '')}</span>${provider.offPeakHalfPrice ? rateHtml() : ''}<span class="spacer"></span>
      <button type="button" class="link-btn" data-do="openCosts" title="Every turn with its cost, and the comparison with the bill">See all →</button></div>
    ${balance ? `<div class="usage-line"><span class="usage-balance mono-num">${esc(balance.text)}</span>${outlook && outlook.short ? `<span class="${outlook.low ? 'needs' : 'secondary'}" title="${esc(outlook.detail || '')}">${esc(outlook.short)}</span>` : ''}</div>${outlook && outlook.note ? `<div class="secondary small" title="${esc(outlook.detail || '')}">${esc(outlook.note)}</div>` : ''}` : ''}</div>`;
  if (s) html += `<div class="divider"></div>${conversationHtml(p, s)}`;
  if (usageWeek && usageWeek.top.length) {
    html += `<div class="divider"></div><div class="usage-part"><div class="usage-line"><span class="bold">Threads that cost the most</span><span class="spacer"></span><span class="secondary mono-num">7 days, ${pure.money(usageWeek.total)}</span></div>${usageWeek.top.map(costRow).join('')}</div>`;
  }
  return html;
}

function renderUsage() {
  if (popover && popover.name === 'usage') drawPopover();
}

Object.assign(DO, {
  usage: async (_d, el) => {
    if (!openPopover('usage', el, { width: 360, draw: usageHtml })) return;
    act('refreshBalance');
    usageWeek = (await act('usageWeek')) || null;
    renderUsage();
  },
  openCosts: () => {
    closePopover();
    act('openCosts');
  },
  compactNow: ({ pane }) => panes[pane].act('compact'),
  openCost: ({ index }) => {
    const { place } = usageWeek.top[Number(index)];
    closePopover();
    if (place.chat) act('openChat', { projectId: place.chat });
    else act('select', place);
  },
});
