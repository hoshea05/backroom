# Changelog

Changes collect under **Unreleased** and ship together as a patch release by default.
Release and commit rules: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). Released headings are
never rewritten.

## [Unreleased]

## [0.5.6] - 2027-01-02
### Changed
- The **Board** has three lists: **Now**, **Soon** and **Later**. Drag a card into Now to start it, and out to stop it. Any card can go in
  any list; what needs you is orange and on top of Now. A date sorts a card to the front of its list and never starts it.
- Before a card that goes into **Now** starts work, the board asks and you can add something. Its note is filled in already. The right-click menu does the same.
- **Done** is one folded line under the lists. After three days a finished card moves to **History**, which has a search now.
- **Triage** moves cards when you ask it to. A line from Backroom says what really moved, and why something did not.
- What Backroom adds to a message for an agent or Triage is in the language you write in. It was always English, in the middle of your own text.
- The title row is higher, and the list of conversations in **General** is always open. Folding a project's threads used to hide it too.

### Fixed
- Triage said that it had closed a card, and nothing happened: it named the card in a way Backroom did not know.
- The arrow beside **Show less** points up.
- Earlier conversations of a project were missing when its folder has a Chinese name.
- How long the balance lasts counts only the time an agent is really at work. An hour with five minutes of work used to count as a whole hour,
  and a pause after a dear stretch made the speed drop, so it promised too much. Waiting for your answer does not count either. A click on
  the balance says what the number means.

## [0.5.5] - 2027-01-02
The Windows app is level with Mac 0.5.5. The window was laid out again for it.
### Added
- **Project tabs** across the top, General first. A click switches the whole window, a tab can be dragged, and a dot says that
  something in that project needs you. **☰** lists every project, **+** adds a folder.
- **Threads, Board and Project** are a panel beside Triage, which is always on the left. Threads are grouped by what they need:
  Needs you, Working, Next, Later, Done. A click opens one in the panel, where you see each step and can write to it. The line
  between the two can be dragged, and the button in the top right corner (Ctrl+Alt+0) folds the panel away.
- The **Board** is a kanban. Any card can be dragged, and the move is real: a waiting task starts, a working one stops, a finished one is
  merged, a thing for later goes to Triage. Every card has a number (`#12`) you can use when you talk to Triage, and a click shows
  its details with dates and a note of several lines.
- **Model** for each task and conversation: Auto, Main or Pro, on DeepSeek when a Pro model is set. Auto is the main model. Pro is used
  where you choose it or tell Triage to; a task Triage puts on Pro asks first (Settings → General).
- **Progress** on the project page: your own notes, and what each task did in the agent's words.
- A **suggested setup** shows what it would change in the one in use.
- A click on the balance shows what is left, how full the conversation is (with **Compact**), and the threads that cost the most this week.
- Settings → General has **Compact long conversations at**.
### Changed
- **Merge** is one click, on the row or in the thread, and removes the task's branch once everything on it is in the base branch.
  **Merge with a message…** is in the menu. A conflict goes back to the agent by itself.
- A question with a few answers is answered on its row, without opening anything.
- Work that is ready to merge is in **Needs you** instead of Next.
- **Effort → Auto** is Low for ordinary work and Max for work that is clearly hard, or when a part has to be repaired.
- A stretch of work may change 400 lines instead of 150, and time without a changed file no longer makes it stop and check itself.
- **Triage** gets the changes and the pictures of a result with every report and compares them with what you asked. Your last
  messages, word for word, and your pictures go to the agent along with the task. "Stop" and "pause" really stop a task. What you
  correct goes into the project's notes, and outdated notes are taken out.
- Work that Triage wrote in a form Backroom could not read is mended or asked for again. It was lost without a word.
- How long the balance lasts is told in hours of work, not days, and is always in view in the title bar.
- The plan of a task is a strip above the input that opens with a click.
- Each conversation and each task has a side chat of its own, which is still there after a restart.
- Auto mode asks before it opens places with keys or passwords (such as `~/.ssh`) or a blocked folder, and before it changes git's own
  files. Other files outside the project are checked first.
