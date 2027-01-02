'use strict';
// What a suggested project setup changes in the one in use. Mirrors SetupDiff.swift.

(() => {
  const FIELDS = ['summary', 'check', 'setupCommand', 'baseBranch'];
  const text = (s) => String(s || '').trim();

  // One rule a line, without list marks.
  const rulesOf = (notes) =>
    text(notes)
      .split(/\r?\n/)
      .map((l) => l.trim().replace(/^([-*•·]|\d+[.)])\s+/, '').trim())
      .filter(Boolean);

  // Lines of `a` that are not in `b`; one that is there twice has to be there twice.
  function without(a, b) {
    const rest = [...b];
    return a.filter((x) => {
      const i = rest.indexOf(x);
      if (i >= 0) rest.splice(i, 1);
      return i < 0;
    });
  }

  const sameTools = (a, b) => text((a || []).join ? (a || []).join(',') : a) === text((b || []).join ? (b || []).join(',') : b);

  // { fields: [{ key, old, new }], added, removed (rules), roles: [{ role, before, change }], gone,
  // same: the rest, { fields: [key], rules: count, roles: [name] } }
  function setupDiff(now, draft) {
    const before = rulesOf(now.notes);
    const after = rulesOf(draft.notes);
    const added = without(after, before);
    const removed = without(before, after);
    const fields = [];
    const sameFields = [];
    for (const key of FIELDS) {
      if (text(now[key]) === text(draft[key])) {
        if (text(draft[key])) sameFields.push(key);
      } else fields.push({ key, old: text(now[key]), new: text(draft[key]) });
    }
    const roles = [];
    const sameRoles = [];
    for (const role of draft.roles || []) {
      const old = (now.roles || []).find((r) => r.name === role.name);
      const same = old && text(old.description) === text(role.description) && text(old.prompt) === text(role.prompt) && sameTools(old.tools, role.tools);
      if (same) sameRoles.push(role.name);
      else roles.push({ role, before: old || null });
    }
    const gone = (now.roles || []).filter((r) => !(draft.roles || []).some((x) => x.name === r.name)).map((r) => r.name);
    return {
      fields,
      added,
      removed,
      roles,
      gone,
      same: { fields: sameFields, rules: after.length - added.length, roles: sameRoles },
      none: !fields.length && !added.length && !removed.length && !roles.length && !gone.length,
    };
  }

  const isEmpty = (setup) => !FIELDS.some((k) => text(setup[k])) && !text(setup.notes) && !(setup.roles || []).length;

  const api = { rulesOf, setupDiff, isEmpty };
  if (typeof window !== 'undefined') window.BackroomSetup = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();
