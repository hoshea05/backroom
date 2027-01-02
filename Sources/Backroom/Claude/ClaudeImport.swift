import Foundation

/// Brings a normal Claude Code setup (~/.claude) into Backroom's config (~/.claude-ds):
/// instructions, subagents, skills, memory, and past conversations. Nothing in ~/.claude is
/// changed; conversations are copied only when you choose to continue one.
enum ClaudeImport {
    static var claudeDir: String { Paths.dataHome + "/.claude" }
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

    static var cacheFile: String { Paths.configDir + "/backroom-claude-index.json" }
    static var overridesFile: String { Paths.configDir + "/backroom-claude-assign.json" }

    /// What the last look found, for transcripts that have not changed since.
    struct Index: Codable {
        /// Counted another way: look again.
        static let current = 2
        var version = Index.current
        /// The blocked folders at that time.
        var blocked: [String]
        var files: [String: Entry]
    }

    /// Per transcript: header and how often each project path / blocked path appears in it.
    struct Entry: Codable {
        var mtime: Double
        var size: Int
        var cwd: String
        var title: String
        var counts: [String: Int]      // project path -> occurrences
        var touchesBlocked: Bool

        /// Still true for a file like this, and counted for all these projects.
        func covers(_ paths: [String], mtime: Double, size: Int) -> Bool {
            self.mtime == mtime && self.size == size && paths.allSatisfy { counts[$0] != nil }
        }
    }

    /// Manual "Move to" choices: transcript file -> project id ("" = hide).
    static func overrides() -> [String: String] {
        guard let data = FileManager.default.contents(atPath: overridesFile),
              let d = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return d
    }

    static func setOverride(file: String, project: UUID?) {
        var d = overrides()
        d[file] = project?.uuidString ?? ""
        if let data = try? JSONEncoder().encode(d) { SafeFile.write(data, to: overridesFile) }
    }

    private nonisolated static func cached(_ blocked: [String]) -> [String: Entry] {
        guard let data = FileManager.default.contents(atPath: cacheFile),
              let index = try? JSONDecoder().decode(Index.self, from: data),
              index.version == Index.current, index.blocked == blocked else { return [:] }
        return index.files
    }

    private nonisolated static func read(_ file: String, mtime: Double, size: Int, paths: [String], blocked: [String]) -> Entry? {
        guard let (cwd, title) = header(file), let raw = FileManager.default.contents(atPath: file) else { return nil }
        let data = actions(raw)
        var counts: [String: Int] = [:]
        for p in paths {
            counts[p] = occurrences(of: p, in: data) + occurrences(of: p.replacingOccurrences(of: Paths.home, with: "~"), in: data)
        }
        let touches = blocked.contains { occurrences(of: $0, in: data, limit: 1) > 0 }
        return Entry(mtime: mtime, size: size, cwd: cwd, title: title, counts: counts, touchesBlocked: touches)
    }

    /// The project a conversation belongs to: the owner's choice, else the folder it ran in, else
    /// the one it worked on most.
    private nonisolated static func owner(_ e: Entry, _ projects: [Project], chosen: String?) -> Project? {
        if let chosen { return projects.first { $0.id.uuidString == chosen } }
        let around = projects.filter { e.cwd == $0.path || e.cwd.hasPrefix($0.path + "/") }
        if let inside = around.max(by: { $0.path.count < $1.path.count }) { return inside }
        let most = projects.max { (e.counts[$0.path] ?? 0) < (e.counts[$1.path] ?? 0) }
        return most.flatMap { (e.counts[$0.path] ?? 0) >= 3 ? $0 : nil }
    }