- The dark theme is **Ink**: flat blue-black, with orange only for what waits for you.
- Going back to General opens the conversation you were in instead of a new one.
- **Delete** asks before it ends an incognito session that has messages.
- The manual and the FAQ describe all this.
### Fixed
- Backroom's own notes to the agent (checkpoints, failed checks) were shown as if you had written them.
- An approval shows the whole change, also several edits at once. It used to cut long ones without a word.
- A task is left alone when git cannot read its changes; it could close without being merged.
- A board file that cannot be read or saved is said on the board, and an unreadable one is kept.
### Removed
- The sidebar and the info panel. Changed files are in the **…** menu, and what runs in the background is in the input bar.

## [0.5.0] - 2026-12-25
The Windows app now does what the Mac app does. The window was rebuilt for it.
### Added
- **One Triage per project that hands out the work.** Say what you want done; it splits it into tasks, runs up to two at a
  time, checks what they did and comes back when something is ready or needs you. A project page holds the setup
  and the notes.
- Triage is the only one you talk to. It also decides who does each task: the coder, a
  researcher, a reviewer or a tester. One that only answers and changed no file is closed by itself, as **Done**.
- Triage speaks up by itself: when a task makes progress, waits for you, shows no sign of life, is cut off or has ended. A dot
  in the sidebar shows that there is something new. Without you it starts at most three tasks.
- Every project has a **Board**: what needs you, is under way, comes next, was left for later, and is done. Triage keeps
  it from the work and your conversation; you can add to it and change it. It has a timeline only when there are dates, and
  Triage can only set a date with your own words for it.
- **Costs and Bill** (click the balance, or in the **…** menu): every turn with its tokens and cost, and Backroom's own
  small calls. Import the month's export from DeepSeek to compare them: hours that agree confirm the turns in them,
  and the others say why they may differ. The bill counts by the hour, not by the turn.
- **Weekly Report** (**…** menu, or on the board): a draft of a project's week on one page, from its tasks and git: what was
  merged with files, lines and cost, what is still open, and commits outside tasks. Edit, copy or save it. No model writes it.
- **Tasks** work in their own copy of the code (a git worktree under `~/.backroom`). **Changes** shows every file line by
  line, a click on a line comments on it, and **Merge** or **Discard** ends the task. Needs git 2.38 or newer.
- Larger tasks go part by part, with the project's check command after each one. A part can be undone.
- Effort is Auto, Low, High or Max, and **Stops** says when Claude waits for you. It checks its own work after 8 minutes or
  150 changed lines and waits after 30 minutes on its own; the limits are in Settings.
- Messages sent while Claude works are read after the current step. Ctrl+Enter sends one at once.
- A side chat (Ctrl+;) for questions that should not interrupt the work.
- Incognito sessions in General: nothing is saved, and Claude's memory is off.
- Background commands show their output and can be stopped one by one.
- The manual is in the app (F1), code in replies is coloured, and there is a dark theme that follows Windows.
### Changed
- Updated to Electron 45 (from 33) and the current versions of the other parts. Saved keys are kept.
- The window shows one project at a time. Switch at the top left or with Ctrl+Shift+P, or with Ctrl+1 to Ctrl+9.
- Quitting while an agent works asks first.
- `/clear` in a project's chat starts that chat over; open tasks go on.
- A conversation that rests for 20 minutes gives its Claude Code process back. The next message picks it up.
- The cost of titles and Auto's checks counts towards the daily pace of the balance.
### Fixed
- Two tasks that started at the same moment could fail with "failed to read … commondir".
- The cost of a conversation was counted twice after it was resumed.
- Messages that start with `<` were missing from reopened conversations.
- When Claude Code was killed in the middle of a turn, nothing was said. Error texts with Chinese characters could get lost.
- An error that Claude Code explains is shown with its reason instead of "Error: unknown".
- Deleting or moving a conversation at work could bring it back or cut it off; a new one had two entries.
- Blocked folders: a link to a folder was not recognised, and `/x/foo-2` counted as `/x/foo`.
- Files that cannot be read (projects, providers, spend) are kept aside instead of being overwritten.
- Pasting from Excel or Word inserts the text, not a picture of it.
- Turning **Needs an API key** off and on again finds the saved key.
### Removed
- Remote access over Tailscale, and the terminal selector. It showed only plain chats, without tasks or the project
  page, and opened a network port. Everything on this PC stays as it was.

