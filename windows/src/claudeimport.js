'use strict';
// Brings a normal Claude Code setup (~/.claude) into ~/.claude-ds: instructions, subagents,
// skills, memory and past conversations. Mirrors ClaudeImport.swift.

const fs = require('fs');
const path = require('path');
const sessions = require('./sessions');
const { readJson, writeJson } = require('./jsonfile');

// Raised when conversations are matched to projects in another way: look at all of them again.
const INDEX_VERSION = 2;

const SKIPPED_SKILLS = new Set(['deepseek-delegate', 'ds']);
const UNSUPPORTED_BLOCKS = new Set([
  'tool_reference', 'tool_addition', 'tool_definition', 'redacted_thinking', 'search_result',
  'code_execution_tool_result', 'mcp_tool_use', 'mcp_tool_result', 'container_upload',
]);

function isSymlink(p) {
  try {
    return fs.lstatSync(p).isSymbolicLink();
  } catch {
    return false;
  }
}

function exists(p) {
  try {
    fs.lstatSync(p);
    return true;
  } catch {
    return false;
  }
}

function linkDir(src, dst) {
  try {
    fs.symlinkSync(src, dst, process.platform === 'win32' ? 'junction' : 'dir');
    return true;
  } catch {
    return false;
  }
}

function createClaudeImport(paths, sessionIndex) {
  const home = paths.home;
  const claudeDir = path.join(home, '.claude');
  const claudeProjects = path.join(claudeDir, 'projects');
  const homeMemory = path.join(claudeProjects, sessions.slug(home), 'memory');
  const cacheFile = path.join(paths.configDir, 'backroom-claude-index.json');
  const overridesFile = path.join(paths.configDir, 'backroom-claude-assign.json');

  function importConfig() {
    const report = [];
    try {
      fs.mkdirSync(path.join(paths.configDir, 'skills'), { recursive: true });
    } catch {}

    const agents = path.join(claudeDir, 'agents');
    const agentsLink = path.join(paths.configDir, 'agents');
    if (exists(agents) && !isSymlink(agentsLink) && !exists(agentsLink)) {
      linkDir(agents, agentsLink);
    }
    if (exists(agentsLink)) report.push('Subagents: linked');

    let skills = [];
    try {
      skills = fs.readdirSync(path.join(claudeDir, 'skills'));
    } catch {}
    const linked = [];
    for (const s of skills) {
      if (s.startsWith('.') || SKIPPED_SKILLS.has(s)) continue;
      const src = path.join(claudeDir, 'skills', s);
      if (!exists(path.join(src, 'SKILL.md'))) continue;
      const dst = path.join(paths.configDir, 'skills', s);
      if (!exists(dst)) linkDir(src, dst);
      linked.push(s);
    }
    report.push('Skills: ' + (linked.length ? linked.join(', ') : 'none'));

    const md = path.join(paths.configDir, 'CLAUDE.md');
    const globalMD = path.join(claudeDir, 'CLAUDE.md');
    let current = '';
    try {
      current = fs.readFileSync(md, 'utf8');
    } catch {}
    if (exists(globalMD) && !current.includes('@' + globalMD)) {
      try {
        fs.mkdirSync(paths.configDir, { recursive: true });
        fs.writeFileSync(md, current + '\n@' + globalMD + '\n');
      } catch {}
    }
    report.push(exists(globalMD) ? 'Global CLAUDE.md: imported' : 'Global CLAUDE.md: none');
    report.push(exists(homeMemory) ? 'Memory: shared with Claude Code' : 'Memory: none found');
    return report;
  }

  function linkMemory(projectPath) {
    if (!exists(homeMemory)) return;
    const dir = sessionIndex.folderFor(projectPath);
    const mem = path.join(dir, 'memory');
    try {
      fs.mkdirSync(dir, { recursive: true });
    } catch {}
    if (isSymlink(mem)) return;
    if (exists(mem)) {
      let contents = [];
      try {
        contents = fs.readdirSync(mem);
      } catch {}
      if (contents.length > 0) return; // has its own memory (or other files): never delete them
      try {
        fs.rmdirSync(mem);
      } catch {}
    }
    const own = path.join(claudeProjects, sessions.slug(projectPath), 'memory');
    let ownFiles = [];
    try {
      ownFiles = fs.readdirSync(own).filter((f) => !f.startsWith('.'));
    } catch {}
    linkDir(ownFiles.length === 0 ? homeMemory : own, mem);
  }

  function overrides() {
    return readJson(overridesFile, {});
  }

  function setOverride(file, projectId) {
    const d = { ...overrides() };
    d[file] = projectId || '';
    writeJson(overridesFile, d);
  }

  function actions(raw) {
    let out = '';
    for (const line of raw.split('\n')) {
      if (line.length <= 20 || !line.slice(0, 400).includes('"assistant"')) continue;
      let o;
      try {
        o = JSON.parse(line);
      } catch {
        continue;
      }
      if (!o || o.type !== 'assistant' || o.isSidechain === true) continue;
      const msg = o.message;
      if (!msg || typeof msg !== 'object' || !Array.isArray(msg.content)) continue;
      for (const b of msg.content) {
        if (!b || typeof b !== 'object') continue;
        if (b.type === 'text' && typeof b.text === 'string') out += b.text;
        else if (b.type === 'tool_use' && b.input !== undefined) {
          try {
            out += JSON.stringify(b.input);
          } catch {}
        }
        out += '\n';
      }
    }
    return out;
  }

  // How often a path is in `data`; `/x/foobar` and `/x/foo-2` do not count for `/x/foo`.
  function occurrences(needle, data, limit = Infinity) {
    if (!needle) return 0;
    let count = 0;
    let start = 0;
    while (count < limit) {
      const i = data.indexOf(needle, start);
      if (i < 0) break;
      start = i + needle.length;
      if (/[\p{L}\p{N}_-]/u.test(data.charAt(start))) continue;
      count++;
    }
    return count;
  }

  function header(file) {
    const cwd = sessions.scanLines(file, (line) => {
      let o;
      try {
        o = JSON.parse(line);
      } catch {
        return null;
      }
      return o && typeof o.cwd === 'string' ? o.cwd : null;
    });
    if (!cwd) return null;
    const title = sessionIndex.firstPrompt(file);
    if (!title) return null;
    return { cwd, title };
  }

  function pathInside(cwd, projectPath) {
    const norm = (s) => String(s || '').replace(/\\/g, '/').replace(/\/+$/, '');
    let c = norm(cwd);
    let p = norm(projectPath);
    if (process.platform === 'win32') {
      c = c.toLowerCase();
      p = p.toLowerCase();
    }
    return c === p || c.startsWith(p + '/');
  }

  function assign(projects) {
    const cache = readJson(cacheFile, {});
    const blocked = paths.blockedFolders();
    const withEscaped = (list) => {
      const out = new Set();
      for (const v of list) {
        if (!v) continue;
        out.add(v);
        if (v.includes('\\')) {
          out.add(v.replace(/\\/g, '\\\\'));
          out.add(v.replace(/\\/g, '/'));
        }
      }
      return [...out];
    };
    const blockedVariants = [];
    for (const r of blocked) {
      blockedVariants.push(r);
      try {
        const real = fs.realpathSync.native(r);
        if (real !== r) blockedVariants.push(real);
      } catch {}
    }
    const blockedNeedles = withEscaped(blockedVariants);
    const blockedSig = blockedNeedles.join('\n');
    const metaOk = !!(cache.__meta && cache.__meta.version === INDEX_VERSION && cache.__meta.blocked === blockedSig);
    const manual = overrides();
    const custom = sessionIndex.names();
    let dirty = !metaOk;
    const pathsList = projects.map((p) => p.path);
    const result = {};
    const newCache = {};

    let dirs = [];
    try {
      dirs = fs.readdirSync(claudeProjects);
    } catch {}
    for (const d of dirs) {
      const dir = path.join(claudeProjects, d);
      let files = [];
      try {
        files = fs.readdirSync(dir);
      } catch {}
      for (const f of files) {
        if (!f.endsWith('.jsonl') || f.startsWith('agent-')) continue;
        const file = path.join(dir, f);
        let stat;
        try {
          stat = fs.statSync(file);
        } catch {
          continue;
        }
        if (!stat.isFile()) continue;
        const mtime = stat.mtimeMs / 1000;
        const size = stat.size;
        let entry = cache[file];
        const stale =
          !entry ||
          !metaOk ||
          entry.mtime !== mtime ||
          entry.size !== size ||
          (!entry.skip && pathsList.some((p) => entry.counts[p] === undefined));
        if (stale) {
          dirty = true;
          const h = header(file);
          if (!h) {
            // Nothing to show; remember that so it is not read again until it changes.
            newCache[file] = { mtime, size, skip: true, counts: {} };
            continue;
          }
          let raw;
          try {
            raw = fs.readFileSync(file, 'utf8');
          } catch {
            continue;
          }
          const data = actions(raw);
          const counts = {};
          for (const p of pathsList) {
            const varied = withEscaped([p, String(p).split(paths.home).join('~')]);
            counts[p] = varied.reduce((sum, needle) => sum + occurrences(needle, data), 0);
          }
          // Windows does not tell upper and lower case apart in a path.
          const lower = data.toLowerCase();
          const touches = blockedNeedles.some((root) => occurrences(root.toLowerCase(), lower, 1) > 0);
          entry = { mtime, size, cwd: h.cwd, title: h.title, counts, touchesBlocked: touches };
        }
        newCache[file] = entry;
        if (entry.skip || entry.touchesBlocked || paths.isBlocked(entry.cwd)) continue;

        let target = null;
        if (Object.prototype.hasOwnProperty.call(manual, file)) {
          target = projects.find((p) => p.id === manual[file]) || null;
        } else {
          const inside = projects
            .filter((p) => pathInside(entry.cwd, p.path))
            .sort((a, b) => b.path.length - a.path.length)[0];
          if (inside) target = inside;
          else {
            let best = null;
            for (const p of projects) {
              if (!best || (entry.counts[p.path] || 0) > (entry.counts[best.path] || 0)) best = p;
            }
            if (best && (entry.counts[best.path] || 0) >= 3) target = best;
          }
        }
        if (!target) continue;
        const id = f.slice(0, -6);
        if (!result[target.id]) result[target.id] = [];
        result[target.id].push({
          id,
          title: custom[id] !== undefined ? custom[id] : entry.title,
          date: stat.mtimeMs,
          file,
          size,
          cwd: entry.cwd,
          fromClaude: true,
        });
      }
    }
    newCache.__meta = { version: INDEX_VERSION, blocked: blockedSig };
    if (dirty || Object.keys(newCache).length !== Object.keys(cache).length) writeJson(cacheFile, newCache);
    return result;
  }

  function copyForResume(s, projectPath) {
    let data;
    try {
      data = fs.readFileSync(s.file, 'utf8');
    } catch {
      return false;
    }
    const keep = new Set(['user', 'assistant', 'system', 'summary']);
    const remap = new Map();
    function root(u) {
      let cur = u;
      let hops = 0;
      while (typeof cur === 'string' && remap.has(cur) && hops < 10000) {
        cur = remap.get(cur);
        hops++;
      }
      return cur;
    }
    function clean(blocks) {
      return blocks.map((b) => {
        if (!b || typeof b !== 'object' || Array.isArray(b)) return b;
        const d = { ...b };
        if (typeof d.type === 'string' && UNSUPPORTED_BLOCKS.has(d.type)) {
          return { type: 'text', text: `[${d.type} omitted]` };
        }
        if (Array.isArray(d.content)) d.content = clean(d.content);
        return d;
      });
    }
    let out = '';
    for (const line of data.split('\n')) {
      if (!line.trim()) continue;
      let o;
      try {
        o = JSON.parse(line);
      } catch {
        continue;
      }
      if (!o || typeof o !== 'object' || Array.isArray(o)) continue;
      if (!keep.has(o.type || '')) {
        if (typeof o.uuid === 'string') {
          remap.set(o.uuid, o.parentUuid !== undefined ? o.parentUuid : null);
        }
        continue;
      }
      if (typeof o.parentUuid === 'string') o.parentUuid = root(o.parentUuid);
      if (o.message && typeof o.message === 'object' && Array.isArray(o.message.content)) {
        o.message = { ...o.message, content: clean(o.message.content) };
      }
      out += JSON.stringify(o) + '\n';
    }
    const dir = sessionIndex.folderFor(projectPath);
    try {
      fs.mkdirSync(dir, { recursive: true });
    } catch {}
    const dst = path.join(dir, s.id + '.jsonl');
    if (exists(dst)) return true; // already continued once
    try {
      fs.writeFileSync(dst, out);
      return true;
    } catch {
      return false;
    }
  }

  return {
    claudeDir,
    claudeProjects,
    homeMemory,
    cacheFile,
    overridesFile,
    importConfig,
    linkMemory,
    overrides,
    setOverride,
    assign,
    actions,
    copyForResume,
  };
}

module.exports = { createClaudeImport, SKIPPED_SKILLS, UNSUPPORTED_BLOCKS };
