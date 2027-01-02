# Backroom

A small desktop app for Windows (Electron) that runs **Claude Code on cheaper models** (DeepSeek by default)
and keeps them from drifting: Claude works on by itself, asks only when it matters, and has to check
its own work every few minutes. No Anthropic account is used.

Why: frontier tokens are expensive. A cheaper model that plans, gets reviewed and fixes its
own mistakes often matches a single pass of a stronger model, at a fraction of the cost.
Claude Code already is a great harness (permissions, tools, skills, project `CLAUDE.md`,
subagents), and DeepSeek officially supports it through an Anthropic-compatible endpoint, so
Backroom reuses it instead of reinventing it.

## Features
The Mac app does the same.
- **Projects are tabs:** pick one at the top and the whole window shows it: Triage on the left, and a panel beside it with the
  project's threads, its board and its page. The panel folds away.
- **Triage is the only one you talk to:** say what you want done. It splits the work into tasks, decides who does each
  (coder, researcher, reviewer, tester, or the project's own specialists), and speaks up by itself when there is
  progress, when something is stuck, and when it is finished. You answer when it matters and click **Merge**.
- **Board:** the same threads in columns: what needs you, is under way, comes next, was left for later, and is done. Drag a card and the
  work starts, stops or is merged. Triage keeps the rest from your conversation. A timeline appears only for dates you have named yourself.
- **Tasks:** an agent works in its own git worktree and branch; your project folder stays as it is.
  **Changes** shows the result file by file, a click on a line leaves a comment for the agent, and
  **Merge** puts it on your branch as one commit (needs git 2.38 or later; nothing is pushed).
- **Asks only when it matters:** small decisions are its own. After 8 minutes or 400 changed lines
  it compares its work with your request before it goes on, and after 30 minutes without you it waits. Larger tasks
  run in parts, and Backroom runs the project's check after each. **Stops → After every part** waits for you instead.
- **Effort** is how deep the model thinks: **Auto** rates each message and part, or pick Low, High or Max. **Model** is the main one, or Pro
  where you choose it.
- **Incognito:** a conversation in General that is not saved and uses no memory. Files it changes
  stay changed, and its cost counts as usual.
- **Side chat:** ask about a conversation without adding to it. It is kept with the conversation.
- **Messages while it works** are read after the current step; **Send now** does not wait.
- **Conversations:** move them between projects, get short AI titles, and
  continue the ones you started in Claude Code (the original is never changed).
- **Permission modes:** **Auto** (a fast model checks each command; pushes, uploads, deletes outside
  the project and anything unclear are asked), **Plan**, and **Bypass** (turned on in Settings).
- **Streaming replies** that fold tool calls into one line, with approval and question cards.
- **Attachments:** paste, drop or pick images, files and folders.
- **Balance** in the title bar, with the hours of work it lasts. A click shows the conversation's length with **Compact**, its cost, and the
  threads that cost the most.
- **Costs and Bill:** every turn with its tokens and cost. Import DeepSeek's monthly export to see which hours agree with
  the bill, and why the others may not.
- **Weekly Report:** a draft of a project's week on one page, from its tasks and git. No model writes it.
- **Providers:** DeepSeek, local Ollama, or any Anthropic-compatible endpoint, with your own prices.
- **Blocked folders** (`blocked-paths.txt`) are refused and their conversations hidden.

## Setup
The app is in `windows/`; its settings and data are in `%USERPROFILE%\.claude-ds`, tasks in `%USERPROFILE%\.backroom`.
1. Install [Git for Windows](https://git-scm.com/downloads/win) 2.38 or newer (tasks need it) and Claude Code for Windows (for example `irm https://claude.ai/install.ps1 | iex`), and reopen the terminal.
2. In PowerShell, from the repo: `powershell -ExecutionPolicy Bypass -File scripts\setup-ds-config.ps1`.
3. Get the app: download the Windows installer (`Backroom.Setup.<version>.exe`) from
   the GitHub **Releases** page, or run from source with Node 22+: `cd windows && npm ci && npm start`. Build the installer with `npm run dist`.
4. Add the DeepSeek key in Settings → Providers; it is stored encrypted (Windows DPAPI) in `%USERPROFILE%\.claude-ds\backroom-keys.json`.

Differences from the Mac app: the key reaches Claude Code through `ANTHROPIC_API_KEY` instead of a Keychain helper, the
rules for agents reach it through `--append-system-prompt-file`, Settings and FAQ open as dialogs, and the taskbar button shows a mark when a task needs you or is done.
Tests: `cd windows && npm test` (Node) and `npm run smoke` (Electron end-to-end, needs a desktop session).

## Privacy
- Model traffic goes only to the active provider. Claude Code's telemetry, error reporting and
  auto-update are turned off in `~/.claude-ds/settings.json`.
- Backroom itself sends nothing anywhere. Its data (projects, providers, blocked folders,
  indexes) lives in `~/.claude-ds`, task copies and project setups in `~/.backroom`.

## Development
Commit, release and deploy rules: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## License
MIT
