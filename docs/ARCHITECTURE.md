# Architecture

```
Backroom.app (SwiftUI)
  └─ one `claude` process per project, started with
       CLAUDE_CONFIG_DIR=~/.claude-ds   (DeepSeek endpoint, own settings)
       -p --input-format stream-json --output-format stream-json --verbose
       --permission-prompt-tool stdio   (approvals come back to the app)
       --append-system-prompt <slow-cook protocol>   (when a level is on)
       --resume <session id>            (continue the last task)
```

- `ClaudeSession.swift`: process lifecycle, writes user turns and `control_response`s to
  stdin, parses stdout events: `system/init` (session id), `assistant` (text, tool_use),
  `user` (tool_result), `control_request/can_use_tool` (approval), `result` (usage → cost).
- `Models.swift`: projects, slow-cook protocol text, DeepSeek prices, blocked-folder check.
- `ContentView.swift`: sidebar, chat, approval bar, toolbar (level, thinking, New Task), settings.
- `SelfTest.swift`: headless pipeline check used during development
  (`BACKROOM_SELFTEST_DIR=<empty dir> .build/debug/Backroom`).

Changing the level or thinking effort restarts the process on the same session, so the next
turn uses the new setting without losing the conversation.

## Known limits (v0.1)
- `modelUsage` in `result` is treated as cumulative per process; cost is an estimate.
- Subagent activity shows as tool rows of the main conversation.
- Markdown rendering is inline-only (no tables or headings yet).
