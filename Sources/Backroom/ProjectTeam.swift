import Foundation

/// A sub-agent of a project, e.g. a reviewer that knows its rules.
struct TeamRole: Codable, Equatable, Identifiable {
    var name: String
    /// When to use it; Claude Code picks a sub-agent by this text.
    var description: String
    var prompt: String
    /// Tools it may use; nil = all.
    var tools: [String]?

    var id: String { name }
    var role: WorkTask.Role { .init(rawValue: name) }

    init(name: String, description: String, prompt: String, tools: [String]? = nil) {
        self.name = name
        self.description = description
        self.prompt = prompt
        self.tools = tools
    }

    /// Lowercase letters, digits and dashes: the only names Claude Code takes.
    static func slug(_ s: String) -> String {
        String(s.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            .split(separator: "-").joined(separator: "-")
    }
}

/// What Backroom knows about a project: written by Triage, accepted by the owner, and given to
/// every agent that works there. Kept outside the project, so a repository gets no extra files
/// and every worktree has it.
struct ProjectTeam: Codable, Equatable {
    var summary = ""
    /// What every agent has to know: rules, traps, where things are.
    var notes = ""
    /// Command that checks a change, e.g. `swift test`.
    var check = ""
    /// Prepares a new task's copy of the code, e.g. `npm ci`.
    var setupCommand = ""
    var baseBranch = ""
    var roles: [TeamRole] = []

    init() {}

    /// A model writes this file: what is missing is left empty, what cannot work is refused.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ k: CodingKeys) throws -> String {
            (try c.decodeIfPresent(String.self, forKey: k) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        summary = try text(.summary)
        notes = try text(.notes)
        check = try text(.check)
        setupCommand = try text(.setupCommand)
        baseBranch = try text(.baseBranch)
        var seen: Set<String> = []
        for var r in try c.decodeIfPresent([TeamRole].self, forKey: .roles) ?? [] {
            r.name = TeamRole.slug(r.name)
            // Coder and Triage are Backroom's own.
            guard !r.name.isEmpty, !r.prompt.isEmpty, !["coder", "triage"].contains(r.name),
                  seen.insert(r.name).inserted else { continue }
            roles.append(r)
        }
        if summary.isEmpty && roles.isEmpty {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "It has no summary and no roles."))
        }
    }

    /// For Claude Code's `--agents`; nil without roles.
    var agentsJSON: String? {
        guard !roles.isEmpty else { return nil }
        var out: [String: Any] = [:]
        for r in roles {
            var a: [String: Any] = ["description": r.description, "prompt": r.prompt]
            if let t = r.tools, !t.isEmpty {
                a["tools"] = t
                // It only reads and judges: that is where thinking pays.
                if !t.contains(where: AutoJudge.editTools.contains) { a["effort"] = Thinking.high.rawValue }
            }
            out[r.name] = a
        }
        return (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Appended to the system prompt of a conversation in this project. `role` is who it works as.
    func prompt(as role: WorkTask.Role) -> String {
        var out = ["PROJECT (set up by the owner in the Backroom app):"]
        if !summary.isEmpty { out.append(summary) }
        if !notes.isEmpty { out.append(notes) }
        if !check.isEmpty { out.append("Check a change with: \(check)") }
        if let me = roles.first(where: { $0.role == role }) {
            out.append("You work as this project's \(role.label): \(me.prompt)")
        }
        let others = roles.filter { $0.role != role }
        if !others.isEmpty {
            out.append("Sub-agents of this project, for the Agent tool. When the work fits one, use it instead of a general one:\n"
                       + others.map { "- \($0.name): \($0.description)" }.joined(separator: "\n"))
        }
        return out.joined(separator: "\n")
    }
}

/// What a conversation adds to the way Claude Code is started.
struct AgentSetup: Equatable {
    var prompt: String?
    var agents: String?
}

/// Files under `~/.backroom/projects/<id>/`: `setup.json` is in use, `draft.json` is what Triage
/// proposes and the owner has not accepted.
enum TeamStore {
    private static let testDir = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"]
    static func folder(_ project: UUID) -> String {
        (testDir ?? Paths.home + "/.backroom") + "/projects/" + project.uuidString.lowercased()
    }
    static func file(_ project: UUID) -> String { folder(project) + "/setup.json" }
    static func draftFile(_ project: UUID) -> String { folder(project) + "/draft.json" }

    /// nil = there is no such file.
    static func read(_ file: String) -> Result<ProjectTeam, Error>? {
        guard let data = FileManager.default.contents(atPath: file) else { return nil }
        return Result { try JSONDecoder().decode(ProjectTeam.self, from: data) }
    }

    static func save(_ team: ProjectTeam, for project: UUID) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(team) { SafeFile.write(data, to: file(project)) }
    }

    /// Sub-agents the project already has in `.claude/agents`; Claude Code loads those itself.
    static func ownAgents(_ projectPath: String) -> [TeamRole] {
        let dir = projectPath + "/.claude/agents"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
        return files.compactMap { f in
            guard let text = try? String(contentsOfFile: dir + "/" + f, encoding: .utf8) else { return nil }
            var name = String(f.dropLast(3)), description = ""
            let lines = text.components(separatedBy: .newlines)
            if lines.first == "---" {
                for l in lines.dropFirst().prefix(while: { $0 != "---" }) {
                    if l.hasPrefix("name:") { name = l.dropFirst(5).trimmingCharacters(in: .whitespaces) }
                    if l.hasPrefix("description:") {
                        description = l.dropFirst(12).trimmingCharacters(in: CharacterSet(charactersIn: " \"'>|"))
                    }
                }
            }
            return TeamRole(name: name, description: description, prompt: "")
        }
    }
}

