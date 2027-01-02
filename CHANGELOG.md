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
- The title row is higher, with the window buttons, the title and the balance in the middle of it.
- The list of conversations in **General** is always open. Folding a project's threads used to hide it too.
- In full screen the window buttons are part of the title row. They were on a bar of their own that floated over it.

### Fixed
- A card could not be dropped in any column since 0.5.4.
- Triage said that it had closed a card, and nothing happened: it named the card in a way Backroom did not know.
- Switching between **Threads** and **Board**, or folding the panel, scrolled the chat up a little.
- The arrow beside **Show less** points up.
- A folded long message with short lines stood in the middle of its bubble.
- Earlier conversations of a project were missing when its folder has a Chinese name.
- The copy button could lie on the last line of an answer after the chat had changed its width.
- How long the balance lasts counts only the time an agent is really at work. An hour with five minutes of work used to count as a whole hour,
  and a pause after a dear stretch made the speed drop, so it promised too much. Waiting for your answer does not count either. A click on
  the balance says what the number means.

## [0.5.5] - 2027-01-02
### Changed
- The **Threads** panel folds away with the button in the top right corner (⌥⌘0), and stays as you left it. While it is folded, the
  button shows how many threads need you.
- The **Details** column is gone. A click on the balance opens a small window instead: what is left, how full the conversation is (with
  **Compact**), and the threads that cost the most this week. **See all** has every turn.
- What runs in the background shows in the input bar, changed files are in the … menu, and when to compact is in Settings → General.

### Fixed
- Backroom's own notes to the agent (checkpoints, failed checks) were shown as if you had written them.

## [0.5.4] - 2027-01-02
### Changed
- **Model → Auto** stays on the main model, also for hard work. It used to move to the Pro model as soon as it had to think
  more, which on DeepSeek is now the older, dearer and for most coding weaker one. Pro is used where you choose it.
- **Effort → Auto** thinks as much as it can (Max) about work that is clearly hard, and when a part has to be repaired. It was
  High. Ordinary work stays on Low, which costs least; Triage now reads finished work on Low too.
- **Triage** works more carefully. It gets the changes themselves and the pictures an agent made of its result with every report, compares them with
  what you asked, and says so when nobody has looked at the result yet. Agents look at what they made before they call it done.
- Your last messages, word for word, and your pictures go to the agent along with the task. They used to stay in the chat.
- Work that Triage wrote in a form Backroom could not read was lost without a word. Small slips are mended, and otherwise it writes it again.
- "Stop" and "pause" in the chat really stop a task, and a waiting one stays on hold until you say so.
- More about the same screen goes to the task that is open there instead of a second one that undoes it. Triage is told which files open tasks have
  changed, which branch new work starts from, and whether another branch is newer.
- What you correct is written into the project's notes the first time, outdated notes are taken out, and the newest ones are repeated with every message.
- **Merge** uses a line in the language of the project's history when the title is in another one.
- It is interrupted less: a stretch of work may change 400 lines instead of 150, and time without a changed file no longer
  makes it stop and check itself.
- How long the balance lasts is told in hours of work, not days: a range from a busy hour to an average one, and by the
  speed of the last half hour while money goes faster than usual.
- Compacting a long conversation keeps your requests, decisions and rules first, and what is still open.
- The window works like a project page with threads. The sidebar is gone: Triage is always on the left, and a panel on the right has
  **Threads**, **Board** and **Project**. Threads are grouped by what they need: Needs you, Working, Next, Later, Done. A click
  opens a thread in the panel, where you see each step and can write to it, and Triage stays beside it. The line between them can be dragged.
- **Merge** is one click, on the row or in the thread, with the title as the message. A conflict goes back to the agent by itself.
  **Merge with a message…** is in the menu.
- A question with a few answers is answered on its row, without opening anything.
- Work that is ready to merge is in **Needs you** instead of Next, in the list and on the board.
- The balance is always in view, at the right end of the title bar.
- What Triage says by itself names the thread it is about; a click opens it.
- **Merge** also removes the task's branch, once the base branch has everything on it. A branch with more on it stays, and
  Backroom says so. Branches of tasks merged earlier are not touched.
- Auto mode asks before it opens places with keys or passwords (such as `~/.ssh`) or a blocked folder, also in a command that
  names one, and before it changes git's own files (`.git`), whose hooks run later without a question. Other files outside
  the project are checked first; files you attach are read at once.
