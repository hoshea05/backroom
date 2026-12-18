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
- `SettingsView.swift`: General (incl. Remote access) and Providers tabs.
- `Tailscale.swift`: lists the machines on the tailnet (`tailscale status --json`) and this
  Mac's Tailscale address.
- `RemoteHost.swift`: embedded host for other Backrooms — HTTP + SSE (`/ping`, `/events`,
  `/rpc`), bound to the Tailscale IP only, wire-compatible with `windows/src/host.js`.
  `GET /events?patch=1` opts a client into incremental session snapshots: the first snapshot
  (and any key change) is full `{key, state}`; later ones are `{key, state (no items),
  itemsFrom, items}` where `items` replaces the tail from index `itemsFrom` onward. Clients
  without the query keep getting full snapshots and images inline. Patch clients get gzip
  compression when they send `Accept-Encoding: gzip`, stripped user-image bytes (`data: ""`)
  in snapshots, and raw bytes from `GET /image?key=<key>&item=<id>&index=<n>`.
- `RemoteClient.swift`: client for another machine's host (SSE stream + RPC). Requests
  `?patch=1`; applies incremental session snapshots in order and coalesces full ones; fills
  stripped user images lazily via `/image`.
- `UsageLog.swift`: daily spend history and the balance ETA; merges local + peer maps
  (`backroom-usage-peers.json`) into one shared pace (mirrors `windows/src/usage.js`).
- `SessionIndex.swift` also stores per-conversation Effort (`backroom-session-efforts.json`,
  shared file name with Windows); `ClaudeSession` runs Claude Code with
  `--include-partial-messages` and coalesces `stream_event` deltas into the chat (~25 fps).
- `RemoteProtocol.swift`: the state/session JSON shared with the Windows line, the remote
  session proxy (ClaudeSession forwarding actions over RPC) and the host RPC handlers.
  AppStore keeps this Mac's local data separate from the remote mirror, so switching back to
  this Mac restores everything immediately and the host keeps serving local state.
- `SelfTest.swift`: headless pipeline check used during development
  (`BACKROOM_SELFTEST_DIR=<empty dir> .build/debug/Backroom`).

Changing Effort or provider restarts the process on the same session, so the next
turn uses the new setting without losing the conversation.

## Known limits (v0.1)
- `modelUsage` in `result` is treated as cumulative per process; cost is an estimate.
- Subagent activity shows as ↳ tool rows of the main conversation.
- General runs in the home folder; moving a conversation moves its transcript file.
- Markdown rendering is inline-only (no tables or headings yet).
