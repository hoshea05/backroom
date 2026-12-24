# Architecture

```
Backroom.app (SwiftUI)
  └─ one `claude` process per open conversation, started with
       CLAUDE_CONFIG_DIR=~/.claude-ds   (DeepSeek endpoint, own settings)
       -p --input-format stream-json --output-format stream-json --verbose
       --permission-prompt-tool stdio   (approvals come back to the app)
       --append-system-prompt <how to work, plus the worktree rules in a task>
       --system-prompt-snapshot off     (if known: a resumed conversation would keep its old prompt)
       --settings <provider json>       (base URL, models, key helper of the active provider)
       --model <main model>             (a resumed conversation would keep its old model)
       --effort <low|high|max>          (first thinking depth; later changed with apply_flag_settings)
       --agents <json>                  (the project's sub-agents, if it has a setup)
       --resume <session id>            (continue a saved conversation)
```

- `ClaudeSession.swift`: process lifecycle, writes user turns and `control_response`s to
  stdin, parses stdout events: `system/init` (session id), `assistant` (text, tool_use),
  `user` (tool_result), `control_request/can_use_tool` (approval), `result` (usage → cost).
- `Models.swift`: projects, when it hands back (`Effort`: natural/steps, sent to other machines as standard/thorough), thinking depth (`Thinking`) and working rules, limits, pricing, blocked-folder check.
- `TaskPlan.swift`, `PlanActions.swift`, `PlanCard.swift`: a task's work in parts. The agent ends a turn with
  a `backroom-plan` block; the plan is saved with the task. Before a part the files are kept as a git tree
  (`GitWorktree.snapshot`), which the result is compared with and Undo goes back to. The time, line and
  sub-agent limits are in `ClaudeSession` (`workLimit`) and also apply to chats. At a limit Backroom sends a
  checkpoint message (`AppStore.checkpoint`, `finishReview`) and the work goes on, until `aloneMinutes`.
- `ProviderCall.swift`: small calls to the fast model, e.g. `DepthJudge`, which rates a message while Claude
  already works on it; `apply_flag_settings` changes the depth in the middle of a turn.
- `ContentView.swift`: sidebar, chat, approval bar, the "…" menu.
- `MarkdownParser.swift` (cmark-gfm to a small tree), `MarkdownText.swift` (tree to attributed text),
  `CodeHighlighter.swift` and `MarkdownView.swift`: replies as native text. Prose up to the next code
  block is one NSTextView, because every extra view costs time in each scroll step.
- `ChatWindow.swift`: which part of a long conversation is laid out (the newest page, earlier ones on
  request). The rows are in a plain VStack, so laying out all of them blocks the main thread.
- `ScrollFollow.swift`: where the chat is scrolled to, read from its NSScrollView, so a scroll step
  updates no SwiftUI view.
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
- `GitWorktree.swift`: every git command behind tasks (inspect, add, copy ignored local files,
  close) and the check for commands that reach past a task. It never forces a removal or deletes a
  branch.
- `GitChanges.swift`: a task's changes (read through an index of its own, so the agent's staging area
  is not touched) and merging: `git merge-tree` combines both sides without a checkout, the result
  becomes one commit, and `git merge --ff-only` brings it into the project folder, which git refuses
  when it would overwrite uncommitted work. `ChangesView.swift`: the page for both.
- `SideChat.swift`: questions next to a conversation, over the control request `side_question`.
- `TaskStore.swift`: the task record (`~/.claude-ds/backroom-tasks.json`), its states and the
  worktree rules given to the agent. Worktrees are in `~/.backroom/worktrees/<project>/<MMdd-xxxx>`
  on the branch `backroom/<MMdd-xxxx>`.
- `TaskActions.swift`: AppStore's task actions: create, set up, continue, merge, discard, reopen. A
  task's conversation is a `ClaudeSession` whose project path is the worktree.
- `ProjectTeam.swift`: a project's setup (summary, notes, check, sub-agents) in
  `~/.backroom/projects/<id>/setup.json`; what the project's chat proposes is in `draft.json` beside it. The setup is given to every conversation of the project through the system prompt and
  `--agents`, so the repository gets no files and every worktree has it.
- `TeamActions.swift`: AppStore's pages, history and roles at work. `ProjectPage.swift`: a project's setup,
  notes and progress (`Selection.home`). `Sidebar.swift`: project picker and the project's list.
- `Dispatch.swift`, `DispatchActions.swift`, `TaskCards.swift`: the project's chat, a `ClaudeSession` with the
  role `triage` (`Project.triageSession`), which hands out work. It ends a turn with a `backroom-work` block:
  new tasks, messages to open tasks, notes. New tasks wait (`WorkTask.queued`) until there is room
  (`AppStore.atOnce`), the tasks they need are closed, and the owner was there within `aloneMinutes`. When one is
  at rest, the chat gets a `<backroom-report>` message, which is not shown, and may send it back twice without the
  owner. The open tasks go along with every message as a `<backroom-hint>` (`ClaudeSession.context`).
- `ManualView.swift`: shows `docs/manual`, which `build-app.sh` copies into the app. The list in its
  `README.md` is the table of contents.
- `Incognito.swift`: incognito sessions in General (`Selection.incognito`). Claude Code runs with
  `--no-session-persistence`, without auto memory and with a temporary folder of its own, which is deleted at
  the end. There is nothing to resume, so the process is never replaced: a new provider or **Stops** waits for
  the next session. AppStore writes nothing down about it except the day's spend in `UsageLog`.
- `TaskView.swift`: task page and header. `ClaudeFlags.swift`: which newer options the
  installed Claude Code knows.
- `SelfTest.swift`: headless pipeline check used during development
  (`BACKROOM_SELFTEST_DIR=<empty dir> .build/debug/Backroom`).

Messages during a turn are written to stdin right away with a `uuid`; Claude Code echoes one
(`isReplay`) when the model gets it, which moves it from the queue into the chat. **Send now** uses
the control requests `background_tasks` (a command is running) or `interrupt`; taking a message back
uses `cancel_async_message`. What runs comes from the `background_tasks_changed` and `task_*` system
events, because sub-agents run in the background by default and their tool call returns at once.

Changing Effort or provider restarts the process on the same session, so the next
turn uses the new setting without losing the conversation.

## Known limits (v0.1)
- `modelUsage` in `result` is a running total that a resumed conversation goes on from; `UsageMeter.swift`
  charges only what is new. Cost is an estimate. A turn that is cut off because Backroom quits is not charged.
- Subagent activity shows as ↳ tool rows of the main conversation.
- General runs in the home folder; moving a conversation moves its transcript file.
- Tasks are local: other machines do not see them, and cannot send while one is open here.
- Side chats are kept until Backroom quits.
- Tasks need a git repository with a commit and without submodules.
