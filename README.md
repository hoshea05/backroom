# Backroom

A small native macOS app that runs **Claude Code on cheaper models** (DeepSeek by default)
and adds one **Effort** switch: on Thorough, every change is planned, reviewed by several
parallel reviewers and judged before it counts as done. No Anthropic account is used.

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
- **Effort** (thinking depth follows it):

  | Effort | What happens |
  |---|---|
  | Quick | Just do it. For questions and small edits. |
  | Standard (default) | Short plan → build → one reviewer on the pro model. |
  | Thorough | Pro plan → 2 plan reviewers → build and test → 3 parallel reviewers (correctness, project rules, security) → pro verdict → ≤2 fix rounds. |
  | Max | Pro model does the work → plan reviewed with rebuttals → **you approve the plan** → tests first → 2 pro + 2 fast reviewers with a debate round → ≤3 fix rounds → fresh pro acceptance check against the request. |

- **Mode** (menu next to Send, changeable any time, even mid-task): Ask, Auto-edit (edits
  without asking), Plan (read-only, ends with a plan to approve), Full auto.
- **Claude Code conversations appear inside the matching project** (marked "Claude"): ones
  that ran in the project folder, or whose assistant actions touched the project path at
  least 3 times. Anything that touched a blocked folder is hidden. They open read-only;
  **Continue** copies only the conversation (no attachments, account ids or request logs)
  into Backroom. The original is never changed.
- **Import from Claude Code** (Settings): links your global `CLAUDE.md`, subagents, skills and
  memory into `~/.claude-ds`.
- **Providers** (Settings → Providers): DeepSeek, local Ollama, or any Anthropic-compatible
  endpoint: base URL, models (main / pro / fast), API key (Keychain), prices. Switch from the
  toolbar.
- Replies render Markdown (headings, lists, tables, code blocks, quotes). **FAQ** (⌘?) explains
  the Effort levels with the active provider's model names.
- **Claude-style input:** Return sends, Shift+Return adds a line (Return while typing with an
  input method only confirms the text), paste or drop screenshots, `/` shows commands
  (skills, `/compact`, `/clear`…), Esc stops, ⌘N starts a new session.
- **Info panel** (right): folder, provider, model, DeepSeek balance, session tokens, cache hit,
  cost estimate, active time, context used with a **Compact** button, and files changed.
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
./scripts/build-app.sh --install  # builds dist/Backroom.app and copies it to ~/Applications
```
Terminal alternative: `./scripts/dsc <project-folder>` runs the same setup in the terminal.

## Privacy
- Model traffic goes only to the active provider. Claude Code's telemetry, error reporting and
  auto-update are turned off in `~/.claude-ds/settings.json`.
- Backroom itself sends nothing anywhere. Its data (projects, providers, blocked folders,
  indexes) lives in `~/.claude-ds`.

## License
MIT
