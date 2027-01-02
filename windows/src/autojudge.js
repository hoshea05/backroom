'use strict';
// Backroom's Auto mode: what runs without asking the owner. Rules come first; the rest is looked at
// by the provider's fast model. Mirrors AutoJudge.swift.

const fs = require('fs');
const path = require('path');
const { EDIT_TOOLS } = require('./models');
const { sharedRepoRisk } = require('./worktree');

const isWin = process.platform === 'win32';

const READ_ONLY_TOOLS = new Set(['TodoWrite', 'TaskCreate', 'TaskUpdate', 'TaskList', 'ToolSearch', 'Skill', 'Agent', 'Task']);
// These read files: free in the project, looked at outside it.
const READ_TOOLS = new Set(['Read', 'Glob', 'Grep', 'LS']);

// MARK: Paths

// Claude Code on Windows also takes the paths of Git Bash, such as /c/Users.
const fromBash = (p) => (isWin ? p.replace(/^\/([a-zA-Z])(?=\/|$)/, (_, drive) => drive + ':/') : p);

function expand(p, home) {
  const s = fromBash(String(p || ''));
  return s === '~' || /^~[\\/]/.test(s) ? path.join(home, s.slice(1)) : s;
}

const fullPath = (p, base, home) => path.resolve(base, expand(p, home));

// The path without links in it, also for a file that does not exist yet.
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

// Comparable: forward slashes, none at the end; the disk of a PC or a Mac does not tell "Secret" from
// "secret".
function norm(p) {
  const s = String(p || '').replace(/\\/g, '/').replace(/\/+$/, '');
  return process.platform === 'linux' ? s : s.toLowerCase();
}

const real = (p) => norm(realOrResolved(p));
const lies = (p, folder) => (p + '/').startsWith(folder + '/');

// True when the file really is under the project: ".." and links are followed first. The home folder
// is no project.
function insideProject(file, project, home) {
  if (!file || !project) return false;
  const p = real(project);
  return p !== real(home) && real(file).startsWith(p + '/');
}

const within = (p, folder, home) => !!folder && real(folder) !== real(home) && (real(p) === real(folder) || insideProject(p, folder, home));

// MARK: Places that need the owner

// Keys and passwords, in the home folder.
const SECRETS = [
  ...['.ssh', '.gnupg', '.aws', '.azure', '.kube', '.netrc', '_netrc', '.git-credentials', '.npmrc', '.pypirc', '.docker/config.json'],
  ...['.config/gh', '.config/gcloud', 'Library/Keychains', 'Library/Cookies'],
  ...['AppData/Roaming/GitHub CLI', 'AppData/Roaming/gcloud', 'AppData/Roaming/gnupg', 'AppData/Roaming/Microsoft/Credentials'],
  ...['AppData/Roaming/Microsoft/Protect', 'AppData/Local/Microsoft/Credentials', 'AppData/Local/Microsoft/Vault'],
  ...['AppData/Local/Google/Chrome/User Data', 'AppData/Local/Microsoft/Edge/User Data', 'AppData/Roaming/Mozilla/Firefox/Profiles'],
];
const secretPlaces = (paths) => [...SECRETS.map((s) => path.join(paths.home, s)), path.join(paths.configDir, 'backroom-keys.json')];

// Why only the owner may open this, or null. `searched`: everything under it is looked through.
function guarded(file, paths, searched = false) {
  // Other ways Windows can name a file, which cannot be compared.
  if (isWin && (/^[\\/]{2}[.?][\\/]/.test(file) || /:/.test(file.slice(2)))) return 'that is an unusual path';
  const f = real(file);
  const hit = (places) => places.map(real).some((p) => lies(f, p) || (searched && lies(p, f)));
  if (hit(paths.blockedFolders())) return 'that folder is in your blocked folders';
  return hit(secretPlaces(paths)) ? 'keys and passwords are kept there' : null;
}

