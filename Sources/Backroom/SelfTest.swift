import Foundation
import AppKit

/// Headless check of the session pipeline (used during development):
/// BACKROOM_SELFTEST_DIR=<empty dir> BACKROOM_SELFTEST_PROMPT="..." Backroom
/// Auto-allows the first permission request, denies the rest, prints items, exits.
@MainActor
enum SelfTest {
    static var timer: Timer?

    static func run(dir: String) {
        let env = ProcessInfo.processInfo.environment
        if let file = env["BACKROOM_SELFTEST_COPY"] {
            let info = ClaudeImport.conversations().flatMap(\.sessions).first { $0.file == file }
            print("COPY:", info.map { ClaudeImport.copyForResume($0) } ?? false)
            exit(0)
        }
        if env["BACKROOM_SELFTEST_CLAUDE"] != nil {
            let groups = ClaudeImport.conversations()
            for g in groups { print("GROUP:", g.name, g.sessions.count, g.cwd) }
            print("TOTAL:", groups.reduce(0) { $0 + $1.sessions.count })
            exit(0)
        }
        if env["BACKROOM_SELFTEST_LIST"] != nil {
            let list = SessionIndex.list(projectPath: dir)
            for s in list { print("SESSION:", s.id.prefix(8), s.date, s.title) }
            if let first = list.first {
                let replayed = ClaudeSession(project: Project(name: "x", path: dir), resume: first)
                print("REPLAY items:", replayed.items.count)
                for item in replayed.items.prefix(6) { print("  ", item.id.prefix(10), String(describing: item).prefix(110)) }
            }
            exit(0)
        }
        let prompt = env["BACKROOM_SELFTEST_PROMPT"] ?? "Create hello.txt containing hi, then run `cat hello.txt`."
        let level = SlowLevel(rawValue: env["BACKROOM_SELFTEST_LEVEL"] ?? "off") ?? .off
        let session = ClaudeSession(project: Project(name: "selftest", path: dir))
        var answered = 0
        var started = Date()
        session.send(prompt, level: level, thinking: .low, provider: ProviderStore.load().first ?? .deepSeek)
        started = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                if let req = session.pending.first {
                    print("PERMISSION:", req.toolName, "|", req.detail.prefix(120).replacingOccurrences(of: "\n", with: " "))
                    session.answer(req, allow: answered < (Int(env["BACKROOM_SELFTEST_ALLOW"] ?? "2") ?? 2))
                    answered += 1
                }
                let timedOut = Date().timeIntervalSince(started) > 900
                if (!session.busy && Date().timeIntervalSince(started) > 3) || timedOut {
                    for item in session.items {
                        switch item {
                        case .user(_, let t): print("USER:", t)
                        case .assistant(_, let t): print("ASSISTANT:", t.prefix(300))
                        case .tool(_, let n, let s, let r, let e):
                            print("TOOL:", n, s, "->", e ? "ERROR" : "ok", (r ?? "nil").prefix(80))
                        case .note(_, let t): print("NOTE:", t)
                        }
                    }
                    print(String(format: "COST: ¥%.4f  session=%@  timedOut=%@", session.costCNY,
                                 session.sessionID ?? "nil", timedOut ? "yes" : "no"))
                    session.stop()
                    exit(0)
                }
            }
        }
    }
}
