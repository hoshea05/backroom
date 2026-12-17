import Foundation

/// Brings a normal Claude Code setup (~/.claude) into Backroom's config (~/.claude-ds):
/// instructions, subagents, skills, memory, and past conversations. Nothing in ~/.claude is
/// changed; conversations are copied only when you choose to continue one.
enum ClaudeImport {
    static var claudeDir: String { Paths.home + "/.claude" }
    static var claudeProjects: String { claudeDir + "/projects" }

    /// Skills that only make sense when Claude is the model (they delegate to DeepSeek).
    static let skippedSkills: Set<String> = ["deepseek-delegate", "ds"]

    /// The memory folder Claude Code uses for sessions started in the home folder.
    static var homeMemory: String { claudeProjects + "/" + SessionIndex.slug(Paths.home) + "/memory" }

    // MARK: Config

    /// Links agents, skills and global instructions. Returns a short report.
    @discardableResult
    static func importConfig() -> [String] {
        let fm = FileManager.default
        var report: [String] = []
        try? fm.createDirectory(atPath: Paths.configDir + "/skills", withIntermediateDirectories: true)

        let agents = claudeDir + "/agents", agentsLink = Paths.configDir + "/agents"
        if fm.fileExists(atPath: agents), (try? fm.destinationOfSymbolicLink(atPath: agentsLink)) == nil,
           !fm.fileExists(atPath: agentsLink) {
            try? fm.createSymbolicLink(atPath: agentsLink, withDestinationPath: agents)
        }
        if fm.fileExists(atPath: agentsLink) { report.append("Subagents: linked") }

        let skills = (try? fm.contentsOfDirectory(atPath: claudeDir + "/skills")) ?? []
        var linked: [String] = []
        for s in skills where !s.hasPrefix(".") && !skippedSkills.contains(s) {
            let src = claudeDir + "/skills/" + s
            guard fm.fileExists(atPath: src + "/SKILL.md") else { continue }
            let dst = Paths.configDir + "/skills/" + s
            if !fm.fileExists(atPath: dst) { try? fm.createSymbolicLink(atPath: dst, withDestinationPath: src) }
            linked.append(s)
        }
        report.append("Skills: " + (linked.isEmpty ? "none" : linked.joined(separator: ", ")))

        let md = Paths.configDir + "/CLAUDE.md"
        let globalMD = claudeDir + "/CLAUDE.md"
        let current = (try? String(contentsOfFile: md, encoding: .utf8)) ?? ""
        if fm.fileExists(atPath: globalMD), !current.contains("@" + globalMD) {
            try? (current + "\n@" + globalMD + "\n").write(toFile: md, atomically: true, encoding: .utf8)
        }
        report.append(fm.fileExists(atPath: globalMD) ? "Global CLAUDE.md: imported" : "Global CLAUDE.md: none")
        report.append(fm.fileExists(atPath: homeMemory) ? "Memory: shared with Claude Code" : "Memory: none found")
        return report
    }

