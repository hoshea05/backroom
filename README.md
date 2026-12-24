# Backroom

A small desktop app for **macOS and Windows** that runs **Claude Code on cheaper models**
(DeepSeek by default). It shows your projects and conversations like the Claude app, asks before
risky actions, and keeps the model from drifting. On macOS it works on by itself, asks only when it
matters, and has to check its own work every few minutes. Several agents can work on one project at
once, each in its own copy of the code. No Anthropic account is used.

Why: frontier tokens are expensive. A cheaper model that plans, gets reviewed and fixes its
own mistakes often matches a single pass of a stronger model, at a fraction of the cost.
Claude Code already is a great harness (permissions, tools, skills, project `CLAUDE.md`,
subagents), and DeepSeek officially supports it through an Anthropic-compatible endpoint, so
Backroom reuses it instead of reinventing it.

## Manual (说明书)
**[使用说明书](https://github.com/hoshea05/backroom/blob/mac/dev/docs/manual/README.md)**: a page for each
part of Backroom, from installing to merging a task, in Chinese. It describes the macOS app and marks what
Windows does not have. On macOS it also opens inside the app (⌘?).

## Download
Get the newest version from [Releases](https://github.com/hoshea05/backroom/releases/latest):
- **macOS 14+:** `Backroom-<version>-mac.dmg`
- **Windows:** `Backroom.Setup.<version>.exe`

Each installer is standalone, so any older version can be installed too. The installers are not
signed by a registered developer, so the system may warn on first start (macOS: System Settings →
Privacy & Security → **Open Anyway**; Windows: **More info** → **Run anyway**).

## Setup
You need [Claude Code](https://code.claude.com/docs/en/setup) (`claude`) and a DeepSeek API key, or
another Anthropic-compatible endpoint. The setup script creates `~/.claude-ds`; your `~/.claude`
is untouched.

macOS:
```sh
git clone -b mac/dev https://github.com/hoshea05/backroom.git && cd backroom
./scripts/setup-ds-config.sh
```
Windows (PowerShell):
```powershell
git clone -b win/dev https://github.com/hoshea05/backroom.git; cd backroom
powershell -ExecutionPolicy Bypass -File scripts\setup-ds-config.ps1
```
Then open Backroom and add the key in Settings → **Providers**. It is kept in the macOS Keychain, or
encrypted with Windows DPAPI.

## Features
### macOS only (since 0.4.0)
- **Projects are pages:** pick a project in the top left corner and the whole window shows its chat,
  its page and its tasks. Old conversations are folded away.
- **One chat per project** (since 0.4.1): say what you want done. It splits the work into tasks, starts them, looks
  at the result and reports; you answer when it matters and click **Merge**.
- **Tasks:** an agent works in its own git worktree and branch; your project folder stays as it is.
  **Changes** shows the result file by file, a click on a line leaves a comment for the agent, and
  **Merge** puts it on your branch as one commit (needs git 2.38 or later; nothing is pushed).
- **Asks only when it matters** (since 0.4.1): small decisions are its own. After 8 minutes or 150 changed lines
  it compares its work with your request before it goes on, and after 30 minutes without you it waits. Larger tasks
  run in parts, and Backroom runs the project's check after each. **Stops → After every part** waits for you instead.
- **Effort** (since 0.4.1) is how deep the model thinks: **Auto** rates each message and part, or pick Low, High or Max.
- **Incognito** (since 0.4.1): a conversation in General (⌥⌘N) that is not saved and
  uses no memory. Files it changes stay changed, and its cost counts as usual.
- **Side chat:** ask about a conversation without adding to it.
- **Messages while it works** are read after the current step; **Send now** does not wait.

### Both apps
- **Projects and conversations:** move conversations between projects, get short AI titles, and
  continue conversations you started in Claude Code (the original is never changed).
- **Permission modes:** **Auto** (a fast model checks each command; pushes, uploads, deletes outside
  the project and anything unclear are asked), **Plan**, and **Bypass** (turned on in Settings).
- **Remote control over [Tailscale](https://tailscale.com):** pick another machine in the toolbar and
  the whole window shows and controls it, Mac and Windows in any combination. Off by default; see
  Privacy below.
- **Streaming replies** that fold tool calls into one line, with approval and question cards.
- **Message queue:** keep typing while a reply is running. On Windows, messages are sent one after
  another when the reply ends.
- **Attachments:** paste, drop or pick images, files and folders.
- **Info panel:** balance and when it runs out, tokens, cache hits, cost, context with **Compact**,
  running commands with a stop button, and changed files.
- **Providers:** DeepSeek, local Ollama, or any Anthropic-compatible endpoint, with your own prices.
- **Blocked folders** (`blocked-paths.txt`) are refused and their conversations hidden.

### Windows only
- **Effort** (thinking depth follows it):

  | Effort | What happens | Use it for |
  |---|---|---|
  | Quick | Just do it (low thinking), one-line progress notes. | questions, one-line fixes, running a script |
  | Standard (default) | Direction card if unclear → 2-line plan → build and test → re-reads its own diff once (no reviewer subagent), low thinking. | everyday changes, small fixes |
  | Thorough | Direction card if unclear → short plan → build → 1 fast reviewer on the diff (only if files changed), medium thinking. | everyday changes, small features |

The full list of changes is in each app's changelog:
[macOS](https://github.com/hoshea05/backroom/blob/mac/dev/CHANGELOG.md),
[Windows](https://github.com/hoshea05/backroom/blob/win/dev/CHANGELOG.md).

## Privacy
- Model traffic goes only to the active provider. Claude Code's telemetry, error reporting and
  auto-update are turned off in `~/.claude-ds/settings.json`.
- Backroom's own data (projects, providers, blocked folders, indexes) stays in `~/.claude-ds`; on
  macOS, task copies and project setups are in `~/.backroom`. It leaves the machine only through
  Remote access, to the machines you connect.
- **Remote access has no password of its own.** While it is on, every device that can reach the
  machine on your Tailscale network can control Backroom there. It listens on no other network.

## Repository
The two apps are separate code lines that are never merged:
- [`mac/dev`](https://github.com/hoshea05/backroom/tree/mac/dev): macOS app (SwiftUI)
- [`win/dev`](https://github.com/hoshea05/backroom/tree/win/dev): Windows app (Electron)
- `main`: this page, the [development rules](docs/DEVELOPMENT.md) and the release workflow; no app code

## License
MIT