/// Triage gets to know a project and proposes its setup.
enum Triage {
    static let request = "Get to know this project and help me set up its agents."

    static func prompt(project: String, draft: String, current: String?, language: String) -> String {
        """
        ROLE: TRIAGE (set by the owner in the Backroom app). You introduce this project to Backroom, so that the
        agents who work on it later know it. You do not build or change anything: the only file you may write is
        \(draft)
        Write to the owner in \(language), unless they write in another language.

        1. LOOK, briefly (about 15 reads): README, CLAUDE.md and the docs it points to, build and test files,
           `git log --oneline -20`, `git branch`, and .claude/agents if it exists. Project: \(project)
        2. TELL the owner in at most 6 lines what the project is, how it is built and checked, and what you could not find out.
        3. ASK with the AskUserQuestion tool only what the files do not answer. Usually: what they want to work on next, what
           agents must never do here, and which roles they want (recommended first, each with what it is good for).
        4. WRITE the setup to the file above as one JSON object. Replace the whole file each time.
           {"summary": "2-3 sentences", "notes": "rules and traps every agent needs, as short lines",
            "check": "command that checks a change, or empty", "setupCommand": "command that prepares a fresh checkout, or empty",
            "baseBranch": "branch new work starts from",
            "roles": [{"name": "reviewer", "description": "when to use it", "prompt": "how it works in THIS project, 5-15 lines",
                       "tools": ["Read", "Grep", "Glob", "Bash"]}]}
           Propose 1 to 4 roles that this project really needs; a reviewer nearly always, with read-only tools. Leave out "tools"
           for a role that changes files. Do not list the Coder, which does the main work, or yourself. Only name commands
           that exist in this project. Never copy a key or a password into the file.
        5. END with one line: the setup is ready, and the owner can look at it on the project's page.
        \(current.map { "The setup in use now is in \($0). Read it first and keep what is still right." } ?? "")
        """
    }

    /// The owner's language, for the first words before they wrote anything.
    static var language: String {
        let code = Locale.preferredLanguages.first ?? "en"
        return Locale(identifier: "en").localizedString(forIdentifier: code) ?? code
    }
}
