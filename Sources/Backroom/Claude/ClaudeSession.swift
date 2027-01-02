import Foundation
import AppKit
import Combine

/// A message typed while a reply is running; it waits above the composer and sends next.
struct QueuedMessage: Identifiable {
    /// Also its id at Claude Code.
    let id = UUID().uuidString.lowercased()
    let text: String
    let attachments: [Attachment]
    /// Who it comes from, and how hard it is, see `send`.
    let stretch: ClaudeSession.Stretch
    let depth: Thinking?
    /// Claude Code has it and reads it after its current step. Otherwise it waits here for the
    /// end of the turn.
    var handedOver = false
}

/// Something running right now in a conversation, listed in its input bar.
struct RunningProcess: Identifiable {
    enum Kind { case tool, background }
    let id: String
    let kind: Kind
    let name: String
    let summary: String
    let startedAt: Date
    let outputPath: String
    let taskId: String
    /// What it is doing right now, e.g. a sub-agent's current step.
    var detail = ""
    /// The full command or request, and a sub-agent's steps so far.
    var request = ""
    var steps: [String] = []
}

struct BackgroundTask {
    let id: String
    let summary: String
    var outputPath: String
    let startedAt: Date
    var status: String
    /// Name of the sub-agent; nil = a command.
    var role: String?
    /// The tool call that started it.
    var toolID = ""
    var detail = ""
    var request = ""
    var steps: [String] = []
}

/// How a turn ended, given to `onTurnEnd`: `completed` is true only when the turn ended normally
/// (not stopped, redirected, failed, wrapped up, or a compaction); `selfStarted` is true for a
/// turn Claude Code started itself (background work that ended) rather than a reply to a message;
/// `answer` is the last text the agent wrote in that turn alone, never an earlier turn's.
struct TurnSummary: Equatable {
    let completed: Bool
    let selfStarted: Bool
    let answer: String
}

/// Runs one long-lived `claude` process for a project in stream-json mode and
/// translates its events into chat items and permission requests.
@MainActor
final class ClaudeSession: ObservableObject {
    /// Not @Published: that copies the whole array on every change. Edits happen in place and
    /// announce themselves here; loading an old conversation announces once at the end.
    var items: [ChatItem] = [] {
        didSet { if !replaying { itemsChanged() } }
    }
    /// Fires after `items` changed (the chat uses it to follow a streaming reply).
    let itemsDidChange = PassthroughSubject<Void, Never>()
    @Published var pending: [PermissionRequest] = [] {
        didSet {
            if oldValue.isEmpty, !pending.isEmpty { clock.ask() } else if !oldValue.isEmpty, pending.isEmpty { clock.answer() }
        }
    }
    /// How long it was really at work since the last charge.
    var clock = WorkClock()
    @Published var queue: [QueuedMessage] = []
    /// A waiting message was taken out before Claude read it.
    var onUnqueued: ((String) -> Void)?
    @Published var busy = false
    @Published var running = false
    @Published var costCNY: Double = 0
    @Published var sessionID: String?
    /// True while an old conversation is read from disk (large ones take a moment).
    @Published var loading = false
    // Session stats, shown in the usage popover.
    @Published var tokensIn: Double = 0
    @Published var tokensOut: Double = 0
    @Published var tokensCached: Double = 0
    @Published var contextUsed: Int = 0
    @Published var contextWindow: Int = 1_000_000
    @Published var outputs: [String] = []          // files written or edited, newest last
    @Published var activeSeconds: Double = 0
    @Published var compacting = false
    @Published var mode: PermissionMode = .auto
    /// Effort chosen for this conversation (saved per session; new sessions start from Settings).
    @Published var effort: Effort = .natural
    /// Which model the main thread uses right now: the main model, or the Pro model where the owner
    /// chose it. There the agent can go back and forth with a model mark (see `ModelSwitch`).
    @Published private(set) var modelTier: ModelTier = .main
    /// The task's or conversation's model choice. Auto, the default, is the main model.
    @Published var modelChoice: ModelChoice = .auto
    /// Called when the Model choice changes (AppStore persists it for this session).
    var onModelChoiceChange: ((ModelChoice) -> Void)?
    /// Thinking depth right now. Automatic unless the owner picked one.
    private(set) var thinking = Thinking.usual
    /// The owner's choice for this conversation; nil = automatic.
    @Published private(set) var fixedThinking: Thinking?
    var onThinkingChange: ((Thinking?) -> Void)?
    /// Says how hard a message of the owner is. Asked while Claude already works on it.
    var judgeDepth: ((String) async -> Thinking)?
    /// Counts the owner's messages, so a late answer about an old one is ignored.
    private var ownerTurn = 0
    private var startedThinking: Thinking?
    /// How long it may work before it has to hand back; nil = no limit.
    var workLimit: (() -> WorkLimit)?
    /// Work since the owner last said something: time at work and lines written.
    @Published private(set) var stretchSeconds = 0.0
    @Published var stretchLines = 0
    /// Work since the owner last took part, over all stretches.
    private(set) var aloneSeconds = 0.0
    var stretchAgents = 0
    /// Tool calls of sub-agents over the limit; they are stopped as soon as they have an id.
    var extraAgents: Set<String> = []
    /// How often the limit is looked at, and how long Claude has to wrap up (tests use less).
    var limitTick = 5.0
    var limitGrace = 60.0
    private var limitTask: Task<Void, Never>?
    var wrapUpAt: Date?
    /// The request to wrap up, until Claude Code has read it.
    var wrapUpID: String?
    var limitReason: String?

