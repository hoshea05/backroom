'use strict';
// The data blocks agents write at the end of a turn: a task's plan in parts, and the work
// Triage, the project's chat, hands out. Reading them, and showing a message without them. Also used by the
// window. Mirrors TaskPlan.swift (parse/visible) and Dispatch.swift.

(() => {
  const PLAN_FENCE = '```backroom-plan';
  const WORK_FENCE = '```backroom-work';
  // A line break inside JSON text is written as \n, so this only matches the real end.
  const WORK_END = '\n```';
  // A message that starts like this tells Triage about tasks. It comes from Backroom and is not shown.
  const REPORT_PREFIX = '<backroom-report>';
  // What Triage is told when a block cannot be read. Not shown, for the same reason.
  const again = (say) =>
    say(
      `<backroom-again>
This is from Backroom, not from the owner. A backroom-work block in your last answer is not valid JSON, so nothing in that answer has
been started or passed on. Write all of it once more in one block, and nothing else: one JSON object, quotes inside a text as \\", line breaks as
\\n, no other backslashes, nothing after the last }.
</backroom-again>`,
      `<backroom-again>
这是 Backroom 说的，不是用户说的。你上一条回答里的 backroom-work 块不是有效的 JSON，所以那条回答里的事都没有开始，也没有转达。
把它们全部重新写进一个块，不要写别的：一个 JSON 对象，文字里的引号写成 \\"，换行写成 \\n，没有其他反斜杠，最后一个 } 之后什么都不写。
</backroom-again>`
    );
  // Triage's answer to a report when there is nothing worth telling. Not shown either.
  const NOTHING_NEW = 'NOTHING-NEW';

  const trimmed = (v) => (typeof v === 'string' ? v.trim() : '');
  const list = (v) => (Array.isArray(v) ? v : []);

  function json(text) {
    try {
      return JSON.parse(text);
    } catch {
      return null;
    }
  }

  // First line of a request, until it has a better title.
  function titleFrom(request) {
    const line = [...(String(request || '').split(/\r?\n/).find((l) => l) || '').trim()];
    return line.length === 0 ? 'Task' : line.length > 40 ? line.slice(0, 40).join('') + '…' : line.join('');
  }

  // MARK: A plan in parts

  // Part of the system prompt in a task.
  function planRules(wait) {
    return `THIS TASK IN PARTS:
- ${
      wait
        ? 'A question, or a change of about 20 lines in one or two files: do it right away, then stop.'
        : 'Most work needs no plan: do it right away. Only work that is clearly larger, over about 150 lines or in several steps, gets one.'
    }
- ${wait ? 'Anything larger' : 'Larger work'}: first only read. Then change nothing and end your turn with 2-6 lines about your approach and the plan:
  ${PLAN_FENCE}
  {"parts": [{"title": "short, in the owner's language", "files": ["paths it changes or creates, tests too"],
              "done": "how to tell it is finished", "effort": "normal"}]}
  \`\`\`
  Use 1 to 5 parts that each leave the project working, the riskiest assumption first. "effort" is "normal" for most
  work and "high" only for a part that is hard to get right.
- ${
      wait
        ? 'Backroom shows the plan. The owner starts each part, and you get it as a message.'
        : 'Do not ask whether the plan is fine. Backroom gives you one part after the other as a message.'
    } Do that part only and change only its
  files. If another file has to change, say why first.
- End each part with at most 4 lines: what you changed, what you checked, what you are not sure about. Do not start the next
  part. Backroom runs the project's check itself.
- If the plan turns out to be wrong, stop, say why, and end your turn with a new plan block for what is still to do.`;
  }

  // The parts of the last plan in `text`; null when there is none that can be used.
  function parsePlan(text) {
    const start = text.lastIndexOf(PLAN_FENCE);
    if (start < 0) return null;
    const rest = text.slice(start + PLAN_FENCE.length);
    const stop = rest.indexOf('```');
    const o = json(stop < 0 ? rest : rest.slice(0, stop));
    const parts = list(o && !Array.isArray(o) ? o.parts : o)
      .slice(0, 12)
      .filter((p) => p && trimmed(p.title))
      .map((p) => ({
        title: trimmed(p.title),
        files: list(p.files).filter((f) => typeof f === 'string' && f),
        done: typeof p.done === 'string' ? p.done : '',
        effort: p.effort === 'high' || p.effort === 'max' ? 'max' : 'low',
      }));
    return parts.length ? parts : null;
  }

  // MARK: Work from the project's chat

  // Mends what models get wrong in a block: a quote, line break or backslash inside a text that is
  // not escaped, and signs after the end. What is still no JSON then is asked for again.
  function mended(body) {
    let out = '';
    let inText = false;
    let depth = 0;
    for (let i = 0; i < body.length; i += 1) {
      const c = body[i];
      if (inText) {
        if (c === '\\') out += i + 1 < body.length && '"\\/bfnrtu'.includes(body[i + 1]) ? c + body[(i += 1)] : '\\\\';
        else if (c === '\n') out += '\\n';
        else if (c === '\r') out += '';
        else if (c === '\t') out += '\\t';
        else if (c === '"') {
          // It ends the text only when JSON goes on after it.
          const next = /\S/.exec(body.slice(i + 1));
          inText = !!next && !',:}]'.includes(next[0]);
          out += inText ? '\\"' : c;
        } else out += c;
        continue;
      }
      if (depth === 0 && c !== '{') continue;
      out += c;
      if (c === '"') inText = true;
      if (c === '{' || c === '[') depth += 1;
      if (c === '}' || c === ']') depth -= 1;
      if (depth === 0) return out;
    }
    return out;
  }

  const MODELS = { auto: 'auto', main: 'main', pro: 'pro', opus: 'pro' };
  const texts = (v) => (typeof v === 'string' ? [v] : list(v)).map(trimmed).filter(Boolean);

  function readWork(body) {
    const isObject = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
    const asWritten = json(body);
    const o = isObject(asWritten) ? asWritten : json(mended(body));
    if (!isObject(o)) return null;
    const work = {
      tasks: list(o.tasks)
        .filter((t) => t && trimmed(t.request))
        .map((t) => ({
          title: trimmed(t.title) || titleFrom(trimmed(t.request)),
          request: trimmed(t.request),
          role: trimmed(t.role) || null,
          // The task whose work it looks at, for a review or a test.
          about: trimmed(t.about) || null,
          // The line in the project's history when it is merged; null = the title.
          commit: trimmed(t.commit) || null,
          model: MODELS[trimmed(t.model).toLowerCase()] || 'auto',
          // Titles or ids of tasks that have to be closed first.
          after: (typeof t.after === 'string' ? [t.after] : list(t.after)).filter((a) => typeof a === 'string' && a),
        })),
      messages: list(o.messages)
        .filter((m) => m && trimmed(m.task) && trimmed(m.text))
        .map((m) => ({ task: trimmed(m.task), text: trimmed(m.text) })),
      // Open tasks the owner wants to hold still.
      stop: texts(o.stop),
      notes: texts(o.notes),
      // Notes that are not true any more.
      forget: texts(o.forget),
      // Changes to the board (see applyChange in board.js).
      board: list(o.board)
        .filter((b) => b && (trimmed(b.item) || trimmed(b.title)))
        .map((b) => ({
          ...Object.fromEntries(['item', 'title', 'start', 'due', 'said', 'move'].map((k) => [k, trimmed(b[k]) || null])),
          note: typeof b.note === 'string' ? b.note.trim() : null,
          done: typeof b.done === 'boolean' ? b.done : null,
          remove: b.remove === true,
        })),
    };
    // Mended into a task without its request: that is not what was meant, so it is asked for again.
    return o !== asWritten && work.tasks.length < list(o.tasks).length ? null : work;
  }

  const workBodies = (text) =>
    String(text || '').split(WORK_FENCE).slice(1).map((piece) => {
      const stop = piece.indexOf(WORK_END);
      return stop < 0 ? piece : piece.slice(0, stop);
    });

  // A block is there that cannot be read, so something was not handed out.
  const isBroken = (text) => workBodies(text).some((body) => readWork(body) === null);

  // All blocks in `text` together; null without one that can be read.
  function parseWork(text) {
    const out = { tasks: [], messages: [], stop: [], notes: [], forget: [], board: [] };
    for (const body of workBodies(text)) {
      const w = readWork(body);
      if (!w) continue;
      for (const k of Object.keys(out)) out[k].push(...w[k]);
    }
    return Object.values(out).some((l) => l.length) ? out : null;
  }

  // The short ids of the tasks a report to Triage is about, each once.
  function reportTasks(message) {
    if (!String(message || '').startsWith(REPORT_PREFIX)) return [];
    return [...new Set([...message.matchAll(/^(?:Task|任务) \[([^\]\n]+)\]/gm)].map((m) => m[1]))];
  }

  // MARK: What the owner sees

  // `text` without the blocks, also while one is still being written. A finished block that
  // cannot be read stays: hiding it would leave the owner with nothing.
  function without(text, fence, end, readable) {
    if (!text.includes(fence)) return text;
    let out = text;
    for (let start = out.indexOf(fence); start >= 0; start = out.indexOf(fence)) {
      const from = start + fence.length;
      const stop = out.indexOf(end, from);
      if (stop >= 0 && !readable(out.slice(from, stop))) return text;
      out = out.slice(0, start) + (stop < 0 ? '' : out.slice(stop + end.length));
    }
    return out.trim();
  }

  function visibleText(text) {
    const said = String(text || '');
    if (said.length < 40 && said.includes(NOTHING_NEW)) return '';
    const plain = without(said, PLAN_FENCE, '```', (body) => parsePlan(PLAN_FENCE + body) !== null);
    return without(plain, WORK_FENCE, WORK_END, (body) => readWork(body) !== null);
  }

  const api = { PLAN_FENCE, WORK_FENCE, NOTHING_NEW, REPORT_PREFIX, again, titleFrom, planRules, parsePlan, parseWork, isBroken, reportTasks, visibleText };
  if (typeof window !== 'undefined') window.BackroomBlocks = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();
