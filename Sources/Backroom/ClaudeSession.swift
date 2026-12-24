import Foundation
import AppKit
import Combine

/// A message typed while a reply is running; it waits above the composer and sends next.
/// The id is a string so a remote terminal's queue ids round-trip unchanged (case-sensitive).
struct QueuedMessage: Identifiable {
    let id: String
    let text: String
    let attachments: [Attachment]
    let queuedAt: Date
    /// Claude Code has it and reads it after its current step. Otherwise it waits here for the
    /// end of the turn.
    var handedOver = false

    init(id: String = UUID().uuidString.lowercased(), text: String, attachments: [Attachment], queuedAt: Date,
         handedOver: Bool = false) {
        self.id = id
        self.handedOver = handedOver
        self.text = text
        self.attachments = attachments
        self.queuedAt = queuedAt
    }
}

/// Something running right now in a conversation, shown in the info panel's Processes section.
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

private struct BackgroundTask {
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
    @Published var pending: [PermissionRequest] = []
    @Published var queue: [QueuedMessage] = []
    @Published var busy = false
    @Published var running = false
    @Published var costCNY: Double = 0
    @Published var sessionID: String?
    /// True while an old conversation is read from disk (large ones take a moment).
    @Published var loading = false
    // Session stats for the info panel.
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
    /// Thinking depth right now. Automatic unless the owner picked one.
    private(set) var thinking = Thinking.low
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
    @Published private(set) var stretchLines = 0
    /// Work since the owner last took part, over all stretches.
    private(set) var aloneSeconds = 0.0
    private var stretchAgents = 0
    /// Tool calls of sub-agents over the limit; they are stopped as soon as they have an id.
    private var extraAgents: Set<String> = []
    /// How often the limit is looked at, and how long Claude has to wrap up (tests use less).
    var limitTick = 5.0
    var limitGrace = 60.0
    private var limitTask: Task<Void, Never>?
    private var wrapUpAt: Date?
    /// The request to wrap up, until Claude Code has read it.
    private var wrapUpID: String?
    private var limitReason: String?

    enum TurnOutcome: Equatable { case finished, stopped, failed, limit(String)
        /// Ended by itself, but only because it was asked to.
        case wrappedUp
    }
    private(set) var turnOutcome = TurnOutcome.finished
    /// What Claude wrote in the current or last turn.
    private(set) var turnText = ""
    /// Its last sub-agent ended while no turn was running.
    var onIdle: (() -> Void)?
    /// Why Auto has to ask before this file is edited; nil = no reason.
    var editGate: ((String) -> String?)?
    /// Files the owner allowed although `editGate` asked.
    private var allowedEdits: Set<String> = []
    /// Session key of the remote snapshot currently shown by a proxy session (nil until a
    /// full snapshot is applied); used to reject patches built for another conversation.
    var remoteProxyKey: String?
    /// Called when the Effort choice changes (AppStore persists it for this session).
    var onEffortChange: ((Effort) -> Void)?
    /// Called when Claude Code changes the mode itself (e.g. leaving plan mode).
    var onModeChange: ((PermissionMode) -> Void)?
    /// Current effort and provider for sending the next queued message (set by AppStore).
    var sendConfig: (() -> (effort: Effort, provider: Provider)?)?
    private var interrupted = false
    /// When each running tool started (only for live turns, not replayed history).
    /// Non-nil when this object mirrors a session on another terminal (see RemoteProtocol.swift):
    /// its published fields are filled from the remote snapshot and its actions go over RPC.
    var remoteBridge: RemoteSessionBridge?
    /// Running processes reported by the remote host (nil = compute locally).
    @Published var remoteProcesses: [RunningProcess]?
    private var toolStart: [String: Date] = [:]
    /// Live Bash calls that asked to run in the background (run_in_background).
    private var backgroundRequested: Set<String> = []
    /// Background Bash commands started with run_in_background, until their task notification.
    @Published private var bgTasks: [BackgroundTask] = []
    private var turnStart: Date?
    /// Model steps (main-thread calls) in this turn, and a running average for Auto compact.
    private var stepIDs: Set<String> = []
    var stepsPerTurn = 15.0
    /// The running turn is a /compact (the compacting flag clears before its result arrives).
    private var compactTurn = false
    /// Context size right after the last compaction; auto-compact waits for real growth past it.
    private var postCompact = 0
    private var lastEvent = Date()

    let project: Project
    /// Set when this conversation works on a task: `project.path` is then the task's worktree.
    var task: TaskContext?
    /// Who this conversation works as.
    var role = WorkTask.Role.coder
    /// The project's briefing and sub-agents, asked for before every start.
    var agentSetup: (() -> AgentSetup)?
    private var startedSetup: AgentSetup?
    /// What Claude has to know with every message but the owner does not see, e.g. the open tasks.
    var context: (() -> String?)?
    /// A file outside the project that Auto lets this conversation write.
    var allowedFile: String?
    /// Set for an incognito session: Claude Code runs without saving it, so its process is all there is
    /// and cannot be replaced without losing what was said.
    var incognito: IncognitoFiles?
    private var toldProvider = false
    /// Sub-agents running right now, by tool call.
    private var runningRoles: [String: String] = [:]
    var activeRole: String? {
        bgTasks.last { $0.role != nil }?.role ?? runningRoles.max { $0.key < $1.key }?.value
    }
    /// Tools of the main conversation that have not answered yet: tool call → name.
    private var mainTools: [String: String] = [:]
    /// Commands the turn waits for that Claude Code can move to the background.
    private var movable: Set<String> = []
    /// Move the running command to the background as soon as Claude Code can.
    private var moveWhenPossible = false
    /// The turn was cut short to send a message, not to stop the work.
    private var redirecting = false
    /// Claude Code reports its background work itself (else it is read from tool results).
    private var reportsTasks = false
    /// Side chat: questions about this conversation that do not become part of it.
    @Published var side: [SideQuestion] = []
    var onSessionID: ((String) -> Void)?
    /// A turn was handed to Claude Code (its end calls onTurnEnd, unless the process dies).
    var onTurnStart: (() -> Void)?
    var onTurnEnd: (() -> Void)?
    private var provider: Provider = .deepSeek
    private(set) var startedProvider: Provider?

