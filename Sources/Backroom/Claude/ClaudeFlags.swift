import Foundation

/// Which newer options the installed Claude Code knows. An unknown option stops it from starting,
/// so it is asked once per launch; until the answer is in, the option is left out.
enum ClaudeFlags {
    private static let lock = NSLock()
    private static var snapshot = false
    private static var agentsFlag = false
    private static var replay = false
    private static var effortFlag = false
    private static var noSaving = false
    private static var asked = false

    static var promptSnapshot: Bool { lock.lock(); defer { lock.unlock() }; return snapshot }
    static var agents: Bool { lock.lock(); defer { lock.unlock() }; return agentsFlag }
    /// The thinking depth is an option, which sub-agents can differ from.
    static var effort: Bool { lock.lock(); defer { lock.unlock() }; return effortFlag }
    /// Claude Code says when it has read a message, so one can be sent while it works.
    static var replayMessages: Bool { lock.lock(); defer { lock.unlock() }; return replay }

    /// It can run without saving the conversation, which incognito needs.
    static var noPersistence: Bool { lock.lock(); defer { lock.unlock() }; return noSaving }
    static var known: Bool { lock.lock(); defer { lock.unlock() }; return asked }

    /// Reads `claude --help`. Blocks; call it off the main thread.
    static func probe(_ claude: String, path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = ["--help"]
        p.environment = ProcessInfo.processInfo.environment.merging(["PATH": path]) { $1 }
        let out = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        lock.lock()
        snapshot = text.contains("--system-prompt-snapshot")
        replay = text.contains("--replay-user-messages")
        effortFlag = text.contains("--effort ")
        agentsFlag = text.contains("--agents ")
        noSaving = text.contains("--no-session-persistence")
        asked = !text.isEmpty
        lock.unlock()
    }
}