    enum TurnOutcome: Equatable { case finished, stopped, failed, limit(String)
        /// Ended by itself, but only because it was asked to.
        case wrappedUp
    }
    var turnOutcome = TurnOutcome.finished
    /// What Claude wrote in the current or last turn.
    var turnText = ""
    /// Its last sub-agent ended while no turn was running.
    var onIdle: (() -> Void)?
    /// Why Auto has to ask before this file is edited; nil = no reason.
    var editGate: ((String) -> String?)?
    /// Files the owner allowed although `editGate` asked.
    var allowedEdits: Set<String> = []
    /// Called when the Effort choice changes (AppStore persists it for this session).
    var onEffortChange: ((Effort) -> Void)?
    /// Called when Claude Code changes the mode itself (e.g. leaving plan mode).
    var onModeChange: ((PermissionMode) -> Void)?
    /// Current effort and provider for sending the next queued message (set by AppStore).
    var sendConfig: (() -> (effort: Effort, provider: Provider)?)?
    var interrupted = false
    /// When each running tool started (only for live turns, not replayed history).
    var toolStart: [String: Date] = [:]
    /// Live Bash calls that asked to run in the background (run_in_background).
    var backgroundRequested: Set<String> = []
    /// Background Bash commands started with run_in_background, until their task notification.
    @Published var bgTasks: [BackgroundTask] = []
    var turnStart: Date?
    /// First item of the running turn, so its answer never comes from an earlier turn.
    private var turnFirstItem = 0
    /// Triage's answers about tasks by themselves, by row: the short ids of those tasks.
    private(set) var about: [String: [String]] = [:]
    private var aboutNext: (tasks: [String], from: Int)?

    /// A report on tasks goes to Triage; its answer is about those.
    private func noteReport(_ text: String) {
        aboutNext = text.hasPrefix(TaskReport.prefix) ? (TaskReport.tasks(in: text), items.count) : nil
    }

    /// The answer to the report is there.
    func markAnswer() {
        guard let next = aboutNext else { return }
        aboutNext = nil
        guard !next.tasks.isEmpty, next.from < items.count, let item = items[next.from...].last(where: {
            if case .assistant(_, let text) = $0 { return !Dispatch.visible(text).isEmpty }
            return false
        }) else { return }
        about[item.id] = next.tasks
    }
    /// The running turn was started by Claude Code itself (background work that ended), not by
    /// a message from the owner or Backroom.
    private(set) var turnSelfStarted = false
    /// Model steps (main-thread calls) in this turn, and a running average for Auto compact.
    var stepIDs: Set<String> = []
    var stepsPerTurn = 15.0
    /// The running turn is a /compact (the compacting flag clears before its result arrives).
    var compactTurn = false
    /// Context size right after the last compaction; auto-compact waits for real growth past it.
    var postCompact = 0
    var lastEvent = Date()

    let project: Project
    /// A Claude Code conversation shown read-only until the owner continues it. It never starts
    /// a process and never turns into a Backroom conversation by itself.
    let imported: Bool
    /// Set when this conversation works on a task: `project.path` is then the task's worktree.
    var task: TaskContext?
    /// Who this conversation works as.
    var role = WorkTask.Role.coder
    /// The project's briefing and sub-agents, asked for before every start.
    var agentSetup: (() -> AgentSetup)?
    private var startedSetup: AgentSetup?
    /// What the owner has answered to questions, besides their messages.
    var answersGiven: [String] = []
    /// What Claude has to know with every message but the owner does not see, e.g. the open tasks.
    var context: ((_ message: String) -> String?)?
    /// A file outside the project that Auto lets this conversation write.
    var allowedFile: String?
    /// Set for an incognito session: Claude Code runs without saving it, so its process is all there is
    /// and cannot be replaced without losing what was said.
    var incognito: IncognitoFiles?
    private var toldProvider = false
    /// Sub-agents running right now, by tool call.
    var runningRoles: [String: String] = [:]
    var activeRole: String? {
        bgTasks.last { $0.role != nil }?.role ?? runningRoles.max { $0.key < $1.key }?.value
    }
    /// Tools of the main conversation that have not answered yet: tool call → name.
    var mainTools: [String: String] = [:]
    /// Commands the turn waits for that Claude Code can move to the background.
    var movable: Set<String> = []
    /// Move the running command to the background as soon as Claude Code can.
    var moveWhenPossible = false
    /// The turn was cut short to send a message, not to stop the work.
    var redirecting = false
    /// Claude Code reports its background work itself (else it is read from tool results).
    var reportsTasks = false
    /// Side chat: questions about this conversation that do not become part of it.
    @Published var side: [SideQuestion] = []
    /// Key of the saved side-chat thread; nil = not saved (e.g. an incognito session).
    var sideThreadKey: String?
    /// Saves the finished answers of `side` (set by AppStore for conversations and tasks).
    var saveSide: (([SideQuestion]) -> Void)?
    var onSessionID: ((String) -> Void)?
    /// A turn was handed to Claude Code. Its end calls onTurnEnd, or onBroken when the process dies.
    var onTurnStart: (() -> Void)?
    var onTurnEnd: ((TurnSummary) -> Void)?
    var onBroken: (() -> Void)?
    var provider: Provider = .deepSeek
    private(set) var startedProvider: Provider?

    private var process: ClaudeProcess?
    /// Unsent text and attachments, kept while you look at other conversations.
    var draft = ""
    var draftAttachments: [Attachment] = []
    /// Every session, so quitting the app can stop their Claude Code processes.
    static let live = NSHashTable<ClaudeSession>.weakObjects()
    /// When it was last looked at or at work.
    var lastUsed = Date()
    /// Passes changes on to the AppStore, and what it last told the list of threads.
    var watcher: AnyCancellable?
    var watchScheduled = false
    var shownActivity = ""
    /// Auto mode checks still waiting for a verdict (request ids).
    var judging: Set<String> = []
    var meter = UsageMeter()
    /// Since when tokens may have been used that no result has reported yet.
    var openSince: Date?
    var startedEffort: Effort?
    var startedTier: ModelTier?
    /// A tier the agent asked for with a model mark for this session; nil = routing decides.
    var agentTier: ModelTier?
    /// Per assistant message of the current turn: the model mark it asked for and whether it
    /// also called a tool. Only the last message, with no tool call, may switch the model.
    var messageRequests: [String: (tier: ModelTier?, tool: Bool)] = [:]
    var lastAssistantMid: String?

    /// One content block streamed with `--include-partial-messages`. Deltas accumulate in
    /// `text`; the published item is refreshed at most ~25 times a second so a long reply
    /// appears line by line without rebuilding the chat for every token.
    struct StreamBlock {
        let mid: String
        let kind: String
        let itemID: String
        let base: String
        let startedAt: Date
        var text = ""
        var finalized = false
    }
    var streamMid: String?
    var streamBlocks: [Int: StreamBlock] = [:]
    var streamFlushScheduled = false

