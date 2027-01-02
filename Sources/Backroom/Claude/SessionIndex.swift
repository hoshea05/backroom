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

/// Not every "user" message was written by the owner: Claude Code and Backroom put notices of their
/// own there. They start with a known tag; anything else in angle brackets is the owner's.
enum OwnerText {
    private static let marks = ["<backroom-", "<task-notification", "<command-", "<local-command", "<system-reminder", "<bash-",
                                "<user-prompt-submit-hook", "<ide_", "<user-memory", "[Request interrupted by user",
                                // What Backroom tells an agent between two stretches (see TaskPlan).
                                "Checkpoint from Backroom, not from the owner.", "You also changed files that are not in the plan for this part:",
                                "这是 Backroom 的检查点，不是用户说的。", "你还改了这一部分计划之外的文件："]
    static func isInternal(_ text: String) -> Bool {
        marks.contains { text.hasPrefix($0) } || (text.hasPrefix("The check failed: ") && text.hasSuffix("say so and change nothing."))
            || (text.hasPrefix("检查没有通过：") && text.hasSuffix("就说明这一点，什么都不要改。"))
    }
}

enum SessionIndex {
    static var namesFile: String { Paths.configDir + "/backroom-session-names.json" }
    /// Per-conversation Effort level (session id -> quick/standard/thorough).
    static var effortsFile: String { Paths.configDir + "/backroom-session-efforts.json" }
    /// First-prompt titles by transcript path, kept until the file's mtime or size changes.
    private static var titleCache: [String: (mtime: Date, size: Int, title: String?)] = [:]
    private static let cacheLock = NSLock()

    /// Claude Code's folder name for a project path: everything but a-z, A-Z and 0-9 becomes '-', Chinese too.
    static func slug(_ path: String) -> String {
        String(decoding: path.utf16.map { c -> UInt8 in
            switch c {
            case 48...57, 65...90, 97...122: return UInt8(c)
            default: return 45
            }
        }, as: UTF8.self)
    }

    static func folder(for projectPath: String) -> String {
        Paths.configDir + "/projects/" + slug(projectPath)
    }

    /// The transcript of a conversation that ran in `workdir`. Claude Code names its folders itself,
    /// so when the expected one does not have it, the others are searched.
    static func transcript(_ id: String, workdir: String) -> String? {
        let fm = FileManager.default
        let expected = folder(for: workdir) + "/" + id + ".jsonl"
        if fm.fileExists(atPath: expected) { return expected }
        let root = Paths.configDir + "/projects"
        return (try? fm.contentsOfDirectory(atPath: root))?.lazy
            .map { root + "/" + $0 + "/" + id + ".jsonl" }
            .first { fm.fileExists(atPath: $0) }
    }

    static func names() -> [String: String] {
        guard let data = FileManager.default.contents(atPath: namesFile),
              let d = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return d
    }

    static func rename(_ id: String, to title: String) {
        var d = names()
        d[id] = title.trimmingCharacters(in: .whitespaces).isEmpty ? nil : title
        if let data = try? JSONEncoder().encode(d) { SafeFile.write(data, to: namesFile) }
    }

    static func efforts() -> [String: String] {
        guard let data = FileManager.default.contents(atPath: effortsFile),
              let d = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return d
    }

    /// Thinking depth the owner picked for a conversation; without an entry it is automatic.
    private static var thinkingFile: String { Paths.configDir + "/backroom-session-thinking.json" }
    static func thinking(_ id: String) -> Thinking? {
        FileManager.default.contents(atPath: thinkingFile)
            .flatMap { try? JSONDecoder().decode([String: Thinking].self, from: $0) }?[id]
    }
    static func setThinking(_ t: Thinking?, for id: String) {
        var d = FileManager.default.contents(atPath: thinkingFile)
            .flatMap { try? JSONDecoder().decode([String: Thinking].self, from: $0) } ?? [:]
        guard d[id] != t else { return }
        d[id] = t
        if let data = try? JSONEncoder().encode(d) { SafeFile.write(data, to: thinkingFile) }
    }

    /// Model choice the owner picked for a conversation; without an entry it is automatic.
    private static var modelFile: String { Paths.configDir + "/backroom-session-model.json" }
    static func modelChoice(_ id: String) -> ModelChoice? {
        FileManager.default.contents(atPath: modelFile)
            .flatMap { try? JSONDecoder().decode([String: ModelChoice].self, from: $0) }?[id]
    }
    static func setModelChoice(_ choice: ModelChoice?, for id: String) {
        guard !id.isEmpty else { return }
        var d = FileManager.default.contents(atPath: modelFile)
            .flatMap { try? JSONDecoder().decode([String: ModelChoice].self, from: $0) } ?? [:]
        let saved = choice == .auto ? nil : choice
        guard d[id] != saved else { return }
        d[id] = saved
        if let data = try? JSONEncoder().encode(d) { SafeFile.write(data, to: modelFile) }
    }

