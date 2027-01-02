import Foundation

// MARK: - Paths and local config (nothing personal is hard-coded; see README)

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    /// Backroom Beta is for trying things: conversations, projects, boards and tasks are its own, and it stays
    /// out of those of the real app. Both can be open at the same time.
    static let beta = Bundle.main.bundleIdentifier?.hasSuffix(".beta") == true || ProcessInfo.processInfo.environment["BACKROOM_BETA"] == "1"
    /// Everything Backroom keeps is under this folder.
    static let dataHome = beta ? home + "/.backroom-beta" : home
    /// Where conversations without a project run.
    static let general: String = {
        guard beta else { return home }
        let folder = dataHome + "/General"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        return folder
    }()
    /// Claude Code config folder for DeepSeek mode.
    static var configDir: String { dataHome + "/.claude-ds" }
    /// Projects, boards and the copies tasks work in.
    static var workDir: String { dataHome + "/.backroom" }
    /// One absolute path per line; '~' allowed. Folders under these are refused.
    static var blockedFile: String { testBlockedFile ?? configDir + "/blocked-paths.txt" }
    /// A self-test uses a list of its own, so the owner's is never touched.
    nonisolated(unsafe) static var testBlockedFile: String?
    static var projectsFile: String { configDir + "/backroom-projects.json" }

    static func expand(_ p: String) -> String {
        p.hasPrefix("~") ? home + p.dropFirst() : p
    }

    static func blockedRoots() -> [String] { blockedFolders().map(real) }

    /// The blocked folders as they are written in the file, without `~`.
    static func blockedFolders() -> [String] {
        let real = beta ? [home + "/.claude-ds", home + "/.backroom"] : []
        guard let text = try? String(contentsOfFile: blockedFile, encoding: .utf8) else { return real }
        return real + text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { expand($0) }
            .map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }

    /// The path without links in it.
    private static func real(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func isBlocked(_ path: String) -> Bool {
        // The Mac's disk does not tell "Secret" from "secret".
        let p = real(path).lowercased() + "/"
        return blockedRoots().contains { p.hasPrefix($0.lowercased() + "/") }
    }
}

/// Saves a file in one step, so a crash cannot leave it cut off.
enum SafeFile {
    /// What reading a saved file found.
    enum Outcome<T> {
        case missing
        case ok(T)
        /// The file could not be read. When `moved`, it was moved aside to `backup` so the next
        /// save cannot replace it, and with it everything the owner has set up; otherwise it is
        /// still at its own path.
        case unreadable(backup: String, moved: Bool)
    }

    /// nil when there is no such file or it cannot be read.
    static func read<T: Decodable>(_ type: T.Type, from path: String) -> T? {
        if case .ok(let value) = outcome(type, from: path) { return value }
        return nil
    }

    /// As `read`, also saying when there was no file and where an unreadable one was kept.
    static func outcome<T: Decodable>(_ type: T.Type, from path: String) -> Outcome<T> {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return .missing }
        guard !isDir.boolValue, let data = fm.contents(atPath: path), let value = try? JSONDecoder().decode(type, from: data) else {
            let aside = setAside(path)
            return .unreadable(backup: aside.path, moved: aside.moved)
        }
        return .ok(value)
    }

    /// Moves a file that cannot be read out of the way, under a name that is not taken yet.
    /// Returns where it is now: the original path, not moved, when it could not be moved.
    private static func setAside(_ path: String) -> (path: String, moved: Bool) {
        let fm = FileManager.default
        let stem = path + ".unreadable-\(Int(Date().timeIntervalSince1970))"
        var backup = stem, n = 1
        while fm.fileExists(atPath: backup) { backup = stem + "-\(n)"; n += 1 }
        return (try? fm.moveItem(atPath: path, toPath: backup)) != nil ? (backup, true) : (path, false)
    }

    @discardableResult
    static func write(_ data: Data, to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

// MARK: - Projects

struct Project: Identifiable, Codable, Hashable {
    /// General: conversations without a project.
    static let generalID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    var id = UUID()
    var name: String
    var path: String
    // Task settings; nil = the default.
    /// Branch new tasks start from (default: the one checked out in the project folder).
    var baseBranch: String?
    /// Shell command that prepares a new worktree, e.g. `npm ci`.
    var setupCommand: String?
    /// Local files copied into a new worktree when git ignores them.
    var copyFiles: [String]?
    /// Claude Code session of the project's chat. (It only introduced the project before; hence the name.)
    var triageSession: String?

    static let defaultCopyFiles = [".env", ".env.local", "CLAUDE.local.md"]
}

enum ProjectStore {
    static func load() -> [Project] {
        SafeFile.read([Project].self, from: Paths.projectsFile) ?? []
    }

    static func save(_ list: [Project]) {
        // Self-tests make up projects; the real list stays as it is.
        guard ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] == nil else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(list) {
            SafeFile.write(data, to: Paths.projectsFile)
        }
    }
}