## [0.4.0] - 2026-12-23
### Changed
- Standard and Thorough no longer stop before a push that your own global `CLAUDE.md` allows
  without asking; every other outward action is still asked.

## [0.3.1] - 2026-12-19
### Changed
- Long conversations stay smooth while a reply streams: the window receives and redraws only
  what changed instead of the whole history on every update (840-item test chat: about 60 ms
  per update before, under 2 ms now). Text you selected in the finished part of a reply stays
  selected while the rest is written.
- Light motion: new messages, opened folds, menus and dialogs fade in, hover colors ease, the
  jump button glides in and out, and switching conversations no longer flashes "Loading…".
  Follows the Windows "Show animations" setting.
- Scripts and programs (`.exe`, `.bat`, `.ps1`, `.js`, `.py`, …) in **Outputs** are shown in
  their folder instead of being run by a click, also when another machine asks for it.
### Fixed
- Turning off **Allow bypass permissions** now also applies to conversations working in the
  background; before, only the one on screen stopped bypassing.
- Stopping a turn that was waiting for approval no longer leaves a dead approval card that
  blocked the queue, and an Auto check that finishes after a stop is ignored.
- Typing in a question's **Other answer** no longer loses the cursor when the window updates,
  and an open terminal list is no longer closed by updates.
- A message that could not be delivered to another terminal goes back into the input, and a
  sent message no longer reappears as a draft after switching terminals.
- Remote access starts by itself when Tailscale connects after Backroom, and web pages can no
  longer reach it through their own domain name (DNS rebinding).
- Settings, projects and keys are saved in one step, so a crash cannot leave a cut-off file; a
  key that could not be saved is now reported as such.
- "Compacting…" no longer sticks when Claude Code exits while compacting.
- The count of running tasks no longer counts a new conversation twice or includes idle ones.
- Remote control over Tailscale opens conversations with long histories and pasted screenshots
  right away: the event stream is gzip-compressed when the client accepts it, incremental
  snapshot clients (`GET /events?patch=1`) get user images as placeholders fetched on demand
  from `GET /image` instead of base64 repeated in every snapshot, and the controller fills them
  in as they arrive. Clients without `?patch=1` still get full snapshots with inline images.

## [0.3.0] - 2026-12-18
### Added
- Replies stream as they are written: Claude Code's partial message events grow the reply
  line by line instead of dropping the whole answer in at once. The chat follows the reply
  only while you are at the bottom, so scrolling up to read stays put.
- Effort is saved per conversation (`backroom-session-efforts.json`): reopening a
  conversation restores its level, and changing it affects only that conversation. Settings
  → General → Effort is the default for new conversations.
- **Terminal switcher (Tailscale):** the toolbar's provider dropdown is now a terminal selector
  listing this PC and the other machines on your Tailscale network. Pick another machine whose
  Backroom has remote access turned on and the whole window (sidebar, conversations, chat,
  info panel, settings) shows and controls that machine; switch back anytime. While the other
  terminal is selected, this PC's tasks keep running in the background, and switching away
  from this PC while it has running tasks asks first. Settings → **Remote access
  (Tailscale)** lets other machines connect here (off by default; listens only on the
  Tailscale address, no other network can reach it); that toggle always belongs to this PC,
  even while another terminal is selected. Model providers stay in Settings → Providers and
  are shown in the info panel. The protocol matches the Mac line (`/ping`, `/events`, `/rpc`
  on port 47810), so Windows and Mac Backrooms can control each other.
