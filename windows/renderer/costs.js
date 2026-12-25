'use strict';
// The window Costs and Bill: every turn of a month with its tokens and cost, and next to DeepSeek's
// bill once that is imported. The numbers come from src/storereports.js. Mirrors CostsView.swift.

(async () => {
  const api = window.backroom;
  const { money, countText } = api.pure;
  const icon = window.icon;
  const root = document.getElementById('costs');
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);
  const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;

  // Bills are in Beijing time, whatever this computer's clock says.
  const beijing = (options) => new Intl.DateTimeFormat('en-US', { timeZone: 'Asia/Shanghai', hourCycle: 'h23', ...options });
  const time = beijing({ hour: '2-digit', minute: '2-digit' });
  const day = beijing({ month: 'short', day: 'numeric' });
  const dayName = beijing({ month: 'short', day: 'numeric', weekday: 'long' });

  const REASONS = {
    agrees: 'Tokens and price agree',
    price: 'The tokens agree, the price does not: a change between peak and off-peak during a turn, a public holiday, or old prices in Settings',
    billMore: 'The bill has more: use of the same account outside Backroom, or a turn that was cut off',
    hereMore: 'Backroom has more: another API key or account, or the bill was exported too early',
    onlyBill: 'Only on the bill: used outside Backroom, for example in a terminal',
    onlyHere: 'Only in Backroom: another API key or account',
    before: 'From before Backroom kept this record',
    later: 'The bill was exported before this',
  };
  const HELPERS = [['check', 'Auto mode check'], ['depth', 'thinking depth'], ['title', 'title'], ['handOff', 'hand-off note']];

  let data = null;
  let problem = '';
  let showBill = true;
  const which = { month: null, key: null };
  const open = new Set(); // the starts of unfolded hours

  // ---------- Text ----------

  const sum = (list, of) => list.reduce((n, x) => n + of(x), 0);
  const costOf = (r) => sum(r.use, (u) => u.cost);
  const tokensText = (use) => `in ${countText(sum(use, (u) => u.miss))}&ensp;cached ${countText(sum(use, (u) => u.hit))}&ensp;out ${countText(sum(use, (u) => u.out))}`;

  function spanText({ start, end, turns }) {
    const sameDay = day.format(start) === day.format(end - 1000);
    const last = sameDay ? time.format(end) : `${day.format(end)}, ${time.format(end)}`;
    const n = turns.filter((t) => !t.helper).length;
    return `${day.format(start)}, ${time.format(start)}–${last === '00:00' ? '24:00' : last}${n ? ` · ${plural(n, 'turn')}` : ''}`;
  }

  // ---------- Drawing ----------

  const total = (name, value, detail) => `<div>${name}<strong>${value}</strong>${detail}</div>`;

  function headHtml() {
    const { month, isLast, keys, key, check, records } = data;
    // Next to the bill only DeepSeek's turns count.
    const mine = records.filter((r) => !check || r.deepSeek);
    const tokens = sum(mine, (r) => sum(r.use, (u) => u.miss + u.hit + u.out));
    const option = (value, label) => `<option value="${esc(value)}" ${value === (key || '') ? 'selected' : ''}>${esc(label)}</option>`;
    const tab = (on, label) => `<button type="button" data-tab="${on ? 'bill' : 'turns'}" aria-pressed="${showBill === on}">${label}</button>`;
    return `<div class="window-bar">
        <button type="button" class="icon-btn" data-move="before" aria-label="Previous month">${icon('chevronLeft', 14)}</button>
        <span class="month">${month}</span>
        <button type="button" class="icon-btn" data-move="after" aria-label="Next month" ${isLast ? 'disabled' : ''}>${icon('chevronRight', 14)}</button>
        <span class="spacer"></span>
        ${keys.length > 1 ? `<label class="secondary small" for="bill-key">API key</label><select id="bill-key" title="Compare only what this key of the bill used">${option('', 'All')}${keys.map((k) => option(k, k)).join('')}</select>` : ''}
        ${check ? `<div class="segmented">${tab(true, 'Compared with the bill')}${tab(false, 'All turns')}</div>` : ''}
        <button type="button" class="plain-btn bordered" id="import-bill">Import Bill…</button>
      </div>
      <div class="cost-totals">
        ${total('Recorded here (est.)', money(sum(mine, costOf)), `${plural(mine.filter((r) => !r.helper).length, 'turn')}, ${countText(tokens)} tokens`)}
        ${check ? total('On the bill', money(check.bill), check.fees > 0 ? `${money(check.fees)} of it for tool calls` : '') + total('Agrees with the bill', `${check.agreeing} of ${check.turns}`, 'turns and small calls') : ''}
      </div>
      ${problem ? `<div class="error-text" role="alert">The bill was not imported. ${esc(problem)}</div>` : ''}
      <div class="secondary small">${
        check
          ? 'The bill counts by the hour and does not list single turns. Hours that agree confirm every turn in them. Times are Beijing time.'
          : "To compare: export the month on DeepSeek's usage page and import the ZIP file here, or drop it on this window. Times are Beijing time, like the bill."
      }</div>`;
  }

  const rowHtml = (when, name, detail, use) =>
    `<div class="cost-row"><span class="time">${when}</span><div class="grow"><div class="ellipsis" title="${esc(name)}">${esc(name)}</div><div class="secondary small ellipsis">${esc(detail)}</div></div>
      <span class="secondary small">${tokensText(use)}</span><span class="sum">${money(sum(use, (u) => u.cost))}</span></div>`;

  // Turns one by one, the newest first, and Backroom's small calls together in one line.
  function listHtml(records) {
    const turns = records.filter((r) => !r.helper).reverse();
    const helpers = records.filter((r) => r.helper);
    const kinds = HELPERS.map(([kind, name]) => [name, helpers.filter((r) => r.kind === kind).length]).filter(([, n]) => n);
    return (
      turns.map((r) => rowHtml(time.format(r.end), r.name, [...new Set(r.use.map((u) => u.model))].join(', '), r.use)).join('') +
      (helpers.length ? rowHtml('', `${plural(helpers.length, 'small call')} of Backroom's own`, kinds.map(([name, n]) => `${name} ×${n}`).join(', '), helpers.flatMap((r) => r.use)) : '')
    );
  }

  function turnsHtml() {
    const { records, began } = data;
    if (!records.length) return `<p class="secondary">${began ? 'No turns in this month.' : 'Nothing yet. From now on every turn is written down here.'}</p>`;
    const days = new Map();
    for (const r of [...records].sort((a, b) => a.end - b.end)) {
      const name = dayName.format(r.end);
      days.set(name, [...(days.get(name) || []), r]);
    }
    return [...days].reverse().map(([name, list]) => `<h2>${name}<span>${money(sum(list, costOf))}</span></h2>${listHtml(list)}`).join('');
  }

  function blockHtml(b) {
    const unfolded = open.has(b.start);
    const lines = b.lines.map(
      (l) => `<div class="cost-row"><span class="cost-model">${esc(l.model)}</span><span class="secondary small">Bill: ${tokensText([l.bill])}<br />Here: ${tokensText([l.here])}</span></div>`
    );
    return `<button type="button" class="cost-row" data-block="${b.start}" aria-expanded="${unfolded}"><span class="secondary">${icon(unfolded ? 'chevronDown' : 'chevronRight', 11)}</span>
        <span class="grow">${spanText(b)}<br /><span class="small ${b.status === 'agrees' ? 'secondary' : 'odd'}">${REASONS[b.status]}</span></span>
        <span class="sum">Bill ${money(b.bill)}<br /><span class="secondary small">Here ${money(b.here)}</span></span></button>
      ${unfolded ? `<div class="cost-block">${lines.join('')}${listHtml(b.turns)}</div>` : ''}`;
  }

  function billHtml({ blocks }) {
    const odd = blocks.filter((b) => b.status !== 'agrees');
    const fine = blocks.filter((b) => b.status === 'agrees');
    return (
      (odd.length ? `<h2>Does not agree</h2>${odd.map(blockHtml).join('')}` : '<p>Everything agrees.</p>') +
      (fine.length ? `<h2>Agrees</h2>${fine.map(blockHtml).join('')}` : '')
    );
  }

  function draw() {
    if (!root.firstChild) root.innerHTML = '<header class="window-head"></header><main class="window-body"></main>';
    const [head, body] = root.children;
    const focused = document.activeElement && document.activeElement.dataset;
    head.innerHTML = headHtml();
    body.innerHTML = data.check && showBill ? billHtml(data.check) : turnsHtml();
    // Drawing again must not take the keyboard away from where it was.
    for (const name of ['move', 'tab', 'block']) {
      const again = focused && focused[name] && root.querySelector(`[data-${name}="${focused[name]}"]`);
      if (again) again.focus({ preventScroll: true });
    }
  }

  // ---------- What it does ----------

  async function load() {
    const asked = { ...which };
    const fresh = await api.action('costs', asked);
    if (asked.month !== which.month || asked.key !== which.key) return; // moved on meanwhile
    data = fresh;
    document.documentElement.style.setProperty('--z', String(data.zoom));
    draw();
  }

  async function importBill(files) {
    if (!files.length) return;
    problem = '';
    try {
      const months = await api.action('importBill', files);
      showBill = true;
      if (!months.includes(data.month)) Object.assign(which, { month: months[months.length - 1], key: null });
    } catch (err) {
      problem = err.message.replace(/^Error invoking remote method '\w+': (Error: )?/, '');
    }
    await load();
  }

  root.addEventListener('click', async (e) => {
    const b = e.target.closest('button');
    if (!b) return;
    if (b.id === 'import-bill') return importBill(await api.action('pickBill'));
    if (b.dataset.move) {
      problem = '';
      which.month = data[b.dataset.move];
      root.children[1].scrollTop = 0;
      return load();
    }
    if (b.dataset.tab) showBill = b.dataset.tab === 'bill';
    const start = Number(b.dataset.block);
    if (start && !open.delete(start)) open.add(start);
    draw();
  });
  root.addEventListener('change', (e) => {
    if (e.target.id !== 'bill-key') return;
    which.key = e.target.value || null;
    load();
  });
  document.addEventListener('dragover', (e) => {
    e.preventDefault();
    root.classList.add('drop-here');
  });
  document.addEventListener('dragleave', (e) => !e.relatedTarget && root.classList.remove('drop-here'));
  document.addEventListener('drop', (e) => {
    e.preventDefault();
    root.classList.remove('drop-here');
    importBill([...e.dataTransfer.files].map(api.getPathForFile).filter(Boolean));
  });

  // New turns come in while the window is open; not more often than every two seconds.
  let waiting = null;
  api.onCommand((command) => {
    if (command !== 'turns' || waiting) return;
    waiting = setTimeout(() => {
      waiting = null;
      load();
    }, 2000);
  });
  await load();
})();