// MARK: - Effort (how far Claude goes on its own)

/// How deep the model thinks. DeepSeek knows these three; it takes "medium" for "high".
enum Thinking: String, Codable, CaseIterable {
    case low, high, max
    /// What work gets unless it is judged hard, which gets `max`. High is only for who picks it: in a
    /// small test (2027-01-01) it cost more than Low and solved no more.
    static let usual = Thinking.low
    var label: String { rawValue.capitalized }
}

/// When Claude hands back to the owner. How deep it thinks is a separate choice, automatic by default.
enum Effort: String, CaseIterable, Identifiable {
    case natural, steps
    var id: String { rawValue }

    var label: String { self == .natural ? "When it matters" : "After every part" }

    var help: String {
        switch self {
        case .natural: return "Just works, and asks only about real choices or when it is not sure. After each stretch it checks itself, and stops when something is wrong."
        case .steps: return "Shows a plan for larger work, and waits for you before every part."
        }
    }

    /// Does the work: the provider's main model, or its Pro model when the task's model choice
    /// and thinking depth route it there (or a hard step asked for it). Pro is used only when
    /// `p.canUsePro` says the provider has one; otherwise this falls back to the main model.
    func worker(_ p: Provider, tier: ModelTier = .main) -> String {
        tier == .pro && p.canUsePro ? p.proModel : p.mainModel
    }