- **Shared usage (Tailscale):** the balance **Est. runs out in** (ETA) in the info panel now
  combines the daily spend of the connected machines (Windows and Mac) instead of each
  machine counting only its own spend. A machine offers its raw daily spend map in `/ping`
  and state pushes while Remote access is on, and sends it over `shareUsage` while it
  controls another terminal; each machine keeps the last seen map for a machine that is
  currently off and computes the pace locally; the balance still comes from the provider.
### Fixed
- Remote control over Tailscale no longer floods the connection: after the first full session
  snapshot, hosts that support incremental snapshots (`GET /events?patch=1`) send only the
  metadata and the changed tail of the item list, so streaming a reply while controlling
  another machine stays small instead of re-sending the whole conversation history.
- A remote terminal no longer lags behind while a reply streams: the host coalesces its
  state and session pushes (at most ~16 a second) instead of sending a full snapshot on
  every streamed chunk.
- Crash diagnostics: main/renderer errors, renderer crashes and exit reasons are written to
  `backroom-main.log` in the app's data folder.

## [0.2.3] - 2026-12-18
### Added
- Long messages you send (a pasted log or a long prompt) are folded to 8 lines with a fade
  and a **Show more** / **Show less** toggle, so they no longer fill the chat.
- **Processes** in the info panel can be stopped from the panel: background shells get a stop
  button that asks Claude Code to stop that task (`stop_task`), and a running tool gets a
  stop button that stops the current turn (same as Stop). Background shells are also tracked
  even when Claude Code's start message uses different wording.
- Clicking the **Peak** / **Off-peak** badge opens a small panel with the price period and
  the time it lasts until.
- The window keeps its size between launches (the size when you resize it is saved), and
  the default size is larger (1440×920, capped to the screen).
- Closing the window keeps Backroom running in the system tray: click the tray icon (or
  **Show Backroom** in its menu) to bring the window back; **Exit** in the tray menu or
  File → Exit quits the app.
### Changed
- Permission modes are now just **Auto**, **Plan** and **Bypass permissions**; Manual and
  Accept edits are removed. A saved old mode opens as Auto.
- Releases now live on `main` with one shared version number for both platforms: a `vX.Y.Z`
  tag on `main` runs the shared `Release` workflow, which builds Windows from `win/dev` and
  macOS from `mac/dev` and publishes one GitHub Release with both platforms' installers
  (one installer per platform; GitHub also lists automatic Source code zip/tar.gz links,
  which are not installers). `windows.yml` on `win/dev` now only builds and tests.
- Windows releases ship only the Setup installer: the portable exe is no longer built.
- Removed the old `feature/windows` branch (its two commits are already in `win/dev`) and
  the branch rules no longer mention it.
### Fixed
- The Effort buttons and the permission-mode chip respond reliably while a reply streams:
  the toolbar is no longer rebuilt on every streamed chunk, the chat redraws at most about
  20 times a second, unchanged messages, tool groups, sidebar rows and info-panel sections
  are reused, and the sidebar caches each transcript's title until the file changes. This
  also fixes the sidebar feeling stuck or not folding when clicked.
- While typing with an IME (e.g. pinyin), the "Message…" placeholder stays hidden until the
  composition is committed or cancelled.
### Removed
- Check-in pause (Settings → **Pause to check in after**) is removed: long turns no longer
  stop after a number of steps, and the "Paused after N steps" card is gone.