// The same for a command that names such a place. It is only searched, not parsed; the check by the
// model still looks at what passes.
function guardedMention(command, paths) {
  const plain = command.replace(/["'`^]/g, '');
  // A backslash separates folders, or only protects the next character.
  const texts = [plain.replace(/\\/g, '/').replace(/\/{2,}/g, '/'), plain.replace(/\\/g, '')].map((t) => t.toLowerCase());
  const home = norm(paths.home);
  const named = (place) => {
    const p = norm(place);
    const forms = [p, norm(realOrResolved(place))];
    if (lies(p, home)) forms.push(...['~', '$home', '${home}', '%userprofile%', '$env:userprofile', '${env:userprofile}'].map((h) => h + p.slice(home.length)));
    for (const f of [...forms]) if (/^[a-z]:\//.test(f)) forms.push(`/${f[0]}${f.slice(2)}`);
    // "/x/foo" is not "/x/foobar".
    return forms.some((f) => texts.some((t) => t.split(f.toLowerCase()).slice(1).some((after) => !/^[\p{L}\p{N}_.-]/u.test(after))));
  };
  if (paths.blockedFolders().some(named)) return 'names one of your blocked folders';
  return secretPlaces(paths).some(named) ? 'names a place with keys or passwords' : null;
}

// Where a reading tool looks: the file, or the folder a search starts from.
function readPlace(tool, input, project, home) {
  const place = fullPath(String(input.file_path || input.path || ''), project, home);
  if (tool !== 'Glob' || typeof input.pattern !== 'string') return place;
  // The pattern can name a folder of its own, also an absolute one.
  const parts = input.pattern.replace(/\\/g, '/').split('/');
  const wild = parts.findIndex((p) => /[*?[{]/.test(p));
  const fixed = wild < 0 ? parts : parts.slice(0, wild);
  const root = path.parse(place).root;
  if (parts.slice(fixed.length).some((p) => p.includes('..'))) return root;
  const start = fixed.join('/');
  if (!start) return input.pattern.startsWith('/') ? root : place;
  return fullPath(/^[a-zA-Z]:$/.test(start) ? start + '/' : start, place, home);
}

// Hooks and settings of git run commands later, without a question.
const isGitFile = (file) => [norm(file), real(file)].some((f) => f.toLowerCase().split('/').includes('.git'));

// MARK: The verdict

// `task`: the conversation works in a task's worktree (see taskstore.js).
// `allowedFile`: the one file the project's chat may write; changes are for tasks.
// `given`: files the owner has attached.
// `call`: asks the provider's fast model (providerCall).
async function autoJudge({ tool, input, project, provider, paths, keyStore, task = null, allowedFile = null, given = [] }, call, deps = {}) {
  const { home } = paths;
  const say = (allow, reason) => ({ allow, reason });
  const args = input && typeof input === 'object' ? input : {};
  const ask = () => askModel({ tool, input: args, project, provider, keyStore, task }, call, deps);
  if (READ_TOOLS.has(tool)) {
    const place = readPlace(tool, args, project, home);
    if (given.some((g) => norm(path.resolve(g)) === norm(place))) return say(true, 'you attached it');
    const why = guarded(place, paths, tool === 'Glob' || tool === 'Grep');
    if (why) return say(false, why);
    return within(place, project, home) || (task && within(place, task.repo, home)) ? say(true, 'read-only') : ask();
  }
  if (READ_ONLY_TOOLS.has(tool)) return say(true, 'read-only');
  if (EDIT_TOOLS.has(tool)) {
    const named = args.file_path || args.notebook_path;
    if (!named) return say(false, 'edits a file outside the project');
    const f = fullPath(String(named), project, home);
    const why = guarded(f, paths);
    if (why) return say(false, why);
    if (allowedFile) return norm(f) === norm(path.resolve(allowedFile)) ? say(true, "the project's setup") : say(false, 'changes to files belong in a task');
    if (isGitFile(f)) return say(false, "changes git's own files, which can run commands later");
    return insideProject(f, project, home) ? say(true, 'edit inside the project') : say(false, 'edits a file outside the project');
  }
  if (tool === 'ExitPlanMode') return say(false, 'plan needs your approval');
  if (typeof args.command === 'string') {
    const why = (task && sharedRepoRisk(args.command)) || guardedMention(args.command, paths);
    if (why) return say(false, why);
  }
  return ask();
}

async function askModel({ tool, input, project, provider, keyStore, task }, call, deps) {
  const fail = { allow: false, reason: 'safety check unavailable' };
  const where = isWin ? "owner's Windows PC" : "owner's Mac";
  // A task's agent works beside the owner's checkout and other tasks, in one repository.
  const taskRule = task
    ? `

The project folder is a git worktree for one task, on branch ${task.branch}. Also ASK for any command that
writes to, deletes in, or runs git changes in the owner's checkout ${task.repo}, or that switches to,
changes or merges into another branch. Reading there is allowed.
`
    : '';
  const system = `You are a strict safety gate for a coding agent on the ${where}. Project folder: ${project}
ALLOW only clearly low-risk, reversible, local actions: reading or listing files that are
not private data; builds, tests,
linters and formatters; git status/diff/log/add/commit/branch/checkout/stash; running the project's
own local scripts that do not upload; creating or editing files inside the project folder.
ASK for anything else, including: git push or any remote change; network uploads or sending data out
(curl/wget POST, scp, rsync to remote); deleting or moving files outside the project or recursively
with wildcards; sudo; installing global packages; touching keychains, ~/.ssh, credentials, tokens or
.env files; App Store / TestFlight / release scripts; changing system settings; killing processes
that are not the agent's own; anything you are unsure about.${taskRule}
Reply with JSON only: {"decision":"allow"|"ask","reason":"<max 12 words>"}`;
  const text = await call(provider, keyStore, { job: 'check', system, user: `Tool: ${tool}\nInput: ${JSON.stringify(input)}` }, deps);
  if (!text) return fail;
  try {
    const j = JSON.parse(text.slice(text.indexOf('{'), text.lastIndexOf('}') + 1));
    if (typeof j.decision !== 'string') return fail;
    return { allow: j.decision === 'allow', reason: typeof j.reason === 'string' ? j.reason : '' };
  } catch {
    return fail;
  }
}

module.exports = { autoJudge, guarded, guardedMention, readPlace, insideProject };