- The note in a card's details holds longer text with line breaks: Return starts a new line, ⌘Return saves.
- **Delete** in the list of conversations asks before it ends an incognito session that has messages.
### Fixed
- "Runs out in" counted made-up costs of self-tests. It now goes by the record of every turn, and the daily totals file is no longer used.
- An approval shows the whole change, also several edits at once and notebook cells. It used to cut long ones without a word.
- A note typed in a card's details is kept however they close.
- A card given to Triage no longer jumps back to **Later** while its message still waits, which invited a second task.
- A task dropped on **Done** is left alone when git cannot read its changes; it could close without being merged.
- A new API key is stored before the old one goes, and is never visible to other programs as a command.
- Ending one incognito session no longer removes the opened pictures of another.
- VoiceOver calls the rows of the list buttons.
### Removed
- The Board coordinator. Triage is beside the board and changes it. Its old conversations stay on disk and out of History.
- The task card above the chat's input; the row in the list does the same.

## [0.5.3] - 2026-12-31
### Added
- Clicking any board card now opens a detail popover anchored on the card instead of navigating away: task cards and Later/Done items alike show the title, `#N` pill, role tag and coloured state word (or Done/Later), the dates in the card's own wording, a task's latest progress line, part indicator and summary, an editable note with **Save**, and the card's actions — a task card has **Open task page** (the old click), items keep **Move to Done / Move to Later** and **Remove**, and non-Done cards get **Set dates…**, which opens the date editor right from the details. The board stays where it is, Esc or a click outside closes it, and keyboard Return/Space and VoiceOver still open it.
### Changed
- Dark mode now uses **Ink** (`docs/design/dark-mode.html`): flat matte blue-black surfaces (window
  `#0B0E15`, cards `#131722`, sidebar `#090B11`, hairline borders `#222A3B`), an ice-blue accent
  (`#7FB2FF`) for working and active states, and the needs-you orange (`#FF9E5E`) kept only for
  what waits on you. The navy gradient, the orange and blue glow circles and the amber accent are
  gone; title bar, tabs, sidebar, board, plan card and Markdown follow the same palette. Light mode
  (A · Daylight Native) is unchanged.
- Project tabs can be dragged sideways to reorder projects: the General tab stays first and is not
  draggable, the order settles with a short ease and is saved, and the bar auto-scrolls at its edge
  when the tabs overflow. Clicking a tab still switches project; right-click, hover, ⌘1–⌘9 and the
  ⇧⌘P list follow the new order.
- The Board page's chat is now its own **Board coordinator**, a separate conversation per project instead of the project's Triage chat: it has its own session and rules (`BoardCoordinator`), its board/task context on every message (every card with its `#N`, column, note, dates, role/state/progress, open tasks), and a **Clear** (start over) action. Its session is kept per project in `~/.backroom/projects/<id>/board-chat.json` and resumed across restarts; old conversations stay out of Triage's transcript and the sidebar History, and Triage's messages stay out of it. It only arranges the board through the existing `board` entries and `takeBoard` path — tasks, messages and notes it tries to hand out are ignored, dates still need the owner's exact words, and it stays on the main model at low effort (never Pro). The toggle now reads **Board coordinator** / **Ask the coordinator**, and the panel reads "Coordinator is ready / at work", "Clearing" and Stop.
- The docked Board coordinator pane is now resizable: a drag handle on its left edge resizes it live between 260pt and about half the window, and the chosen width is remembered across launches.
### Changed
- The Board is simpler to look at and every card on it can be dragged. A card is its title and number, and adds one small
  line only when there is something to know: a due date, a note, or a state its list does not say. Grab a card anywhere
  and it follows the pointer; the list that takes it lights up and says what the drop does, the ones that do not step
  back, and letting go does it at once: a thing for later dropped on **Working** or **Next** goes to Triage (one message),
  a waiting task starts, an interrupted one continues, a ready one is told what to do next or starts its next part, a
  working one dropped on **Next** stops, a closed one reopens, and one dropped on **Done** is merged after a look at the
  commit message (or closed when it changed nothing). **Needs you** takes nothing, and tasks do not go to **Later**. The
  pencil, **···**, drag handle, dashed gap and *Add date* chip are gone from the cards: notes and dates are in the
  details a click opens and in the right-click menu, which has the same moves.
- Dragging a project tab is now a lifted, pointer-driven drag instead of a dimmed tab with a thin blue line: the tab itself lifts out of the row (badge, name and needs-you dot in a slightly raised, scaled pill) and follows the pointer 1:1, the other tabs slide aside live around a dashed slot where it will land, the tab settles into place with a short ease on release and the order is saved, and the bar still auto-scrolls at its edges when the tabs overflow. General stays first, a click without dragging still switches, hover/tooltip/right-click/⌘1–⌘9 are unchanged, the cursor shows an open/closed hand, and Reduce Motion drops the animations.

- The top of the window is one full-width tab strip under a title bar that shows only the app name
  **Backroom**; the current project's name and path no longer appear as a title block above or
  beside the tabs (they stay in the tab tooltip and the ☰ menu).
- The top bar now matches `docs/design/project-tabs.html`: the system titlebar material and the
  automatic sidebar-toggle button are gone, replaced by Backroom's own 34pt themed bar (dark navy
  gradient in dark mode, light grey in light mode) with the real traffic lights on the left and
  **Backroom** centred across the whole window; its empty area drags the window and double-click
  zooms or minimises per the system preference, and full screen and zoom still work.