## [0.2.2] - 2026-12-18
### Added
- Windows app (`windows/`): an Electron port of the Mac app with the same features and
  `~/.claude-ds` data: chat and streaming, folded tool steps, approval bar and question card,
  Effort levels, permission modes (incl. Auto judging), sidebar with projects and Claude Code
  conversations, providers/settings, info panel with balance and ETA, auto-compact, check-in
  pause, Claude Code import, light theme and text zoom (no dark mode on Windows). Keys are stored encrypted with Windows
  DPAPI and passed to Claude Code via `ANTHROPIC_API_KEY`; the review protocol uses
  `--append-system-prompt-file`. Adds `scripts/setup-ds-config.ps1`, a Windows build workflow
  (`.github/workflows/windows.yml`) producing an installer and portable exe, Node tests and an
  Electron smoke test.
- Text zoom like the Claude app: View → **Zoom In** (⌘+), **Zoom Out** (⌘−), **Actual Size**
  (⌘0), or Settings → **Text size** (80%–150%). Chat, input, sidebar and info panel scale
  together.
- Queued messages: while a reply is running, Return (or the send button) lines the message up
  instead of dropping it. Queued messages sit above the input (**×** removes one) and send one
  after another when the turn ends; after **Stop**, an error or a check-in pause the queue
  waits with **Resume** / **Clear**, and the Stop button is now separate from Send.
- **Processes** in the info panel: what is running right now in the conversation — tools and
  subagents still working, and background commands started with `run_in_background` — with a
  live elapsed time; the section is hidden when nothing runs.
### Changed
- Repository branch cleanup: `main` is now the repository guide (README, docs and LICENSE
  only, no code), the old `dev` branch was deleted (its history stays in `mac/dev` and
  `win/dev`), and `feature/windows` remains a frozen archive.
- Effort levels re-tuned for speed (same as the Mac line): **Standard** is now the fast middle
  level (2-line plan, build and test, one self-review of the diff, low thinking, no reviewer
  subagent); **Thorough** takes the old Standard protocol (direction card when unclear, short
  plan, one fast reviewer when the diff is over ~20 lines, medium thinking). The old heavy
  Thorough flow (2 plan critics, plan approval, 2 reviewers, pro verdict) is removed.
- Sidebar redrawn by hand to match the HTML draft (`design/ui/type-scale.html`): plain project
  rows with a small chevron, a soft grey selection pill instead of system blue, a bordered
  **New Session** button, and the dark sidebar colour from the draft. Fixes rows drawn over
  each other when a project is expanded or collapsed, and over-large, bold conversation titles.
  Arrow keys move through the conversations and Delete removes the selected one.
