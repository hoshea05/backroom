# Backroom

A small desktop app (native macOS, Electron on Windows) that runs **Claude Code on cheaper models** (DeepSeek by default)
and adds one **Effort** switch: on Thorough, changes get a short plan, tests, and a fast
reviewer when the diff is over a few lines; on Standard the main model does the same work
without a reviewer, for speed. No Anthropic account is used.

Why: frontier tokens are expensive. A cheaper model that plans, gets reviewed and fixes its
own mistakes often matches a single pass of a stronger model, at a fraction of the cost.
Claude Code already is a great harness (permissions, tools, skills, project `CLAUDE.md`,
subagents), and DeepSeek officially supports it through an Anthropic-compatible endpoint, so
Backroom reuses it instead of reinventing it.

## Features (v0.1)
- **Sidebar like the Claude app:** General (conversations not tied to a project) and your
  projects, each with its conversations underneath. **New Session** starts in General; drag a
  conversation onto a project (or right-click → Move to). Drag projects to reorder; Delete key
  removes a conversation (Backroom ones go to the Trash, Claude ones are hidden).
  New conversations get a short AI title after the first answer; right-click →
  **Summarize Title** / **Summarize All Titles** for older ones.
- **Effort** (thinking depth follows it):

  | Effort | What happens | Use it for |
  |---|---|---|
  | Quick | Just do it (low thinking), one-line progress notes. | questions, one-line fixes, running a script |
  | Standard (default) | Direction card if unclear → 2-line plan → build and test → re-reads its own diff once (no reviewer subagent), low thinking. | everyday changes, small fixes |
  | Thorough | Direction card if unclear → short plan → build → 1 fast reviewer on the diff (only if files changed), medium thinking. | everyday changes, small features |

- **Permission modes** (chip next to Send, menu like Claude Code's, changeable
  mid-task): **Auto** (the app asks the provider's fast model whether each command is low-risk;
  pushes, uploads, deletes outside the project, sudo, keys and release scripts are asked;
  failures ask), Plan, and Bypass (enable in Settings). Claude Code's own
  auto mode needs Anthropic's safety check, which does not run on other providers.
- **Attachments:** 📎 button, paste, or drop anywhere: images go inline (shown as thumbnails),
  other files and folders are passed by path for the model to read.
- **Claude Code conversations appear inside the matching project** (marked "Claude"): ones
  that ran in the project folder, or whose assistant actions touched the project path at
  least 3 times. Anything that touched a blocked folder is hidden. They open read-only;
  **Continue** copies only the conversation (no attachments, account ids or request logs)
  into Backroom. The original is never changed.
- **Import from Claude Code** (Settings): links your global `CLAUDE.md`, subagents, skills and
  memory into `~/.claude-ds`.
- **Providers** (Settings → Providers): DeepSeek, local Ollama, or any Anthropic-compatible
  endpoint: base URL, models (main / pro / fast), API key (Keychain), prices. Switch in
  Settings → Providers (on Windows the toolbar slot is the terminal selector).
- **FAQ** (⌘?) explains
  the Effort levels with the active provider's model names.
- **Claude-style input:** Return sends (while a reply is running, it queues the message instead:
  queued messages sit above the input and send one after another, with Resume / Clear after a
  Stop or error), Shift+Return adds a line (Return while typing with an
  input method only confirms the text), `/` shows commands
  (skills, `/compact`, `/clear`…), Esc stops, ⌘N starts a new session.
- **Info panel** (right): folder, provider, model, DeepSeek balance, session tokens, cache hit,
  cost estimate, active time, context used with a **Compact** button and an **Auto-compact at** setting (Auto picks 250K–400K
  from how many steps your turns take), running tools / background commands with elapsed time,
  and files changed.
- Replies are rendered with [MarkdownUI](https://github.com/gonzalezreal/swift-markdown-ui) (remote images are never fetched); consecutive tool calls fold into one line ("Ran 3 commands") that expands on click.
- Streaming chat with tool calls, and an **approval bar** for every action Claude Code would
  ask about (Allow / Deny / Allow all edits this task).
- Dock badge when a task finishes in the background. Blocked folders (`blocked-paths.txt`) are refused.

## Requirements
- macOS 14+, Xcode command line tools (Swift 5.9+)
- Claude Code CLI (`claude`) installed
- A DeepSeek API key (or another Anthropic-compatible endpoint)

## Setup
```sh
security add-generic-password -s deepseek-api-key -a "$USER" -w   # paste key
./scripts/setup-ds-config.sh      # creates ~/.claude-ds (your ~/.claude is untouched)
./scripts/build-app.sh --install  # builds dist/Backroom.app and copies it to /Applications
```
Terminal alternative: `./scripts/dsc <project-folder>` runs the same setup in the terminal.

## Windows
The same app lives in `windows/` (Electron) and shares the same `~/.claude-ds` state files on Windows (`%USERPROFILE%\.claude-ds`).
1. Install Claude Code for Windows (for example `irm https://claude.ai/install.ps1 | iex`) and reopen the terminal.
2. In PowerShell, from the repo: `powershell -ExecutionPolicy Bypass -File scripts\setup-ds-config.ps1`.
3. Get the app: download the Windows installer (`Backroom.Setup.<version>.exe`) from
   the GitHub **Releases** page, or run from source with Node 22+: `cd windows && npm ci && npm start`. Build the installer with `npm run dist`.
4. Add the DeepSeek key in Settings → Providers; it is stored encrypted (Windows DPAPI) in `%USERPROFILE%\.claude-ds\backroom-keys.json`.

**Remote terminals (Windows, Tailscale):** every Backroom can host the app for another machine
on the same Tailscale network. Turn on Settings → **Remote access (Tailscale)** on the machine to
control (it listens only on its Tailscale address), then pick it from the terminal selector in
the toolbar (the slot the provider dropdown used to take). The window then shows that machine's
projects, conversations, chat and info panel; this PC's tasks keep running in the background.
Works between the Windows and Mac apps; connected machines also share their daily spend maps
so the balance ETA in the info panel is one estimate covering both.

Windows differences: the key reaches Claude Code through `ANTHROPIC_API_KEY` instead of a Keychain helper, the review
protocol reaches it through `--append-system-prompt-file`, Settings and FAQ open as dialogs, and there is no taskbar badge.
Tests: `cd windows && npm test` (Node) and `npm run smoke` (Electron end-to-end, needs a desktop session).

## Privacy
- Model traffic goes only to the active provider. Claude Code's telemetry, error reporting and
  auto-update are turned off in `~/.claude-ds/settings.json`.
- Backroom itself sends nothing anywhere. Its data (projects, providers, blocked folders,
  indexes) lives in `~/.claude-ds`.

## Development
Commit, release and deploy rules: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## License
MIT
