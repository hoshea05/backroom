# Backroom

A small native macOS app that runs **Claude Code on DeepSeek models** and adds a
**slow-cook** setting: the same task is planned, reviewed and argued over several times by
cheap models before it counts as done. No Anthropic account is used.

Why: frontier tokens are expensive. A cheaper model that plans, gets reviewed by several
parallel reviewers and fixes its own mistakes often matches a single pass of a stronger model,
at a fraction of the cost. Claude Code already is a great harness (permissions, tools, skills,
project `CLAUDE.md`, subagents), and DeepSeek officially supports it through an
Anthropic-compatible endpoint, so Backroom reuses it instead of reinventing it.

## Features (v0.1)
- Projects with their past conversations underneath (like the Claude app): open, continue,
  rename, move to Trash; projects can be renamed, reordered and removed from the list.
- **Providers** (Settings → Providers): DeepSeek, local Ollama, or any Anthropic-compatible
  endpoint. Edit base URL, models (main / pro / fast), API key (stored in the Keychain) and
  prices; switch the active one from the toolbar.
- **Import from Claude Code** (Settings → General, and the sidebar's "From Claude Code"):
  links your global `CLAUDE.md`, subagents, skills and memory into `~/.claude-ds`, and lists
  past Claude Code conversations by folder. Open one read-only, or **Continue** it on the
  active provider: Backroom copies only the conversation (no attachments, account ids or
  request logs) and never changes the original.
- Streaming chat with tool calls (commands, edited files) and their output.
- **Approval bar** for every action Claude Code would ask about: Allow / Deny /
  Allow all edits this task.
- **Slow-cook** level: Off, Light, Medium (default), Heavy. See below.
- Thinking effort: low / medium / high / max.
- Cost estimate in CNY from DeepSeek prices (off-peak half price is applied).
- Blocked folders: Backroom refuses to add or run in folders listed in `blocked-paths.txt`.

## Slow-cook levels
| Level | Plan | Plan review | Code review (parallel subagents) | Verdict | Fix rounds |
|---|---|---|---|---|---|
| Light | main model | none | 1 | main | 1 |
| Medium | v4-pro | 2 flash | 3 flash: correctness, project rules, security | v4-pro | ≤2 |
| Heavy | v4-pro | 3 flash + rebuttals | 3 flash + 1 v4-pro + debate | v4-pro | ≤3 |

The protocol is appended to Claude Code's system prompt (`Sources/Backroom/Models.swift`).
Pure questions, or a message containing "quick", skip the rounds.

## Requirements
- macOS 14+, Xcode command line tools (Swift 5.9+)
- Claude Code CLI (`claude`) installed
- A DeepSeek API key

## Setup
```sh
security add-generic-password -s deepseek-api-key -a "$USER" -w   # paste key
./scripts/setup-ds-config.sh      # creates ~/.claude-ds (your ~/.claude is untouched)
./scripts/build-app.sh --install  # builds dist/Backroom.app and copies it to ~/Applications
```
Terminal alternative: `./scripts/dsc <project-folder>` runs the same setup in the terminal.

## Privacy
- Model traffic goes to `api.deepseek.com` only. Telemetry, error reporting and auto-update
  of Claude Code are turned off in `~/.claude-ds/settings.json`.
- Backroom itself sends nothing anywhere. Project list and blocked folders live in `~/.claude-ds`.

## License
MIT