    /// Claude Code conversations that belong to the given projects. Runs off the main thread.
    /// A conversation belongs to a project when it ran inside the project folder, or (for
    /// conversations started elsewhere, e.g. the home folder) when the project path appears in
    /// it at least 3 times. Anything that mentions a blocked folder is left out entirely.
    nonisolated static func assign(projects: [Project]) -> [UUID: [SessionInfo]] {
        let fm = FileManager.default
        let blocked = Paths.blockedRoots()
        let cache = cached(blocked)
        let manual = overrides()
        let names = SessionIndex.names()
        let paths = projects.map(\.path)
        var result: [UUID: [SessionInfo]] = [:]
        var newCache: [String: Entry] = [:], changed = false

        for d in (try? fm.contentsOfDirectory(atPath: claudeProjects)) ?? [] {
            let dir = claudeProjects + "/" + d
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".jsonl") && !f.hasPrefix("agent-") {
                let file = dir + "/" + f
                guard let attrs = try? fm.attributesOfItem(atPath: file),
                      let date = attrs[.modificationDate] as? Date else { continue }
                let mtime = date.timeIntervalSince1970, size = (attrs[.size] as? Int) ?? 0
                let known = cache[file].flatMap { $0.covers(paths, mtime: mtime, size: size) ? $0 : nil }
                guard let e = known ?? read(file, mtime: mtime, size: size, paths: paths, blocked: blocked) else { continue }
                newCache[file] = e
                if known == nil { changed = true }
                if e.touchesBlocked || Paths.isBlocked(e.cwd) { continue }

                guard let target = owner(e, projects, chosen: manual[file]) else { continue }
                let id = String(f.dropLast(6))
                result[target.id, default: []].append(
                    SessionInfo(id: id, title: names[id] ?? e.title, date: date, file: file,
                                size: size, cwd: e.cwd, fromClaude: true))
            }
        }
        if changed || newCache.count != cache.count, let data = try? JSONEncoder().encode(Index(blocked: blocked, files: newCache)) {
            SafeFile.write(data, to: cacheFile)
        }
        return result
    }

    /// Only what the assistant itself wrote or did (text and tool inputs). Injected context
    /// such as memory, rules and attachments mentions every project, so it is ignored.
    nonisolated static func actions(_ raw: Data) -> Data {
        var out = Data()
        for line in raw.split(separator: 0x0A) {
            // Cheap pre-filter before parsing JSON.
            guard line.count > 20, line.prefix(400).range(of: Data("\"assistant\"".utf8)) != nil,
                  let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  o["type"] as? String == "assistant", (o["isSidechain"] as? Bool) != true,
                  let msg = o["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { continue }
            for b in content {
                switch b["type"] as? String {
                case "text":
                    if let t = b["text"] as? String { out.append(Data(t.utf8)) }
                case "tool_use":
                    if let i = b["input"], let j = try? JSONSerialization.data(withJSONObject: i, options: [.withoutEscapingSlashes]) {
                        out.append(j)
                    }
                default: break
                }
                out.append(0x0A)
            }
        }
        return out
    }

    /// How often a path is in `data`; `/x/foobar` does not count for `/x/foo`.
    nonisolated static func occurrences(of needle: String, in data: Data, limit: Int = .max) -> Int {
        guard let n = needle.data(using: .utf8), !n.isEmpty else { return 0 }
        var count = 0
        var start = data.startIndex
        while count < limit, let r = data.range(of: n, options: [], in: start..<data.endIndex) {
            start = r.upperBound
            if start < data.endIndex, data[start] < 0x80, Character(UnicodeScalar(data[start])).isPartOfName { continue }
            count += 1
        }
        return count
    }

    nonisolated private static func header(_ path: String) -> (String, String)? {
        guard let cwd = SessionIndex.scanLines(path, { line in
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            return o["cwd"] as? String
        }) else { return nil }
        guard let title = SessionIndex.firstPrompt(path) else { return nil }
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
    static func copyForResume(_ s: SessionInfo, into projectPath: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: s.file) else { return false }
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
        let dir = SessionIndex.folder(for: projectPath)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let dst = dir + "/" + s.id + ".jsonl"
        if FileManager.default.fileExists(atPath: dst) { return true }   // already continued once
        return SafeFile.write(out, to: dst)
    }
}

private extension Character {
    var isPartOfName: Bool { isLetter || isNumber || self == "-" || self == "_" }
}
