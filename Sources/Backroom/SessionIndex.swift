import Foundation

/// Past conversations, read from Claude Code's own transcript files
/// (~/.claude-ds/projects/<slug>/<session id>.jsonl). Titles can be renamed in the app.
struct SessionInfo: Identifiable, Hashable {
    let id: String          // Claude Code session id
    var title: String
    let date: Date
    let file: String
    var size: Int = 0
    var cwd: String? = nil
    /// true = a Claude Code conversation (read-only until continued).
    var fromClaude = false
}

enum SessionIndex {
    static var namesFile: String { Paths.configDir + "/backroom-session-names.json" }

    /// Claude Code's folder name for a project path: every non-alphanumeric char becomes '-'.
    static func slug(_ path: String) -> String {
        String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    static func folder(for projectPath: String) -> String {
        Paths.configDir + "/projects/" + slug(projectPath)
    }

    static func names() -> [String: String] {
        guard let data = FileManager.default.contents(atPath: namesFile),
              let d = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return d
    }

    static func rename(_ id: String, to title: String) {
        var d = names()
        d[id] = title.trimmingCharacters(in: .whitespaces).isEmpty ? nil : title
        if let data = try? JSONEncoder().encode(d) { FileManager.default.createFile(atPath: namesFile, contents: data) }
    }

    static func list(projectPath: String) -> [SessionInfo] {
        let dir = folder(for: projectPath)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        let custom = names()
        var out: [SessionInfo] = []
        for f in files where f.hasSuffix(".jsonl") {
            let path = dir + "/" + f
            let id = String(f.dropLast(6))
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let date = attrs[.modificationDate] as? Date else { continue }
            guard let title = custom[id] ?? firstPrompt(path) else { continue }  // skip empty sessions
            out.append(SessionInfo(id: id, title: title, date: date, file: path))
        }
        return out.sorted { $0.date > $1.date }
    }

    /// First real user message, used as the default title.
    static func firstPrompt(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 256 * 1024)
        for line in data.split(separator: 0x0A) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  o["type"] as? String == "user", (o["isSidechain"] as? Bool) != true,
                  (o["isMeta"] as? Bool) != true,
                  let msg = o["message"] as? [String: Any] else { continue }
            var text = ""
            if let s = msg["content"] as? String { text = s }
            else if let arr = msg["content"] as? [[String: Any]] {
                text = arr.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .filter { !$0.hasPrefix("<backroom-hint>") }.joined(separator: " ")
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.hasPrefix("<") { continue }
            let line = text.replacingOccurrences(of: "\n", with: " ")
            return line.count > 24 ? String(line.prefix(24)) + "…" : line
        }
        return nil
    }

    /// The latest messages (newest last), used to hand a long conversation to a fresh session.
    static func tail(_ path: String, limit: Int = 14000) -> String {
        var parts: [String] = []
        var size = 0
        for o in history(path).reversed() {
            guard let msg = o["message"] as? [String: Any] else { continue }
            var text = ""
            if let s = msg["content"] as? String { text = s }
            else if let arr = msg["content"] as? [[String: Any]] {
                text = arr.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .filter { !$0.hasPrefix("<") }.joined(separator: " ")
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.hasPrefix("<") { continue }
            let line = (o["type"] as? String == "user" ? "User: " : "Assistant: ") + String(text.prefix(1500))
            parts.append(line)
            size += line.count
            if size > limit { break }
        }
        return parts.reversed().joined(separator: "\n")
    }

    /// A short excerpt (first user messages and replies) used to summarize a title.
    static func excerpt(_ path: String, limit: Int = 2500) -> String {
        var out = ""
        for o in history(path) {
            guard let msg = o["message"] as? [String: Any] else { continue }
            var text = ""
            if let s = msg["content"] as? String { text = s }
            else if let arr = msg["content"] as? [[String: Any]] {
                text = arr.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .filter { !$0.hasPrefix("<") }.joined(separator: " ")
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.hasPrefix("<") { continue }
            out += (o["type"] as? String == "user" ? "User: " : "Assistant: ") + String(text.prefix(600)) + "\n"
            if out.count > limit { break }
        }
        return String(out.prefix(limit))
    }

    /// Transcript events for showing an old conversation (pure; safe off the main thread).
    static func history(_ path: String) -> [[String: Any]] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        return data.split(separator: 0x0A).compactMap { line in
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  (o["isSidechain"] as? Bool) != true, (o["isMeta"] as? Bool) != true else { return nil }
            let t = o["type"] as? String
            return (t == "user" || t == "assistant") ? o : nil
        }
    }

    static func trash(_ s: SessionInfo) {
        try? FileManager.default.trashItem(at: URL(fileURLWithPath: s.file), resultingItemURL: nil)
        rename(s.id, to: "")
    }
}