    /// `resume`: a saved conversation. It is read off the main thread; until then it is `loading`.
    init(project: Project, resume: SessionInfo? = nil, imported: Bool = false) {
        self.project = project
        self.imported = imported
        Self.live.add(self)
        guard let resume else { return }
        sessionID = resume.id
        loading = true
        let file = resume.file
        Task.detached(priority: .userInitiated) {
            let events = ClaudeProcess.Events(list: SessionIndex.history(file))
            await MainActor.run {
                self.replay(events.list)
                self.loading = false
            }
        }
    }

    /// Show an old conversation from its transcript.
    var replaying = false

    private func itemsChanged() {
        objectWillChange.send()
        itemsDidChange.send()
    }

    /// Where a row is. An old conversation asks this for every tool result, so its rows are looked
    /// up in a table; in a live one the row is near the end.
    func place(of id: String) -> Int? {
        if replaying {
            while placed < items.count { places[items[placed].id] = placed; placed += 1 }
            guard let i = places[id] else { return nil }
            if i < items.count, items[i].id == id { return i }
        }
        return items.lastIndex { $0.id == id }
    }
    private var places: [String: Int] = [:]
    private var placed = 0

    private func replay(_ events: [[String: Any]]) {
        replaying = true
        defer {
            markAnswer()
            replaying = false
            places = [:]
            placed = 0
            itemsChanged()
        }
        for o in events {
            if o["type"] as? String == "user", let msg = o["message"] as? [String: Any] {
                var text = ""
                var pics: [Data] = []
                if let s = msg["content"] as? String { text = s }
                else if let arr = msg["content"] as? [[String: Any]] {
                    text = arr.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                        .filter { !$0.hasPrefix(Self.hintPrefix) }.joined(separator: "\n")
                    pics = arr.compactMap { b in
                        guard b["type"] as? String == "image", let src = b["source"] as? [String: Any],
                              let d = src["data"] as? String else { return nil }
                        return Data(base64Encoded: d)
                    }
                }
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { markAnswer(); noteReport(text) }
                if text.hasPrefix("This session is being continued from a previous conversation") {
                    items.append(.note(text: "Conversation compacted (earlier part summarized)"))
                } else {
                    if OwnerText.isInternal(text) { text = ""; pics = [] }
                    if !text.isEmpty || !pics.isEmpty { items.append(.user(text: text, images: pics)) }
                }
            }
            handle(o)
        }
    }

    // MARK: Start / stop

    static func claudePath() -> String? {
        if let p = ProcessInfo.processInfo.environment["BACKROOM_CLAUDE_PATH"], !p.isEmpty,
           FileManager.default.isExecutableFile(atPath: p) { return p }
        let candidates = [Paths.home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// PATH from the user's login shell, so project scripts find brew, node, gh, xcodebuild.
    nonisolated static let loginPath: String = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // Its own line: the owner's .zprofile may print something too.
        p.arguments = ["-lc", "printf '\\n%s\\n' \"$PATH\""]
        let pipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "/usr/bin:/bin:/usr/sbin:/sbin" }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let s = out.split(separator: "\n").last.map(String.init) ?? ""
        let fallback = "\(Paths.home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return s.isEmpty ? fallback : s + ":" + fallback
    }()

    func start(effort: Effort, provider: Provider, resume: String?) {
        guard process == nil else { return }
        if Paths.isBlocked(project.path) {
            items.append(.note(text: "Blocked folder. Backroom will not run here."))
            return
        }
        // Without its worktree the agent would run in another folder, or not at all.
        if let task, !GitWorktree.isWorktree(task.worktree) {
            items.append(.note(text: "The task's worktree is missing: \(task.worktree)"))
            return
        }
        guard let claude = Self.claudePath() else {
            items.append(.note(text: "Claude Code (claude) not found. Install it first."))
            return
        }
        if incognito != nil {
            if !ClaudeFlags.known { ClaudeFlags.probe(claude, path: Self.loginPath) }
            // Never fall back to a session that is saved.
            guard ClaudeFlags.noPersistence else {
                items.append(.note(text: "Incognito needs a newer Claude Code. Update it with `claude update`, then restart Backroom."))
                return
            }
            if sessionID != nil {
                sessionID = nil
                contextUsed = 0
                items.append(.note(text: "Claude Code had stopped. Incognito is not saved, so Claude does not know what was said above."))
            }
        }
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--include-partial-messages",
                    "--permission-prompt-tool", "stdio", "--permission-mode", mode.cliMode,
                    "--allow-dangerously-skip-permissions"]
        args += ["--settings", provider.settingsJSON()]
        // A resumed conversation keeps its old model name otherwise.
        if !provider.canUsePro { modelTier = .main }
        let worker = effort.worker(provider, tier: modelTier)
        if !worker.isEmpty { args += ["--model", worker] }
        let setup = agentSetup?() ?? AgentSetup()
        startedSetup = setup
        // The project's chat has rules of its own, not the ones for changing code. Incognito
        // sessions cannot be restarted, so they get no model-switching rule.
        let extra = [role == .triage ? nil : effort.protocolText(inTask: task != nil, limit: workLimit?() ?? WorkLimit(),
                                                                   provider: incognito == nil && modelChoice == .pro ? provider : nil, tier: modelTier),
                     task?.prompt, setup.prompt].compactMap { $0 }
        if !extra.isEmpty { args += ["--append-system-prompt", extra.joined(separator: "\n\n")] }
        // Claude Code otherwise keeps the prompt of the conversation's first message, so a changed
        // Effort would only change the thinking depth and not the way of working.
        if ClaudeFlags.promptSnapshot { args += ["--system-prompt-snapshot", "off"] }
        if ClaudeFlags.agents, let agents = setup.agents { args += ["--agents", agents] }
        if ClaudeFlags.replayMessages { args.append("--replay-user-messages") }
        if ClaudeFlags.effort { args += ["--effort", thinking.rawValue] }
        if incognito != nil { args.append("--no-session-persistence") }
        else if let resume { args += ["--resume", resume] }

        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_CONFIG_DIR"] = Paths.configDir
        // The variable would also overrule the effort of every sub-agent.
        env["CLAUDE_CODE_EFFORT_LEVEL"] = ClaudeFlags.effort ? nil : thinking.rawValue
        env["PATH"] = Self.loginPath
        if let incognito {
            incognito.create()
            env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
            env["CLAUDE_CODE_TMPDIR"] = incognito.folder
        }
        env.removeValue(forKey: "ANTHROPIC_API_KEY")
        env.removeValue(forKey: "ANTHROPIC_AUTH_TOKEN")