    /// Appended to Claude Code's system prompt. Subagents default to the fast model.
    /// With `provider` (only when the owner chose Pro), the agent also learns how to move between the
    /// Pro model and the main one.
    func protocolText(inTask: Bool, limit: WorkLimit, provider: Provider? = nil, tier: ModelTier = .main) -> String {
        let asking = self == .natural ? """
        HOW YOU WORK (set by the owner in the Backroom app). Be like a capable colleague:
        - Do the obvious thing without asking, and never ask for permission to go on. Small decisions are yours: take the usual
          choice and mention it in half a line.
        - Ask when the answer changes the result and you cannot find it yourself: approaches with really different outcomes, an
          unclear goal, or something very complex or hard to take back. Ask once, with the AskUserQuestion tool: 2-4 concrete
          options, recommended first, each with its trade-off.
        - Do not run in the wrong direction for long. After about \(limit.minutes) minutes of changing files, or \(limit.lines) changed lines, Backroom asks you
          to stop and check yourself. If you notice earlier that something does not fit, stop and say so.
        """ : """
        HOW YOU WORK (set by the owner in the Backroom app). The owner wants to see every part before the next one:
        - Work in small parts of at most \(limit.minutes) minutes and \(limit.lines) changed lines. After a part, stop and hand back.
        - If the request is unclear, or there is more than one reasonable approach, ask with the AskUserQuestion tool
          (2-4 concrete options, recommended first, each with its trade-off) before you change anything.
        """
        let common = asking + "\n" + """
        - After each meaningful step write ONE short line of plain text about what you did and what is next. If you take a
          detour or something unexpected happens, say so before you go on.
        - State only what you checked: name the file and line, or the command and its real output. If you are not sure, say so.
          Never guess names, versions, options or results.
        - Before the first change read the project's CLAUDE.md, CLAUDE.local.md and the docs they point to. Follow documented
          scripts step by step.
        - Before git push, app uploads or any other outward action, stop and ask the owner, unless the owner's
          own global CLAUDE.md allows that exact action without asking.
        - Start at most \(limit.agents) subagent\(limit.agents == 1 ? "" : "s") (Agent/Task tool) per part; Backroom stops any more. Subagents are expensive, so do
          reading and searching yourself. They default to the fast model. The owner asks you to start one with effort "high" for a
          single hard question, such as a bug whose cause is unclear. Reviewer subagents get the diff and the relevant rules
          and report only concrete problems, each with file and line.
        """
        let switching: String
        if let p = provider, p.canUsePro {
            let proMark = ModelSwitch.mark(.pro), mainMark = ModelSwitch.mark(.main)
            let cost = p.proCostRange ?? "several times"
            if tier == .pro {
                switching = "\n\n" + """
                MODEL SWITCHING (set by the owner in the Backroom app):
                - You are on the Pro model (\(p.proName)) for this complex work, and it is the right model for the hard steps. Stay on it while the work is genuinely hard.
                - Pro costs about \(cost) the main model (\(p.mainName)) per token (half price off-peak). When a step is ordinary — simple edits, reading, searches, commands, tests or simple questions — return to the main model:
                  end your message with \(mainMark) on a line of its own and make no tool call in that message.
                  Backroom restarts the same conversation on the main model and tells you to continue from where you stopped.
                - For a later genuinely hard step, switch back to the Pro model the same way with \(proMark).
                - Never switch for ordinary edits while already on the main model; when unsure, stay on the model you are on.
                - A genuinely hard, self-contained sub-agent may run on Pro by passing model: "opus" to the Agent/Task tool
                  (that is the provider's Pro model). Ordinary reviewer and search sub-agents stay on the default fast model;
                  do not pass opus to them.
                """
            } else {
                switching = "\n\n" + """
                MODEL SWITCHING (set by the owner in the Backroom app):
                - You start on the main model (\(p.mainName)), and it is the right model for ordinary steps. Stay on it unless a step is genuinely hard.
                - Pro costs about \(cost) the main model per token (half price off-peak); switch only for a step that genuinely needs it.
                - For a genuinely hard step only — a tricky bug, a subtle concurrency or performance problem, a deep design choice,
                  an unclear failure you cannot explain — switch to the Pro model (\(p.proName)) for that step:
                  end your message with \(proMark) on a line of its own and make no tool call in that message.
                  Backroom restarts the same conversation on Pro and tells you to continue from where you stopped.
                - As soon as the hard step is done, end your message the same way with \(mainMark).
                  Backroom returns the conversation to the main model and tells you to continue.
                - Never switch for ordinary edits, reading, searches, commands, tests or simple questions. When unsure, stay on the main model.
                - A genuinely hard, self-contained sub-agent may run on Pro by passing model: "opus" to the Agent/Task tool
                  (that is the provider's Pro model). Ordinary reviewer and search sub-agents stay on the default fast model;
                  do not pass opus to them.
                """
            }
        } else {
            switching = ""
        }
        let full = common + switching
        guard inTask else {
            return self == .natural ? full : full + """

            - For work that needs more than one part, first list the parts and wait for the owner's go. Then do one part at a time.
              After each part run the project's build or test command and report the real output.
            """
        }
        return full + "\n\n" + TaskPlan.rules(wait: self == .steps)
    }
}

// MARK: - Model routing

/// Which model of the provider the main thread uses: the main model for ordinary work, or the
/// Pro model for a hard task, a hard step, or a step the agent asked for.
enum ModelTier: String, Codable {
    case main, pro
}

/// Where the owner chose Pro, an agent asks for the other model by ending its message with a mark on a line of its own:
/// `<backroom-model>pro</backroom-model>` or `<backroom-model>main</backroom-model>`.
/// Backroom hides the mark in the chat and continues the same session on that model.
enum ModelSwitch {
    static let tag = "backroom-model"

    static func mark(_ tier: ModelTier) -> String { "<\(tag)>\(tier.rawValue)</\(tag)>" }

    private static let markRegex = try? NSRegularExpression(
        pattern: "<\(tag)>\\s*(main|pro)\\s*</\(tag)>", options: [.caseInsensitive])
    private static let openRegex = try? NSRegularExpression(
        pattern: "<\(tag)>[\\s\\S]*$", options: [.caseInsensitive])

