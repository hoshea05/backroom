import Foundation
import AppKit

/// Runs one long-lived `claude` process for a project in stream-json mode and
/// translates its events into chat items and permission requests.
@MainActor
final class ClaudeSession: ObservableObject {
    @Published var items: [ChatItem] = []
    @Published var pending: [PermissionRequest] = []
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
    /// Set when Backroom paused a long turn to let the owner check the direction (steps so far).
    @Published var checkpoint: Int?
    static let checkpointKey = "checkpointSteps"
    /// Pause a turn after this many model steps (0 = never). Default 25.
    static var checkpointSteps: Int {
        UserDefaults.standard.object(forKey: checkpointKey) == nil ? 25 : UserDefaults.standard.integer(forKey: checkpointKey)
    }
    @Published var mode: PermissionMode = .auto
    /// Called when Claude Code changes the mode itself (e.g. leaving plan mode).
    var onModeChange: ((PermissionMode) -> Void)?
    private var turnStart: Date?
    /// Model steps (main-thread calls) in this turn, and a running average for Auto compact.
    private var stepIDs: Set<String> = []
    private(set) var stepsPerTurn = 15.0
    /// The running turn is a /compact (the compacting flag clears before its result arrives).
    private var compactTurn = false
    /// Context size right after the last compaction; auto-compact waits for real growth past it.
    private var postCompact = 0
    private var lastEvent = Date()

    let project: Project
    var onSessionID: ((String) -> Void)?
    var onTurnEnd: (() -> Void)?
    private var provider: Provider = .deepSeek
    private var startedProvider: Provider?

    private var process: Process?
    /// Unsent text and attachments, kept while you look at other conversations.
    var draft = ""
    var draftAttachments: [Attachment] = []
    /// Every session, so quitting the app can stop their Claude Code processes.
    static let live = NSHashTable<ClaudeSession>.weakObjects()
    private var stdin: FileHandle?
    private var buffer = Data()
    private var lastUsage: [String: [String: Any]] = [:]
    private var startedEffort: Effort?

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

