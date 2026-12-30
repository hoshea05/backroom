# Backroom

A small desktop app for **macOS and Windows** that runs **Claude Code on cheaper models**
(DeepSeek by default). It shows your projects and conversations like the Claude app, asks before
risky actions, and keeps the model from drifting: it works on by itself, asks only when it
matters, and has to check its own work every few minutes. Several agents can work on one project at
once, each in its own copy of the code. No Anthropic account is used.

Why: frontier tokens are expensive. A cheaper model that plans, gets reviewed and fixes its
own mistakes often matches a single pass of a stronger model, at a fraction of the cost.
Claude Code already is a great harness (permissions, tools, skills, project `CLAUDE.md`,
subagents), and DeepSeek officially supports it through an Anthropic-compatible endpoint, so
Backroom reuses it instead of reinventing it.

## Manual (说明书)
**[使用说明书](https://github.com/hoshea05/backroom/blob/mac/dev/docs/manual/README.md)**: a page for each
part of Backroom, from installing to merging a task, in Chinese. It also opens inside the app (⌘? on macOS, F1 on Windows).

## Download
Get the newest version from [Releases](https://github.com/hoshea05/backroom/releases/latest):
- **macOS 14+:** `Backroom-<version>-mac.dmg`
- **Windows:** `Backroom.Setup.<version>.exe` (included in a release when the Windows line has the same version)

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
Both apps do the same.
- **Projects are pages:** switch projects from the row of tabs across the top of the window (macOS: one
  click per project, drag a tab sideways to reorder, a **☰** button lists all of them with badges and paths,
  all under a single **Backroom** title bar; Windows: the sidebar list) and
  the whole window shows its Triage, its board, its page and its tasks. Old conversations are folded away; coming
  back to **General** reopens the General conversation you were last in (a running one keeps going).
- **Triage is the only one you talk to:** say what you want done. It splits the work into tasks, decides who does
  each (coder, researcher, reviewer or tester), and speaks up by itself when there is progress, when something is stuck and when
  it is finished. You answer when it matters and click **Merge**.
- **Board:** a kanban work tracker with **Needs you**, **Working**, **Next**, **Later** and **Done** side by side, the same
  lanes as the sidebar. Clicking any card opens its details in a popover on the board — title, number, role, state, dates,
  progress and an editable note, with **Open task page** on a task card and **Move to Done / Move to Later**, **Set dates…**
  and **Remove** on an item — instead of jumping away. Every card can be dragged to another column: the card follows the
  pointer, the column that takes it shows where it will land, and each drop does what it means (an item handed to Triage,
  a waiting task started, a working one stopped, a closed one reopened or merged). Each card can carry your own note, a
  due-date chip (click to set or change it), and a stable per-project number (`#12`). On macOS the columns tighten to fit the
  window and scroll sideways when they cannot, the **Board coordinator** (its own chat per project, open by default) arranges
  the board, its pane resizes by dragging its edge, and the timeline sits at the top — collapsible, with a span picker — for
  the dates you have named yourself.
- **Look (macOS):** light mode is **Daylight Native** (plain white, warm orange accent) and dark mode is **Ink** — flat
  matte blue-black surfaces, hairline borders and an ice-blue accent, with no glow.
- **Tasks:** an agent works in its own git worktree and branch; your project folder stays as it is.
  **Changes** shows the result file by file, a click on a line leaves a comment for the agent, and
  **Merge** puts it on your branch as one commit (needs git 2.38 or later; nothing is pushed) and removes the task's branch.
  The Triage chat keeps at most one card, for the task that most needs you; other open tasks live in the sidebar with their
  state and one line of progress.
- **Asks only when it matters:** small decisions are its own. After 8 minutes or 150 changed lines
  it compares its work with your request before it goes on, and after 30 minutes without you it waits. Larger tasks
  run in parts, and Backroom runs the project's check after each. **Stops → After every part** waits for you instead.
  On macOS the task's plan is a progress card above the input: while a part runs it folds to a compact row (parts
  checked, the current one highlighted, time and lines used), and a click opens every part with what each one did.
- **Effort** is how deep the model thinks: **Auto** rates each message and part, or pick Low, High or Max.
- **Model choice:** each task and conversation can use **Auto**, **Main** or **Pro** (DeepSeek's `deepseek-v4-pro`). Auto sends
  clearly hard work to Pro and ordinary work to the main model; Triage keeps Pro for genuinely hard problems (it is told Pro
  costs about 3–8× the main model) and an agent can move the same conversation to Pro for a hard step and back. On macOS a
  Pro task Triage hands out waits on its card as **Allow Pro?** until you pick **Start on Main** or **Start on Pro**
  (Settings → General turns this off), a Pro task shows a cost badge, and a running one can switch to Auto. Other providers
  and providers without a Pro model never switch.
- **Project page:** the accepted setup and notes are easy to scan (rules as a list, commands on one line with copy), and a
  **Progress** tracker keeps your notes with what each task did.
- **Incognito:** a conversation in General that is not saved and uses no memory. Files it changes
  stay changed, and its cost counts as usual.
- **Side chat:** each conversation and task has its own small side chat with its own saved history, opened from its row in
  the sidebar (or ⌘; / `/btw`); it sits beside the info panel and never enters the conversation.
- **Messages while it works** are read after the current step; **Send now** does not wait.
- **Conversations:** move them between projects, get short AI titles, and
  continue the ones you started in Claude Code (the original is never changed).
- **Permission modes:** **Auto** (a fast model checks each command; pushes, uploads, deletes outside
  the project and anything unclear are asked), **Plan**, and **Bypass** (turned on in Settings).
- **Streaming replies** that fold tool calls into one line, with approval and question cards.
- **Attachments:** paste, drop or pick images, files and folders.
- **Info panel:** balance and when it runs out (reacts to today's spending pace as well as the recent average), tokens, cache hits, cost, context with **Compact**,
  running commands with a stop button, and changed files.
- **Costs and Bill:** every turn with its tokens and cost. Import DeepSeek's monthly export to compare them hour by hour, the
  finest the bill has.
- **Weekly report:** a draft of a project's week on one page, put together from its tasks and git, without a model.
- **Providers:** DeepSeek, local Ollama, or any Anthropic-compatible endpoint, with your own prices.
- **Blocked folders** (`blocked-paths.txt`) are refused and their conversations hidden.

The full list of changes is in each app's changelog:
[macOS](https://github.com/hoshea05/backroom/blob/mac/dev/CHANGELOG.md),
[Windows](https://github.com/hoshea05/backroom/blob/win/dev/CHANGELOG.md).

## Privacy
- Model traffic goes only to the active provider. Claude Code's telemetry, error reporting and
  auto-update are turned off in `~/.claude-ds/settings.json`.
- Backroom itself sends nothing anywhere. Its data (projects, providers, blocked folders, indexes) stays in
  `~/.claude-ds`; task copies and project setups are in `~/.backroom`.

## Repository
The two apps are separate code lines that are never merged:
- [`mac/dev`](https://github.com/hoshea05/backroom/tree/mac/dev): macOS app (SwiftUI)
- [`win/dev`](https://github.com/hoshea05/backroom/tree/win/dev): Windows app (Electron)
- `main`: this page, the [development rules](docs/DEVELOPMENT.md) and the release workflow; no app code

## License
MIT