    /// Remembers the Effort level chosen in one conversation (shared file name with Windows).
    static func setEffort(_ effort: Effort, for id: String) {
        guard !id.isEmpty else { return }
        var d = efforts()
        guard d[id] != effort.rawValue else { return }
        d[id] = effort.rawValue
        if let data = try? JSONEncoder().encode(d) { SafeFile.write(data, to: effortsFile) }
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
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            let title: String?
            if let name = custom[id] {
                title = name
            } else {
                let cached = cacheLock.withLock { titleCache[path] }
                // A file only grows: its first message stays what it is.
                if let cached, cached.title != nil && size >= cached.size || cached.mtime == date && cached.size == size {
                    title = cached.title
                } else {
                    let t = firstPrompt(path)
                    cacheLock.withLock { titleCache[path] = (date, size, t) }
                    title = t
                }
            }
            guard let title else { continue }  // skip empty sessions
            out.append(SessionInfo(id: id, title: title, date: date, file: path))
        }
        return out.sorted { $0.date > $1.date }
    }

    /// Reads a transcript file line by line in chunks and passes each complete line to
    /// `onLine`; stops at the first line where `onLine` returns a non-nil value and returns
    /// it. A line longer than `maxLine` (e.g. a pasted image in the first message) is skipped
    /// as a whole instead of breaking parsing of that line or the ones after it.
    static func scanLines(_ path: String, maxLine: Int = 32 * 1024 * 1024,
                          maxBytes: Int = 64 * 1024 * 1024,
                          _ onLine: (String) -> String?) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let chunkSize = 64 * 1024
        var line = Data()
        var tooLong = false
        var offset = 0
        var eof = false
        while offset < maxBytes {
            let want = min(chunkSize, maxBytes - offset)
            guard let chunk = try? handle.read(upToCount: want), !chunk.isEmpty else { eof = true; break }
            offset += chunk.count
            let bytes = [UInt8](chunk)
            var start = 0
            var i = 0
            while i < bytes.count {
                if bytes[i] == 0x0A {
                    var text: String?
                    if !tooLong {
                        if start < i { line.append(contentsOf: bytes[start..<i]) }
                        text = String(decoding: line, as: UTF8.self)
                    }
                    start = i + 1
                    line.removeAll(keepingCapacity: true)
                    tooLong = false
                    if let text, let r = onLine(text) { return r }
                }
                i += 1
            }
            if start < bytes.count, !tooLong {
                line.append(contentsOf: bytes[start..<bytes.count])
                if line.count > maxLine {
                    line.removeAll(keepingCapacity: false)
                    tooLong = true
                }
            }
        }
        // Only a line that ended with the file (not one cut off by maxBytes) is complete.
        if eof, !line.isEmpty, !tooLong, let r = onLine(String(decoding: line, as: UTF8.self)) {
            return r
        }
        return nil
    }

    /// Title from one transcript line; nil when the line is not a usable first user message.
    private static func title(fromLine line: String) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              o["type"] as? String == "user", (o["isSidechain"] as? Bool) != true,
              (o["isMeta"] as? Bool) != true,
              let msg = o["message"] as? [String: Any] else { return nil }
        var text = ""
        var hasImage = false
        if let s = msg["content"] as? String { text = s }
        else if let arr = msg["content"] as? [[String: Any]] {
            text = arr.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .filter { !OwnerText.isInternal($0) }.joined(separator: " ")
            hasImage = arr.contains { $0["type"] as? String == "image" }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || OwnerText.isInternal(text) { return hasImage ? "Image" : nil }
        let one = text.replacingOccurrences(of: "\n", with: " ")
        return one.count > 24 ? String(one.prefix(24)) + "…" : one
    }

    /// First real user message, used as the default title.
    static func firstPrompt(_ path: String) -> String? {
        scanLines(path, title(fromLine:))
    }

    /// "User: …" / "Assistant: …" for one transcript event; nil when it has no readable text.
    private static func spoken(_ o: [String: Any], max: Int) -> String? {
        guard let msg = o["message"] as? [String: Any] else { return nil }
        var text = ""
        if let s = msg["content"] as? String { text = s }
        else if let arr = msg["content"] as? [[String: Any]] {
            text = arr.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .filter { !OwnerText.isInternal($0) }.joined(separator: " ")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || OwnerText.isInternal(text) { return nil }
        return (o["type"] as? String == "user" ? "User: " : "Assistant: ") + String(text.prefix(max))
    }

    /// The latest messages (newest last), used to hand a long conversation to a fresh session.
    static func tail(_ path: String, limit: Int = 14000) -> String {
        var parts: [String] = []
        var size = 0
        for o in history(path).reversed() {
            guard let line = spoken(o, max: 1500) else { continue }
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
            guard let line = spoken(o, max: 600) else { continue }
            out += line + "\n"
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
            // A message Claude read in the middle of a turn is stored as an attachment.
            if t == "attachment", let a = o["attachment"] as? [String: Any], a["type"] as? String == "queued_command",
               a["commandMode"] as? String == "prompt", let prompt = a["prompt"] {
                return ["type": "user", "message": ["role": "user", "content": prompt] as [String: Any]]
            }
            return (t == "user" || t == "assistant") ? o : nil
        }
    }

    static func trash(_ s: SessionInfo) {
        try? FileManager.default.trashItem(at: URL(fileURLWithPath: s.file), resultingItemURL: nil)
        rename(s.id, to: "")
    }
}