### Fixed
- Switching back to the General tab no longer throws away where you were: it reopens the General
  conversation you were last in (a running one keeps going with the same session), falls back to
  one at work or waiting, then the newest, and only starts a new conversation when General has
  none. **New Session** and ⌘N still start a fresh conversation every time.
- A tab half hidden at the edge of the bar can be reached while another tab is dragged there, and a
  drag the system breaks off no longer leaves the lifted tab hanging over the bar.
- The **…** menu of a conversation shows what is chosen now (effort, stops, model, permissions, side
  chat, details), not what was chosen when the page opened.
- Esc stops the Board coordinator, as its Stop button says.
- Dragging a project tab no longer blows up the tab bar: the dashed drop slot keeps the tab's own 30pt height and the tab row stays at its normal height, so the title bar, sidebar and chat no longer get pushed down while a tab is carried.
- The Board's timeline is always at the top — a slim **Timeline — set dates on cards** row until dates exist — and with
  dates it has a chevron collapse toggle, the **Timeline · N dated** count (with its date range when collapsed), a **Show**
  span picker, and "No dates inside these days." when the chosen span has none.
- Cards hold up at real window widths: the **#N** stays on one line and the title wraps only at word boundaries. Columns
  keep a comfortable minimum width: five fit when there is room, and the board scrolls sideways when there is not.
- The **…** menu no longer floats over the middle of the title bar: it sits at the far right of
  Backroom's own 34pt title bar (small, in the theme's text colour) on the chat, project and board
  pages, instead of a system toolbar item the hidden title bar drew centred over the **Backroom**
  title. It opens the same menu as before.
- Dragging a project tab now really reorders it: the tab is a plain view whose high-priority drag
  wins over the bar's scroll, so a press-and-drag moves it sideways (General stays first and does
  not drag), the tab dims and the blue insertion line follows the pointer, the order settles and
  saves on release with a short ease, the bar auto-scrolls at its edges when the tabs overflow, and
  a plain click still switches project.
- The Board coordinator header no longer truncates: the title and its status (**Coordinator is
  ready / at work**, **Needs your answer**, **Clearing**) now sit on two lines, so the full words
  show at the default and wider pane widths while the Clear and close buttons stay reachable at the
  right.
- A board card no longer hangs in the air when macOS takes a drag away half-way.

## [0.5.2] - 2026-12-28
### Added
- The task's plan is now a progress card above the input: while a part runs it folds to one
  compact row — a segmented strip (done parts checked, the current one highlighted with a moving
  gleam, the rest empty), the part's title, and its time/lines used — and a click anywhere on the
  header opens it to every part (title, effort, files, what a finished part did, the current
  part's time and lines bars, and the review's files +/− and check output). A new plan opens by
  default, starting its part folds it back to the compact row, and the fold, chevron, bars and
  gleam move with short, non-bouncy ease (instant under Reduce Motion). The look is archived in
  `docs/design/task-plan-progress.html`.

### Changed
- Projects now switch through a row of tabs across the top of the window (General first, then each
  project): one click turns the whole window to it, the active tab is a white pill with a blue
  underline, and a tab shows an orange dot when its project has something for you. A **☰** button on
  the far left opens a vertical dropdown of every project — badge, name, shortened path, needs-you
  dot, a checkmark on the current one, and an **Add a project folder…** row at the bottom; clicking
  a row switches the window to it, right-clicking opens its actions, and Esc or an outside click
  closes it. The **+** button at the right adds a project folder, right-clicking a tab opens its
  actions, and the tabs scroll horizontally when the window is narrow or there are many projects. The
  old top-left sidebar picker is gone; the quick-switch list stays behind ⇧⌘P (and ⌘1–⌘9), where
  projects can still be reordered. The chosen look is archived in `docs/design/project-tabs.html`
  (and the earlier `docs/design/project-switcher.html`).

### Added
- Every board card can have an owner's note, written inline from a small pencil button (multi-line, Return/blur saves, Escape cancels); it shows on the card and is kept in `board.json`.
- A **Board chat** panel on the Board page — a collapsible docked column to talk to Triage about arranging the board (add, move, rename, note, which task to start next), reusing the project's Triage conversation so its changes show live on the kanban.
- The Board got a compact, always-fitting look (tighter paddings, gaps and type; five columns fill the window and scroll sideways — with a hint — only when genuinely narrow), a **due-date chip on every non-done card** (always visible, red when late; undated cards show an *Add date* chip on hover; the popover adds **Today / Tomorrow / +1 week** quick buttons), and a **stable card number** (`#12`) per project in creation order — never reused, kept in `board.json`, understood by Triage in chat. The board chat is now open by default, its header toggle reads **Triage chat** / **Ask Triage**, and it docks below the board on narrow windows instead of squeezing the columns. The look is archived in `docs/design/board-ddl-compact.html`.

