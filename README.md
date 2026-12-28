# Backroom

A small native macOS app that runs **Claude Code on cheaper models** (DeepSeek by default)
and keeps them from drifting: Claude works on by itself, asks only when it matters, and has to check
its own work every few minutes. No Anthropic account is used.

Why: frontier tokens are expensive. A cheaper model that plans, gets reviewed and fixes its
own mistakes often matches a single pass of a stronger model, at a fraction of the cost.
Claude Code already is a great harness (permissions, tools, skills, project `CLAUDE.md`,
subagents), and DeepSeek officially supports it through an Anthropic-compatible endpoint, so
Backroom reuses it instead of reinventing it.

## Features
- **Projects are pages:** a row of project tabs across the top of the window (⇧⌘P, or ⌘1–⌘9)
  turns the whole window to a project with one click: Triage, its board, its page, its tasks. Old
  conversations are folded under **History**. General holds conversations not tied to a project;
  right-click one → Move to. Its incognito sessions (⌥⌘N) are not saved. Drag projects in the
  ⇧⌘P list to reorder them; Delete key removes a conversation (Backroom ones go to the Trash,
  Claude ones are hidden).
- **Triage is the only one you talk to:** say what you want done. It splits the work into tasks, decides who does each
  (coder, researcher, reviewer, tester, or the project's own specialists), and speaks up by itself when there is
  progress, when something is stuck, and when it is finished. You answer when it matters and click **Merge**.
- **Board:** each project's list of what needs you, is under way, comes next, was left for later, and is done. Triage keeps it
  from the work and your conversation. A timeline appears only for dates you have named yourself.
- **Tasks** work in a git worktree and branch of their own, so your project folder stays as it is.
- **Changes** (⇧⌘D) shows what a task changed, file by file. Click a line to comment on it and send
  all comments to the agent. **Merge** puts the task on its base branch as one commit (needs git
  2.38 or later; nothing is pushed); **Discard** closes it and keeps its branch.
- **Side chat** (⌘; or `/btw`): ask about a conversation, also while Claude works, without adding to
  it. Claude answers from what it already knows and uses no tools.
- **Titles:** new conversations get a short AI title after the first answer; right-click →
  **Summarize Title** / **Summarize All Titles** for older ones.
- **Asks only when it matters:** small decisions are Claude's. After 8 minutes or 150 changed lines it compares its
  work with your request before it goes on, and after 30 minutes without you it waits. In a task, larger work runs in
  parts, and Backroom runs the project's check after each. **Stops → After every part** waits for you instead. The
  limits are in Settings → General.
- **Effort** is how deep the model thinks: **Auto** rates each message and part, or pick Low, High or Max.
- **Hard work on the Pro model:** on DeepSeek with a Pro model set, each task and conversation has a **Model** choice
  (**Auto / Main / Pro**), on the task page and in the … menu. **Auto** sends clearly hard work (High or Max thinking)
  to Pro and ordinary work stays on the main model; Triage assigns Pro only to genuinely hard problems (never UI, docs,
  broad edits, tests or reviews), and a task it marks Pro waits for your OK on its card before it starts (Settings →
  General). The agent can move the same session to Pro for a genuinely hard step and back. Other providers and
  providers without a Pro model never change. The info panel shows the model in use.
- **Permission modes** (in the … menu, changeable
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
  endpoint: base URL, models (main / pro / fast), API key (Keychain), prices. Switch there too.
  Pro is used for hard work on DeepSeek when set to a different model than Main.
- **Manual** (⌘?): the [pages in docs/manual](docs/manual/README.md) (Chinese), inside the app. **FAQ** (Help menu)
  explains which models do the work, with the active provider's names.
- **Claude-style input:** Return sends. While Claude works, the message is read after the current
  step of the same turn; ⌘↩ or **Send now** does not wait. Commands such as `/compact` run at the
  end of the turn. Shift+Return adds a line (Return while typing with an
  input method only confirms the text), `/` shows commands
  (skills, `/compact`, `/clear`…), Esc stops, ⌘N starts new work, ⇧⌘N a new session in General.
- **Info panel** (right): folder, provider, model, DeepSeek balance, session tokens, cache hit,
  cost estimate, active time, context used with a **Compact** button and an **Auto-compact at** setting (Auto picks 250K–400K
  from how many steps your turns take), running tools / background commands with elapsed time,
  and files changed.
- Replies are parsed with [cmark-gfm](https://github.com/swiftlang/swift-cmark) and shown as native text (remote images are never fetched); consecutive tool calls fold into one line ("Ran 3 commands") that expands on click.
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

## Privacy
- Model traffic goes only to the active provider. Claude Code's telemetry, error reporting and
  auto-update are turned off in `~/.claude-ds/settings.json`.
- Backroom itself sends nothing anywhere. Its data (projects, providers, blocked folders,
  indexes) lives in `~/.claude-ds`.

## Development
Commit, release and deploy rules: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## License
MIT
