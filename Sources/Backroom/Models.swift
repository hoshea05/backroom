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
    case quick, standard, thorough, max
    var id: String { rawValue }

    var label: String {
        switch self {
        case .quick: return "Quick"
        case .standard: return "Standard"
        case .thorough: return "Thorough"
        case .max: return "Max"
        }
    }

    var help: String {
        switch self {
        case .quick: return "Just do it, no review. For questions and small edits."
        case .standard: return "Short plan, do it, one reviewer on the pro model."
        case .thorough: return "Pro plan, plan review, build, three parallel reviewers, pro verdict."
        case .max: return "Pro does the work; you approve the plan; tests first; mixed reviewers with debate; final acceptance check."
        }
    }

    /// Does the work: the provider's main model, or the pro model on Max.
    func worker(_ p: Provider) -> String {
        self == .max && !p.proModel.isEmpty ? p.proModel : p.mainModel
    }

    /// Model thinking effort passed to Claude Code.
    var thinking: String {
        switch self {
        case .quick: return "medium"
        case .standard, .thorough: return "high"
        case .max: return "max"
        }
    }

    /// Appended to Claude Code's system prompt. "opus" = the provider's pro model,
    /// "haiku" = its fast model, no model = the default subagent model (fast).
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
            3. Implement. Run tests.
            4. Code review: 3 subagents in parallel (default model), focused on (a) correctness and edge cases, (b) project rules and docs, (c) security and data safety.
            5. Verdict: one subagent with model "opus" weighs the findings and decides what must be fixed.
            6. Fix and re-test. At most 2 fix rounds.
            """
        case .max:
            return common + """

            Mode MAX (you are running on the pro model):
            1. Plan: write a detailed plan yourself: requirements restated, files to change, risks, test plan.
            2. Plan review: 2 subagents in parallel, one with model "opus" and one default; each then sees the other's critique and writes a short rebuttal. Revise the plan.
            3. Show the final plan to the owner and WAIT for approval before changing any file.
            4. Tests first: add or extend tests that capture the requirements; run them and confirm they fail for the right reason where applicable.
            5. Implement. Run all tests and the build.
            6. Code review: 4 subagents in parallel: 2 with model "opus" (correctness; design and project rules) and 2 default (security and data safety; edge cases and error paths). Then one debate round where each reviewer answers the others' findings.
            7. Fix and re-test. At most 3 fix rounds.
            8. Acceptance: a fresh subagent with model "opus" that saw none of the above checks the final diff against the owner's original request, item by item, and reports gaps.
            """
        }
    }
}

// MARK: - Permission mode (how much runs without asking)

enum PermissionMode: String, CaseIterable, Identifiable {
    case ask = "default"
    case acceptEdits
    case plan
    case full = "bypassPermissions"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .ask: return "Ask"
        case .acceptEdits: return "Auto-edit"
        case .plan: return "Plan"
        case .full: return "Full auto"
        }
    }

    var icon: String {
        switch self {
        case .ask: return "hand.raised"
        case .acceptEdits: return "pencil"
        case .plan: return "list.bullet.clipboard"
        case .full: return "bolt"
        }
    }

    var help: String {
        switch self {
        case .ask: return "Ask before every edit and command"
        case .acceptEdits: return "Edit files without asking; still ask for commands"
        case .plan: return "Read-only: explore and propose a plan, change nothing"
        case .full: return "Run everything without asking (blocked folders and deny rules still apply)"
        }
    }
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