    /// The tier a message asks for (its last complete mark), if any.
    static func request(in text: String) -> ModelTier? {
        guard let re = markRegex else { return nil }
        let ns = text as NSString
        guard let m = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).last,
              m.numberOfRanges > 1 else { return nil }
        return ModelTier(rawValue: ns.substring(with: m.range(at: 1)).lowercased())
    }

    /// Text as shown in the chat: complete marks, an unfinished mark at the end, and the first
    /// characters of a mark that is still streaming are hidden.
    static func display(_ text: String) -> String {
        var s = text
        let full = NSRange(location: 0, length: (s as NSString).length)
        if let re = markRegex { s = re.stringByReplacingMatches(in: s, range: full, withTemplate: "") }
        // An opening mark without its end (still streaming, or cut off) hides the rest.
        if let re = openRegex, let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
            s = (s as NSString).substring(to: m.range.location)
        }
        // A mark whose first characters have arrived but not the whole opening tag yet.
        let openTag = "<\(tag)>"
        let chars = Array(s)
        for k in stride(from: min(openTag.count - 1, chars.count), through: 2, by: -1) {
            let suffix = String(chars.suffix(k)).lowercased()
            if openTag.hasPrefix(suffix) {
                s = String(chars.prefix(chars.count - k))
                break
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Which model a task or conversation runs on. Auto is the main model, also for hard work, which
/// gets more thought instead: DeepSeek's Pro model is older than its main one, weaker at most coding
/// and several times dearer (checked 2027-01-01), and a switch makes it read everything again.
/// Look at this again when a newer Pro model comes out.
/// On a provider without a usable Pro model (`Provider.canUsePro`) every choice uses Main.
enum ModelChoice: String, Codable, CaseIterable, Identifiable {
    case auto, main, pro
    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .main: return "Main"
        case .pro: return "Pro"
        }
    }

    var help: String {
        switch self {
        case .auto: return "Uses the main model, and thinks more about hard work."
        case .main: return "Always starts on the main model."
        case .pro: return "Starts on the Pro model when the provider has one."
        }
    }

    /// The tier a conversation with this choice starts on.
    func tier(provider: Provider) -> ModelTier {
        self == .pro && provider.canUsePro ? .pro : .main
    }

    /// Reads the choice Triage writes in a task (`"pro"`, `"main"`, `"auto"`; `"opus"` = Pro).
    static func parse(_ text: String) -> ModelChoice? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto": return .auto
        case "main": return .main
        case "pro", "opus": return .pro
        default: return nil
        }
    }
}

/// How long one stretch of work may get before Claude has to hand back.
struct WorkLimit: Equatable {
    var minutes = 8
    var lines = 400
    /// How long it may read, build or test without changing a file: there is nothing to check yet.
    var quietMinutes = 30
    /// Sub-agents it may start; each one reads the files again and costs accordingly.
    var agents = 1
    /// What Claude is told shortly before the limit.
    var wrapUp = "Time for a stop, set by Backroom. Finish the step you are in, leave the code in a working state, and end your turn with at most 4 lines: what you did, what is left, what you are unsure about. Do not start anything new."

    /// Time or lines used, as a share of what is allowed.
    func used(seconds: Double, lines changed: Int) -> Double {
        Swift.max(seconds / Double(time(changed) * 60), Double(changed) / Double(lines))
    }

    private func time(_ changed: Int) -> Int { changed == 0 ? Swift.max(minutes, quietMinutes) : minutes }

    func reason(seconds: Double, lines changed: Int) -> String {
        seconds >= Double(time(changed) * 60) ? "it took longer than \(time(changed)) minutes" : "it changed more than \(lines) lines"
    }
}

// MARK: - Permission mode (how much runs without asking)

enum PermissionMode: String, CaseIterable, Identifiable {
    /// Backroom's own auto mode: Claude Code runs in "default" and the app judges each request.
    case auto = "backroom-auto"
    case plan
    case bypass = "bypassPermissions"
    var id: String { rawValue }

    /// Mode passed to Claude Code.
    var cliMode: String { self == .auto ? "default" : rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .plan: return "Plan"
        case .bypass: return "Bypass permissions"
        }
    }

    var help: String {
        switch self {
        case .auto: return "Runs what it judges lower-risk, asks for the rest"
        case .plan: return "Explores and presents a plan before editing"
        case .bypass: return "Runs everything without asking"
        }
    }
}

