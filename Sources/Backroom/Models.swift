import Foundation

// MARK: - Paths and local config (nothing personal is hard-coded; see README)

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    /// Claude Code config folder for DeepSeek mode.
    static var configDir: String { home + "/.claude-ds" }
    /// One absolute path per line; '~' allowed. Folders under these are refused.
    static var blockedFile: String { configDir + "/blocked-paths.txt" }
    static var projectsFile: String { configDir + "/backroom-projects.json" }

    static func expand(_ p: String) -> String {
        p.hasPrefix("~") ? home + p.dropFirst() : p
    }

    static func blockedRoots() -> [String] {
        guard let text = try? String(contentsOfFile: blockedFile, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { URL(fileURLWithPath: expand($0)).standardizedFileURL.path }
    }

    static func isBlocked(_ path: String) -> Bool {
        let p = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return blockedRoots().contains { root in p == root || p.hasPrefix(root + "/") }
    }
}

/// Saves a file in one step, so a crash cannot leave it cut off.
enum SafeFile {
    @discardableResult
    static func write(_ data: Data, to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

// MARK: - Projects

struct Project: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var path: String
    var lastSessionID: String?
    // Task settings; nil = the default.
    /// Branch new tasks start from (default: the one checked out in the project folder).
    var baseBranch: String?
    /// Shell command that prepares a new worktree, e.g. `npm ci`.
    var setupCommand: String?
    /// Local files copied into a new worktree when git ignores them.
    var copyFiles: [String]?
    /// Claude Code session in which Triage got to know the project.
    var triageSession: String?
    /// The owner does not want Triage's introduction.
    var triageSkipped: Bool?

    static let defaultCopyFiles = [".env", ".env.local", "CLAUDE.local.md"]
}

enum ProjectStore {
    static func load() -> [Project] {
        guard let data = FileManager.default.contents(atPath: Paths.projectsFile),
              let list = try? JSONDecoder().decode([Project].self, from: data) else { return [] }
        return list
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

// MARK: - Effort (how much checking a task gets)

enum Effort: String, CaseIterable, Identifiable {
    case quick, standard, thorough
    var id: String { rawValue }

    var label: String {
        switch self {
        case .quick: return "Quick"
        case .standard: return "Standard"
        case .thorough: return "Thorough"
        }
    }

    var help: String {
        switch self {
        case .quick: return "Just do it, with a one-line progress note after each step. Low thinking. Questions, one-line fixes, running a script."
        case .standard: return "Asks a direction card when the task is unclear; 2-line plan, build, run tests; re-reads its own diff once instead of calling a reviewer. Low thinking. Everyday changes, small fixes."
        case .thorough: return "Asks a direction card when the task is unclear; short plan, build; one fast reviewer when the diff is over ~20 lines. Progress notes as it goes. Medium thinking. Everyday changes, small features."
        }
    }

    /// Does the work.
    func worker(_ p: Provider) -> String { p.mainModel }

    /// Model thinking effort passed to Claude Code.
    var thinking: String {
        switch self {
        case .quick: return "low"
        case .standard: return "low"
        case .thorough: return "medium"
        }
    }

    /// Appended to Claude Code's system prompt. Subagents default to the fast model;
    /// no level uses the pro model by default.
    var protocolText: String? {
        // Every level reports as it goes, so the owner can redirect early.
        let reporting = """
        WORKING STYLE (set by the owner in the Backroom app):
        - Keep the owner posted while you work: after each meaningful step write ONE short line of plain text,
          e.g. "Step 2/4 done: ETA math in UsageLog.swift. Next: info panel." No long prose between steps.
        - If the plan changes, you take a detour, or something unexpected happens, say so in one line before continuing.
        """
        let common = reporting + "\n" + """
        REVIEW MODE (set by the owner in the Backroom app). For any task that changes files:
        - First read the project's CLAUDE.md, CLAUDE.local.md and the docs they point to. Follow documented scripts step by step.
        - Run the project's own build/test command after changes and report the real output.
        - Before git push, app uploads or any other outward action, stop and ask the owner, unless the owner's
          own global CLAUDE.md allows that exact action without asking.
        - Reviewer subagents get the plan or diff plus the relevant rules, review independently, and report only concrete problems.
        - Finish with a short table: each review finding, verdict (fixed / rejected with reason).
        Run every step of this mode for ANY task that writes or edits files, however small it looks.
        Skip the steps only for pure questions, or when the owner's message says "quick".
        Use the Agent/Task tool for subagents. Subagents default to the fast model.
        """
        switch self {
        case .quick:
            return reporting
        case .standard:
            return common + """

            Mode STANDARD:
            0. Direction: restate the task in 1-2 lines. If the request is unclear, or there is more than one reasonable approach,
               ask with the AskUserQuestion tool (2-4 concrete options, recommended first, each with its trade-off) and wait.
               Otherwise start right away.
            1. Write a short plan (2 lines at most), then implement. Run tests.
            2. Re-read your own diff once against the request and project rules; fix real issues once.
               Do not start reviewer subagents on this level.
            """
        case .thorough:
            return common + """

            Mode THOROUGH:
            0. Direction: restate the task in 1-2 lines. If the request is unclear, or there is more than one reasonable approach,
               ask with the AskUserQuestion tool (2-4 concrete options, recommended first, each with its trade-off) and wait.
               Otherwise start right away.
            1. Write a short plan yourself (3-6 lines), then implement. Run tests.
            2. Check the size of your change (git diff --stat, or count the lines you wrote).
               Over ~20 changed lines: one reviewer subagent (default fast model — do NOT pass opus) reviews the diff against the request and project rules.
               20 lines or fewer: skip the subagent; re-read your own diff once against the request.
            3. Fix real issues once.
            """
        }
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
