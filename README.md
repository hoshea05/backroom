# Backroom

A small native macOS app that runs **Claude Code on cheaper models** (DeepSeek by default)
and adds one **Effort** switch: on Thorough, changes get a short plan, tests, and a fast
reviewer when the diff is over a few lines; on Standard the main model does the same work
without a reviewer, for speed. No Anthropic account is used.

Why: frontier tokens are expensive. A cheaper model that plans, gets reviewed and fixes its
own mistakes often matches a single pass of a stronger model, at a fraction of the cost.
Claude Code already is a great harness (permissions, tools, skills, project `CLAUDE.md`,
subagents), and DeepSeek officially supports it through an Anthropic-compatible endpoint, so
Backroom reuses it instead of reinventing it.

## Features
- **Projects are pages:** the project picker in the top left corner (⇧⌘P, or ⌘1–⌘9) turns the
  whole window to a project: its team, its tasks, its conversations. Old conversations are folded
  under **History**. General holds conversations not tied to a project; right-click one → Move to.
  Drag projects in the picker to reorder them; Delete key removes a conversation (Backroom ones go
  to the Trash, Claude ones are hidden).
- **Triage** introduces a new project: it reads it, asks a few questions and proposes sub-agents
  (such as a reviewer) and what they must know. You accept it before it is used.
- **Tasks:** **New** (⌘N) gives an agent its own git worktree and branch, so several work at once
  and your project folder stays as it is.
- **Changes** (⇧⌘D) shows what a task changed, file by file. Click a line to comment on it and send
  all comments to the agent. **Merge** puts the task on its base branch as one commit (needs git
  2.38 or later; nothing is pushed); **Discard** closes it and keeps its branch.
- **Side chat** (⌘; or `/btw`): ask about a conversation, also while Claude works, without adding to
  it. Claude answers from what it already knows and uses no tools.
- **Titles:** new conversations get a short AI title after the first answer; right-click →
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
  Settings → Providers (the toolbar slot is the terminal selector).
- **Manual** (⌘?): the [pages in docs/manual](docs/manual/README.md) (Chinese), inside the app. **FAQ** (Help menu)
  explains the Effort levels with the active provider's model names.
- **Claude-style input:** Return sends. While Claude works, the message is read after the current
  step of the same turn; ⌘↩ or **Send now** does not wait. Commands such as `/compact` run at the
  end of the turn. Shift+Return adds a line (Return while typing with an
  input method only confirms the text), `/` shows commands
  (skills, `/compact`, `/clear`…), Esc stops, ⌘N starts new work, ⇧⌘N a new session in General.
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

**Remote terminals (Tailscale):** every Backroom can host the app for another machine on the
same Tailscale network. Turn on Settings → **Remote access (Tailscale)** on the machine to
control (it listens only on its Tailscale address), then pick it from the terminal selector in
the toolbar (the slot the provider dropdown used to take). The window then shows that
machine's projects, conversations, chat and info panel; this Mac's tasks keep running in the
background. Works between the Mac and Windows apps. Connected machines also share their daily
spend maps so the balance ETA in the info panel is one estimate covering both.

## Privacy
- Model traffic goes only to the active provider. Claude Code's telemetry, error reporting and
  auto-update are turned off in `~/.claude-ds/settings.json`.
- Backroom itself sends nothing anywhere. Its data (projects, providers, blocked folders,
  indexes) lives in `~/.claude-ds`.

## Development
Commit, release and deploy rules: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## License
MIT