### Changed
- Board cards are readable and fully clickable: titles and notes wrap over 2-3 lines (long text truncates with a tooltip), a task card opens the task, and a Later item opens a popover with its note. **Move to Done / Move to Later** is on the card's right-click menu and popover, so a card moves without dragging.

### Fixed
- The plan card stays in bounds and folds correctly: its expanded part list now scrolls inside a height cap (the header and Start/Continue row stay visible at the smallest window, largest text zoom and with Side Chat open), starting or continuing a part folds the card back to the compact row, a narrow window no longer collapses the part title, and the card no longer rebuilds on every streamed line while a part runs.

### Changed
- Triage is now cost-aware when it picks a model: it leaves **Model** out (Auto, on the main model) for UI and layout changes, docs, tests, reviews, and broad or clear-spec multi-file edits, and reserves Pro for a genuinely hard problem — an unclear-cause bug, concurrency or performance work, a security-sensitive change, or a deep design with real trade-offs. The MODEL rule and the agent's model-switching rule both state Pro costs about **3–8×** the main model per token (half price off-peak), read from the provider's prices, and say to leave it out when unsure.

### Added
- A cost guard on Triage's Pro tasks: with **Settings → General → Ask before Triage starts a task on Pro** on (the default), a task Triage marks Pro waits on its card as **Allow Pro?** with the cost difference shown, and starts only when you pick **Start on Main** (pins Main) or **Start on Pro**. A task on Pro shows an orange **Pro ~N×** badge in its header and card, and a running Pro task gets a **Switch to Auto** button.

## [0.5.1] - 2026-12-27
### Added
- **Hard work runs on the Pro model** on DeepSeek when a Pro model is set (different from the main model): every task and
  conversation has a **Model** choice (**Auto** / **Main** / **Pro**) — Triage can assign it per task and it can be changed on
  the task page and in the … menu. **Auto** sends clearly hard work (High or Max thinking, complex Triage tasks) to
  `deepseek-v4-pro` and ordinary work stays on `deepseek-flash`; Triage is told to assign Pro to complex tasks. The agent
  can also move the same conversation to Pro for a genuinely hard step and back to the main model on the same session
  (the mark is hidden from the chat and the session restarts where it was). Other providers and providers without a
  Pro model never change models, and the info panel shows the model in use.
- Project page: a **Progress** tracker beside **Notes**. Your own progress notes are kept with the project, and open and
  finished tasks are grouped by lane (Needs you, Working, Next, Finished) with what each did, taken from the agent's final
  reply after a turn that ended normally. A stopped, failed, redirected, compacting, wrapped-up, background or notification
  turn never replaces it, and a plan-only final reply leaves it as it was. Every task agent is asked to end with a short summary.
### Changed
- The Board is a kanban: **Needs you**, **Working**, **Next**, **Later** and **Done** side by side, the same lanes as the
  sidebar, with compact cards (title, role, state and one line of progress) that open the task when clicked. Things on the
  list can be dragged between **Later** and **Done**. A board file that cannot be read or saved is said on the board.
- **Ready for you** tasks now sit in **Next** in the sidebar as well as on the board.
- The project page is easier to read: notes show as a bullet list (first three rules, then **Show all**), the check
  and setup commands as one line with a copy button that opens on click, and a **Suggested setup** shows only what
  differs from the setup in use (changed fields, added and removed rules, added, changed and removed roles) with
  unchanged parts folded; the setup in use folds to a header while a suggestion is open. Editing stays inline.
- Side chat is now one small thread per conversation and task, each with its own saved history in
  `~/.claude-ds/backroom-side-chats.json`. Open it from the bubble on a conversation's row in the
  sidebar, or with ⌘; and `/btw` on the current conversation. It opens in its own column beside the
  info panel, which stays visible. Answers still come only from what the conversation already knows,
  use no tools, and never enter it. A thread is removed with its conversation, task or project; a
  file that cannot be read is kept aside, never overwritten.
- Info panel: **Est. runs out in** reacts to spending the same day. The estimate uses the
  faster of today's run rate (today's spend over the elapsed part of today, ignored in the
  first hour) and the recent daily average; when today's pace wins, the detail line shows both.
- The Triage chat no longer stacks a card for every open task under the conversation. It shows at most one card above the
  input, for the task that most needs you (a question, a stopped turn, failed setup, or ready work). Working and Next tasks
  live in the sidebar, each row with title, state, role and one short line of the latest progress; clicking opens the task.
