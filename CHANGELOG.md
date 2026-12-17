# Changelog

Changes collect under **Unreleased** and ship together. A release bumps the version in
`scripts/build-app.sh` (`VERSION`) and installs with `./scripts/build-app.sh --install`.
Released headings are never rewritten.

## [Unreleased]
### Added
- App icon: warm arch doorway with an amber slit of light on cream
  (`assets/AppIcon.svg`; `scripts/make-icon.sh` rebuilds `assets/AppIcon.icns`).
### Changed
- The Dock icon no longer bounces. While Backroom is in the background a quiet badge
  shows instead: **!** waits for your approval, **✓** a task finished.

## [0.2.0] - 2026-12-17
### Changed
- Permission mode menu: number keys removed (they did not work); click to pick.
- New session in a project: hover the project name and click **+** (like the Claude app).
  The extra "New Task" row inside each project is gone, so a new session shows once.
### Fixed
- Opening a long conversation no longer freezes the window: it loads in the background
  with a "Loading conversation…" indicator, then jumps to the newest message. Sending is
  held until it has loaded.
- Expanding or collapsing a project no longer draws old and new rows on top of each other.

## [0.1.0] - 2026-12-17
First version: Claude Code on DeepSeek (or Ollama / any Anthropic-compatible endpoint) in a
native window.
### Added
- Sidebar with General and projects; drag to reorder and move; Delete without confirmation.
- Claude Code conversations listed inside matching projects; Continue copies them over.
- Effort levels Quick / Standard / Thorough; permission modes Auto / Manual / Accept edits /
  Plan / Bypass, changeable mid-task.
- Attachments (paste, drop, 📎), Markdown replies, folded tool rows and "Thought for Ns".
- Info panel: balance, tokens, cost estimate, context with Compact, files changed.
- Settings: providers with Keychain keys, import from Claude Code, blocked folders; FAQ (⌘?).
- AI session titles: automatic after the first answer, plus Summarize Title / Summarize All
  Titles; default names cut to 24 characters.
### Fixed
- Chat and imported conversations open at the newest message and follow streaming replies.
- Drafts and attachments survive switching conversations.
- The approval bar no longer captures Esc / Return typed in the input.
- Return in the slash menu completes only commands that start with what you typed.
- Quitting stops running Claude Code processes.
