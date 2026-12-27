import SwiftUI

// MARK: - Incognito: a session in General that is not kept

/// Files an incognito session needs while it is open: Claude Code's temporary folder and long
/// command outputs. They go when it ends; what a crash leaves goes at the next launch.
final class IncognitoFiles {
    private static let prefix = "backroom-incognito-"
    private static var root: URL { FileManager.default.temporaryDirectory }

    /// Short, because Claude Code puts a socket in it and a socket's path may only be 104 bytes long.
    let folder = root.appendingPathComponent(prefix + UUID().uuidString.prefix(8).lowercased()).path
    private var outputs: Set<String> = []

    func create() {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    /// Claude Code keeps long outputs next to its transcripts and says where. It removes them when it
    /// ends, but not when it is killed.
    func noteOutput(_ result: String) {
        let projects = Paths.configDir + "/projects/"
        guard result.contains("/tool-results/"), let start = result.range(of: projects)?.lowerBound else { return }
        let parts = result[start...].dropFirst(projects.count).prefix { !$0.isNewline }.split(separator: "/")
        // <project>/<id>/tool-results/<file>
        guard parts.count == 4, parts[2] == "tool-results", UUID(uuidString: String(parts[1])) != nil else { return }
        outputs.insert(projects + parts[0] + "/" + parts[1])
    }

    func remove() {
        let fm = FileManager.default
        // A folder with a transcript beside it belongs to a saved conversation.
        for o in outputs where !fm.fileExists(atPath: o + ".jsonl") { try? fm.removeItem(atPath: o) }
        outputs = []
        try? fm.removeItem(atPath: folder)
    }

    /// Pictures opened in another app need a file.
    static func pictureFolder() -> URL {
        let dir = root.appendingPathComponent(prefix + "pictures")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func removePictures() { try? FileManager.default.removeItem(at: root.appendingPathComponent(prefix + "pictures")) }

    /// At launch and when Backroom quits: no incognito session is open.
    static func removeAll() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for n in names where n.hasPrefix(prefix) { try? FileManager.default.removeItem(at: root.appendingPathComponent(n)) }
    }
}

extension AppStore {
    /// Opens a new incognito session, or the one that is still empty. Always in General, on this Mac.
    func newIncognito() {
        let empty = incognito.last { sessions[.incognito(token: $0)]?.items.isEmpty ?? true }
        let token = empty ?? UUID()
        if empty == nil { incognito.append(token) }
        selection = .incognito(token: token)
    }

    func incognitoTitle(_ token: UUID) -> String {
        let n = incognito.firstIndex(of: token) ?? 0
        return n == 0 ? "Incognito" : "Incognito \(n + 1)"
    }

    /// Unlike other conversations nothing is remembered about it: no title, no Effort, no list entry.
    func incognitoSession(_ token: UUID) -> ClaudeSession? {
        let sel = Selection.incognito(token: token)
        if let s = sessions[sel] { return s }
        guard incognito.contains(token) else { return nil }
        let s = ClaudeSession(project: Self.general)
        s.incognito = IncognitoFiles()
        // Nothing about an incognito session is kept, its side chat included.
        s.sideThreadKey = nil
        s.saveSide = nil
        s.effort = effort
        connect(s)
        s.judgeDepth = { [weak self, weak s] text in
            guard let provider = s?.startedProvider ?? self?.activeProvider else { return .low }
            return await DepthJudge.judge(text, provider: provider)
        }
        s.onIdle = { [weak self, weak s] in if let s { self?.checkpoint(s) } }
        s.onTurnEnd = { [weak self, weak s] _ in
            // After the session is done with the turn: a waiting message may start the next one.
            if let s { Task { @MainActor in self?.checkpoint(s) } }
        }
        attach(s, to: sel)
        return s
    }

    /// Ends it for good. The task is done when its process and files are gone.
    @discardableResult
    func endIncognito(_ token: UUID) -> Task<Void, Never> {
        let sel = Selection.incognito(token: token)
        let s = sessions[sel]
        sessions[sel] = nil
        incognito.removeAll { $0 == token }
        if selection == sel { newTask(in: Self.general.id) }
        return Task { @MainActor in
            await s?.endIncognito()
            IncognitoFiles.removePictures()
        }
    }
}
