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
  main.js            Electron windows (app, manual, costs, weekly report), menu, tray, IPC handlers (dialogs, shell, safeStorage keys)
  preload.js         contextBridge API: actions, state/session events, pure helper functions
  src/
    paths.js         Paths (blocked folders, ~ expansion)
    jsonfile.js      read/write small JSON files (through a temp file; unreadable ones are kept aside)
    prefs.js         settings of the app
    models.js        effort, permission modes, prices, auto-compact, questions, slash commands
    modelchoice.js   which model a conversation runs on: main, or Pro where the owner chose it, and switching on the way
    autojudge.js     Auto mode: what runs without asking; keys, blocked folders and `.git` always go to the owner
    layout.js        widths of the chat and the panel, and where a dragged tab lands (also loaded by the window)
    providers.js     ProviderStore, KeyStore, Balance, small provider calls (titles, depth, hand-off)
    proc.js          starting claude and other programs, ending them with their children; what this Claude Code can do
    sessions.js      SessionIndex (list, replay history, excerpt/tail, rename, trash)
    claudeimport.js  ClaudeImport (config links/junctions, conversation assignment, copyForResume)
    session.js       ClaudeSession: one `claude` process over stream-json, approvals, waiting messages, side chat
    sessionview.js   paces session pushes to the window; sends only the changed tail of the items
    coordinator.js   what Triage is told: its prompt, and how news about a task is worded
    board.js         the board: items, dates the owner has said, timeline, the lists Now, Soon and Later, what a
                     move means, card numbers (also loaded by the window)
    say.js           what Backroom adds to a message, in the language the owner writes in
    incognito.js     conversations that leave nothing behind
    tools.js         tool rows, headlines, grouping (also loaded by the window, so no Node modules in it)
    blocks.js        the blocks the chat and the agents answer with: work, plan, setup (also loaded by the window)
    worktree.js      git: a task's own copy, merging, undo
    changes.js       a task's changes as files and lines
    team.js          the project's setup and the instructions of each role
    setupdiff.js     what a suggested setup changes in the one in use (also loaded by the window)
    taskplan.js      a task's plan, part by part
    taskstore.js     tasks on disk and their states
    taskpictures.js  the owner's pictures on their way to a task, and a task's on their way to Triage
    usage.js, usagemeter.js   how amounts are written, what one turn cost
    outlook.js       how long the balance lasts, in hours of work, from the last 14 days of the record; only time at work counts
    workclock.js     how long a conversation is at work: not while it waits for the owner
    turnlog.js       every charge as one line in `~/.claude-ds/backroom-turns/<month>.jsonl` (Beijing's months): time, kind,
                     project and session id, tokens per model, cost; no text. The same file format as on the Mac
    bill.js, zip.js  reads DeepSeek's export (one row per hour, model and key; no single requests), keeps it as
                     `bill-<month>.json` beside the record, and compares both. A record's `start` to `end` has to cover
                     all it used, so hours it runs across are compared as one block
    weekreport.js    a project's week as Markdown, from its tasks, git and the record; no model call
    manual.js        the pages of the manual
    store.js         AppStore: projects, conversations, providers, balances
    storetasks.js    AppStore: tasks from start to merge
    storechat.js     AppStore: Triage (the project's chat, role `triage`), handing out work and hearing back
    storefollow.js   AppStore: looks at the tasks every 20 seconds, without a model, and tells Triage what the owner should hear
    storeboard.js    AppStore: the board in `~/.backroom/projects/<id>/board.json`, the same file format as on the Mac, and what
                     a card dropped on another column does
    storeprogress.js AppStore: a project's notes and what each task did, in `progress.json` beside the board
    storesides.js    AppStore: side chats, one per conversation and task, in `~/.claude-ds/backroom-side-chats.json`
    storereports.js  AppStore: what the windows for costs and the weekly report show; changed drafts are in `~/.claude-ds/backroom-weeks`
  renderer/          index.html, styles.css (light and dark); classic scripts that share one scope, in the order
                     index.html loads them: base (state, menus, patching), pane (a conversation on screen; the window has two:
                     the chat on the left and a thread in the panel), one file per part of the window, app (layout and start).
                     layout.css has the look of the newer parts; colours are variables in styles.css.
                     manual, costs and week are windows of their own
  manual/            the manual in Windows wording (the source is docs/manual on the Mac line)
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