// MARK: - Chat items

enum ChatItem: Identifiable, Equatable {
    case user(id: UUID = UUID(), text: String, images: [Data] = [], files: [String] = [])
    case assistant(id: String, text: String)
    case tool(id: String, name: String, summary: String, result: String?, isError: Bool)
    case note(id: UUID = UUID(), text: String)
    case thinking(id: String, text: String, seconds: Double)

    var id: String {
        switch self {
        case .user(let id, _, _, _): return id.uuidString
        case .assistant(let id, _): return "a-" + id
        case .tool(let id, _, _, _, _): return "t-" + id
        case .note(let id, _): return id.uuidString
        case .thinking(let id, _, _): return "k-" + id
        }
    }
}

struct PermissionRequest: Identifiable {
    let id: String           // request_id
    let toolName: String
    let detail: String
    let input: Any
    let suggestions: [Any]
    var reason: String = ""      // why Auto mode asked
}

// MARK: - AskUserQuestion

/// One multiple-choice question from Claude Code's AskUserQuestion tool.
struct AskQuestion: Identifiable {
    struct Option: Identifiable {
        let id: Int                   // position within the question (labels are unique upstream)
        let label: String
        let detail: String
    }
    let id: Int                       // position in the request (question texts are unique upstream)
    let text: String
    let header: String
    let multiSelect: Bool
    let options: [Option]
}

enum AskUserQuestion {
    /// Reads the tool input `{ "questions": [ { "question", "header", "multiSelect", "options": [...] } ] }`.
    static func parse(_ input: Any) -> [AskQuestion] {
        guard let dict = input as? [String: Any],
              let list = dict["questions"] as? [[String: Any]] else { return [] }
        return list.enumerated().compactMap { (i, q) -> AskQuestion? in
            guard let text = q["question"] as? String else { return nil }
            let opts = (q["options"] as? [[String: Any]] ?? []).enumerated().compactMap { (j, o) -> AskQuestion.Option? in
                guard let label = o["label"] as? String else { return nil }
                return AskQuestion.Option(id: j, label: label, detail: (o["description"] as? String) ?? "")
            }
            return AskQuestion(id: i, text: text, header: (q["header"] as? String) ?? "",
                               multiSelect: (q["multiSelect"] as? Bool) ?? false, options: opts)
        }
    }

    /// The `updatedInput` the tool expects back: the original input plus
    /// `answers` (question text -> chosen label(s), comma-separated for multi-select).
    static func updatedInput(_ input: Any, answers: [String: String]) -> [String: Any] {
        var d = (input as? [String: Any]) ?? [:]
        d["answers"] = answers
        return d
    }
}

// MARK: - Cost

enum Pricing {
    /// DeepSeek peak = Mon-Fri 01-04 and 06-10 UTC (09-12 and 14-18 Beijing); off-peak is half
    /// price (api-docs.deepseek.com/quick_start/pricing). Chinese public holidays are off-peak
    /// all day there; they are not detected here, so those days show as peak.
    static func multiplier(at date: Date = Date()) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let wd = cal.component(.weekday, from: date)   // 1 = Sunday
        let h = cal.component(.hour, from: date)
        let weekday = (2...6).contains(wd)
        let peak = weekday && ((1..<4).contains(h) || (6..<10).contains(h))
        return peak ? 1.0 : 0.5
    }

    /// When the rate next changes (peak windows start and end on the hour, UTC).
    static func nextChange(after date: Date = Date()) -> Date? {
        let now = multiplier(at: date)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard var t = cal.dateInterval(of: .hour, for: date)?.start else { return nil }
        for _ in 0..<(24 * 7) {
            t = t.addingTimeInterval(3600)
            if multiplier(at: t) != now { return t }
        }
        return nil
    }

    /// usage: a modelUsage entry from Claude Code's result event.
    static func cost(_ p: Provider.Price, usage: [String: Any]) -> Double {
        let input = (usage["inputTokens"] as? Double) ?? 0
        let cached = (usage["cacheReadInputTokens"] as? Double) ?? 0
        let output = (usage["outputTokens"] as? Double) ?? 0
        return (input * p.input + cached * p.cacheHit + output * p.output) / 1_000_000
    }
}
