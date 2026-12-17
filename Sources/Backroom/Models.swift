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

// MARK: - Slow-cook levels

enum SlowLevel: String, CaseIterable, Identifiable {
    case off, light, medium, heavy
    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .light: return "Light"
        case .medium: return "Medium"
        case .heavy: return "Heavy"
        }
    }

    /// Appended to Claude Code's system prompt. "opus" = deepseek-v4-pro, default = deepseek-flash.
    var protocolText: String? {
        let common = """
        SLOW-COOK MODE (set by the owner in the Backroom app). For any task that changes files:
        - First read the project's CLAUDE.md, CLAUDE.local.md and the docs they point to. Follow documented scripts step by step.
        - Run the project's own build/test command after changes and report the real output.
        - Before git push, TestFlight upload or any other outward action, stop and ask the owner.
        - Reviewer subagents get the plan or diff plus the relevant rules, review independently, and report only concrete problems.
        - Finish with a short table: each review finding, verdict (fixed / rejected with reason).
        Run every round of your level for ANY task that writes or edits files, however small it looks.
        Skip the rounds only for pure questions, or when the owner's message says "quick".
        Use the Agent/Task tool for subagents; pass model "opus" where a step says so.
        """
        switch self {
        case .off:
            return nil
        case .light:
            return common + """

            Level LIGHT:
            1. Write a short plan yourself.
            2. Implement. Run tests.
            3. One reviewer subagent (default model) reviews the diff. Fix real issues once.
            """
        case .medium:
            return common + """

            Level MEDIUM:
            1. Plan: one subagent with model "opus" writes the plan from the requirements and docs.
            2. Plan review: 2 subagents (default model) critique the plan in parallel; revise it.
            3. Implement. Run tests.
            4. Code review: 3 subagents in parallel (default model), focused on (a) correctness and edge cases, (b) project rules and docs, (c) security and data safety.
            5. Verdict: one subagent with model "opus" weighs the findings and decides what must be fixed.
            6. Fix and re-test. At most 2 fix rounds.
            """
        case .heavy:
            return common + """

            Level HEAVY:
            1. Plan: one subagent with model "opus" writes the plan.
            2. Plan review: 3 subagents critique it in parallel; then each sees the others' critiques and writes a short rebuttal; revise the plan.
            3. Implement. Run tests.
            4. Code review: 3 subagents (default model: correctness, project rules, security) plus 1 subagent with model "opus" (overall design), in parallel. Then one debate round where reviewers answer each other.
            5. Verdict: one subagent with model "opus" decides what must be fixed.
            6. Fix and re-test. At most 3 fix rounds.
            """
        }
    }
}

enum Thinking: String, CaseIterable, Identifiable {
    case low, medium, high, max
    var id: String { rawValue }
}

// MARK: - Chat items

enum ChatItem: Identifiable {
    case user(id: UUID = UUID(), text: String)
    case assistant(id: String, text: String)
    case tool(id: String, name: String, summary: String, result: String?, isError: Bool)
    case note(id: UUID = UUID(), text: String)

    var id: String {
        switch self {
        case .user(let id, _): return id.uuidString
        case .assistant(let id, _): return "a-" + id
        case .tool(let id, _, _, _, _): return "t-" + id
        case .note(let id, _): return id.uuidString
        }
    }
}

struct PermissionRequest: Identifiable {
    let id: String           // request_id
    let toolName: String
    let detail: String
    let input: Any
    let suggestions: [Any]
}

// MARK: - Cost (DeepSeek prices, CNY per 1M tokens; editable in Settings later)

enum Pricing {
    struct Rate { let hit: Double; let miss: Double; let out: Double }
    static let flash = Rate(hit: 0.04, miss: 2.0, out: 8.0)
    static let pro = Rate(hit: 0.3, miss: 9.0, out: 27.0)

    /// Peak = Mon-Fri 01-04 and 06-10 UTC; off-peak is half price.
    static func multiplier(at date: Date = Date()) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let wd = cal.component(.weekday, from: date)   // 1 = Sunday
        let h = cal.component(.hour, from: date)
        let weekday = (2...6).contains(wd)
        let peak = weekday && ((1..<4).contains(h) || (6..<10).contains(h))
        return peak ? 1.0 : 0.5
    }

    /// modelUsage entry from Claude Code's result event.
    static func cny(model: String, usage: [String: Any]) -> Double {
        let rate = model.contains("pro") ? pro : flash
        let input = (usage["inputTokens"] as? Double) ?? 0
        let cached = (usage["cacheReadInputTokens"] as? Double) ?? 0
        let output = (usage["outputTokens"] as? Double) ?? 0
        return (input * rate.miss + cached * rate.hit + output * rate.out) / 1_000_000
    }
}
