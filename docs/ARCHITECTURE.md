# Architecture

```
Backroom.app (SwiftUI)
  └─ one `claude` process per project, started with
       CLAUDE_CONFIG_DIR=~/.claude-ds   (DeepSeek endpoint, own settings)
       -p --input-format stream-json --output-format stream-json --verbose
       --permission-prompt-tool stdio   (approvals come back to the app)
       --append-system-prompt <review protocol>     (Standard and Thorough)
       --settings <provider json>       (base URL, models, key helper of the active provider)
       --model <main model>             (a resumed conversation would keep its old model)
       --resume <session id>            (continue a saved conversation)
```

- `ClaudeSession.swift`: process lifecycle, writes user turns and `control_response`s to
  stdin, parses stdout events: `system/init` (session id), `assistant` (text, tool_use),
  `user` (tool_result), `control_request/can_use_tool` (approval), `result` (usage → cost).
- `Models.swift`: projects, Effort levels and their review protocol, pricing, blocked-folder check.
- `ContentView.swift`: sidebar, chat, approval bar, toolbar (level, thinking, New Task), settings.
- `Providers.swift`: provider profiles (`~/.claude-ds/backroom-providers.json`); keys in the
  login Keychain via `/usr/bin/security`, read by Claude Code's `apiKeyHelper`.
- `SessionIndex.swift`: lists past conversations from Claude Code's transcripts
  (`~/.claude-ds/projects/<slug>/*.jsonl`), custom titles, replay, move to Trash.
- `ClaudeImport.swift`: links ~/.claude config and memory; assigns Claude Code conversations
  to projects (cwd inside the project, or ≥3 mentions of the project path in the assistant's
  own text and tool inputs; injected memory/rules are ignored; anything touching a blocked
  folder is hidden; results cached in `backroom-claude-index.json`, manual moves in
  `backroom-claude-assign.json`); `copyForResume` keeps only user/assistant/system/summary lines,
  re-joins `parentUuid` links over dropped lines, and replaces block types the DeepSeek
  endpoint rejects (e.g. `tool_reference`) with a text note.
- `SettingsView.swift`: General and Providers tabs.
- `SelfTest.swift`: headless pipeline check used during development
  (`BACKROOM_SELFTEST_DIR=<empty dir> .build/debug/Backroom`).

Changing Effort or provider restarts the process on the same session, so the next
turn uses the new setting without losing the conversation.

## Windows port (`windows/`)
The Electron app in `windows/` mirrors the Swift sources file by file and uses the same
`~/.claude-ds` data files and Claude Code transcript format:

```
windows/
  main.js            Electron window, menu, IPC handlers (dialogs, shell, safeStorage keys)
  preload.js         contextBridge API: actions, state/session events, pure helper functions
  src/
    paths.js         Paths (blocked folders, ~ expansion)
    jsonfile.js      read/write small JSON files (written through a temp file)
    sessionview.js   paces session pushes to the window; sends only the changed tail of the items
    models.js        Effort, PermissionMode, Pricing, AutoCompact, AskUserQuestion, ListContinuation, SlashCommands
    providers.js     ProviderStore, KeyStore, Balance, ProviderCall, HandOff, TitleMaker, AutoJudge
    sessions.js      SessionIndex (list, replay history, excerpt/tail, rename/efforts, trash)
    claudeimport.js  ClaudeImport (config links/junctions, conversation assignment, copyForResume)
    tools.js         ToolMeta, StepBuilder rows/headline/live line, DisplayBlock grouping
                     (also loaded by the window, so no Node modules in it)
    session.js       ClaudeSession: spawns `claude` via cross-spawn, stream-json + partial deltas, approvals
    usage.js         UsageLog and the balance ETA; merges local + peer daily spend into one shared pace
    store.js         AppStore: projects, conversations, sessions, providers, balances
    tailscale.js     lists machines on the tailnet (`tailscale status --json`) and this PC's address
    host.js          embedded host: HTTP + SSE (/ping, /events, /rpc, /image), bound to the Tailscale IP only;
                     GET /events?patch=1 opts into incremental session snapshots: after the first full
                     snapshot (and any key change), session pushes are { key, state (no items), itemsFrom,
                     items } where items replaces the tail from itemsFrom onward; the event stream is
                     gzip-compressed when Accept-Encoding includes gzip; patch clients get user-image data
                     as "" placeholders and fetch raw bytes from GET /image?key=&item=&index= (item ids
                     matched case-insensitively); other clients get full snapshots with inline images.
                     RPC resyncSession resets baselines and pushes a full snapshot.
    remote.js        client for another machine's host (state/session stream + RPC); requests ?patch=1,
                     merges incremental snapshots, asks to resync when out of step, and fills stripped
                     user images lazily via /image
    terminals.js     TerminalManager: picks the local store or a remote host; routes actions and events
  renderer/          index.html, styles.css (light theme, text zoom), app.js, markdown.js, icons.js
  test/              node --test suites + fake claude + Electron smoke test
```

Windows-only differences: provider keys are encrypted with Electron `safeStorage` (DPAPI) and passed to
`claude` as `ANTHROPIC_API_KEY`; the system prompt is passed through `--append-system-prompt-file` so
cmd shims never see a multi-line argument; symlinks from Claude Code import use directory junctions.

## Known limits (v0.1)
- `modelUsage` in `result` is treated as cumulative per process; cost is an estimate.
- Subagent activity shows as ↳ tool rows of the main conversation.
- General runs in the home folder; moving a conversation moves its transcript file.
- On macOS Markdown rendering uses MarkdownUI; the Windows renderer has its own small renderer (headings, lists, tables, code fences, blockquotes, emphasis).