    private var process: Process?
    /// Unsent text and attachments, kept while you look at other conversations.
    var draft = ""
    var draftAttachments: [Attachment] = []
    /// Every session, so quitting the app can stop their Claude Code processes.
    static let live = NSHashTable<ClaudeSession>.weakObjects()
    private var stdin: FileHandle?
    private var buffer = Data()
    /// Counts started processes, so late output of a replaced one is ignored.
    private var runID = 0
    /// Auto mode checks still waiting for a verdict (request ids).
    private var judging: Set<String> = []
    private var meter = UsageMeter()
    private var startedEffort: Effort?

    /// One content block streamed with `--include-partial-messages`. Deltas accumulate in
    /// `text`; the published item is refreshed at most ~25 times a second so a long reply
    /// appears line by line without rebuilding the chat for every token.
    private struct StreamBlock {
        let mid: String
        let kind: String
        let itemID: String
        let base: String
        let startedAt: Date
        var text = ""
        var finalized = false
    }
    private var streamMid: String?
    private var streamBlocks: [Int: StreamBlock] = [:]
    private var streamFlushScheduled = false

    /// `background: true` reads the transcript off the main thread so the window never stalls.
    init(project: Project, resume: SessionInfo? = nil, background: Bool = false) {
        self.project = project
        Self.live.add(self)
        guard let resume else { return }
        sessionID = resume.id
        guard background else { replay(SessionIndex.history(resume.file)); return }
        loading = true
        let file = resume.file
        Task.detached(priority: .userInitiated) {
            let events = Events(list: SessionIndex.history(file))
            await MainActor.run {
                self.replay(events.list)
                self.loading = false
            }
        }
    }

    private struct Events: @unchecked Sendable { let list: [[String: Any]] }

    /// Show an old conversation from its transcript.
    private var replaying = false

    private func itemsChanged() {
        objectWillChange.send()
        itemsDidChange.send()
    }