- One type scale across the window (sidebar 13, chat 14, info panel 13, notes 12; draft in
  the project's `design/ui/type-scale.html`): the info panel is no longer smaller than the
  rest, and its headings are quiet gray instead of bold.
- Less crowded layout: messages and the input bar keep a ~760pt reading width with side
  margins and more space between messages; the rate badge reads just **Peak** / **Off-peak ½**
  (time in its tooltip); the info panel drops rows already shown elsewhere (provider, effort,
  mode), hides session stats until there are any, and lists the 5 latest output files with
  **Show all**.
### Fixed
- New sessions no longer disappear from the sidebar: a pasted image in the first message
  (a transcript line over 256 KB, or an image with no text) gave the session no title, so it
  was hidden. The transcript reader and the Claude Code importer now read long lines, and a
  new session is listed as soon as its transcript is written instead of only when the turn
  ends.
- **Est. runs out in** no longer looks too optimistic: today counts only for the part of the
  day that has passed, and the first day of use no longer counts as a whole day of spending.
- Opening a thinking step or a folded tool card no longer jumps the chat to the top: the
  chat keeps its scroll position, and while a reply streams it only follows the newest
  message when you are at the bottom.
- The **Working…** spinner and the small spinners keep turning smoothly while a reply streams:
  they were re-created on every update, which restarted the animation and made them look stuck.
- Picking an option in a long question card no longer scrolls the card back to the top.
- Resizing the window keeps the chat's scroll position: when you were following the newest
  message it stays pinned to the bottom, and when you had scrolled up it stays put instead of
  jumping back to the top. The info panel also keeps its scroll while messages stream.

## [0.2.1] - 2026-12-17
### Added
- Rate badge in the toolbar: DeepSeek **Peak** or **Off-peak · ½ price**, and until when (your
  Mac's time). Hours from DeepSeek's pricing page: peak is Mon–Fri 01–04 and 06–10 UTC.
- Check-in pause (Settings → **Pause to check in after**, default 25 steps): a long turn
  stops and shows what it did last, with **Continue** or room to type a correction.
- Direction cards: Standard asks a question card (2–4 approaches) when a task is unclear;
  Thorough always asks one before planning, so work starts in the direction you picked.
- Progress notes: on every level the model writes one short line after each step
  ("Step 2/4 done: … Next: …") so you can redirect it early.
- Auto-compact (info panel → **Auto-compact at**: Auto / Off / 250K–800K). After a turn, a
  conversation over the limit is compacted. **Auto** compares the cost of one compaction with
  what it saves on later steps and keeps the limit between 250K and 400K: long multi-step
  turns compact around 250K, short turns wait until 400K.
- Long-conversation banner at 300k context (shown when auto-compact is Off): Compact, or **New session** that opens a fresh
  session in the same project with a hand-off note in the input (goal, decisions, done,
  next) for you to check and send.
- App icon: warm arch doorway with an amber slit of light on cream
  (`assets/AppIcon.svg`; `scripts/make-icon.sh` rebuilds `assets/AppIcon.icns`).
- **Est. runs out in** (info panel): estimated time until the DeepSeek balance runs out, from
  your recent daily spend (`~/.claude-ds/backroom-usage.json`) or this session's active
  burn rate. Display only — no limit is enforced.
- AskUserQuestion opens as a real question card (options, multi-select, free-text answer,
  Skip) instead of an Allow / Deny bar, in every mode including Bypass.
- Shift/Option+Return continues Markdown lists: `1.` → `2.`, `-` → `-`, `- [ ]` → `- [ ]`;
  pressing it on an empty item clears the marker.
- Jump-to-bottom arrow: when you scroll far up in a long conversation, a small ↓ button
  (bottom-right) takes you back to the newest message.
### Changed
- Standard skips its reviewer subagent when the change is 20 lines or fewer (it re-reads its
  own diff instead).
- Tool steps fold like the Claude app: one headline such as "Created and edited
  code-review.md, ran a command +30 −1" (live: "Writing code-review.md"). Expanding shows a
  compact card with one line per step; runs of reads, searches, new files and edits share a
  line, a subagent's steps count toward its own line, and thinking between tools and
  "Allowed" notes are left out. Each line opens to its command and output, or the edit.
- New UI theme (drafts in the project's `design/ui/`): light mode uses **Daylight Native**
  (clean light macOS panes, amber accent); dark mode uses **Midnight Glass** (navy gradient,
  translucent sidebar / info panel, frosted composer and question card).
- Effort levels toned down: Quick uses low thinking; Standard replaces the pro reviewer with
  one fast reviewer (medium thinking, only when files changed); Thorough plans with the main
  model, uses 2 fast plan critics and 2 fast code reviewers, keeps exactly one pro call (the
  final verdict) and 1 fix round.
- The Dock icon no longer bounces. While Backroom is in the background a quiet badge
  shows instead: **!** waits for your approval, **✓** a task finished.
### Fixed
- Moving the window to another display keeps the chat pinned to the newest message.
- Dark mode matches the Midnight Glass design: the window background is navy, so the
  sidebar, toolbar and info panel blend in with the gradient instead of system grey.
- The message box no longer gets stuck one line tall and clips wrapped text: its height is
  re-measured when the width changes (window resize, inspector) and for a trailing newline.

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
