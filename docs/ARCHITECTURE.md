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
       --model <main model, or the Pro model when the owner chose it>
                                        (a resumed conversation would keep its old model)
       --effort <low|high|max>          (first thinking depth; later changed with apply_flag_settings)
       --agents <json>                  (the project's sub-agents, if it has a setup)
       --resume <session id>            (continue a saved conversation)
```

The sources are in `App` (window, projects, settings), `Claude` (running Claude Code and reading its
files), `Chat` (what a conversation looks like), `Tasks` and `SelfTest`.

- `AppStore.swift`: the state of the app. What can be done with it is in extensions by subject:
  `SessionActions` (open, list, name, move, delete), `ProjectActions`, `TeamActions`, `TaskActions`,
  `PlanActions`, `DispatchActions`, `Incognito`. Lists are read off the main thread and assigned when they changed.
- `ClaudeProcess.swift`: one `claude`. Writes messages in order and reads and parses its output off the main
  thread; `ClaudeSession` only gets finished events. A conversation that rests for 20 minutes gives its process
  up (`AppStore.stopIdle`) and is resumed by the next message.
- `ClaudeSession.swift`: a conversation: starting, sending, the queue, limits, approvals.
  `SessionEvents.swift` turns events into chat rows: `system/init` (session id), `assistant` (text, tool_use),
  `user` (tool_result), `control_request/can_use_tool` (approval), `result` (usage → cost).
  `SessionProcesses.swift`: what runs in the background, and the cost of a turn.
- `Models.swift`: projects, when it hands back (`Effort`: natural/steps), thinking depth (`Thinking`) and working rules,
  model routing (`ModelTier`, `ModelChoice`, `ModelSwitch`), limits, pricing, blocked-folder check.
- `TaskPlan.swift`, `PlanActions.swift`, `PlanCard.swift`: a task's work in parts. The agent ends a turn with
  a `backroom-plan` block; the plan is saved with the task. Before a part the files are kept as a git tree
  (`GitWorktree.snapshot`), which the result is compared with and Undo goes back to. The time, line and
  sub-agent limits are in `ClaudeSession` (`workLimit`) and also apply to chats. At a limit Backroom sends a
  checkpoint message (`AppStore.checkpoint`, `finishReview`) and the work goes on, until `aloneMinutes`.
- `ProviderCall.swift`: small calls to the fast model, e.g. `DepthJudge`, which rates a message while Claude
  already works on it; `apply_flag_settings` changes the depth in the middle of a turn.
- `AutoJudge.swift`: Auto mode. Reading and editing in the project is free. Keys (`~/.ssh`, …), blocked folders, `.git` and
  commands that name such a place always go to the owner; the fast model judges the rest. An approval shows
  `ClaudeSession.approvalDetail`, which cuts nothing without saying so; `detail` is the short form for the chat.
- `ContentView.swift`: the window. `ChatView.swift`: input, queue and the "…" menu; `ChatTranscript.swift`: the rows;
  `MessageView.swift`: one message; `ApprovalView.swift`: approvals and questions.
- `MarkdownParser.swift` (cmark-gfm to a small tree), `MarkdownText.swift` (tree to attributed text),
  `CodeHighlighter.swift` and `MarkdownView.swift`: replies as native text. Prose up to the next code
  block is one NSTextView, because every extra view costs time in each scroll step.
- `ChatWindow.swift`: which part of a long conversation is laid out (the newest page, earlier ones on
  request). The rows are in a plain VStack, so laying out all of them blocks the main thread.
- `ScrollFollow.swift`: where the chat is scrolled to, read from its NSScrollView, so a scroll step
  updates no SwiftUI view.
- `Providers.swift`: provider profiles (`~/.claude-ds/backroom-providers.json`); keys in the
  login Keychain via `/usr/bin/security`, read by Claude Code's `apiKeyHelper`. `Provider.canUsePro` is
  true only on DeepSeek when `proModel` is set and differs from the main model.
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
- `Outlook.swift`: how long the balance lasts, in hours of work, from `TurnLog`'s last 14 days: a range from a busy hour to an average one, or the speed of the last 30 minutes of work when that is faster. Only time at work counts (`TurnRecord.worked`, measured by `WorkClock`), so idle time changes nothing; turns at the same time share the clock. `OutlookModel.shared.text(balance:)` is what views show.
- `TurnLog.swift`: every charge as one line in `~/.claude-ds/backroom-turns/<month>.jsonl`: time, kind, project and session id,
  tokens per model, cost; no text. `Bill.swift`: reads DeepSeek's export (`amount-*.csv` and `cost-*.csv`, one row per hour, model
  and key; no single requests), keeps it as `bill-<month>.json` beside it, and `BillCheck` compares both. A turn's `start` to
  `end` has to cover all it used, so hours it runs across are compared as one block. `CostsView.swift`: the window. Months are Beijing's.
- `WeekReport.swift`: a project's week as Markdown, from `allTasks`, git and `TurnLog`; no model call. `WeekReportView.swift`: the
  window (`openWindow(id: "week")`). A changed draft is kept in `~/.claude-ds/backroom-weeks`.
- `SessionIndex.swift` also stores per-conversation Effort (`backroom-session-efforts.json`) and Model choice
  (`backroom-session-model.json`); `ClaudeSession` runs Claude Code with
  `--include-partial-messages` and coalesces `stream_event` deltas into the chat (~25 fps).
- `GitWorktree.swift`: every git command behind tasks (inspect, add, copy ignored local files,
  close) and the check for commands that reach past a task. It never forces a removal or deletes a
  branch.
- `GitChanges.swift`: a task's changes (read through an index of its own, so the agent's staging area
  is not touched) and merging: `git merge-tree` combines both sides without a checkout, the result
  becomes one commit, and `git merge --ff-only` brings it into the project folder, which git refuses
  when it would overwrite uncommitted work. `ChangesView.swift`: the page for both.
- `SideChat.swift`: one side-chat thread per conversation (`session:<id>`) and per task (`task:<id>`), kept in
  `~/.claude-ds/backroom-side-chats.json` (only answered questions; self-test isolated; a file that cannot be read is
  moved aside and never overwritten). It uses the control request `side_question`, so answers come only from the
  conversation's known context, with no tools, and never enter the main conversation. `AppStore` loads the thread
  into `ClaudeSession.side` when a session is attached and saves answers back; deleting a conversation or forgetting
  a task removes its thread; an incognito session keeps its side chat in memory only. In General every row has a
  bubble for it; the thread opens in its own column beside the chat, and ⌘; and `/btw` act on
  the current conversation.
- `TaskStore.swift`: the task record (`~/.claude-ds/backroom-tasks.json`), its states, its model
  choice (`model`: nil = Auto, or `main`/`pro`) and the worktree rules given to the agent. Worktrees
  are in `~/.backroom/worktrees/<project>/<MMdd-xxxx>` on the branch `backroom/<MMdd-xxxx>`.
- `TaskActions.swift`: AppStore's task actions: create, set up, continue, merge, discard, reopen. A
  task's conversation is a `ClaudeSession` whose project path is the worktree; it inherits the
  task's model choice and `setTaskModel` updates a live session when the owner changes it.
- `ProjectTeam.swift`: a project's setup (summary, notes, check, sub-agents) in
  `~/.backroom/projects/<id>/setup.json`; what the project's chat proposes is in `draft.json` beside it. The setup is given to every conversation of the project through the system prompt and
  `--agents`, so the repository gets no files and every worktree has it.
- `TeamActions.swift`: AppStore's pages, history and roles at work; the Triage prompt gets the active
  provider so it can assign Pro to genuinely hard problems when available (and hold those tasks for the
  owner's OK). `ProjectPage.swift`: a project's setup,
  notes and Progress tracker (`Selection.home`). `ContentView.swift` and `PanelLayout.swift`: the window is the
  project's chat on the left and a panel on the right; `AppStore.selection` alone says what the panel shows: a thread (`isThread`: a
  task or a separate chat), `.board`, `.home`, or else the list. General has no chat of its own, so its chosen conversation is on the
  left. The panel folds away (`AppStore.panelFolded`, `togglePanel`), but a page that was opened is always shown (`panelShown`).
  `BalanceLine.swift` and `UsagePopover.swift`: the balance in the title bar and the numbers under it; `CostsView` has every turn.
  `Processes.swift`: what runs in the background, from the input bar. `ThreadsPanel.swift`: the panel's tabs and list, grouped like the board (`ThreadGroup`, from `boardRows`).
  `TaskButtons.swift`: what a row can do; Merge is one click (`mergeNow`), and a question with a few answers is answered there (`ThreadAsk`). `ProjectTabs.swift`: the row of project tabs above the window; the ⇧⌘P quick-switch list is in
  `ThreadsPanel.swift` (`ProjectList`).
- `ProjectProgress.swift`: a project's Progress / Notes tracker in `~/.backroom/projects/<id>/progress.json`:
  the owner's notes and one summary per task. `onTurnEnd` gives a `TurnSummary` (`ClaudeSession.swift`,
  `SessionEvents.turnEnded`): `completed` is true only for a normally finished turn (not stopped, failed,
  redirected, compacting, out of limit or wrapped up), `selfStarted` marks a turn Claude Code started itself
  for background work (not a reply to a handed-over message), and `answer` is only the final assistant reply of
  that turn (Backroom's own blocks stripped, empty when the final reply is plan-only). Only a completed,
  non-self-started turn with a non-empty answer replaces the task's entry (`AppStore.recordProgress`);
  `AppStore.renameProgress` keeps the entry's title in step when the task is renamed or forgotten. Every task
  prompt asks for a short summary in `TaskContext.prompt`. The page lists open tasks by `TaskState.lane` and
  finished tasks beside the recorded entries; `AppStore.taskLanes` is shared with the list of threads. Typed notes stay
  in view state and are written after a short pause or when the field is left.
- `Dispatch.swift`, `DispatchActions.swift`, `TaskButtons.swift`: the project's chat, a `ClaudeSession` with the
  role `triage` (`Project.triageSession`), which hands out work. It ends a turn with a `backroom-work` block:
  new tasks, messages to open tasks, notes. New tasks wait (`WorkTask.queued`) until there is room
  (`AppStore.atOnce`), the tasks they need are closed, and the owner was there within `aloneMinutes`. When one is
  at rest, the chat gets a `<backroom-report>` message, which is not shown, and may send it back twice without the
  owner. The open tasks go along with every message as a `<backroom-hint>` (`ClaudeSession.context`). A task in the
  block may carry `"model": "pro"` (guided by the provider-dependent Triage prompt) and keeps it as its model choice.
  `stop` interrupts a task or holds a waiting one (`WorkTask.paused`), `forget` takes notes out. `createTasks` adds the owner's last
  three messages word for word and their pictures (`TaskPictures`, files under `~/.backroom/projects/<id>/pictures` until the merge). A
  report carries the changes themselves (`TaskChanges.excerpt`) and the pictures the agent named in its last message. `Dispatch.mended`
  repairs usual slips in the JSON; a block that still cannot be read is asked for again (`Dispatch.again`, `maxAgain`). What failed goes
  along with the next message (`handTrouble`), as do the newest notes, the files open tasks have changed and `GitWorktree.baseNews`.
- `Claude/Say.swift`: every sentence Backroom puts into a message exists in English and Chinese; `Say` picks the one the owner writes in
  (`AppStore.say(in:)`, or the request of the task). The rules in the system prompt (`Coordinator.prompt`, `WorkTask.prompt`) stay English. Where code
  knows a message by its first words (`OwnerText`, `TaskReport.tasks`, `isFromBoard`), it knows both.
- `FollowUp.swift`: Triage speaks up by itself. `watchTasks` looks at the tasks every 20 seconds, without a model, and sends a
  `<backroom-report>` when one made progress, waits for an answer or is silent (`FollowPace`); `DispatchActions` does it when one
  ends or was cut off. Triage answers `NOTHING-NEW`, which is not shown, when there is nothing to tell. `ClaudeSession.about` remembers
  which tasks such an answer is about; the chat shows their titles above it.
- `Board.swift`, `BoardMove.swift`, `BoardActions.swift`, `BoardView.swift`: a project's board (`Selection.board`): three lists by when
  something is wanted (`BoardRow.Place`: Now, Soon, Later) and a folded strip for Done. The list of threads groups the same rows by state
  (`BoardRow.Column`). Any card can be dragged; `BoardMove.of` is the one table of what a drop means (nil: not taken) and `moveOnBoard`
  does it. Work going on and what it asks is always in Now; otherwise a card is where the owner put it (`Board.places` in `board.json`), and
  a task that begins loses that place. A thing handed to Triage waits in Now (`AppStore.boardHanded`, not saved) until the turn that read its
  message ends. Done things leave the board after `BoardRow.daysKept` days; History has them, with a search. The pointer lives in `BoardLift`,
  outside the view's state, so a drag redraws only the lifted card. Tasks are on it by themselves; `board.json` beside the setup holds what is for later, and
  dates. Every card has a stable per-project number (`#N`), kept as `nextNumber` + a UUID map in `board.json` and assigned
  in creation order when an older board is read (`Board.assignNumbers`); the number survives moves and task/item linking, and
  Triage resolves `#N` names in chat and its board block. A card shows its due date only when it has one (red when late),
  and opens its thread from its details. The board had a chat of its own up to 0.5.3; `BoardChat.swift` only keeps those old
  conversations out of History. An unreadable board file is kept aside when it can be moved, and a failed save is said on the board
  (`AppStore.boardProblems`). Triage also changes it through `board` in its block, `move` included.
  What really changed, and what could not, is said by Backroom (`takeBoard`, `tellUntouched`), never taken from Triage's words. A date needs the owner's own words (`said`),
  which `Board.isSaid` looks up in their messages.
- Triage can give a task to a role of the project or to one of `TeamRole.builtIn`. One that only answers and changed no file is closed
  by itself (`WorkTask.answered`).
- `ManualView.swift`: shows `docs/manual`, which `build-app.sh` copies into the app. The list in its
  `README.md` is the table of contents.
- `Incognito.swift`: incognito sessions in General (`Selection.incognito`). Claude Code runs with
  `--no-session-persistence`, without auto memory and with a temporary folder of its own, which is deleted at
  the end. There is nothing to resume, so the process is never replaced: a new provider or **Stops** waits for
  the next session. AppStore writes nothing down about it except its cost in `TurnLog` (as `incognito`, without an id).
- `TaskView.swift`: task page and header (with the Model picker). `ClaudeFlags.swift`: which newer options the
  installed Claude Code knows.
- `SelfTest/`: checks without a person, against a fake Claude Code
  (`BACKROOM_SELFTEST_DIR=<empty dir> BACKROOM_SELFTEST_TASKS=1 .build/debug/Backroom`; the names are in
  `SelfTest.swift`). `PERF` measures how long the window stands still; run it with HOME and CFFIXED_USER_HOME set
  to an empty folder.

Messages during a turn are written to stdin right away with a `uuid`; Claude Code echoes one
(`isReplay`) when the model gets it, which moves it from the queue into the chat. **Send now** uses
the control requests `background_tasks` (a command is running) or `interrupt`; taking a message back
uses `cancel_async_message`. What runs comes from the `background_tasks_changed` and `task_*` system
events, because sub-agents run in the background by default and their tool call returns at once.

Changing Effort or provider restarts the process on the same session, so the next
turn uses the new setting without losing the conversation.

Model routing: `ModelChoice` (Auto by default, Main, Pro) picks the starting tier through
`ModelChoice.tier(provider:)`, gated by `Provider.canUsePro`. Auto is the main model, also for hard
work, which gets Max thinking instead of `Thinking.usual` (Low). `WorkTask.model` stores the task's choice
(nil = Auto); Triage sets it from `"model"` in its `backroom-work` block, the task header and the
… menu let the owner change it, and `ClaudeSession.setModelChoice` applies the next start without
cutting off a working turn. Triage is told to assign Pro only when the owner asks for it and is
given the cost ratio (`Provider.proCostRange`, read from the prices); a Pro task it hands out is
held as `WorkTask.proHold` — shown as **Allow Pro?** — until the owner answers (`AppStore.holdsForPro`,
`answerProHold`; Settings → General → Ask before Triage starts a task on Pro). On any other provider
or without a Pro model every choice uses the main model. The usage popover shows the resolved model
through `ClaudeSession.shownModel` (the running tier while alive, the routed tier otherwise).
Incognito sessions cannot be restarted and get no switching rule.

Model switching: where the owner chose Pro, the Effort protocol tells the agent it may ask
for the Pro model for a genuinely hard step by ending a message (with no tool call) with
`<backroom-model>pro</backroom-model>`, and return to the main model the same way with
`<backroom-model>main</backroom-model>`. `ClaudeSession` hides these marks in the chat
(`ModelSwitch.display`, streaming and replay included), and on `result` restarts the process on
the same session with `--model` set to the requested tier and sends a hidden continuation
prompt, so the agent goes on without the owner typing. A restart the agent did not ask for
(settings or model choice changed, process stopped) goes back to the conversation's starting
tier (Pro where the owner chose it, main otherwise). On any other provider, or without a
Pro model, no rule is shown and no switch is made. A hard sub-agent can use the Pro model by
passing `model: "opus"` to the Agent tool (the provider's opus slot is
`ANTHROPIC_DEFAULT_OPUS_MODEL`).

## Known limits (v0.1)
- `modelUsage` in `result` is a running total that a resumed conversation goes on from; `UsageMeter.swift`
  charges only what is new. Cost is an estimate. A turn that is cut off because Backroom quits is not charged.
- Subagent activity shows as ↳ tool rows of the main conversation.
- General runs in the home folder; moving a conversation moves its transcript file.
- Tasks need a git repository with a commit and without submodules.
