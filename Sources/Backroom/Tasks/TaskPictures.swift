import Foundation

/// Pictures on their way between the owner, Triage and a task: the owner's go to the task with the
/// request, and the ones a task makes of its result go to Triage with the report.
enum TaskPictures {
    /// In one message; more make every later step of a conversation dearer.
    static let most = 4

    /// Kept beside the project's setup, because a task may start much later. Returns the paths.
    static func save(_ pictures: [Attachment], task: WorkTask) -> [String] {
        guard !pictures.isEmpty else { return [] }
        let folder = TeamStore.folder(task.projectID) + "/pictures"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        return pictures.prefix(most).compactMap { p in
            guard p.isImage, !p.data.isEmpty else { return nil }
            let file = folder + "/\(task.shortID)-\(UUID().uuidString.prefix(8).lowercased())." + (p.mediaType == "image/jpeg" ? "jpg" : "png")
            return (try? p.data.write(to: URL(fileURLWithPath: file), options: .atomic)) == nil ? nil : file
        }
    }

    static func load(_ paths: [String]) -> [Attachment] {
        paths.prefix(most).compactMap { Attachment.from(url: URL(fileURLWithPath: $0)) }.filter(\.isImage)
    }

    /// Models on this Mac mostly read text only, and a picture would make the whole message fail.
    static func seen(by provider: Provider?) -> Bool {
        guard let host = provider.flatMap({ URL(string: $0.baseURL)?.host?.lowercased() }) else { return false }
        return !(["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".local"))
    }

    static func remove(_ paths: [String]) { paths.forEach { try? FileManager.default.removeItem(atPath: $0) } }

    /// For the end of a request.
    static func mention(_ paths: [String], _ say: Say) -> String {
        paths.isEmpty ? "" : "\n\n" + say("The owner's pictures from the chat, newest message first, come with this; they are also here:",
                                             "用户在对话里发的图片随这条消息一起，最新的在前；文件也在这里：") + "\n"
            + paths.map { "- " + $0 }.joined(separator: "\n")
    }

    static func type(_ data: Data) -> String { data.first == 0xFF ? "image/jpeg" : "image/png" }

    /// The pictures of the result that an agent names in its last message. Only ones made since the
    /// task began, so a path it merely talks about sends nothing. The last ones named count.
    static func named(in text: String, by t: WorkTask) -> [String] {
        guard let pattern = try? NSRegularExpression(pattern: #"[^\s`'"()\[\]<>“”，。：；、（）]+\.(?:png|jpe?g)\b"#, options: .caseInsensitive) else { return [] }
        let whole = text as NSString
        var out: [String] = []
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            var path = whole.substring(with: m.range)
            if path.hasPrefix("file://") { path.removeFirst(7) }
            if !path.hasPrefix("/") { path = t.workdir + "/" + path }
            guard !out.contains(path), !Paths.isBlocked(path),
                  let made = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date, made >= t.createdAt
            else { continue }
            out.append(path)
        }
        return Array(out.suffix(most))
    }
}
