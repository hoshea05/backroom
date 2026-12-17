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

// MARK: - Projects

struct Project: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var path: String
    var lastSessionID: String?
}

enum ProjectStore {
    static func load() -> [Project] {
        guard let data = FileManager.default.contents(atPath: Paths.projectsFile),
              let list = try? JSONDecoder().decode([Project].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [Project]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(list) {
            try? FileManager.default.createDirectory(atPath: Paths.configDir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: Paths.projectsFile, contents: data)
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
        case .quick: return "Just do it. Questions, explanations, one-line fixes, running a script."
        case .standard: return "Short plan, build, one reviewer on the pro model. Everyday changes."
        case .thorough: return "Pro plan, reviewed, then you approve it; build and test; three reviewers; pro verdict. Features, hard bugs, data, releases."
        }
    }

    /// Does the work.
    func worker(_ p: Provider) -> String { p.mainModel }

    /// Model thinking effort passed to Claude Code.
    var thinking: String { self == .quick ? "medium" : "high" }

    /// Appended to Claude Code's system prompt. "opus" = the provider's pro model.
    var protocolText: String? {
        let common = """
        REVIEW MODE (set by the owner in the Backroom app). For any task that changes files:
        - First read the project's CLAUDE.md, CLAUDE.local.md and the docs they point to. Follow documented scripts step by step.
        - Run the project's own build/test command after changes and report the real output.
        - Before git push, app uploads or any other outward action, stop and ask the owner.
        - Reviewer subagents get the plan or diff plus the relevant rules, review independently, and report only concrete problems.
        - Finish with a short table: each review finding, verdict (fixed / rejected with reason).
        Run every step of this mode for ANY task that writes or edits files, however small it looks.
        Skip the steps only for pure questions, or when the owner's message says "quick".
        Use the Agent/Task tool for subagents; pass model "opus" where a step says pro.
        """
        switch self {
        case .quick:
            return nil
        case .standard:
            return common + """

            Mode STANDARD:
            1. Write a short plan yourself (3-6 lines), then implement. Run tests.
            2. One reviewer subagent with model "opus" (pro) reviews the diff against the request and project rules.
            3. Fix real issues once.
            """
        case .thorough:
            return common + """

            Mode THOROUGH:
            1. Plan: one subagent with model "opus" (pro) writes the plan from the requirements and docs.
            2. Plan review: 2 subagents (default model) critique the plan in parallel; revise it.
            3. Show the final plan to the owner (use ExitPlanMode if available, else ask) and WAIT for approval before changing any file. If the owner redirects, re-plan.
            4. Implement. Run tests.
            5. Code review: 3 subagents in parallel (default model), focused on (a) correctness and edge cases, (b) project rules and docs, (c) security and data safety.
            6. Verdict: one subagent with model "opus" weighs the findings and decides what must be fixed.
            7. Fix and re-test. At most 2 fix rounds.
            """
        }
    }
}

// MARK: - Permission mode (how much runs without asking)

enum PermissionMode: String, CaseIterable, Identifiable {
    /// Backroom's own auto mode: Claude Code runs in "default" and the app judges each request.
    case auto = "backroom-auto"
    case manual = "default"
    case acceptEdits
    case plan
    case bypass = "bypassPermissions"
    var id: String { rawValue }

    /// Mode passed to Claude Code.
    var cliMode: String { self == .auto ? "default" : rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .manual: return "Manual"
        case .acceptEdits: return "Accept edits"
        case .plan: return "Plan"
        case .bypass: return "Bypass permissions"
        }
    }

    var help: String {
        switch self {
        case .auto: return "Runs what it judges lower-risk, asks for the rest"
        case .manual: return "Asks before edits and most commands"
        case .acceptEdits: return "Edits project files without asking"
        case .plan: return "Explores and presents a plan before editing"
        case .bypass: return "Runs everything without asking"
        }
    }
}

// MARK: - Chat items

enum ChatItem: Identifiable {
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
    /// DeepSeek peak = Mon-Fri 01-04 and 06-10 UTC; off-peak is half price.
    static func multiplier(at date: Date = Date()) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let wd = cal.component(.weekday, from: date)   // 1 = Sunday
        let h = cal.component(.hour, from: date)
        let weekday = (2...6).contains(wd)
        let peak = weekday && ((1..<4).contains(h) || (6..<10).contains(h))
        return peak ? 1.0 : 0.5
    }

    /// usage: a modelUsage entry from Claude Code's result event.
    static func cost(_ p: Provider.Price, usage: [String: Any]) -> Double {
        let input = (usage["inputTokens"] as? Double) ?? 0
        let cached = (usage["cacheReadInputTokens"] as? Double) ?? 0
        let output = (usage["outputTokens"] as? Double) ?? 0
        return (input * p.input + cached * p.cacheHit + output * p.output) / 1_000_000
    }
}