    private func replay(_ events: [[String: Any]]) {
        replaying = true
        defer { replaying = false }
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
        let candidates = [Paths.home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// PATH from the user's login shell, so project scripts find brew, node, gh, xcodebuild.
    static let loginPath: String = {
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
        guard let claude = Self.claudePath() else {
            items.append(.note(text: "Claude Code (claude) not found. Install it first."))
            return
        }
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--permission-prompt-tool", "stdio", "--permission-mode", mode.cliMode,
                    "--allow-dangerously-skip-permissions"]
        args += ["--settings", provider.settingsJSON()]
        // A resumed conversation keeps its old model name otherwise.
        let worker = effort.worker(provider)
        if !worker.isEmpty { args += ["--model", worker] }
        if let text = effort.protocolText { args += ["--append-system-prompt", text] }
        if let resume { args += ["--resume", resume] }

        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_CONFIG_DIR"] = Paths.configDir
        env["CLAUDE_CODE_EFFORT_LEVEL"] = effort.thinking
        env["PATH"] = Self.loginPath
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

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            Task { @MainActor in self?.consume(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            let line = s.trimmingCharacters(in: .whitespacesAndNewlines)
            // Known harmless warning for non-Claude model names.
            if line.isEmpty || line.contains("unrecognized_model") { return }
            Task { @MainActor in self?.items.append(.note(text: line)) }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self else { return }
                self.running = false
                self.busy = false
                self.process = nil
                self.stdin = nil
                self.pending.removeAll()
                if proc.terminationStatus != 0 && proc.terminationReason != .uncaughtSignal {
                    self.items.append(.note(text: "Session ended (exit \(proc.terminationStatus))."))
                }
            }
        }
        do {
            try p.run()
            process = p
            stdin = inPipe.fileHandleForWriting
            running = true
            startedEffort = effort
            startedProvider = provider
            self.provider = provider
        } catch {
            items.append(.note(text: "Could not start claude: \(error.localizedDescription)"))
        }
    }

    func stop() {
        process?.terminate()
    }

    /// Settings changed: restart on the same session so the next turn uses them.
    func ensure(effort: Effort, provider: Provider) {
        if running, effort == startedEffort, provider == startedProvider { return }
        if running {
            process?.terminationHandler = nil
            process?.terminate()
            process = nil
            running = false
        }
        start(effort: effort, provider: provider, resume: sessionID)
    }

    // MARK: Send

    func send(_ text: String, images: [Attachment] = [], effort: Effort, provider: Provider) {
        checkpoint = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        ensure(effort: effort, provider: provider)
        guard running else { return }
        let pics = images.filter(\.isImage)
        let files = images.compactMap(\.fileURL).map(\.path)
        items.append(.user(text: trimmed, images: pics.map(\.data), files: files))
        var prompt = trimmed
        if !files.isEmpty {
            prompt += (prompt.isEmpty ? "" : "\n\n") + "Attached files (read them with the Read tool):\n"
                + files.map { "- " + $0 }.joined(separator: "\n")
        }
        if pics.isEmpty {
            write(["type": "user", "message": ["role": "user", "content": prompt]])
        } else {
            var blocks: [[String: Any]] = pics.map {
                ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType,
                                             "data": $0.data.base64EncodedString()]]
            }
            if !prompt.isEmpty { blocks.append(["type": "text", "text": prompt]) }
            write(["type": "user", "message": ["role": "user", "content": blocks]])
        }
        if trimmed == "/compact" { compacting = true; compactTurn = true }
        busy = true
        turnStart = Date()
        stepIDs = []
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
        write(["type": "control_request", "request_id": UUID().uuidString,
               "request": ["subtype": "interrupt"]])
    }

    func answer(_ req: PermissionRequest, allow: Bool, always: Bool = false) {
        var inner: [String: Any]
        if allow {
            inner = ["behavior": "allow", "updatedInput": req.input]
            if always, !req.suggestions.isEmpty { inner["updatedPermissions"] = req.suggestions }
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
        if allow && always && (mode == .manual || mode == .auto) && ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(req.toolName) {
            mode = .acceptEdits
            onModeChange?(.acceptEdits)
        }
        pending.removeAll { $0.id == req.id }
        items.append(.note(text: (allow ? "Allowed: " : "Denied: ") + req.toolName))
    }

    /// Answers an AskUserQuestion request: allows the tool with `answers` merged into its input.
    func answerQuestion(_ req: PermissionRequest, answers: [String: String]) {
        let updated = AskUserQuestion.updatedInput(req.input, answers: answers)
        write(["type": "control_response",
               "response": ["subtype": "success", "request_id": req.id,
                            "response": ["behavior": "allow", "updatedInput": updated]]])
        pending.removeAll { $0.id == req.id }
        let summary = answers.map { "\($0.key) → \($0.value)" }.joined(separator: "; ")
        items.append(.note(text: "Answered: " + String(summary.prefix(160))))
    }

    /// Skips an AskUserQuestion request (the model is told the owner skipped it).
    func skipQuestion(_ req: PermissionRequest) {
        write(["type": "control_response",
               "response": ["subtype": "success", "request_id": req.id,
                            "response": ["behavior": "deny", "message": "The owner skipped the question."]]])
        pending.removeAll { $0.id == req.id }
        items.append(.note(text: "Skipped: AskUserQuestion"))
    }

    private func write(_ obj: [String: Any]) {
        guard let stdin, var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        do { try stdin.write(contentsOf: data) } catch {
            items.append(.note(text: "Write failed: \(error.localizedDescription)"))
        }
    }

    // MARK: Parse

    private func consume(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                handle(obj)
            }
        }
    }

    private func handle(_ o: [String: Any]) {
        defer { lastEvent = Date() }
        switch o["type"] as? String {
        case "system":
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
            if !isSub, stepIDs.insert(mid).inserted, !compactTurn, checkpoint == nil {
                let limit = Self.checkpointSteps
                if limit > 0, stepIDs.count >= limit {
                    checkpoint = stepIDs.count
                    interrupt()
                }
            }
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
                    let secs = max(1, Date().timeIntervalSince(lastEvent))
                    if let i = items.firstIndex(where: { $0.id == "k-" + mid }),
                       case .thinking(_, let old, let s) = items[i] {
                        items[i] = .thinking(id: mid, text: old + "\n\n" + t, seconds: s + secs)
                    } else {
                        items.append(.thinking(id: mid, text: t, seconds: replaying ? 0 : secs))
                    }
                case "text":
                    let t = (block["text"] as? String) ?? ""
                    if t.isEmpty || isSub { continue }
                    if let i = items.firstIndex(where: { $0.id == "a-" + mid }),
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
                    ToolMeta.store["t-" + tid] = ToolMeta.make(raw, input, detail: Self.detail(raw, input))
                    items.append(.tool(id: tid, name: name, summary: Self.summary(name, input),
                                       result: nil, isError: false))
                default: break
                }
            }
        case "user":
            guard let msg = o["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            for block in content where block["type"] as? String == "tool_result" {
                let tid = (block["tool_use_id"] as? String) ?? ""
                let isErr = (block["is_error"] as? Bool) ?? false
                let text = Self.text(of: block["content"])
                if let i = items.firstIndex(where: { $0.id == "t-" + tid }),
                   case .tool(let id, let name, let summary, _, _) = items[i] {
                    items[i] = .tool(id: id, name: name, summary: summary,
                                     result: String(text.prefix(4000)), isError: isErr)
                }
            }
        case "control_request":
            guard let rid = o["request_id"] as? String,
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
            if mode == .auto {
                let dict = input as? [String: Any] ?? [:]
                let path = project.path, prov = provider
                Task { @MainActor in
                    let v = await AutoJudge.judge(tool: name, input: dict, project: path, provider: prov)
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
            let wasCompacting = compacting || compactTurn
            compacting = false
            compactTurn = false
            if !wasCompacting, !stepIDs.isEmpty { stepsPerTurn = stepsPerTurn * 0.6 + Double(stepIDs.count) * 0.4 }
            if let t = turnStart { activeSeconds += Date().timeIntervalSince(t); turnStart = nil }
            onTurnEnd?()
            if let mu = o["modelUsage"] as? [String: [String: Any]] {
                addCost(mu)
                let w = mu.values.compactMap { $0["contextWindow"] as? Int }.max() ?? 0
                if w > 0 { contextWindow = w }
            }
            Self.markDock("✓")
            if checkpoint != nil {
                // Interrupted on purpose; the checkpoint card explains it.
            } else if (o["is_error"] as? Bool) == true {
                items.append(.note(text: "Error: " + ((o["result"] as? String) ?? "unknown")))
            } else if !wasCompacting, pending.isEmpty, let limit = autoCompactLimit(), contextUsed > limit,
                      contextUsed > postCompact + 50_000, let effort = startedEffort, let provider = startedProvider {
                items.append(.note(text: "Auto-compacting: \(contextUsed / 1000)K over the \(limit / 1000)K limit"))
                DispatchQueue.main.async { [weak self] in self?.compact(effort: effort, provider: provider) }
            }
        default:
            break
        }
    }

    /// modelUsage is cumulative per process; charge only the growth.
    private func addCost(_ mu: [String: [String: Any]]) {
        let mult = provider.offPeakHalfPrice ? Pricing.multiplier() : 1.0
        var added = 0.0
        for (model, u) in mu {
            var delta: [String: Any] = [:]
            for key in ["inputTokens", "cacheReadInputTokens", "outputTokens"] {
                let now = (u[key] as? Double) ?? 0
                let before = (lastUsage[model]?[key] as? Double) ?? 0
                delta[key] = now >= before ? now - before : now
            }
            let cost = Pricing.cost(provider.price(for: model), usage: delta) * mult
            costCNY += cost
            added += cost
            tokensIn += (delta["inputTokens"] as? Double) ?? 0
            tokensCached += (delta["cacheReadInputTokens"] as? Double) ?? 0
            tokensOut += (delta["outputTokens"] as? Double) ?? 0
        }
        lastUsage = mu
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