    /// Where a row is. An old conversation asks this for every tool result, so its rows are looked
    /// up in a table; in a live one the row is near the end.
    private func place(of id: String) -> Int? {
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
                if text.hasPrefix("This session is being continued from a previous conversation") {
                    items.append(.note(text: "Conversation compacted (earlier part summarized)"))
                } else if (!text.isEmpty && !text.hasPrefix("<")) || !pics.isEmpty {
                    items.append(.user(text: text.hasPrefix("<") ? "" : text, images: pics))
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
        p.arguments = ["-lc", "echo $PATH"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        let s = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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
        let worker = effort.worker(provider)
        if !worker.isEmpty { args += ["--model", worker] }
        let setup = agentSetup?() ?? AgentSetup()
        startedSetup = setup
        // The project's chat has rules of its own, not the ones for changing code.
        let extra = [role == .triage ? nil : effort.protocolText(inTask: task != nil, limit: workLimit?() ?? WorkLimit()), task?.prompt, setup.prompt].compactMap { $0 }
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

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: project.path)
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        runID += 1
        let run = runID
        buffer.removeAll()
        // The main queue keeps the pieces in order. An empty read is the end of the output; the
        // handler has to be removed then, or it keeps firing.
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.runID == run else { return }
                    self.consume(data)
                }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            guard let s = String(data: data, encoding: .utf8) else { return }
            let line = s.trimmingCharacters(in: .whitespacesAndNewlines)
            // Known harmless warning for non-Claude model names.
            if line.isEmpty || line.contains("unrecognized_model") { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.runID == run else { return }
                    self.items.append(.note(text: line))
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Stopped or replaced on purpose: already cleaned up.
                    guard let self, self.process === proc else { return }
                    self.endRun()
                    if proc.terminationStatus != 0 && proc.terminationReason != .uncaughtSignal {
                        self.items.append(.note(text: "Session ended (exit \(proc.terminationStatus))."))
                    }
                }
            }
        }
        // Writing to a Claude Code that just exited must fail, not kill the app with SIGPIPE.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try p.run()
            process = p
            meter.processStarted()
            stdin = inPipe.fileHandleForWriting
            running = true
            reportsTasks = false
            startedEffort = effort
            startedThinking = thinking
            startedProvider = provider
            toldProvider = false
            self.provider = provider
        } catch {
            items.append(.note(text: "Could not start claude: \(error.localizedDescription)"))
        }
    }

    func stop() {
        guard remoteBridge == nil, let p = process else { return }
        endRun()
        p.terminate()
    }

    /// Stops and waits until Claude Code is really gone, so nothing writes to its folder any more.
    func stopAndWait() async {
        guard let p = process else { return }
        stop()
        await Task.detached {
            for _ in 0..<50 where p.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL); p.waitUntilExit() }
        }.value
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
        stdin = nil
        running = false
        busy = false
        interrupted = false
        compacting = false
        compactTurn = false
        turnStart = nil
        pending.removeAll()
        judging.removeAll()
        flushStreamItems()
        streamMid = nil
        streamBlocks.removeAll()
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
        if running, effort == startedEffort, provider == startedProvider,
           (agentSetup?() ?? AgentSetup()) == startedSetup, applyThinking() { return }
        stop()
        start(effort: effort, provider: provider, resume: sessionID)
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
        guard remoteBridge == nil, t != fixedThinking else { return }
        fixedThinking = t
        onThinkingChange?(t)
        useDepth(t ?? .low)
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
    /// Returns false when the message was not sent, so the caller can keep the text. A remote
    /// terminal answers later: `onFailed` runs if it never got there.
    @discardableResult
    func send(_ text: String, images: [Attachment] = [], effort: Effort, provider: Provider, stretch: Stretch = .owner, depth: Thinking? = nil,
              onFailed: (() -> Void)? = nil) -> Bool {
        if let rb = remoteBridge { return rb.send(text: text, attachments: images, onFailed: onFailed) }
        if busy {
            enqueue(text, images: images)
            return true
        }
        interrupted = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return false }
        if stretch == .owner || depth != nil { thinking = fixedThinking ?? depth ?? .low }
        ensure(effort: effort, provider: provider)
        guard running else { return false }
        var (content, pics, files) = Self.content(trimmed, images)
        if !trimmed.hasPrefix("/"), let context = context?() {
            let blocks = content as? [[String: Any]] ?? [["type": "text", "text": content]]
            content = [["type": "text", "text": Self.hintPrefix + "\n" + context + "\n</backroom-hint>"] as [String: Any]] + blocks
        }
        guard write(["type": "user", "message": ["role": "user", "content": content] as [String: Any]]) else { return false }
        if !trimmed.hasPrefix(TaskReport.prefix) { items.append(.user(text: trimmed, images: pics.map(\.data), files: files)) }
        if trimmed == "/compact" { compacting = true; compactTurn = true }
        else {
            if stretch != .same { resetStretch() }
            if stretch == .owner { aloneSeconds = 0 }
            ownerTurn += 1
            if stretch == .owner, depth == nil, fixedThinking == nil, let judgeDepth {
                let turn = ownerTurn
                Task { [weak self] in
                    let depth = await judgeDepth(trimmed)
                    guard let self, self.ownerTurn == turn, self.busy, depth != .low else { return }
                    self.useDepth(depth)
                }
            }
        }
        beginTurn()
        return true
    }

    /// For Backroom's own messages: an old conversation is read from disk first.
    func sendWhenLoaded(_ text: String, provider: Provider, stretch: Stretch) {
        guard loading else { send(text, effort: effort, provider: provider, stretch: stretch); return }
        Task { @MainActor [weak self] in
            while self?.loading == true { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard let self else { return }
            self.send(text, effort: self.effort, provider: provider, stretch: stretch)
        }
    }

    private func beginTurn() {
        busy = true
        turnStart = Date()
        stepIDs = []
        turnText = ""
        onTurnStart?()
        watchLimit()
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
            prompt += (prompt.isEmpty ? "" : "\n\n") + "Attached files (read them with the Read tool):\n"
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
        guard !question.isEmpty, remoteBridge == nil, sessionID != nil else { return }
        let q = SideQuestion(question: question)
        let before = side.compactMap { q in q.answer.map { ["question": q.question, "response": $0] } }.suffix(20)
        side.append(q)
        // A new process would know nothing of an incognito session.
        if !running, incognito == nil { start(effort: effort, provider: provider, resume: sessionID) }
        guard running, write(["type": "control_request", "request_id": q.id,
                              "request": ["subtype": "side_question", "question": question, "history": Array(before)] as [String: Any]])
        else { answerSide(q.id, nil, error: "Claude Code could not be started."); return }
    }

    func cancelSide(_ id: String) {
        write(["type": "control_cancel_request", "request_id": id])
        side.removeAll { $0.id == id }
    }

    private func answerSide(_ id: String, _ answer: String?, error: String?) {
        guard let i = side.firstIndex(where: { $0.id == id }) else { return }
        side[i].answer = answer
        if answer == nil { side[i].error = error ?? "No answer." }
    }

    // MARK: Queue

    func enqueue(_ text: String, images: [Attachment] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        var q = QueuedMessage(text: trimmed, attachments: images, queuedAt: Date())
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
        if let rb = remoteBridge { rb.fire("sendQueuedNow", NSNull()); return }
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

    private func moveToBackground() {
        moveWhenPossible = false
        write(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "background_tasks"]])
    }

    /// Claude Code has read a message that was sent while it worked: it is part of the chat now.
    private func delivered(_ id: String) {
        if id == wrapUpID { wrapUpID = nil; return }
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        let q = queue.remove(at: i)
        resetStretch()
        aloneSeconds = 0
        let (_, pics, files) = Self.content(q.text, q.attachments)
        items.append(.user(text: q.text, images: pics.map(\.data), files: files))
    }

    private func takeBack(_ id: String) {
        write(["type": "control_request", "request_id": UUID().uuidString,
               "request": ["subtype": "cancel_async_message", "message_uuid": id]])
    }

    func removeQueued(_ id: String) {
        if let rb = remoteBridge {
            rb.fire("removeQueued", ["id": id])
            return
        }
        // Claude Code may be reading it right now; its answer ("cancelled") removes the row.
        if queue.contains(where: { $0.id == id && $0.handedOver }) { takeBack(id); return }
        queue.removeAll { $0.id == id }
    }

    func clearQueue() {
        if let rb = remoteBridge {
            rb.fire("clearQueue", NSNull())
            return
        }
        for q in queue where q.handedOver { takeBack(q.id) }
        queue.removeAll { !$0.handedOver }
    }

    /// Send the next queued message now (after Stop or an error paused the queue).
    @discardableResult
    func resumeQueue() -> Bool {
        if let rb = remoteBridge {
            rb.fire("resumeQueue", NSNull())
            return true
        }
        return drainQueue()
    }

    @discardableResult
    private func drainQueue() -> Bool {
        // What Claude Code already has goes first, and it starts that turn itself.
        guard !busy, !queue.isEmpty, pending.isEmpty, !queue.contains(where: \.handedOver) else { return false }
        guard let cfg = sendConfig?() else { return false }
        let next = queue.removeFirst()
        send(next.text, images: next.attachments, effort: cfg.effort, provider: cfg.provider)
        if !busy {
            // The process could not be started; keep the message queued.
            queue.insert(next, at: 0)
            return false
        }
        return true
    }

    /// Changing when it stops needs a new process, which an incognito session cannot have.
    var stopsFixed: Bool { incognito != nil && running }

    /// Change this conversation's Effort level. On a remote terminal it goes over RPC.
    func setEffort(_ e: Effort) {
        if let rb = remoteBridge {
            effort = e
            rb.fire("setEffort", e.wire)
            return
        }
        guard e != effort, !stopsFixed else { return }
        effort = e
        onEffortChange?(e)
    }

    /// Change how much runs without asking; applies immediately to a running session.
    func setMode(_ m: PermissionMode) {
        if let rb = remoteBridge {
            mode = m
            rb.fire("setMode", m.rawValue)
            return
        }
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
        if let rb = remoteBridge {
            rb.fire("compact", NSNull())
            return
        }
        guard !busy else { return }
        send("/compact", effort: effort, provider: provider)
    }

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
        if let rb = remoteBridge {
            rb.fire("interrupt", NSNull())
            return
        }
        interrupted = true
        write(["type": "control_request", "request_id": UUID().uuidString,
               "request": ["subtype": "interrupt"]])
    }

    /// Stop one entry from the Processes panel: a background shell through the CLI's stop_task
    /// control request, or the running tool of the current turn through interrupt (Stop).
    func stopProcess(_ procId: String) -> Bool {
        guard !procId.isEmpty else { return false }
        if let rb = remoteBridge {
            rb.fire("stopProcess", procId)
            return true
        }
        if procId.hasPrefix("bg-") {
            let taskId = String(procId.dropFirst(3))
            return write(["type": "control_request", "request_id": UUID().uuidString,
                          "request": ["subtype": "stop_task", "task_id": taskId]])
        }
        interrupt()
        return true
    }

    func answer(_ req: PermissionRequest, allow: Bool, always: Bool = false) {
        if let rb = remoteBridge {
            rb.fire("answer", ["reqId": req.id, "allow": allow, "always": always])
            return
        }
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
        items.append(.note(text: (allow ? "Allowed: " : "Denied: ") + req.toolName))
    }

    /// The file an edit tool is about to change; nil for other tools.
    private static func editedFile(_ tool: String, _ input: Any) -> String? {
        guard AutoJudge.editTools.contains(tool), let d = input as? [String: Any] else { return nil }
        return (d["file_path"] as? String) ?? (d["notebook_path"] as? String)
    }

    /// Answers an AskUserQuestion request: allows the tool with `answers` merged into its input.
    func answerQuestion(_ req: PermissionRequest, answers: [String: String]) {
        if let rb = remoteBridge {
            rb.fire("answerQuestion", ["reqId": req.id, "answers": answers])
            return
        }
        let updated = AskUserQuestion.updatedInput(req.input, answers: answers)
        write(["type": "control_response",
               "response": ["subtype": "success", "request_id": req.id,
                            "response": ["behavior": "allow", "updatedInput": updated]]])
        pending.removeAll { $0.id == req.id }
        aloneSeconds = 0
        let summary = answers.map { "\($0.key) → \($0.value)" }.joined(separator: "; ")
        items.append(.note(text: "Answered: " + String(summary.prefix(160))))
    }

    /// Skips an AskUserQuestion request (the model is told the owner skipped it).
    func skipQuestion(_ req: PermissionRequest) {
        if let rb = remoteBridge {
            rb.fire("skipQuestion", ["reqId": req.id])
            return
        }
        write(["type": "control_response",
               "response": ["subtype": "success", "request_id": req.id,
                            "response": ["behavior": "deny", "message": "The owner skipped the question."]]])
        pending.removeAll { $0.id == req.id }
        items.append(.note(text: "Skipped: AskUserQuestion"))
    }

    @discardableResult
    private func write(_ obj: [String: Any]) -> Bool {
        guard let stdin, var data = try? JSONSerialization.data(withJSONObject: obj) else { return false }
        data.append(0x0A)
        do {
            try stdin.write(contentsOf: data)
            return true
        } catch {
            items.append(.note(text: "Write failed: \(error.localizedDescription)"))
            return false
        }
    }

    // MARK: Parse

    private func consume(_ data: Data) {
        guard !data.isEmpty else { return }
        // A line with a picture in it comes in hundreds of pieces: look only at the new piece.
        guard let end = data.lastIndex(of: 0x0A) else { buffer.append(data); return }
        let lines = buffer + data[data.startIndex..<end]
        buffer = Data(data[(end + 1)...])
        for line in lines.split(separator: 0x0A) {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
                handle(obj)
            }
        }
    }

    // MARK: Partial streaming

    private func handleStreamEvent(_ o: [String: Any]) {
        // Subagent (reviewer) output stays hidden, like its final assistant messages.
        if o["parent_tool_use_id"] is String { return }
        guard let ev = o["event"] as? [String: Any], let kind = ev["type"] as? String else { return }
        switch kind {
        case "message_start":
            let mid = ((ev["message"] as? [String: Any])?["id"] as? String) ?? UUID().uuidString
            streamMid = mid
            streamBlocks.removeAll()
        case "content_block_start":
            guard let idx = ev["index"] as? Int, let mid = streamMid,
                  let cb = ev["content_block"] as? [String: Any], let type = cb["type"] as? String else { return }
            let now = Date()
            if type == "text" {
                let itemID = "a-" + mid
                var base = ""
                if let i = place(of: itemID), case .assistant(_, let old) = items[i] {
                    base = old
                } else {
                    items.append(.assistant(id: mid, text: ""))
                }
                streamBlocks[idx] = StreamBlock(mid: mid, kind: "text", itemID: itemID, base: base, startedAt: now)
            } else if type == "thinking" {
                let itemID = "k-" + mid
                var base = ""
                if let i = place(of: itemID), case .thinking(_, let old, _) = items[i] {
                    base = old.isEmpty ? "" : old + "\n\n"
                } else {
                    items.append(.thinking(id: mid, text: "", seconds: 0))
                }
                streamBlocks[idx] = StreamBlock(mid: mid, kind: "thinking", itemID: itemID, base: base, startedAt: now)
            }
        case "content_block_delta":
            guard let idx = ev["index"] as? Int, var block = streamBlocks[idx],
                  let delta = ev["delta"] as? [String: Any], let dt = delta["type"] as? String else { return }
            if block.kind == "text", dt == "text_delta", let t = delta["text"] as? String {
                block.text += t
                streamBlocks[idx] = block
                scheduleStreamFlush()
            } else if block.kind == "thinking", dt == "thinking_delta", let t = delta["thinking"] as? String {
                block.text += t
                streamBlocks[idx] = block
                scheduleStreamFlush()
            }
        case "message_stop":
            flushStreamItems()
            let ab = (ev["abandoned_blocks"] as? [String: Any]) ?? (o["abandoned_blocks"] as? [String: Any])
            let fromIdx = (ab?["from_block_index"] as? Int) ?? Int.max
            removeProvisionalBlocks(from: fromIdx)
            streamMid = nil
            streamBlocks.removeAll()
        default:
            break
        }
    }

    /// A block that never got its final `assistant` event (empty block, or a stream the CLI
    /// abandoned before retrying) must not leave an empty/stale bubble behind.
    private func removeProvisionalBlocks(from abandonedFrom: Int) {
        let sorted = streamBlocks.keys.sorted(by: >)
        for idx in sorted {
            guard let b = streamBlocks[idx] else { continue }
            if b.finalized && idx < abandonedFrom { continue }
            guard let i = place(of: b.itemID) else { continue }
            var base = b.base
            if b.kind == "thinking", base.hasSuffix("\n\n") { base = String(base.dropLast(2)) }
            if base.isEmpty {
                items.remove(at: i)
            } else if case .thinking(_, _, let secs) = items[i] {
                items[i] = .thinking(id: b.mid, text: base, seconds: secs)
            } else {
                items[i] = .assistant(id: b.mid, text: base)
            }
        }
    }

    private func scheduleStreamFlush() {
        guard !streamFlushScheduled else { return }
        streamFlushScheduled = true
        // A long reply is parsed again on every refresh, so it refreshes a little less often.
        let length = streamBlocks.values.reduce(0) { max($0, $1.text.utf8.count) }
        let delay = length < 8_000 ? 0.04 : (length < 30_000 ? 0.08 : 0.15)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.streamFlushScheduled = false
                self.flushStreamItems()
            }
        }
    }

    private func flushStreamItems() {
        for (_, block) in streamBlocks where !block.finalized && !block.text.isEmpty {
            guard let i = place(of: block.itemID) else { continue }
            switch items[i] {
            case .assistant:
                items[i] = .assistant(id: block.mid, text: block.base + block.text)
            case .thinking(_, _, let secs):
                items[i] = .thinking(id: block.mid, text: block.base + block.text, seconds: secs)
            default:
                break
            }
        }
    }

    private func takeStreamBlock(mid: String, kind: String) -> (Int, StreamBlock)? {
        for idx in streamBlocks.keys.sorted() {
            if var b = streamBlocks[idx], !b.finalized, b.kind == kind, b.mid == mid {
                b.finalized = true
                streamBlocks[idx] = b
                return (idx, b)
            }
        }
        return nil
    }

    private func handle(_ o: [String: Any]) {
        defer { lastEvent = Date() }
        if o["type"] as? String == "stream_event" {
            handleStreamEvent(o)
            return
        }
        // Flush queued streamed text before a real event (not for the system events the CLI
        // interleaves between deltas, which would defeat the ~25 fps coalescing).
        let eventType = o["type"] as? String
        if eventType == "assistant" || eventType == "user" || eventType == "result" {
            flushStreamItems()
        }
        switch eventType {
        case "control_response":
            guard let r = o["response"] as? [String: Any], let id = r["request_id"] as? String else { return }
            answerSide(id, (r["response"] as? [String: Any])?["response"] as? String, error: r["error"] as? String)
        case "command_lifecycle":
            guard let id = o["command_uuid"] as? String else { return }
            if o["state"] as? String == "cancelled" { queue.removeAll { $0.id == id } }
        case "system":
            // A turn Claude Code starts itself: a message it still had, or background work that ended.
            if o["subtype"] as? String == "init", !busy, !replaying { beginTurn() }
            if let sub = o["subtype"] as? String { taskEvent(sub, o) }
            if o["subtype"] as? String == "init", let sid = o["session_id"] as? String {
                sessionID = sid
                onSessionID?(sid)
                if let cmds = o["slash_commands"] as? [String], !cmds.isEmpty { SlashCommands.known = cmds }
            }
            if o["subtype"] as? String == "compact_boundary", let m = o["compact_metadata"] as? [String: Any] {
                let pre = (m["pre_tokens"] as? Int) ?? 0, post = (m["post_tokens"] as? Int) ?? 0
                contextUsed = post
                postCompact = post
                compacting = false
                items.append(.note(text: "Compacted: \(pre.formatted()) → \(post.formatted()) tokens"))
            }
        case "assistant":
            guard let msg = o["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            let mid = (msg["id"] as? String) ?? UUID().uuidString
            // Subagent (reviewer) output: hide its prose, keep its tool rows marked with ↳.
            let isSub = o["parent_tool_use_id"] is String
            if !isSub { _ = stepIDs.insert(mid) }
            if !isSub, let u = msg["usage"] as? [String: Any] {
                let used = ((u["input_tokens"] as? Int) ?? 0) + ((u["cache_read_input_tokens"] as? Int) ?? 0)
                    + ((u["cache_creation_input_tokens"] as? Int) ?? 0)
                if used > 0 { contextUsed = used }
            }
            for block in content {
                switch block["type"] as? String {
                case "thinking":
                    let t = ((block["thinking"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty || isSub { continue }
                    if let (idx, sb) = takeStreamBlock(mid: mid, kind: "thinking") {
                        streamBlocks[idx]?.finalized = true
                        streamBlocks[idx]?.text = t
                        let secs = max(1, Date().timeIntervalSince(sb.startedAt))
                        if let i = place(of: sb.itemID),
                           case .thinking(_, _, let oldSecs) = items[i] {
                            items[i] = .thinking(id: mid, text: sb.base + t, seconds: oldSecs + (replaying ? 0 : secs))
                        } else {
                            items.append(.thinking(id: mid, text: sb.base + t, seconds: replaying ? 0 : secs))
                        }
                    } else {
                        let secs = max(1, Date().timeIntervalSince(lastEvent))
                        if let i = place(of: "k-" + mid),
                           case .thinking(_, let old, let s) = items[i] {
                            items[i] = .thinking(id: mid, text: old + "\n\n" + t, seconds: s + (replaying ? 0 : secs))
                        } else {
                            items.append(.thinking(id: mid, text: t, seconds: replaying ? 0 : secs))
                        }
                    }
                case "text":
                    let t = (block["text"] as? String) ?? ""
                    if t.isEmpty || isSub { continue }
                    if !replaying { turnText += t + "\n" }
                    if let (idx, sb) = takeStreamBlock(mid: mid, kind: "text") {
                        streamBlocks[idx]?.finalized = true
                        streamBlocks[idx]?.text = t
                        if let i = place(of: sb.itemID),
                           case .assistant = items[i] {
                            items[i] = .assistant(id: mid, text: sb.base + t)
                        } else {
                            items.append(.assistant(id: mid, text: sb.base + t))
                        }
                    } else if let i = place(of: "a-" + mid),
                              case .assistant(_, let old) = items[i] {
                        items[i] = .assistant(id: mid, text: old + t)
                    } else {
                        items.append(.assistant(id: mid, text: t))
                    }
                case "tool_use":
                    let tid = (block["id"] as? String) ?? UUID().uuidString
                    let name = (isSub ? "↳ " : "") + ((block["name"] as? String) ?? "tool")
                    let input = block["input"] as? [String: Any] ?? [:]
                    let raw = (block["name"] as? String) ?? ""
                    if ["Write", "Edit", "MultiEdit", "NotebookEdit"].contains(raw),
                       let f = (input["file_path"] as? String) ?? (input["notebook_path"] as? String) {
                        outputs.removeAll { $0 == f }
                        outputs.append(f)
                    }
                    let meta = ToolMeta.make(raw, input, detail: Self.detail(raw, input))
                    ToolMeta.store["t-" + tid] = meta
                    if !replaying, meta.added + meta.removed > 0 { stretchLines += meta.added + meta.removed }
                    items.append(.tool(id: tid, name: name, summary: Self.summary(name, input),
                                       result: nil, isError: false))
                    if !replaying {
                        toolStart[tid] = Date()
                        if !isSub { mainTools[tid] = raw }
                        if !isSub, raw == "Agent" || raw == "Task" {
                            runningRoles[tid] = (input["subagent_type"] as? String) ?? "general-purpose"
                            stretchAgents += 1
                            if let limit = workLimit?(), stretchAgents > limit.agents {
                                extraAgents.insert(tid)
                                items.append(.note(text: "Stopped a sub-agent: at most \(limit.agents) per part"))
                            }
                        }
                        if raw == "Bash", (input["run_in_background"] as? Bool) == true {
                            backgroundRequested.insert(tid)
                        }
                    }
                default: break
                }
            }
        case "user":
            guard let msg = o["message"] as? [String: Any] else { return }
            if (o["isReplay"] as? Bool) == true {
                if let id = o["uuid"] as? String { delivered(id) }
                return
            }
            if let s = msg["content"] as? String {
                if s.contains("<task-notification>") { handleTaskNotification(s) }
                return
            }
            guard let content = msg["content"] as? [[String: Any]] else { return }
            let now = Date()
            for block in content {
                if block["type"] as? String == "text", let t = block["text"] as? String,
                   t.contains("<task-notification>") {
                    handleTaskNotification(t)
                    continue
                }
                guard block["type"] as? String == "tool_result" else { continue }
                let tid = (block["tool_use_id"] as? String) ?? ""
                let isErr = (block["is_error"] as? Bool) ?? false
                let text = Self.text(of: block["content"])
                incognito?.noteOutput(text)
                if let i = place(of: "t-" + tid),
                   case .tool(let id, let name, let summary, _, _) = items[i] {
                    items[i] = .tool(id: id, name: name, summary: summary,
                                     result: String(text.prefix(4000)), isError: isErr)
                    if !replaying {
                        trackBackgroundResult(toolID: tid, name: name, summary: summary, text: text,
                                              isError: isErr, now: now)
                        toolStart.removeValue(forKey: tid)
                        runningRoles.removeValue(forKey: tid)
                        mainTools.removeValue(forKey: tid)
                        backgroundRequested.remove(tid)
                    }
                }
            }
        case "control_cancel_request":
            // Claude Code withdrew a request (e.g. the turn was stopped): nothing to answer.
            guard let rid = o["request_id"] as? String else { return }
            judging.remove(rid)
            if pending.contains(where: { $0.id == rid }) { pending.removeAll { $0.id == rid } }
        case "control_request":
            guard running, let rid = o["request_id"] as? String,
                  let req = o["request"] as? [String: Any],
                  req["subtype"] as? String == "can_use_tool" else { return }
            let name = (req["tool_name"] as? String) ?? "tool"
            let input = req["input"] ?? [String: Any]()
            let detail = Self.detail(name, input as? [String: Any] ?? [:])
            var request = PermissionRequest(id: rid, toolName: name, detail: detail, input: input,
                                            suggestions: (req["permission_suggestions"] as? [Any]) ?? [])
            // AskUserQuestion is not a permission check: the user must pick an answer, in every
            // mode (including Bypass — Claude Code always routes it through the question dialog).
            if name == "AskUserQuestion" {
                pending.append(request)
                Self.markDock("!")
                return
            }
            if mode == .auto, let f = Self.editedFile(name, input), !allowedEdits.contains(f), let why = editGate?(f) {
                request.reason = why
                pending.append(request)
                Self.markDock("!")
                return
            }
            if mode == .auto {
                let dict = input as? [String: Any] ?? [:]
                let path = project.path, prov = provider, task = task, file = allowedFile
                judging.insert(rid)
                Task { @MainActor in
                    let v = await AutoJudge.judge(tool: name, input: dict, project: path, provider: prov, task: task,
                                                  allowedFile: file)
                    // Stopped, withdrawn or restarted while the check ran: the verdict is void.
                    guard self.judging.remove(rid) != nil else { return }
                    if v.allow {
                        self.write(["type": "control_response",
                                    "response": ["subtype": "success", "request_id": rid,
                                                 "response": ["behavior": "allow", "updatedInput": input]]])
                        self.items.append(.note(text: "Auto-allowed \(name): \(v.reason)"))
                    } else {
                        request.reason = v.reason
                        self.pending.append(request)
                        Self.markDock("!")
                    }
                }
                return
            }
            pending.append(request)
            Self.markDock("!")
        case "result":
            busy = false
            let wasInterrupted = interrupted
            interrupted = false
            let redirected = redirecting
            redirecting = false
            moveWhenPossible = false
            let wasCompacting = compacting || compactTurn
            compacting = false
            compactTurn = false
            finishRunningTools()
            if !wasCompacting, !stepIDs.isEmpty { stepsPerTurn = stepsPerTurn * 0.6 + Double(stepIDs.count) * 0.4 }
            if let t = turnStart { activeSeconds += Date().timeIntervalSince(t); turnStart = nil }
            // Not read before the turn ended: it would start a turn of its own.
            if let id = wrapUpID { takeBack(id); wrapUpID = nil }
            if !wasCompacting {
                if let limitReason { turnOutcome = .limit(limitReason) }
                else if wasInterrupted { turnOutcome = .stopped }
                else if (o["is_error"] as? Bool) == true, !redirected { turnOutcome = .failed }
                else { turnOutcome = wrapUpAt == nil ? .finished : .wrappedUp }
            }
            onTurnEnd?()
            if let mu = o["modelUsage"] as? [String: [String: Any]] {
                addCost(o)
                let w = mu.values.compactMap { $0["contextWindow"] as? Int }.max() ?? 0
                if w > 0 { contextWindow = w }
            }
            Self.markDock("✓")
            var paused = false
            var compactScheduled = false
            if wasInterrupted {
                // Interrupted on purpose (Stop); queued messages wait instead of running at once,
                // and nothing from the stopped turn still needs an answer.
                paused = true
                pending.removeAll()
                judging.removeAll()
            } else if redirected {
                // Cut short for a message, which starts the next turn.
            } else if (o["is_error"] as? Bool) == true {
                items.append(.note(text: "Error: " + ((o["result"] as? String) ?? "unknown")))
                paused = true
            } else if !wasCompacting, pending.isEmpty, let limit = autoCompactLimit(), contextUsed > limit,
                      contextUsed > postCompact + 50_000, let effort = startedEffort, let provider = startedProvider {
                items.append(.note(text: "Auto-compacting: \(contextUsed / 1000)K over the \(limit / 1000)K limit"))
                compactScheduled = true
                DispatchQueue.main.async { [weak self] in self?.compact(effort: effort, provider: provider) }
            }
            if !paused && !compactScheduled && !queue.isEmpty { drainQueue() }
        default:
            break
        }
    }

    // MARK: Processes

    /// Working on a turn, or a background command is still going.
    var isWorking: Bool { busy || bgTasks.contains { $0.status == "running" } }
    /// An agent is at work. A server it left running in the background does not count.
    var isThinking: Bool { busy || bgTasks.contains { $0.role != nil } }

    /// What is running right now in this conversation: live tools/subagents and background shells.
    var processes: [RunningProcess] {
        if let remoteProcesses { return remoteProcesses }
        var out: [RunningProcess] = []
        let shown = Set(bgTasks.map(\.toolID))
        // Only what is running can be in the list; a long conversation is not searched otherwise.
        for item in toolStart.isEmpty ? [] : items {
            if case .tool(let id, let name, let summary, let result, _) = item,
               result == nil, !name.hasPrefix("↳ "), !shown.contains(id), let started = toolStart[id] {
                let meta = ToolMeta.store["t-" + id]
                out.append(RunningProcess(id: "t-" + id, kind: .tool, name: name, summary: meta?.label ?? summary,
                                          startedAt: started, outputPath: "", taskId: "", request: meta?.detail ?? ""))
            }
        }
        for t in bgTasks where t.status == "running" {
            out.append(RunningProcess(id: "bg-" + t.id, kind: .background,
                                      name: t.role.map { WorkTask.Role(rawValue: $0).label } ?? "Bash",
                                      summary: t.summary, startedAt: t.startedAt,
                                      outputPath: t.outputPath, taskId: t.id,
                                      detail: t.detail, request: t.request, steps: t.steps))
        }
        return out
    }

    /// Tools still running when a turn ended are no longer active.
    private func finishRunningTools() {
        var list = items
        var changed = false
        for i in list.indices {
            if case .tool(let id, let name, let summary, nil, let isError) = list[i] {
                list[i] = .tool(id: id, name: name, summary: summary, result: "", isError: isError)
                changed = true
            }
        }
        if changed { items = list }
        toolStart.removeAll()
        runningRoles.removeAll()
        mainTools.removeAll()
        movable.removeAll()
        backgroundRequested.removeAll()
    }

    private func trackBackgroundResult(toolID: String, name: String, summary: String, text: String,
                                       isError: Bool, now: Date) {
        let label = ToolMeta.store["t-" + toolID]?.label ?? (summary.isEmpty ? name : summary)
        if let id = text.isEmpty ? nil : Self.firstMatch(#"(?:Command running in background with ID:|moved to the background \(ID:|manually backgrounded by user with ID:)\s*([A-Za-z0-9_-]+)"#, text) {
            var outputPath = ""
            if let p = Self.firstMatch(#"Output is (?:being )?written to:\s*([^\n]+?)(?:\.\s*(?:You will be notified|$))"#, text) {
                outputPath = p.trimmingCharacters(in: .whitespaces)
            }
            if outputPath.isEmpty,
               let p = Self.firstMatch(#"Output is (?:being )?written to:\s*([^\n]+)"#, text) {
                outputPath = p.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            }
            if let i = bgTasks.firstIndex(where: { $0.id == id }) {
                bgTasks[i].outputPath = outputPath
                return
            }
            if reportsTasks { return }   // it has ended already
            bgTasks.append(BackgroundTask(id: id, summary: label, outputPath: outputPath,
                                          startedAt: toolStart[toolID] ?? now, status: "running"))
            return
        }
        // A background shell whose start text uses other wording: keep tracking it under the
        // tool call id so it still shows in Processes and can be stopped.
        if !reportsTasks, backgroundRequested.contains(toolID), !isError,
           !bgTasks.contains(where: { $0.id == toolID }) {
            bgTasks.append(BackgroundTask(id: toolID, summary: label, outputPath: "",
                                          startedAt: toolStart[toolID] ?? now, status: "running"))
        }
    }

    /// Claude Code's own reports about sub-agents and commands. Sub-agents run in the background
    /// by default: their tool call returns at once, long before the work is done.
    private func taskEvent(_ kind: String, _ o: [String: Any]) {
        guard !replaying else { return }
        let id = (o["task_id"] as? String) ?? ""
        let wasThinking = isThinking
        defer {
            // Claude Code usually answers with a turn of its own; without one nobody else would notice.
            if wasThinking, !isThinking {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    MainActor.assumeIsolated { if let self, !self.isThinking { self.onIdle?() } }
                }
            }
        }
        switch kind {
        case "background_tasks_changed":
            reportsTasks = true
            bgTasks = ((o["tasks"] as? [[String: Any]]) ?? []).compactMap { t in
                guard let id = t["task_id"] as? String else { return nil }
                if let old = bgTasks.first(where: { $0.id == id }) { return old }
                let type = (t["task_type"] as? String) ?? ""
                let started = (t["start_time"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
                return BackgroundTask(id: id, summary: (t["description"] as? String) ?? "", outputPath: "",
                                      startedAt: started, status: "running",
                                      role: (t["subagent_type"] as? String) ?? (type == "local_bash" ? nil : type.contains("agent") ? "general-purpose" : nil))
            }
        case "task_started":
            // A sub-agent's own commands belong to its row.
            if (o["owned_by_subagent"] as? Bool) == true { return }
            let tool = (o["tool_use_id"] as? String) ?? ""
            if extraAgents.remove(tool) != nil { _ = stopProcess("bg-" + id) }
            if (o["is_backgrounded"] as? Bool) == false {
                movable.insert(id)
                if moveWhenPossible { moveToBackground() }
            }
            if let i = bgTasks.firstIndex(where: { $0.id == id }) {
                bgTasks[i].toolID = tool
                bgTasks[i].request = (o["prompt"] as? String) ?? ToolMeta.store["t-" + tool]?.detail ?? ""
            }
        case "task_progress":
            guard let i = bgTasks.firstIndex(where: { $0.id == id }), let what = o["description"] as? String else { return }
            bgTasks[i].detail = what
            if bgTasks[i].steps.last != what { bgTasks[i].steps = Array((bgTasks[i].steps + [what]).suffix(50)) }
        case "task_updated":
            if ((o["patch"] as? [String: Any])?["is_backgrounded"] as? Bool) == true { movable.remove(id) }
        case "task_notification":
            movable.remove(id)
            bgTasks.removeAll { $0.id == id }
        default:
            break
        }
    }

    private func handleTaskNotification(_ text: String) {
        guard !replaying,
              let re = try? NSRegularExpression(pattern: #"<task-notification>[\s\S]*?</task-notification>"#)
        else { return }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let block = ns.substring(with: m.range)
            guard let id = Self.firstMatch(#"<task-id>([\s\S]*?)</task-id>"#, block)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { continue }
            let status = Self.firstMatch(#"<status>([\s\S]*?)</status>"#, block)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "completed"
            guard let i = bgTasks.firstIndex(where: { $0.id == id }) else { continue }
            if status == "running" {
                bgTasks[i].status = "running"
            } else {
                bgTasks.remove(at: i)
            }
        }
    }

    private static func firstMatch(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        let r = m.range(at: 1)
        guard r.location != NSNotFound else { return nil }
        return ns.substring(with: r)
    }

    /// Charges what is new in a `result` (see UsageMeter).
    private func addCost(_ result: [String: Any]) {
        let mult = provider.offPeakHalfPrice ? Pricing.multiplier() : 1.0
        var added = 0.0
        let new = meter.charge(result) {
            UsageMeter.savedTotal(sessionID.flatMap { SessionIndex.transcript($0, workdir: project.path) })
        }
        for (model, delta) in new {
            let cost = Pricing.cost(provider.price(for: model), usage: delta) * mult
            costCNY += cost
            added += cost
            tokensIn += (delta["inputTokens"] as? Double) ?? 0
            tokensCached += (delta["cacheReadInputTokens"] as? Double) ?? 0
            tokensOut += (delta["outputTokens"] as? Double) ?? 0
        }
        if provider.baseURL.contains("api.deepseek.com") { UsageLog.add(added) }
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

    static func text(of content: Any?) -> String {
        if let s = content as? String { return s }
        if let arr = content as? [[String: Any]] {
            return arr.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }
}