- The task card shows what the task needs first (its question, a waiting plan, ready work or setup error, with a ready
  card's file and line summary) and never duplicates the question shown above the input. **Next** in the sidebar now
  holds ready work as well as queued tasks.
### Fixed
- Side chat is only offered where the conversation is on screen: no bubble or shortcut on closed, queued or setting-up
  tasks or on read-only Claude Code conversations (continue one first), and it closes when switching to a project page or
  board. Asking on the side of a read-only Claude Code row no longer starts a process or turns it into an editable
  conversation. Removing a project also removes the side-chat threads of its tasks and conversations, and a side-chat file
  that exists but cannot be read is kept aside like a corrupt one.
- Board: every column now fills the board's height and scrolls its own cards, so a card dropped anywhere on **Later** or
  **Done** lands and the drop highlight covers the whole column, and the horizontal scroll bar stays at the bottom of
  the window. Columns are narrower at small windows and at larger text sizes, the details wrap instead of truncating,
  and dragging to the edge scrolls the board to **Later** / **Done**. Cards can be focused with the keyboard (Return
  opens a task or moves a thing between **Later** and **Done**) and read and moved with VoiceOver; the hover calendar
  button is no longer in the focus chain while hidden. **Done** things show the same green **Done** as tasks, things on
  the list show a drag handle and hover border, and an empty board shows one calm note above the columns.
- Project page: clearing **Base branch** (in the setup editor or by accepting a setup with none) returns the project to the
  repository's checked-out branch instead of keeping the old one.
- Hovering a task, a queued message or a board date shows a short one-line tip instead of the whole request or message.
- Project page **Progress**: notes are saved after a short pause or when you leave the field instead of on every keystroke;
  a finished task with no summary shows no request text; renaming a task (or Backroom naming it after its first answer)
  updates its progress entry title.
- One-line progress skips fenced code blocks and strips `__bold__` and `*italic*` marks. Closed tasks show no progress line.

## [0.5.0] - 2026-12-25
### Added
- Every project has a **Triage**, the only one you talk to: say what you want, and it splits it into tasks, decides who does
  each (coder, researcher, reviewer or tester), starts them, looks at each result and tells you. Tasks show as cards
  under the chat with **Merge** and **See changes**, and their questions appear above its input. At most two work at
  once; when you have been away for 30 minutes no new one starts, and it sends a task back at most twice by itself.
- Triage speaks up by itself: when a task makes progress, waits for you, shows no sign of life, is cut off or has ended. A dot
  in the sidebar shows that there is something new.
- Every project has a **Board**: what needs you, is under way, comes next, was left for later, and is done. Triage keeps
  it from the work and your conversation; you can add to it and change it. It has a timeline only when there are dates, and
  Triage can only set a date with your own words for it.
- **Costs and Bill** (click the balance, or in the **…** menu): every turn with its tokens and cost, and Backroom's own
  small calls. Import the month's export from DeepSeek to compare them: hours that agree confirm the turns in them,
  and the others say why they may differ. The bill counts by the hour, not by the turn.
- **Weekly Report** (**…** menu): a draft of a project's week on one page, from its tasks and git: what was merged with files,
  lines and cost, what is still open, and commits outside tasks. Edit, copy or save it. No model writes it.
- The project page shows the setup and notes, and you can edit them there. Saying "remember …" to Triage adds a note.
- The balance is at the bottom of the sidebar.
- Claude asks only when it matters, and checks itself: after 8 minutes or 150 changed lines it has to compare its
  work with your request before it goes on. After 30 minutes without you it waits. At most one sub-agent per
  stretch. The limits are in Settings → General.
- In a task, larger work is split into parts. Backroom runs the project's check after each one, lets Claude repair
  a failure once, and stops when it fails again. **Undo this part** takes back one part.
- **Stops → After every part** shows a plan first and waits for you before each part.
- Manual (⌘?, or in the **…** menu): a page for every part of Backroom, with search and
  links between the pages. It is in Chinese, comes with the app and works offline. The same pages are
  on GitHub in `docs/manual`.
- Incognito sessions, only in General (**New Incognito Session**, or ⌥⌘N): the conversation is not saved and
  is gone when you end it or quit Backroom, and Claude's memory is neither read nor written. Files it changes
  stay changed, and its cost counts towards the balance estimate. Needs a Claude Code
  with `--no-session-persistence`.
### Changed
- The sidebar shows Triage, the board, the project page, and tasks as Needs you, Working and Next. Finished tasks and old
  conversations are folded at the end.
- Effort, Stops, permissions, side chat and the manual are in one **…** menu. The panel with the
  numbers is closed until you choose **Show Details** there.
- **Effort** is now how deep the model thinks: **Auto** (default) rates each message and part, or pick Low, High or
  Max. It replaces Quick / Standard / Thorough; Thorough asked for "medium", which DeepSeek takes for "high" on every step.
- The FAQ is now only in the Help menu.
- Replies look like Claude's: clearer headings, lists, tables and quotes, and code blocks as cards with their
  language, colours and a copy button (without a language, long lines wrap). A whole reply can be selected
  at once up to the next code block, and bold text next to Chinese punctuation is shown as bold.
- Quitting while an agent works asks first.
- The cost of titles and Auto's checks counts towards the daily pace of the balance.
- Sending a picture, long command outputs and reading the lists of conversations no longer hold up the window.
- A conversation that rests for 20 minutes gives its Claude Code process (a few hundred megabytes) back. The next
  message picks it up where it was.
- A long pasted text is laid out only as far as it is shown.
### Fixed
- Long conversations scrolled slowly and the input did not answer. The chat now lays out
  the newest part and adds earlier messages when you stop scrolling near its top. Scrolling itself no
  longer updates the chat. Scrolling up while a reply is written, even a little, is not pulled back.
- The window froze while a tool result with a large picture came in, and while a conversation with thousands
  of steps opened. Moving any window to another display no longer jumps the chat to the newest message.
- `build-app.sh --install` stops when signing fails, and moves the old app to `~/Backroom-backups`
  instead of deleting it.
- Two spinners showed while Claude was thinking or running a step.
- Continuing a conversation after Backroom was restarted charged all its earlier turns again, so the
  cost was too high and the balance seemed to last shorter. Days already recorded are not changed.
- Messages: ones that start with `<` were missing from reopened conversations; Backroom's own waiting messages counted as
  yours, so Claude worked on longer without you; Stop at rest marked the next turn as stopped.
- When Claude Code was killed in the middle of a turn, nothing was said and the project's chat waited for ever. Error
  texts with Chinese characters could get lost.
- Tasks: more than eight in one answer were dropped without a word; one that waits for a task listed after it started
  at once; a message to a task that had not started was refused; a role without a description made the whole setup unreadable;
  a waiting task counted as "Setup failed" after a restart.
- A task whose plan waits for you said "No files changed" and offered to close it, and one with parts to go offered
  **Merge**. The card now says what it waits for. A turn that fails before it starts says why instead of "unknown".
- Several git commands at once could wait for each other for ever, and then no task started, showed its changes or merged
  until Backroom was restarted. Macs with few cores were hit first.
- Two tasks that started at the same moment could fail with "failed to read … commondir".
- **Stop** and quitting left a check or setup command running when it did not listen.
- Lists: a new conversation had two entries; deleting or moving a conversation at work could bring it back or cut it off; an older look
  through the Claude Code conversations could replace a newer one; a project could not be dragged to the last place.
- **Delete** in the sidebar with the project's chat selected threw the whole chat away.
- Blocked folders: a link to a folder, or its name in other capitals, was not recognised, and conversations
  read before a folder was blocked stayed visible. `/x/foo-2` no longer counts as `/x/foo`.
- Files that cannot be read (projects, providers, spend) are kept aside instead of being overwritten.
- Pasting from Excel, Word or Numbers inserts the text, not a picture of it.
- Turning **Needs an API key** off and on again finds the saved key.
- An output of `.zprofile` no longer ends up in the PATH. The day in the spend log follows the time zone.
### Removed
- The Team list, the page for new tasks, and Triage as a step of its own: the chat learns the project while it works.
- Remote access over Tailscale, and the terminal selector. It showed only plain chats, without tasks or the project
  page, and opened a network port. Everything on this Mac stays as it was.

## [0.4.0] - 2026-12-23
### Added
- Projects are pages: the project picker in the top left corner (⇧⌘P, or ⌘1–⌘9) turns the whole
  window to a project, with its team, tasks and conversations. **New** (⌘N) is a page of its own.
- Triage: a project nobody set up yet starts with an introduction. Triage reads it, asks a few
  questions and proposes its sub-agents, what every agent must know, and how to prepare a task.
  Nothing is used before you accept it, and your project's files are not changed.
- Roles: a project's page and the sidebar show who is on the team and who is at work, also when a
  task hands over to a sub-agent. A task can be given to a role. Sub-agents in the project's
  `.claude/agents` show too.
- Tasks: **New** in a project gives an agent its own copy of the code, a git worktree on its own
  branch, so several tasks can change the same files at once and your project folder stays as it is. A task keeps its conversation, shows whether it is working,
  needs you or was interrupted, and can be continued after a restart. An optional setup command
  per project (such as `npm ci`) prepares each new copy.
- Discarding a task commits what is left to its branch and removes the copy; the branch stays and
  the task can be reopened.
- Changes (⇧⌘D): what a task changed, file by file, with the numbers in its header. Click a line to
  comment on it; all comments go to the agent as one message.
- Merge: puts a task on its base branch as one commit and closes it. Nothing is pushed, uncommitted
  work in the project folder is never overwritten, and on a conflict nothing changes and the agent
  can resolve it. Needs git 2.38 or later.
- Side chat (⌘; or `/btw`): ask about a conversation, also while Claude works, without adding to it.
  Only on this Mac, not for conversations on other machines.
- In a task, Auto asks before git commands that reach other tasks, such as `git stash`,
  `git worktree` or deleting a branch.
- Messages while Claude works: Return hands a message over at once and Claude reads it after its
  current step, in the same turn. **Send now** (⌘↩) does not wait: a running command or sub-agent
  goes on in the background, and a reply being written is cut short. Needs a Claude Code with
  `--replay-user-messages`; otherwise messages wait for the turn's end as before.
- Info panel: a click on something running shows the whole command or request, with its live
  output or a sub-agent's steps.
### Changed
- **Stop** with messages queued now sends them next, like Claude Code.
- Old conversations are folded away under **History**; only the ones in use have a row.
- Backroom opens on the page of the project used last.
- Standard and Thorough no longer stop before a push that your own global `CLAUDE.md` allows
  without asking; every other outward action is still asked.
### Fixed
- Info panel: sub-agents no longer vanish from the running list right after they start, commands
  that ended in the background no longer stay in it, and long names are no longer cut to one line.
  The list is now at the top.
- A conversation that goes on by itself, after background work ended, shows as working.
- Changing Effort in an existing conversation now also changes its working rules. Before, Claude
  Code kept the rules the conversation had started with; only the thinking depth changed.

## [0.3.1] - 2026-12-19
### Changed
- Long conversations stay responsive: typing no longer lays out the whole history, finished
  messages are skipped while a reply streams, pictures are decoded once, and an old
  conversation is shown in one go.
- With Remote access on, nothing is prepared for other machines while none is connected, and
  pictures are no longer packed into every update.
- Folds open with a short fade and a turning arrow, and approval and question cards fade in.
  Follows the system's **Reduce motion** setting.
- Every push to a Mac branch is now built and self-tested on GitHub, with a DMG to download.
### Fixed
- Turning off **Allow bypass permissions** now switches every open conversation, and the
  default for new ones, back to Auto; before, they kept running everything without asking.
- Auto mode no longer takes a path such as `project/../elsewhere`, or a link out of the
  project, for an edit inside the project.
- Approval cards that Claude Code withdrew, or that belong to a stopped turn, go away instead
  of blocking the queue, and an Auto check that finishes after a stop is ignored.
- A message that could not be sent stays in the input instead of being lost.
- Backroom no longer risks quitting when it writes to a Claude Code that has just exited.
- Changing Effort no longer leaves old background commands listed as running, and
  "Compacting…" no longer sticks when Claude Code exits while compacting.
- Remote access starts by itself when Tailscale connects after Backroom, and web pages can no
  longer reach it through their own domain name (DNS rebinding).
- The count of running tasks no longer counts a new conversation twice or includes idle ones.
- Settings, projects and titles are saved in one step, so a crash cannot leave a cut-off file.

## [0.3.0] - 2026-12-18
### Added
- Replies stream as they are written: Claude Code's partial message events grow the reply
  line by line (up to ~25 updates a second) instead of dropping the whole answer in at once.
  The chat follows the reply only while you are at the bottom, so scrolling up to read stays
  put; sending a message jumps to the bottom once, and queued or background turns do not
  pull you down.
- Effort is saved per conversation (`backroom-session-efforts.json`): reopening a
  conversation restores its level, and changing it affects only that conversation. Settings
  → General → Effort is the default for new conversations.
- **Terminal switcher (Tailscale):** the toolbar's provider dropdown is now a terminal selector
  listing this Mac and the other machines on your Tailscale network. Pick another machine whose
  Backroom has remote access turned on and the whole window (sidebar, conversations, chat,
  info panel, settings) shows and controls that machine; switch back anytime. While the other
  terminal is selected, this Mac's tasks keep running in the background, and switching away
  from this Mac while it has running tasks asks first. Settings → **Remote access
  (Tailscale)** lets other machines connect here (off by default; listens only on the
  Tailscale address, no other network can reach it); that toggle always belongs to this Mac,
  even while another terminal is selected. Model providers stay in Settings → Providers and
  are shown in the info panel. The protocol matches the Windows line (`/ping`, `/events`,
  `/rpc` on port 47810), so Mac and Windows Backrooms can control each other.
- **Shared usage (Tailscale):** the balance **Est. runs out in** (ETA) in the info panel now
  combines the daily spend of the connected machines (Mac and Windows) instead of each
  machine counting only its own spend. A machine offers its raw daily spend map in `/ping`
  and state pushes while Remote access is on, and sends it over `shareUsage` while it
  controls another terminal; each machine keeps the last seen map for a machine that is
  currently off and computes the pace locally; the balance still comes from the provider.
- Long messages you send (a pasted log or a long prompt) are folded to 8 lines with a fade
  and a **Show more** / **Show less** toggle, so they no longer fill the chat.
- **Processes** in the info panel can be stopped from the panel: background shells get a stop
  button that asks Claude Code to stop that task (`stop_task`), and a running tool gets a
  stop button that stops the current turn (same as Stop). Background shells are also tracked
  even when Claude Code's start message uses different wording.
- Clicking the **Peak** / **Off-peak** badge opens a small panel with the price period and
  the time it lasts until.
- The default window is larger (1440×920); the size you resize it to is kept between
  launches.
- Closing the window keeps Backroom running in the menu bar: click the menu bar icon (or
  **Show Backroom** in its menu) to bring the window back; **Exit** in the menu or ⌘Q quits.
- Queued messages: while a reply is running, Return (or the send button) lines the message up
  instead of dropping it. Queued messages sit above the input (**×** removes one) and send one
  after another when the turn ends; after **Stop** or an error the queue waits with **Resume** /
  **Clear**, and the Stop button is now separate from Send.
- **Processes** in the info panel: what is running right now in the conversation — tools and
  subagents still working, and background commands started with `run_in_background` — with a
  live elapsed time; the section is hidden when nothing runs.
### Changed
- Permission modes are now just **Auto**, **Plan** and **Bypass permissions**; Manual and
  Accept edits are removed. A saved old mode opens as Auto.
### Fixed
- Remote control over Tailscale no longer floods the connection or stalls loading a
  conversation: the event stream is gzip-compressed when the client accepts it, hosts that
  support incremental snapshots (`GET /events?patch=1`) send only the metadata and the
  changed tail of the item list after the first full snapshot, and user images are fetched
  separately on demand (`GET /image`) instead of being re-sent as base64 in every snapshot.
  Streaming a reply while controlling another machine stays small, and a conversation with a
  long history and pasted screenshots opens right away while its images fill in.
- Chat status spinners ("Thinking…", "Working…" and running steps) now share one size and
  spacing, so the rows line up instead of one spinner being smaller and the text cramped.
- The chat no longer clears or stays blank after sending a message or reopening a
  conversation: message rows are laid out eagerly instead of in a lazy stack that could stay
  empty until scrolled; history appears at the newest message as soon as loading finishes.
- Resizing the window keeps the chat's scroll position: when you were following the newest
  message it stays pinned to the bottom, and when you had scrolled up it stays put instead of
  jumping back to the top.
- The sidebar no longer stalls re-reading every conversation's first prompt on each refresh:
  titles are cached until the transcript file changes.
- While typing with an IME (e.g. pinyin), the "Message…" placeholder stays hidden until the
  composition is committed or cancelled.
### Removed
- Check-in pause (Settings → **Pause to check in after**) is removed: long turns no longer
  stop after a number of steps, and the "Paused after N steps" card is gone.

## [0.2.3] - 2026-12-18
### Changed
- Releases now live on `main` with one shared version number for both platforms: a `vX.Y.Z`
  tag on `main` runs the new `Release` workflow, which builds macOS from `mac/dev` and
  Windows from `win/dev` and publishes one GitHub Release with one installer per platform:
  the macOS DMG and the Windows Setup installer (choose the version and platform on the
  Releases page). `./scripts/build-app.sh --dmg` packages the macOS installer.
- Repository branch cleanup: `main` is now the repository guide (`README.md`, `docs/`,
  `LICENSE`) plus the release workflow, with no app code; the old `dev` and `feature/windows`
  branches were deleted (their history stays in `mac/dev` and `win/dev`).
- Branch lines split: Mac work continues on `mac/dev` (`mac/<name>` feature branches), Windows
  on `win/dev`. The two lines are never merged; cross-line writes need the owner's explicit
  permission for that exact action. Each session also checks the other line's `CHANGELOG.md`
  and reminds the owner whether to sync new fixes or changes.
### Fixed
- New sessions no longer disappear from the sidebar: transcripts are read in chunks, so a long
  paste in the first message (e.g. an image) no longer hides the session; image-only first
  messages get the title **Image**; the Claude Code importer reads long lines too; and a new
  session is listed as soon as its transcript is written instead of only when the turn ends.
- **Est. runs out in** no longer looks too optimistic: today counts only for the part of the
  day that has passed, and the first hour of the first day falls back to the session pace.
- While a reply streams, the chat only follows the newest message when you are already at
  the bottom, so scrolling up during a reply stays put.

## [0.2.2] - 2026-12-18
### Added
- Text zoom like the Claude app: View → **Zoom In** (⌘+), **Zoom Out** (⌘−), **Actual Size**
  (⌘0), or Settings → **Text size** (80%–150%). Chat, input, sidebar and info panel scale
  together.
### Changed
- Effort levels re-tuned for speed: **Standard** is now the fast middle level (2-line plan, build
  and test, one self-review of the diff, low thinking, no reviewer subagent); **Thorough** takes
  the old Standard protocol (direction card when unclear, short plan, one fast reviewer when the
  diff is over ~20 lines, medium thinking). The old heavy Thorough flow (2 plan critics, plan
  approval, 2 reviewers, pro verdict) is removed.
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
