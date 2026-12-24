'use strict';
// Processes: finding `claude`, asking which options it knows, running a project's own commands,
// and ending a process with everything it started.

const fs = require('fs');
const path = require('path');
const { spawn, spawnSync } = require('child_process');
const { StringDecoder } = require('string_decoder');
const crossSpawnModule = require('cross-spawn');
const crossSpawn = crossSpawnModule.spawn || crossSpawnModule;

const isWin = process.platform === 'win32';

function findClaude(paths) {
  const home = paths.home;
  const candidates = [process.env.BACKROOM_CLAUDE_PATH];
  if (paths.isWin) {
    const appData = process.env.APPDATA || path.join(home, 'AppData', 'Roaming');
    candidates.push(
      path.join(home, '.local', 'bin', 'claude.exe'),
      path.join(home, '.local', 'bin', 'claude.cmd'),
      path.join(appData, 'npm', 'claude.cmd'),
      path.join(appData, 'npm', 'claude.exe'),
      path.join(home, '.claude', 'local', 'claude.exe')
    );
  } else {
    candidates.push(path.join(home, '.local', 'bin', 'claude'), '/opt/homebrew/bin/claude', '/usr/local/bin/claude');
  }
  const found = candidates.find((c) => c && fs.existsSync(c));
  if (found) return found;
  if (paths.isWin) {
    try {
      const r = spawnSync('where.exe', ['claude'], { encoding: 'utf8', windowsHide: true });
      const line = r.status === 0 && r.stdout.split(/\r?\n/).map((x) => x.trim()).find(Boolean);
      if (line && fs.existsSync(line)) return line;
    } catch {}
  }
  return null;
}

// Ends a process and what it started. `group`: it was started as the head of its own group, and is
// ended by force, since a command can ignore a polite request (on Windows it always is).
function killTree(child, { group = false } = {}) {
  if (!child || !child.pid) return;
  if (isWin) {
    try {
      const r = spawnSync('taskkill', ['/pid', String(child.pid), '/t', '/f'], { windowsHide: true, stdio: 'ignore' });
      if (r && r.status === 0) return;
    } catch {}
  }
  try {
    if (group && !isWin) process.kill(-child.pid, 'SIGKILL');
    else child.kill();
  } catch {}
}

// MARK: Options of the installed Claude Code

// Which newer options the installed Claude Code knows. An unknown option stops it from starting,
// so it is asked once per launch; until the answer is in, the option is left out.
class ClaudeFlags {
  constructor(known = null) {
    this.set(known || {});
    this.known = !!known;
  }

  set({ promptSnapshot = false, agents = false, agentsFile = false, effort = false, replayMessages = false, noPersistence = false }) {
    // The thinking depth is an option, which sub-agents can differ from.
    // replayMessages: it says when it has read a message, so one can be sent while it works.
    // noPersistence: it can run without saving the conversation, which incognito needs.
    Object.assign(this, { promptSnapshot, agents, agentsFile, effort, replayMessages, noPersistence });
  }

  static parse(help) {
    return {
      promptSnapshot: help.includes('--system-prompt-snapshot'),
      agents: help.includes('--agents '),
      agentsFile: help.includes('--agents <json-or-file>'),
      effort: help.includes('--effort '),
      replayMessages: help.includes('--replay-user-messages'),
      noPersistence: help.includes('--no-session-persistence'),
    };
  }

  // Asks at once, for the rare start that cannot wait for `probe`. Blocks for a moment.
  probeNow(claude) {
    if (this.known) return;
    const r = crossSpawnModule.sync(claude, ['--help'], { encoding: 'utf8', windowsHide: true, timeout: 20000 });
    if (!r.stdout) return;
    this.set(ClaudeFlags.parse(r.stdout));
    this.known = true;
  }

  // Reads `claude --help` once; resolves when the answer is in or cannot be had.
  probe(claude, spawnImpl = crossSpawn) {
    if (this.known || !claude) return Promise.resolve(this);
    if (!this.probing) {
      this.probing = new Promise((resolve) => {
        const done = (help) => {
          clearTimeout(timer);
          this.probing = null;
          if (help) {
            this.set(ClaudeFlags.parse(help));
            this.known = true;
          }
          resolve(this);
        };
        let text = '';
        let child = null;
        const timer = setTimeout(() => {
          killTree(child);
          done('');
        }, 20000);
        try {
          child = spawnImpl(claude, ['--help'], { stdio: ['ignore', 'pipe', 'ignore'], windowsHide: true });
          child.stdout.on('data', (d) => (text += d));
          child.on('error', () => done(''));
          child.on('close', () => done(text));
        } catch {
          done('');
        }
      });
    }
    return this.probing;
  }
}

// MARK: A project's own commands

// One job on a task's copy of the code: git work, the setup command or the project's check.
class Job {
  constructor() {
    this.stopped = false;
    this.child = null;
    // Settles when nothing is touching the worktree any more.
    this.done = Promise.resolve();
  }

  stop() {
    this.stopped = true;
    // What the shell started (npm, msbuild) has to stop too, or it keeps writing files.
    if (this.child) killTree(this.child, { group: true });
  }

  // Runs `command` in the shell and reports its output (the last few thousand characters) as it
  // comes. Resolves with the exit code, -1 when it could not run or was stopped.
  run(command, dir, onOutput = () => {}) {
    if (this.stopped) return Promise.resolve(-1);
    return new Promise((resolve) => {
      let text = '';
      let timer = null;
      const flush = () => {
        clearTimeout(timer);
        timer = null;
        onOutput(text);
      };
      const read = (stream) => {
        const decoder = new StringDecoder('utf8');
        stream.on('data', (d) => {
          text += decoder.write(d);
          if (text.length > 8000) text = text.slice(-6000);
          if (!timer) timer = setTimeout(flush, 200);
        });
      };
      let child;
      const end = (code) => {
        if (this.child !== child) return;
        this.child = null;
        flush();
        child.stdout.destroy();
        child.stderr.destroy();
        resolve(code);
      };
      try {
        child = spawn(command, { cwd: dir, shell: true, windowsHide: true, detached: !isWin, stdio: ['ignore', 'pipe', 'pipe'] });
      } catch (err) {
        onOutput(String(err.message || err));
        resolve(-1);
        return;
      }
      this.child = child;
      read(child.stdout);
      read(child.stderr);
      child.on('error', (err) => {
        text += err.message;
        end(-1);
      });
      // The command's end counts, not the pipe's: a server it left in the background keeps the
      // pipe open for good. The last output may still be on its way.
      child.on('exit', (code) => setTimeout(() => end(code === null ? -1 : code), 100));
    });
  }
}

module.exports = { crossSpawn, findClaude, killTree, ClaudeFlags, Job };
