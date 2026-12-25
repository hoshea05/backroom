@preconcurrency import Combine
import Foundation

extension SelfTest {
    /// Auto mode's project check, Bypass being turned off, and approval cards
    /// that go away when Claude Code withdraws them or exits.
    static func runSafetyTest(_ dir: String) {
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "ok  " : "FAIL", name)
            if !ok { failed.append(name) }
        }
        let fm = FileManager.default
        let root = dir + "/proj"
        try? fm.createDirectory(atPath: root + "/sub", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: dir + "/outside", withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: root + "/link", withDestinationPath: dir + "/outside")
        check("file in the project", AutoJudge.insideProject(root + "/sub/a.txt", project: root))
        check("new folder in the project", AutoJudge.insideProject(root + "/new/deep/a.txt", project: root))
        check(".. inside the project", AutoJudge.insideProject(root + "/sub/../a.txt", project: root))
        check(".. out of the project", !AutoJudge.insideProject(root + "/../outside/a.txt", project: root))
        check("link out of the project", !AutoJudge.insideProject(root + "/link/a.txt", project: root))
        check("folder with the same start", !AutoJudge.insideProject(root + "-other/a.txt", project: root))
        check("home is not a project", !AutoJudge.insideProject(Paths.home + "/a.txt", project: Paths.home))

        let store = AppStore()
        let wasAllowed = store.allowBypass, wasMode = store.mode
        store.allowBypass = true
        store.mode = .bypass
        let first = store.selection.flatMap { store.session(for: $0) }
        store.newTask(in: AppStore.general.id)
        let second = store.selection.flatMap { store.session(for: $0) }
        check("both conversations bypass", first?.mode == .bypass && second?.mode == .bypass && first !== second)
        store.allowBypass = false
        check("bypass off reaches both", first?.mode == .auto && second?.mode == .auto && store.mode == .auto)
        store.allowBypass = wasAllowed
        store.mode = wasMode

        let saved = dir + "/saved/file.json"
        check("saves in one step", SafeFile.write(Data("{}".utf8), to: saved) && fm.contents(atPath: saved) == Data("{}".utf8))

        let script = dir + "/fake-claude-ask.sh"
        let ask = #"'{"type":"control_request","request_id":"ID","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[]}}}'"#
        let body = """
        #!/bin/sh
        read line
        echo \(ask.replacingOccurrences(of: "ID", with: "r1"))
        sleep 1
        echo '{"type":"control_cancel_request","request_id":"r1"}'
        sleep 1
        echo \(ask.replacingOccurrences(of: "ID", with: "r2"))
        sleep 1
        exit 3
        """
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        let session = ClaudeSession(project: Project(name: "ask", path: root))
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        // Every change counts, also when a slow Mac stands still while one card replaces another.
        var seen: [String] = []
        let watch = session.$pending.sink { cards in
            let now = cards.map(\.id).joined(separator: ",")
            if seen.last != now { seen.append(now) }
        }
        check("message accepted", session.send("/compact", effort: .steps, provider: provider))
        let started = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !session.running || Date().timeIntervalSince(started) > 15 else { return }
                timer?.invalidate()
                _ = watch
                // Leave a moment for anything that would still arrive after the exit.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    MainActor.assumeIsolated {
                        print("cards:", seen)
                        check("approval cards come and go", seen == ["", "r1", "", "r2", ""])
                        check("nothing left after the exit", session.pending.isEmpty && !session.busy && !session.compacting)
                        let notes = session.items.contains { if case .note(_, let t) = $0 { return t.contains("exit 3") }; return false }
                        check("the exit is reported", notes)
                        print("SAFETY:", failed.isEmpty ? "PASS" : "FAIL")
                        exit(failed.isEmpty ? 0 : 1)
                    }
                }
            }
        }
    }
}
