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
The Windows app is still at 0.5.0, so what is marked macOS, and the numbers below, may differ there.
- **Projects are pages:** switch projects from the row of tabs across the top of the window (macOS: one
  click per project, drag a tab sideways to reorder, a **☰** button lists all of them with badges and paths,
  all under a single **Backroom** title bar; Windows: the sidebar list) and
  the whole window shows its Triage, its threads, its board and its page. Old conversations are folded away; coming
  back to **General** reopens the General conversation you were last in (a running one keeps going).
- **Triage is the only one you talk to:** say what you want done. It splits the work into tasks, decides who does
  each (coder, researcher, reviewer or tester), and speaks up by itself when there is progress, when something is stuck and when
  it is finished. You answer when it matters and click **Merge**. On macOS it passes your words and pictures on to the agent,
  checks the result against them, and stops a task when you say so.
- **Threads (macOS):** Triage is always on the left. The panel on the right lists every piece of work by what it needs:
  **Needs you**, **Working**, **Next**, **Later** and **Done**. A click opens a thread there, with its live steps and its own
  chat, and Triage stays beside it. A question with a few answers is answered on its row, and **Merge** is one click. On
  Windows the same lanes are in the sidebar.
- **Board:** the same work in columns. On macOS every card can be dragged to another column, and each drop does what it means
  (an item handed to Triage, a waiting task started, a working one stopped, a closed one reopened or merged). A click on a card
  shows its details: title, number, role, state, dates, progress, a note of several lines, and its actions. The timeline at the
  top holds the dates you have named yourself. The columns tighten to fit the window and scroll sideways when they cannot.
- **Look (macOS):** light mode is **Daylight Native** (plain white, warm orange accent) and dark mode is **Ink** — flat
  matte blue-black surfaces, hairline borders and an ice-blue accent, with no glow.
- **Tasks:** an agent works in its own git worktree and branch; your project folder stays as it is.
  **Changes** shows the result file by file, a click on a line leaves a comment for the agent, and
  **Merge** puts it on your branch as one commit (needs git 2.38 or later; nothing is pushed) and removes the task's branch.
  A conflict goes back to the agent by itself.
- **Asks only when it matters:** small decisions are its own. After 8 minutes or 400 changed lines
  it compares its work with your request before it goes on, and after 30 minutes without you it waits. Larger tasks
  run in parts, and Backroom runs the project's check after each. **Stops → After every part** waits for you instead.
  On macOS the task's plan is a progress card above the input: while a part runs it folds to a compact row (parts
  checked, the current one highlighted, time and lines used), and a click opens every part with what each one did.
- **Effort** is how deep the model thinks: **Auto** is Low for ordinary work, which costs least, and Max for clearly
  hard work; or pick Low, High or Max.
- **Model choice:** each task and conversation can use **Auto**, **Main** or **Pro** (DeepSeek's `deepseek-v4-pro`). On macOS Auto
  stays on the main model, also for hard work: DeepSeek's Pro is now the older one, and costs about 3–8× as much. Pro is used
  where you choose it or ask Triage for it, and such a task waits as **Allow Pro?** until you pick **Start on Main** or
  **Start on Pro** (Settings → General turns this off). Providers without a Pro model never switch.
- **Project page:** the accepted setup and notes are easy to scan (rules as a list, commands on one line with copy), and a
  **Progress** tracker keeps your notes with what each task did.
- **Incognito:** a conversation in General that is not saved and uses no memory. Files it changes
  stay changed, and its cost counts as usual.
- **Side chat:** each conversation and task has its own small side chat with its own saved history (⌘; or `/btw`).
  It never enters the conversation.
- **Messages while it works** are read after the current step; **Send now** does not wait.
- **Conversations:** move them between projects, get short AI titles, and
  continue the ones you started in Claude Code (the original is never changed).
- **Permission modes:** **Auto** (a fast model checks each command; pushes, uploads, deletes outside
  the project and anything unclear are asked), **Plan**, and **Bypass** (turned on in Settings).
- **Streaming replies** that fold tool calls into one line, with approval and question cards.
- **Attachments:** paste, drop or pick images, files and folders.
- **Balance (macOS):** always in the title bar, with about how many hours of work it is enough for. A click shows how full the
  conversation is, with **Compact**, and the threads that cost the most this week. The Windows app has these numbers in an info panel.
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