    /// Point a project's memory at the shared Claude Code memory, unless it has its own.
    static func linkMemory(projectPath: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: homeMemory) else { return }
        let dir = SessionIndex.folder(for: projectPath)
        let mem = dir + "/memory"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: mem)) != nil { return }        // already a link
        if fm.fileExists(atPath: mem) {
            let contents = (try? fm.contentsOfDirectory(atPath: mem)) ?? []
            guard contents.filter({ !$0.hasPrefix(".") }).isEmpty else { return }   // has its own memory
            try? fm.removeItem(atPath: mem)
        }
        // A project that has real memory in Claude Code keeps using that one.
        let own = claudeProjects + "/" + SessionIndex.slug(projectPath) + "/memory"
        let ownFiles = (try? fm.contentsOfDirectory(atPath: own))?.filter { !$0.hasPrefix(".") } ?? []
        try? fm.createSymbolicLink(atPath: mem, withDestinationPath: ownFiles.isEmpty ? homeMemory : own)
    }

    // MARK: Conversations

    struct Group: Identifiable {
        var id: String { cwd }
        let cwd: String
        var sessions: [SessionInfo]
        var name: String {
            cwd == Paths.home ? "Home (~)" : URL(fileURLWithPath: cwd).lastPathComponent
        }
    }

    /// Claude Code conversations grouped by the folder they ran in. Blocked and missing folders are left out.
    static func conversations() -> [Group] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(atPath: claudeProjects) else { return [] }
        var groups: [String: [SessionInfo]] = [:]
        for d in dirs {
            let dir = claudeProjects + "/" + d
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".jsonl") && !f.hasPrefix("agent-") {
                let path = dir + "/" + f
                guard let attrs = try? fm.attributesOfItem(atPath: path),
                      let date = attrs[.modificationDate] as? Date,
                      let (cwd, title) = header(path),
                      fm.fileExists(atPath: cwd), !Paths.isBlocked(cwd) else { continue }
                let size = (attrs[.size] as? Int) ?? 0
                groups[cwd, default: []].append(SessionInfo(id: String(f.dropLast(6)), title: title, date: date,
                                                            file: path, size: size, cwd: cwd))
            }
        }
        return groups.map { Group(cwd: $0.key, sessions: $0.value.sorted { $0.date > $1.date }) }
            .sorted { ($0.sessions.first?.date ?? .distantPast) > ($1.sessions.first?.date ?? .distantPast) }
    }

    private static func header(_ path: String) -> (String, String)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 128 * 1024)
        var cwd: String?
        for line in data.split(separator: 0x0A) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if cwd == nil, let c = o["cwd"] as? String { cwd = c }
            if cwd != nil { break }
        }
        guard let cwd, let title = SessionIndex.firstPrompt(path) else { return nil }
        return (cwd, title)
    }

    /// Block types the DeepSeek endpoint rejects; replaced by a short text note.
    static let unsupportedBlocks: Set<String> = [
        "tool_reference", "tool_addition", "tool_definition", "redacted_thinking", "search_result",
        "code_execution_tool_result", "mcp_tool_use", "mcp_tool_result", "container_upload",
    ]

    /// Copy a Claude Code conversation so Backroom can resume it in the same folder.
    /// Keeps only the conversation (user, assistant, system, summary lines): attachments
    /// (old tool lists, rule snapshots), account ids and request logs are dropped, and the
    /// parent links are re-joined. The original file is never changed.
    static func copyForResume(_ s: SessionInfo) -> Bool {
        guard let cwd = s.cwd, let data = FileManager.default.contents(atPath: s.file) else { return false }
        let keep: Set<String> = ["user", "assistant", "system", "summary"]
        var remap: [String: Any] = [:]       // dropped uuid -> its parentUuid (String or NSNull)
        func root(_ u: String) -> Any {
            var cur: Any = u
            var hops = 0
            while let k = cur as? String, let next = remap[k], hops < 10_000 { cur = next; hops += 1 }
            return cur
        }
        func clean(_ blocks: [Any]) -> [Any] {
            blocks.map { b in
                guard var d = b as? [String: Any] else { return b }
                if let t = d["type"] as? String, unsupportedBlocks.contains(t) {
                    return ["type": "text", "text": "[\(t) omitted]"]
                }
                if let inner = d["content"] as? [Any] { d["content"] = clean(inner) }
                return d
            }
        }
        var out = Data()
        for line in data.split(separator: 0x0A) {
            guard var o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if !keep.contains(o["type"] as? String ?? "") {
                if let u = o["uuid"] as? String { remap[u] = o["parentUuid"] ?? NSNull() }
                continue
            }
            if let p = o["parentUuid"] as? String { o["parentUuid"] = root(p) }
            if var msg = o["message"] as? [String: Any], let content = msg["content"] as? [Any] {
                msg["content"] = clean(content)
                o["message"] = msg
            }
            if let json = try? JSONSerialization.data(withJSONObject: o) {
                out.append(json)
                out.append(0x0A)
            }
        }
        let dir = SessionIndex.folder(for: cwd)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let dst = dir + "/" + s.id + ".jsonl"
        if FileManager.default.fileExists(atPath: dst) { return true }   // already continued once
        return FileManager.default.createFile(atPath: dst, contents: out)
    }
}
