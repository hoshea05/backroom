'use strict';
// The data blocks agents write at the end of a turn: a task's plan in parts, and the work
// Triage, the project's chat, hands out. Reading them, and showing a message without them. Also used by the
// window. Mirrors TaskPlan.swift (parse/visible) and Dispatch.swift.

(() => {
  const PLAN_FENCE = '```backroom-plan';
  const WORK_FENCE = '```backroom-work';
  // A line break inside JSON text is written as \n, so this only matches the real end.
  const WORK_END = '\n```';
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
              "done": "how to tell it is finished", "effort": "low"}]}
  \`\`\`
  Use 1 to 5 parts that each leave the project working, the riskiest assumption first. "effort" is "low" for normal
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
        effort: p.effort === 'high' || p.effort === 'max' ? 'high' : 'low',
      }));
    return parts.length ? parts : null;
  }

  // MARK: Work from the project's chat

  function readWork(body) {
    const o = json(body);
    if (!o || typeof o !== 'object' || Array.isArray(o)) return null;
    return {
      tasks: list(o.tasks)
        .filter((t) => t && trimmed(t.request))
        .map((t) => ({
          title: trimmed(t.title) || titleFrom(trimmed(t.request)),
          request: trimmed(t.request),
          role: trimmed(t.role) || null,
          // Titles or ids of tasks that have to be closed first.
          // The task whose work it looks at, for a review or a test.
          about: trimmed(t.about) || null,
          after: (typeof t.after === 'string' ? [t.after] : list(t.after)).filter((a) => typeof a === 'string' && a),
        })),
      messages: list(o.messages)
        .filter((m) => m && trimmed(m.task) && trimmed(m.text))
        .map((m) => ({ task: trimmed(m.task), text: trimmed(m.text) })),
      notes: list(o.notes).map(trimmed).filter(Boolean),
      // Changes to the board (see applyChange in board.js).
      board: list(o.board)
        .filter((b) => b && (trimmed(b.item) || trimmed(b.title)))
        .map((b) => ({
          ...Object.fromEntries(['item', 'title', 'start', 'due', 'said'].map((k) => [k, trimmed(b[k]) || null])),
          note: typeof b.note === 'string' ? b.note.trim() : null,
          done: typeof b.done === 'boolean' ? b.done : null,
          remove: b.remove === true,
        })),
    };
  }

  // All blocks in `text` together; null without one that can be read.
  function parseWork(text) {
    const out = { tasks: [], messages: [], notes: [], board: [] };
    for (const piece of text.split(WORK_FENCE).slice(1)) {
      const stop = piece.indexOf(WORK_END);
      const w = readWork(stop < 0 ? piece : piece.slice(0, stop));
      if (!w) continue;
      for (const k of Object.keys(out)) out[k].push(...w[k]);
    }
    return Object.values(out).some((l) => l.length) ? out : null;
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

  const api = { PLAN_FENCE, WORK_FENCE, NOTHING_NEW, titleFrom, planRules, parsePlan, parseWork, visibleText };
  if (typeof window !== 'undefined') window.BackroomBlocks = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();
