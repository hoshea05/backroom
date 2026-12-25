'use strict';
// What Backroom knows about a project: proposed by its chat, accepted by the owner, and given to
// every agent that works there. Kept outside the project, so a repository gets no extra files
// and every worktree has it. Mirrors ProjectTeam.swift.
//
// A team is { summary, notes, check, setupCommand, baseBranch, roles }; a role is a sub-agent:
// { name, description, prompt, tools } (tools null = all).

const fs = require('fs');
const path = require('path');
const { writeJson } = require('./jsonfile');
const { EDIT_TOOLS } = require('./models');
const { slugName, roleLabel } = require('./taskstore');

const TEXTS = ['summary', 'notes', 'check', 'setupCommand', 'baseBranch'];

// Every project has these besides the coder, unless its setup or repository brings its own.
const BUILT_IN = [
  {
    name: 'researcher',
    description: 'finds something out, in the code or on the web, and reports it. Changes no files.',
    prompt:
      'Find out what the request asks and change no files. Read the code and the documents yourself; use the web when the answer ' +
      'is not in the project. Your last message is the result: the answer first, then what it rests on (file and line, command ' +
      'and output, or link), then what you could not find out. The reader has not seen your work.',
  },
  {
    name: 'reviewer',
    description: 'looks for mistakes in the changes of a task before they are merged. Changes no files.',
    prompt:
      'Look for real mistakes in the changes you are pointed to, and change no files. Read the whole diff and the code around it, ' +
      'and compare it with what was asked. For every finding give the file and line, what goes wrong and when. Try to prove it; ' +
      'leave out taste and guesses. Your last message is the result: is it fine to merge, then the findings, worst first.',
  },
  {
    name: 'tester',
    description: 'writes tests that are missing, or tries out a change and reports what it saw.',
    prompt:
      'Test what the request names, the way this project tests. Run what you write and quote the real result. If a test shows a ' +
      'mistake in the code, report it with the steps to see it; do not change the test to make it pass, and do not fix the code ' +
      'unless the request says so.',
  },
];
// These only answer: without a changed file there is nothing left for the owner to do.
const ANSWERING = new Set(['researcher', 'reviewer', 'tester']);

function emptyTeam() {
  return { summary: '', notes: '', check: '', setupCommand: '', baseBranch: '', roles: [] };
}

// A model writes this file: what is missing is left empty, what cannot work is refused.
function cleanTeam(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new Error('It is not a JSON object.');
  const team = emptyTeam();
  for (const k of TEXTS) {
    if (raw[k] === undefined || raw[k] === null) continue;
    if (typeof raw[k] !== 'string') throw new Error(`"${k}" is not a text.`);
    team[k] = raw[k].trim();
  }
  if (raw.roles !== undefined && raw.roles !== null && !Array.isArray(raw.roles)) throw new Error('"roles" is not a list.');
  const seen = new Set(['coder', 'triage', '']); // the coder and the project's chat are Backroom's own
  for (const r of raw.roles || []) {
    // One role that cannot be used must not cost the owner the whole setup.
    if (!r || typeof r.name !== 'string' || typeof r.prompt !== 'string') continue;
    const name = slugName(r.name);
    if (seen.has(name) || !r.prompt) continue;
    seen.add(name);
    const tools = (typeof r.tools === 'string' ? r.tools.split(',') : Array.isArray(r.tools) ? r.tools : []).map((t) => String(t).trim()).filter(Boolean);
    team.roles.push({ name, description: (typeof r.description === 'string' && r.description.trim()) || r.prompt.trim().split('\n')[0].slice(0, 120), prompt: r.prompt, tools: tools.length ? tools : null });
  }
  if (TEXTS.every((k) => !team[k]) && !team.roles.length) throw new Error('It has no summary and no roles.');
  return team;
}

// Someone has looked at the project; the owner's own notes alone do not count.
const isIntroduced = (team) => !!team && (!!team.summary || team.roles.length > 0);

// For Claude Code's `--agents`; null without roles.
function agentsJSON(team) {
  if (!team.roles.length) return null;
  const out = {};
  for (const r of team.roles) {
    out[r.name] = { description: r.description, prompt: r.prompt };
    if (!r.tools || !r.tools.length) continue;
    out[r.name].tools = r.tools;
    // It only reads and judges: that is where thinking pays.
    if (!r.tools.some((t) => EDIT_TOOLS.has(t))) out[r.name].effort = 'high';
  }
  return JSON.stringify(out);
}

// Appended to the system prompt of a conversation in this project. `role` is who it works as.
function teamPrompt(team, role) {
  const out = ['PROJECT (set up by the owner in the Backroom app):'];
  if (team.summary) out.push(team.summary);
  if (team.notes) out.push(team.notes);
  if (team.check) out.push('Check a change with: ' + team.check);
  const me = team.roles.find((r) => r.name === role);
  if (me) out.push(`You work as this project's ${roleLabel(role)}: ${me.prompt}`);
  const others = team.roles.filter((r) => r.name !== role);
  if (others.length) {
    out.push(
      'Sub-agents of this project, for the Agent tool. When the work fits one, use it instead of a general one:\n' +
        others.map((r) => `- ${r.name}: ${r.description}`).join('\n')
    );
  }
  return out.join('\n');
}

// Files under `~/.backroom/projects/<id>/`: `setup.json` is in use, `draft.json` is what the
// project's chat proposes and the owner has not accepted.
class TeamStore {
  constructor(paths) {
    this.root = path.join(paths.home, '.backroom', 'projects');
  }

  file(projectId) {
    return path.join(this.root, projectId.toLowerCase(), 'setup.json');
  }

  draftFile(projectId) {
    return path.join(this.root, projectId.toLowerCase(), 'draft.json');
  }

  // { team } or { error }; null = there is no such file.
  read(file) {
    let text;
    try {
      text = fs.readFileSync(file, 'utf8');
    } catch {
      return null;
    }
    try {
      return { team: cleanTeam(JSON.parse(text.replace(/^\uFEFF/, ''))) };
    } catch (err) {
      return { error: err.message };
    }
  }

  save(projectId, team) {
    return writeJson(this.file(projectId), team, { indent: 2 });
  }
}

// Sub-agents the project already has in `.claude/agents`; Claude Code loads those itself.
function ownAgents(projectPath) {
  const dir = path.join(projectPath, '.claude', 'agents');
  let files = [];
  try {
    files = fs.readdirSync(dir).filter((f) => f.endsWith('.md')).sort();
  } catch {}
  return files.flatMap((f) => {
    let text;
    try {
      text = fs.readFileSync(path.join(dir, f), 'utf8');
    } catch {
      return [];
    }
    const head = /^---\r?\n([\s\S]*?)\r?\n---/.exec(text);
    const field = (key) => ((head && new RegExp(`^${key}:(.*)$`, 'm').exec(head[1])) || [])[1];
    return [
      {
        name: (field('name') || '').trim() || f.slice(0, -3),
        description: (field('description') || '').replace(/^[ "'>|]+|[ "'>|\r]+$/g, ''),
        prompt: '',
        tools: null,
      },
    ];
  });
}

module.exports = { TeamStore, BUILT_IN, ANSWERING, emptyTeam, cleanTeam, isIntroduced, agentsJSON, teamPrompt, ownAgents };
