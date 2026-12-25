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

    /// A model writes this: a role without a description is fine, and tools may come as one text.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ k: CodingKeys) -> String {
            ((try? c.decodeIfPresent(String.self, forKey: k)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        name = text(.name)
        description = text(.description)
        prompt = text(.prompt)
        tools = (try? c.decodeIfPresent([String].self, forKey: .tools))
            ?? text(.tools).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if tools?.isEmpty == true { tools = nil }
        if description.isEmpty { description = prompt.split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) } ?? "" }
    }

    /// Every project has these besides the coder, unless its setup or repository brings its own.
    static let builtIn = [
        TeamRole(name: "researcher", description: "finds something out, in the code or on the web, and reports it. Changes no files.",
                 prompt: """
                 Find out what the request asks and change no files. Read the code and the documents yourself; use the web when the answer \
                 is not in the project. Your last message is the result: the answer first, then what it rests on (file and line, command \
                 and output, or link), then what you could not find out. The reader has not seen your work.
                 """),
        TeamRole(name: "reviewer", description: "looks for mistakes in the changes of a task before they are merged. Changes no files.",
                 prompt: """
                 Look for real mistakes in the changes you are pointed to, and change no files. Read the whole diff and the code around it, \
                 and compare it with what was asked. For every finding give the file and line, what goes wrong and when. Try to prove it; \
                 leave out taste and guesses. Your last message is the result: is it fine to merge, then the findings, worst first.
                 """),
        TeamRole(name: "tester", description: "writes tests that are missing, or tries out a change and reports what it saw.",
                 prompt: """
                 Test what the request names, the way this project tests. Run what you write and quote the real result. If a test shows a \
                 mistake in the code, report it with the steps to see it; do not change the test to make it pass, and do not fix the code \
                 unless the request says so.
                 """),
    ]
    /// These only answer: without a changed file there is nothing left for the owner to do.
    static let answering: Set<String> = ["researcher", "reviewer", "tester"]

    /// Lowercase letters, digits and dashes: the only names Claude Code takes.
    static func slug(_ s: String) -> String {
        String(s.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            .split(separator: "-").joined(separator: "-")
    }
}

/// What Backroom knows about a project: proposed by its chat, accepted by the owner, and given to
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
            // The coder and the project's chat (saved as "triage") are Backroom's own.
            guard !r.name.isEmpty, !r.prompt.isEmpty, !["coder", "triage"].contains(r.name),
                  seen.insert(r.name).inserted else { continue }
            roles.append(r)
        }
        if [summary, notes, check, setupCommand, baseBranch].allSatisfy(\.isEmpty) && roles.isEmpty {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "It has no summary and no roles."))
        }
    }

    /// Someone has looked at the project; the owner's own notes alone do not count.
    var isIntroduced: Bool { !summary.isEmpty || !roles.isEmpty }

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

/// Files under `~/.backroom/projects/<id>/`: `setup.json` is in use, `draft.json` is what the
/// project's chat proposes and the owner has not accepted.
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