        let p = ClaudeProcess(claude, args, folder: project.path, environment: env)
        do {
            // Late output of a process that was replaced does not count.
            try p.run(
                onEvents: { [weak self, weak p] events in
                    for e in events.list { if let self, self.process === p { self.handle(e) } }
                },
                onError: { [weak self, weak p] text in
                    if let self, self.process === p { self.items.append(.note(text: text)) }
                },
                onEnd: { [weak self, weak p] status, signal in
                    if let self, self.process === p { self.ended(status, signal) }
                })
        } catch {
            items.append(.note(text: "Could not start claude: \(error.localizedDescription)"))
            return
        }
        process = p
        meter.processStarted()
        running = true
        reportsTasks = false
        startedEffort = effort
        startedThinking = thinking
        startedTier = modelTier
        startedProvider = provider
        toldProvider = false
        self.provider = provider
    }

    /// Claude Code ended by itself: it crashed, was killed, or refused to start.
    private func ended(_ status: Int32, _ signal: Bool) {
        let working = busy
        endRun()
        if working {
            items.append(.note(text: "Claude Code stopped in the middle of its work (\(signal ? "signal" : "exit") \(status)). Send a message to go on."))
            onBroken?()
        } else if status != 0, !signal {
            items.append(.note(text: "Session ended (exit \(status))."))
        }
    }

    func stop() {
        guard let p = process else { return }
        endRun()
        p.terminate()
    }

    /// Stops and waits until Claude Code is really gone, so nothing writes to its folder any more.
    func stopAndWait() async {
        guard let p = process else { return }
        stop()
        await Task.detached { p.waitForEnd(seconds: 5) }.value
    }

    /// The app quits. A short wait lets each one save what it used.
    static func stopAll() {
        let all = live.allObjects, processes = all.compactMap(\.process)
        for s in all { s.stop() }
        for p in processes { p.waitForEnd(seconds: 1.5) }
        for s in all { s.incognito?.remove() }
    }

    /// Nothing would be lost if its process ended now.
    var isResting: Bool {
        process != nil && !isWorking && !loading && incognito == nil && pending.isEmpty && queue.isEmpty && judging.isEmpty
            && !side.contains(where: \.waiting)
    }

    /// Ends an incognito session and removes its files. A running turn is stopped first, so that
    /// Claude Code still says what it cost.
    func endIncognito() async {
        onTurnEnd = nil
        onIdle = nil
        clearQueue()
        if busy {
            interrupt()
            for _ in 0..<50 where busy { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        await stopAndWait()
        items = []
        side = []
        incognito?.remove()
    }

    /// The process is gone: nothing it was doing can still be running, waiting for an answer
    /// or compacting.
    private func endRun() {
        process = nil
        running = false
        busy = false
        interrupted = false
        compacting = false
        compactTurn = false
        // What a stopped turn used comes with the next result.
        openSince = openSince ?? turnStart
        turnStart = nil
        pending.removeAll()
        clock.stop()
        judging.removeAll()
        flushStreamItems()
        streamMid = nil
        streamBlocks.removeAll()
        messageRequests.removeAll()
        lastAssistantMid = nil
        finishRunningTools()
        bgTasks = []
        redirecting = false
        // Messages it had not read yet wait here again.
        for i in queue.indices { queue[i].handedOver = false }
        for q in side where q.waiting { answerSide(q.id, nil, error: "Claude Code stopped before it answered.") }
    }

    /// Settings changed: restart on the same session so the next turn uses them.
    func ensure(effort: Effort, provider: Provider) {
        if running, incognito != nil {
            _ = applyThinking()
            if provider != startedProvider, !toldProvider {
                toldProvider = true
                items.append(.note(text: "This incognito session stays on \(self.provider.name), with the settings it started with. Start a new one to use the changed provider."))
            }
            return
        }
        let desired = routedTier(provider)
        let effective = provider.canUsePro ? (agentTier ?? desired) : .main
        if running, effort == startedEffort, provider == startedProvider, modelTier == startedTier, modelTier == effective,
           (agentSetup?() ?? AgentSetup()) == startedSetup, applyThinking() { return }
        // A new start would end the sub-agents that are at work.
        if running, provider == startedProvider, isThinking, applyThinking() { return }
        // A restart the agent did not ask for (settings or model choice changed, or a stopped
        // process) goes back to the conversation's starting tier: Pro where the owner chose it, main
        // otherwise. Only the agent's model mark switches mid-task.
        agentTier = nil
        modelTier = desired
        stop()
        start(effort: effort, provider: provider, resume: sessionID)
    }

    /// The tier the conversation's choice starts on.
    func routedTier(_ provider: Provider) -> ModelTier {
        modelChoice.tier(provider: provider)
    }

    /// The model tier this conversation uses right now (while running), or will start on its
    /// next turn. Used where it is shown, so the shown model matches how it is routed.
    func shownTier(_ provider: Provider) -> ModelTier {
        if running, let startedTier { return provider.canUsePro ? startedTier : .main }
        return routedTier(provider)
    }

    /// The model this conversation uses, as shown to people (without Claude Code's `[1m]`).
    func shownModel(_ provider: Provider) -> String {
        effort.worker(provider, tier: shownTier(provider)).replacingOccurrences(of: "[1m]", with: "")
    }

    /// Owner changed the conversation's or task's model choice: the next turn starts on the
    /// newly routed model. An idle process is left alone until then (so a waiting side question
    /// or background shell is not cut off); if the choice keeps the same tier, no restart is needed.
    func setModelChoice(_ choice: ModelChoice, provider: Provider) {
        guard choice != modelChoice else { return }
        modelChoice = choice
        agentTier = nil
        onModelChoiceChange?(choice)
        if !running { modelTier = routedTier(provider) }
    }

    // MARK: Model switching

    /// The model the final assistant message of the turn asked for. A message that called a
    /// tool cannot switch, and asking for the model already in use changes nothing.
    func requestedModel() -> ModelTier? {
        guard let mid = lastAssistantMid, let entry = messageRequests[mid], !entry.tool else { return nil }
        return entry.tier
    }

    /// Restart the same conversation on the model the agent asked for, then let it go on
    /// without anything typed by the owner. Returns false when the switch could not be made.
    @discardableResult
    func switchModel(to tier: ModelTier, effort: Effort, provider: Provider) -> Bool {
        guard incognito == nil, let sid = sessionID, tier == .main || provider.canUsePro else { return false }
        let previous = modelTier
        stop()
        agentTier = tier
        modelTier = tier
        start(effort: effort, provider: provider, resume: sid)
        guard running else {
            agentTier = nil
            modelTier = previous
            return false
        }
        let note: String
        let text: String
        if tier == .pro {
            note = "Switched to \(provider.proName) for a hard step"
            text = """
            \(ModelSwitch.mark(.pro))
            Backroom switched this conversation to the Pro model (\(provider.proName)) for the hard step you marked. Continue from where you stopped and do not repeat work already done. As soon as the hard step is done, end your message with \(ModelSwitch.mark(.main)) on a line of its own and make no tool call in that message to return to the main model.
            """
        } else {
            note = "Back to the main model (\(provider.mainName))"
            text = """
            \(ModelSwitch.mark(.main))
            Backroom switched this conversation back to the main model (\(provider.mainName)). Continue from where you stopped. Stay on the main model unless another step is genuinely hard.
            """
        }
        items.append(.note(text: note))
        let (content, _, _) = Self.content(text, [])
        guard write(["type": "user", "message": ["role": "user", "content": content] as [String: Any]]) else {
            items.append(.note(text: "Could not continue after switching models."))
            return false
        }
        beginTurn()
        return true
    }

    /// Changes the thinking depth without a restart, which would end background commands.
    private func applyThinking() -> Bool {
        if thinking == startedThinking { return true }
        guard ClaudeFlags.effort, write(["type": "control_request", "request_id": UUID().uuidString,
                                         "request": ["subtype": "apply_flag_settings",
                                                     "settings": ["effortLevel": thinking.rawValue]] as [String: Any]])
        else { return false }
        startedThinking = thinking
        return true
    }

    /// The last turn had to stop because it got long. True once, so nobody answers it twice.
    func takeLimit() -> Bool {
        switch turnOutcome {
        case .limit, .wrappedUp: turnOutcome = .finished; return true
        default: return false
        }
    }

    // MARK: Send

    /// Who a message comes from, for the limits: the owner, or Backroom itself, which goes on with
    /// the same stretch of work or starts the next one.
    enum Stretch { case owner, same, next }

    /// The owner picks the thinking depth, or leaves it to Backroom (nil).
    func fixThinking(_ t: Thinking?) {
        guard t != fixedThinking else { return }
        fixedThinking = t
        onThinkingChange?(t)
        useDepth(t ?? .usual)
    }

    /// For a conversation that is opened again.
    func restoreThinking(_ t: Thinking?) {
        fixedThinking = t
        thinking = t ?? thinking
    }

    /// Also while Claude works: it counts from the next step on.
    private func useDepth(_ t: Thinking) {
        thinking = fixedThinking ?? t
        if running { _ = applyThinking() }
    }

    /// `depth`: how hard the work is, when that is known already.
    /// Returns false when the message was not sent, so the caller can keep the text.
    @discardableResult
    func send(_ text: String, images: [Attachment] = [], effort: Effort, provider: Provider, stretch: Stretch = .owner, depth: Thinking? = nil) -> Bool {
        // The old messages would land behind the new one.
        guard !loading else { return false }
        if busy {
            enqueue(text, images: images, stretch: stretch, depth: depth)
            return true
        }
        interrupted = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return false }
        if stretch == .owner || depth != nil { thinking = fixedThinking ?? depth ?? .usual }
        ensure(effort: effort, provider: provider)
        guard running else { return false }
        var (content, pics, files) = Self.content(trimmed, images)
        if !trimmed.hasPrefix("/"), let context = context?(trimmed) {
            let blocks = content as? [[String: Any]] ?? [["type": "text", "text": content]]
            content = [["type": "text", "text": Self.hintPrefix + "\n" + context + "\n</backroom-hint>"] as [String: Any]] + blocks
        }
        guard write(["type": "user", "message": ["role": "user", "content": content] as [String: Any]]) else { return false }
        let compacts = trimmed == "/compact" || trimmed.hasPrefix("/compact ")
        // What a summary has to keep is not the owner's text.
        let shown = trimmed == Self.compactCommand ? "/compact" : trimmed
        noteReport(trimmed)
        if !OwnerText.isInternal(trimmed) { items.append(.user(text: shown, images: pics.map(\.data), files: files)) }
        if compacts { compacting = true; compactTurn = true }
        else {
            if stretch != .same { resetStretch() }
            if stretch == .owner { aloneSeconds = 0 }
            ownerTurn += 1
            if stretch == .owner, depth == nil, fixedThinking == nil, let judgeDepth {
                let turn = ownerTurn
                Task { [weak self] in
                    let depth = await judgeDepth(trimmed)
                    guard let self, self.ownerTurn == turn, self.busy, depth != .usual else { return }
                    self.useDepth(depth)
                }
            }
        }
        beginTurn()
        return true
    }

    /// For Backroom's own messages: an old conversation is read from disk first.
    func sendWhenLoaded(_ text: String, images: [Attachment] = [], provider: Provider, stretch: Stretch = .owner) {
        guard loading else { send(text, images: images, effort: effort, provider: provider, stretch: stretch); return }
        Task { @MainActor [weak self] in
            while self?.loading == true { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard let self else { return }
            self.send(text, images: images, effort: self.effort, provider: provider, stretch: stretch)
        }
    }

    func beginTurn(selfStarted: Bool = false) {
        busy = true
        turnSelfStarted = selfStarted
        turnStart = Date()
        clock.start()
        turnFirstItem = items.count
        lastUsed = Date()
        stepIDs = []
        turnText = ""
        messageRequests.removeAll()
        lastAssistantMid = nil
        onTurnStart?()
        watchLimit()
    }

    /// The final assistant reply of the turn that just ended, never an earlier turn's and never an
    /// earlier message in the same turn. Backroom's own blocks (e.g. a plan) are left out; a
    /// plan-only final reply has no answer.
    func answerInTurn() -> String {
        guard turnFirstItem < items.count else { return "" }
        guard let last = items[turnFirstItem...].last(where: {
            if case .assistant(_, _) = $0 { return true }
            return false
        }), case .assistant(_, let text) = last else { return "" }
        return TaskPlan.visible(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The plan in the last turn's text, handed out once.
    func takePlan() -> [TaskPlan.Part]? {
        guard let parts = TaskPlan.parse(turnText) else { return nil }
        turnText = ""
        return parts
    }

    /// The work handed out in the last turn, once.
    func takeWork() -> Dispatch? {
        guard let work = Dispatch.parse(turnText) else { return nil }
        turnText = ""
        return work
    }

    // MARK: Limit

    private func resetStretch() {
        stretchSeconds = 0
        stretchLines = 0
        stretchAgents = 0
        wrapUpAt = nil
        limitReason = nil
    }

    /// Counts while an agent works. Time in which it waits for the owner does not count.
    private func watchLimit() {
        guard limitTask == nil, workLimit != nil else { return }
        limitTask = Task { @MainActor [weak self] in
            var last = Date()
            while let tick = self?.limitTick {
                try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
                guard let self, self.isThinking else { break }
                let now = Date()
                // A Mac that was asleep did not work.
                if self.pending.isEmpty, !self.compactTurn {
                    let worked = min(now.timeIntervalSince(last), tick * 2)
                    self.stretchSeconds += worked
                    self.aloneSeconds += worked
                }
                last = now
                self.checkLimit(now)
            }
            self?.limitTask = nil
        }
    }

    /// Close to the limit Claude is asked to wrap up; if it is still at work past the limit, it is stopped.
    private func checkLimit(_ now: Date) {
        guard let limit = workLimit?(), !compactTurn, pending.isEmpty else { return }
        let used = limit.used(seconds: stretchSeconds, lines: stretchLines)
        guard let asked = wrapUpAt else {
            guard used >= 0.8 else { return }
            wrapUpAt = now
            guard busy, ClaudeFlags.replayMessages else { return }
            let id = UUID().uuidString.lowercased()
            let text = Self.hintPrefix + "\n" + limit.wrapUp + "\n</backroom-hint>"
            if write(["type": "user", "uuid": id, "message": ["role": "user", "content": text]]) {
                wrapUpID = id
                items.append(.note(text: "Time for a check: Claude was asked to finish its step"))
            }
            return
        }
        guard used >= 1, now.timeIntervalSince(asked) >= limitGrace else { return }
        wrapUpAt = now
        let reason = limit.reason(seconds: stretchSeconds, lines: stretchLines)
        if limitReason == nil { items.append(.note(text: "Stopped by Backroom: \(reason)")) }
        limitReason = reason
        for t in bgTasks where t.role != nil { _ = stopProcess("bg-" + t.id) }
        if busy { interrupt() }
    }

    /// A message the way Claude Code takes it: pictures inline, other files by path.
    private static func content(_ text: String, _ images: [Attachment]) -> (Any, [Attachment], [String]) {
        let pics = images.filter(\.isImage)
        let files = images.compactMap(\.fileURL).map(\.path)
        var prompt = text
        if !files.isEmpty {
            prompt += (prompt.isEmpty ? "" : "\n\n") + (text.isEmpty ? Say.system : Say(text))("Attached files (read them with the Read tool):", "附件（用 Read 工具读）：") + "\n"
                + files.map { "- " + $0 }.joined(separator: "\n")
        }
        var content: Any = prompt
        if !pics.isEmpty {
            var blocks: [[String: Any]] = pics.map {
                ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType,
                                             "data": $0.data.base64EncodedString()]]
            }
            if !prompt.isEmpty { blocks.append(["type": "text", "text": prompt]) }
            content = blocks
        }
        return (content, pics, files)
    }

    // MARK: Side chat

    /// Asks about the conversation without adding to it, also while Claude works. The answer comes
    /// from what is already in the conversation; it uses no tools.
    func askSide(_ text: String, provider: Provider) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A read-only Claude Code conversation cannot be started; it has to be continued first.
        guard !question.isEmpty, sessionID != nil, !imported else { return }
        let q = SideQuestion(question: question)
        let before = side.compactMap { q in q.answer.map { ["question": q.question, "response": $0] } }.suffix(20)
        side.append(q)
        // A new process would know nothing of an incognito session.
        if !running, incognito == nil {
            agentTier = nil
            modelTier = routedTier(provider)
            start(effort: effort, provider: provider, resume: sessionID)
        }
        openSince = openSince ?? Date()   // counted in the next result
        guard running, write(["type": "control_request", "request_id": q.id,
                              "request": ["subtype": "side_question", "question": question, "history": Array(before)] as [String: Any]])
        else { answerSide(q.id, nil, error: "Claude Code could not be started."); return }
    }

    func cancelSide(_ id: String) {
        write(["type": "control_cancel_request", "request_id": id])
        side.removeAll { $0.id == id }
    }

    func answerSide(_ id: String, _ answer: String?, error: String?) {
        guard let i = side.firstIndex(where: { $0.id == id }) else { return }
        side[i].answer = answer
        if answer == nil { side[i].error = error ?? "No answer." }
        if answer != nil { saveSide?(side) }
    }

    /// Clears the finished questions of this side chat, also from the saved thread.
    func clearSide() {
        side.removeAll { !$0.waiting }
        saveSide?(side)
    }

    // MARK: Queue

    func enqueue(_ text: String, images: [Attachment] = [], stretch: Stretch = .owner, depth: Thinking? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        var q = QueuedMessage(text: trimmed, attachments: images, stretch: stretch, depth: depth)
        // Claude Code reads a message between two steps of the same turn. Commands such as
        // /compact need a turn of their own, and what is behind one keeps its place.
        if busy, running, ClaudeFlags.replayMessages, !compacting, !compactTurn, !trimmed.hasPrefix("/"),
           queue.allSatisfy(\.handedOver) {
            let (content, _, _) = Self.content(trimmed, images)
            q.handedOver = write(["type": "user", "uuid": q.id, "message": ["role": "user", "content": content] as [String: Any]])
        }
        queue.append(q)
    }

    /// Do not wait for the current step: a running command or sub-agent goes on in the background
    /// and Claude reads the messages in the same turn; a reply being written is cut short.
    func sendQueuedNow() {
        guard busy, queue.contains(where: \.handedOver) else { _ = resumeQueue(); return }
        if !movable.isEmpty {
            moveToBackground()
        } else if pending.isEmpty, mainTools.values.contains("Bash") {
            // It can be moved a few seconds after it started; a short one ends by itself.
            moveWhenPossible = true
        } else {
            redirecting = true
            write(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]])
        }
    }

    func moveToBackground() {
        moveWhenPossible = false
        write(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "background_tasks"]])
    }

    /// Claude Code has read a message that was sent while it worked: it is part of the chat now.
    func delivered(_ id: String) {
        if id == wrapUpID { wrapUpID = nil; return }
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        let q = queue.remove(at: i)
        if q.stretch != .same { resetStretch() }
        if q.stretch == .owner { aloneSeconds = 0 }
        if let depth = q.depth { useDepth(depth) }
        let (_, pics, files) = Self.content(q.text, q.attachments)
        if !OwnerText.isInternal(q.text) { items.append(.user(text: q.text, images: pics.map(\.data), files: files)) }
    }

    func takeBack(_ id: String) {
        write(["type": "control_request", "request_id": UUID().uuidString,
               "request": ["subtype": "cancel_async_message", "message_uuid": id]])
    }

    func removeQueued(_ id: String) {
        // Claude Code may be reading it right now; its answer ("cancelled") removes the row.
        if queue.contains(where: { $0.id == id && $0.handedOver }) { takeBack(id); return }
        unqueue { $0.id == id }
    }

    func clearQueue() {
        for q in queue where q.handedOver { takeBack(q.id) }
        unqueue { !$0.handedOver }
    }

    /// Takes messages out that Claude never read.
    func unqueue(_ which: (QueuedMessage) -> Bool) {
        let gone = queue.filter(which)
        guard !gone.isEmpty else { return }
        queue.removeAll(where: which)
        for q in gone { onUnqueued?(q.text) }
    }

    /// Send the next queued message now (after Stop or an error paused the queue).
    @discardableResult
    func resumeQueue() -> Bool {
        return drainQueue()
    }

    @discardableResult
    func drainQueue() -> Bool {
        // What Claude Code already has goes first, and it starts that turn itself.
        guard !busy, !queue.isEmpty, pending.isEmpty, !queue.contains(where: \.handedOver) else { return false }
        guard let cfg = sendConfig?() else { return false }
        let next = queue.removeFirst()
        send(next.text, images: next.attachments, effort: cfg.effort, provider: cfg.provider, stretch: next.stretch, depth: next.depth)
        if !busy {
            // The process could not be started; keep the message queued.
            queue.insert(next, at: 0)
            return false
        }
        return true
    }

    /// Changing when it stops needs a new process, which an incognito session cannot have.
    var stopsFixed: Bool { incognito != nil && running }

    /// Changes when this conversation stops.
    func setEffort(_ e: Effort) {
        guard e != effort, !stopsFixed else { return }
        effort = e
        onEffortChange?(e)
    }

    /// Change how much runs without asking; applies immediately to a running session.
    func setMode(_ m: PermissionMode) {
        mode = m
        if running {
            write(["type": "control_request", "request_id": UUID().uuidString,
                   "request": ["subtype": "set_permission_mode", "mode": m.cliMode]])
        }
    }

    /// The context size that triggers compaction after a turn (nil = off). See AutoCompact.
    func autoCompactLimit(provider: Provider? = nil) -> Int? {
        guard let p = provider ?? startedProvider else { return nil }
        return AutoCompact.limit(window: contextWindow, stepsPerTurn: stepsPerTurn, price: p.mainPrice)
    }

    func compact(effort: Effort, provider: Provider) {
        guard !busy else { return }
        send(Self.compactCommand, effort: effort, provider: provider)
    }

    /// A summary alone keeps the code and loses the owner: 250-400K tokens become about 10K. So it is
    /// told what must not get lost. One line, as a command is.
    static let compactCommand = "/compact Keep as completely as you can, before anything about code: every request, decision, rule and preference "
        + "of the owner, in their own words and with the reason they gave; what was promised to them; what is done, still open or waiting for "
        + "them; names and numbers of tasks and cards with their state; what was tried and did not work. Newer words of the owner replace older "
        + "ones. Leave out tool output, file contents and details that can be read again from the files."

    /// Older Backroom builds added a hidden "<backroom-hint>" block; it is filtered when shown.
    static let hintPrefix = "<backroom-hint>"

    /// A quiet badge on the Dock icon while the app is in the background (no bouncing).
    /// "!" waits for your approval, "✓" means a task finished. Cleared when you come back.
    static func markDock(_ label: String) {
        guard let app = NSApp, !app.isActive else { return }
        if app.dockTile.badgeLabel == "!" && label == "✓" { return }
        app.dockTile.badgeLabel = label
    }

    func interrupt() {
        guard busy else { return }
        interrupted = true
        write(["type": "control_request", "request_id": UUID().uuidString,
               "request": ["subtype": "interrupt"]])
    }

    /// Stop one entry from the Processes panel: a background shell through the CLI's stop_task
    /// control request, or the running tool of the current turn through interrupt (Stop).
    func stopProcess(_ procId: String) -> Bool {
        guard !procId.isEmpty else { return false }
        if procId.hasPrefix("bg-") {
            let taskId = String(procId.dropFirst(3))
            return write(["type": "control_request", "request_id": UUID().uuidString,
                          "request": ["subtype": "stop_task", "task_id": taskId]])
        }
        interrupt()
        return true
    }

    func answer(_ req: PermissionRequest, allow: Bool, always: Bool = false) {
        var inner: [String: Any]
        if allow {
            inner = ["behavior": "allow", "updatedInput": req.input]
            if always, !req.suggestions.isEmpty { inner["updatedPermissions"] = req.suggestions }
            if let f = Self.editedFile(req.toolName, req.input) { allowedEdits.insert(f) }
        } else {
            inner = ["behavior": "deny", "message": "The owner denied this action in Backroom."]
        }
        write(["type": "control_response",
               "response": ["subtype": "success", "request_id": req.id, "response": inner]])
        // Approving a plan leaves plan mode, like in Claude Code.
        if allow && req.toolName == "ExitPlanMode" && mode == .plan {
            setMode(.auto)
            onModeChange?(.auto)
        }
        pending.removeAll { $0.id == req.id }
        aloneSeconds = 0
        // It has just been told to go on.
        lastEvent = Date()
        items.append(.note(text: (allow ? "Allowed: " : "Denied: ") + req.toolName))
    }

    /// The file an edit tool is about to change; nil for other tools.
    static func editedFile(_ tool: String, _ input: Any) -> String? {
        guard AutoJudge.editTools.contains(tool), let d = input as? [String: Any] else { return nil }
        return (d["file_path"] as? String) ?? (d["notebook_path"] as? String)
    }

    /// Answers an AskUserQuestion request: allows the tool with `answers` merged into its input.
    func answerQuestion(_ req: PermissionRequest, answers: [String: String]) {
        let updated = AskUserQuestion.updatedInput(req.input, answers: answers)
        write(["type": "control_response",
               "response": ["subtype": "success", "request_id": req.id,
                            "response": ["behavior": "allow", "updatedInput": updated]]])
        pending.removeAll { $0.id == req.id }
        aloneSeconds = 0
        // It has just been told to go on.
        lastEvent = Date()
        answersGiven += answers.values
        let summary = answers.map { "\($0.key) → \($0.value)" }.joined(separator: "; ")
        items.append(.note(text: "Answered: " + String(summary.prefix(160))))
    }

    /// Skips an AskUserQuestion request (the model is told the owner skipped it).
    func skipQuestion(_ req: PermissionRequest) {
        write(["type": "control_response",
               "response": ["subtype": "success", "request_id": req.id,
                            "response": ["behavior": "deny", "message": "The owner skipped the question."]]])
        pending.removeAll { $0.id == req.id }
        aloneSeconds = 0
        // It has just been told to go on.
        lastEvent = Date()
        items.append(.note(text: "Skipped: AskUserQuestion"))
    }

    /// False when there is no process to write to.
    @discardableResult
    func write(_ obj: [String: Any]) -> Bool {
        guard let process else { return false }
        process.write(obj)
        return true
    }

    // MARK: Formatting

    static func summary(_ name: String, _ input: [String: Any]) -> String {
        if let c = input["command"] as? String { return c }
        if let f = input["file_path"] as? String { return f.replacingOccurrences(of: Paths.home, with: "~") }
        if let p = input["pattern"] as? String { return p }
        if let d = input["description"] as? String { return d }
        if let u = input["url"] as? String { return u }
        return ""
    }

    static func detail(_ name: String, _ input: [String: Any]) -> String {
        var lines: [String] = []
        if name == "ExitPlanMode", let plan = input["plan"] as? String { return plan }
        if let c = input["command"] as? String { lines.append("$ " + c) }
        if let d = input["description"] as? String { lines.append(d) }
        if let f = input["file_path"] as? String { lines.append(f) }
        if let old = input["old_string"] as? String, let new = input["new_string"] as? String {
            lines.append("- " + old.prefix(1500).replacingOccurrences(of: "\n", with: "\n- "))
            lines.append("+ " + new.prefix(1500).replacingOccurrences(of: "\n", with: "\n+ "))
        } else if let content = input["content"] as? String {
            lines.append(String(content.prefix(3000)))
        }
        if lines.isEmpty, let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted]),
           let s = String(data: data, encoding: .utf8) {
            lines.append(String(s.prefix(3000)))
        }
        return lines.joined(separator: "\n")
    }

    /// Everything the owner says yes to. Only something enormous is cut, and then that is said first.
    static func approvalDetail(_ name: String, _ input: [String: Any], limit: Int = 50_000) -> String {
        if name == "ExitPlanMode", let plan = input["plan"] as? String { return plan }
        func marked(_ text: String, _ mark: String) -> String {
            mark + " " + text.replacingOccurrences(of: "\n", with: "\n" + mark + " ")
        }
        func change(_ o: [String: Any]) -> [String] {
            var out: [String] = []
            if let old = o["old_string"] as? String { out.append(marked(old, "-")) }
            if let new = o["new_string"] as? String { out.append(marked(new, "+")) }
            return out
        }
        var lines: [String] = []
        if let c = input["command"] as? String { lines.append("$ " + c) }
        if let d = input["description"] as? String { lines.append(d) }
        for key in ["file_path", "notebook_path"] { if let f = input[key] as? String { lines.append(f) } }
        lines += change(input)
        for e in input["edits"] as? [[String: Any]] ?? [] {
            lines += change(e)
            if e["replace_all"] as? Bool == true { lines.append("(everywhere in the file)") }
        }
        if input["replace_all"] as? Bool == true { lines.append("(everywhere in the file)") }
        for key in ["content", "new_source"] { if let text = input[key] as? String { lines.append(text) } }
        // Whatever else belongs to it, such as the cell of a notebook or a command in the background.
        let texts: Set = ["command", "description", "file_path", "notebook_path", "old_string", "new_string", "content", "new_source"]
        let rest = input.filter { key, value in
            switch key {
            case "edits": return !(value is [[String: Any]])
            case "replace_all": return !(value is Bool)
            default: return !(texts.contains(key) && value is String)
            }
        }
        if !rest.isEmpty, let data = try? JSONSerialization.data(withJSONObject: rest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            lines.append(String(decoding: data, as: UTF8.self))
        }
        let text = lines.joined(separator: "\n")
        guard text.count > limit else { return text }
        return "NOT SHOWN IN FULL: the first \(limit) of \(text.count) characters.\n\n" + text.prefix(limit)
    }

    static func text(of content: Any?) -> String {
        if let s = content as? String { return s }
        if let arr = content as? [[String: Any]] {
            return arr.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }
}
