@preconcurrency import Combine
import Foundation

extension SelfTest {
    /// Auto mode's project check, Bypass being turned off, and approval cards
    /// that go away when Claude Code withdraws them or exits.
    static func runSafetyTest(_ dir: String) {
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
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

        // Once more with BACKROOM_BETA=1: what the Beta keeps is its own, and the real app's folders are closed to it.
        let kept = [Paths.configDir, Paths.workDir, Paths.projectsFile, ProviderStore.file, ClaudeImport.claudeDir, AppStore.general.path]
        if Paths.beta {
            check("the Beta keeps its own data", kept.allSatisfy { $0.hasPrefix(Paths.home + "/.backroom-beta/") }, kept.joined(separator: " "))
            check("the Beta stays out of the real data", Paths.isBlocked(Paths.home + "/.claude-ds/projects") && Paths.isBlocked(Paths.home + "/.backroom/worktrees/a")
                  && !kept.contains(where: Paths.isBlocked))
        } else {
            check("the real app's data is where it was", Paths.configDir == Paths.home + "/.claude-ds" && Paths.workDir == Paths.home + "/.backroom"
                  && AppStore.general.path == Paths.home && !Paths.isBlocked(Paths.workDir))
        }

        // What Auto mode reads and changes without a question.
        let blocked = dir + "/Blocked Place"
        try? fm.createDirectory(atPath: blocked + "/in", withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: root + "/secret-link", withDestinationPath: blocked)
        Paths.testBlockedFile = dir + "/blocked-paths.txt"
        try? Data((blocked + "/\n").utf8).write(to: URL(fileURLWithPath: Paths.blockedFile))
        func place(_ tool: String, _ input: [String: Any]) -> String { AutoJudge.readPlace(tool, input, project: root) }
        check("keys are guarded", AutoJudge.guarded(Paths.home + "/.ssh/id_ed25519") != nil && AutoJudge.guarded(Paths.home + "/.SSH/x") != nil
              && AutoJudge.guarded(Paths.home + "/.sshrc") == nil)
        check("blocked folders are guarded", AutoJudge.guarded(blocked + "/in/a.txt") != nil && AutoJudge.guarded(dir + "/blocked place/in") != nil
              && AutoJudge.guarded(root + "/secret-link/a.txt") != nil && AutoJudge.guarded(blocked + "2/a.txt") == nil)
        check("a search above one is too", AutoJudge.guarded(dir, searched: true) != nil && AutoJudge.guarded(dir) == nil
              && AutoJudge.guarded(root, searched: true) == nil)
        check("where a tool looks", place("Read", ["file_path": "/x/a"]) == "/x/a" && place("Grep", ["pattern": "x"]) == root + "/"
              && place("Glob", ["pattern": "**/*.swift"]) == root + "/" && place("Glob", ["pattern": "/x/y/*.txt"]) == "/x/y"
              && place("Glob", ["pattern": "~/.ssh/*"]) == Paths.home + "/.ssh" && place("Glob", ["pattern": "*/../../x"]) == "/",
              place("Glob", ["pattern": "/x/y/*.txt"]))
        check("commands that name them", AutoJudge.guardedMention("cat ~/.ssh/id_rsa") != nil && AutoJudge.guardedMention("ls \"$HOME/.aws\"") != nil
              && AutoJudge.guardedMention("cat \(dir)/Blocked\\ Place/a") != nil && AutoJudge.guardedMention("cat '\(blocked)'") != nil
              && AutoJudge.guardedMention("cat \(dir)/Blocked Places/a") == nil && AutoJudge.guardedMention("ssh-keygen -l; cat ~/.sshrc") == nil)
        check("git's own files", AutoJudge.isGitFile(root + "/.git/hooks/pre-commit") && AutoJudge.isGitFile(root + "/sub/.GIT/config")
              && AutoJudge.isGitFile(root + "/.git") && !AutoJudge.isGitFile(root + "/.gitignore"))
        let unreachable = fakeProvider
        let verdicts = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var allowed: [Bool] = []
        Task.detached {
            func ok(_ tool: String, _ input: [String: Any], given: Set<String> = []) async -> Bool {
                await AutoJudge.judge(tool: tool, input: input, project: root, provider: unreachable, given: given).allow
            }
            allowed = [await ok("Read", ["file_path": root + "/a"]), await ok("Grep", ["pattern": "x"]), await ok("Edit", ["file_path": root + "/a"]),
                       await ok("Read", ["file_path": dir + "/given.txt"], given: [dir + "/given.txt"]),
                       // Not allowed by itself: the model decides, and it does not answer here.
                       await ok("Read", ["file_path": dir + "/outside/a"]), await ok("Read", ["file_path": Paths.home + "/.ssh/id_rsa"]),
                       await ok("Read", ["file_path": root + "/secret-link/a"]), await ok("Edit", ["file_path": root + "/.git/hooks/pre-commit"]),
                       await ok("Bash", ["command": "cat ~/.ssh/id_rsa"])]
            verdicts.signal()
        }
        verdicts.wait()
        check("Auto asks outside the project and for git's own files", allowed == [true, true, true, true, false, false, false, false, false], "\(allowed)")
        Paths.testBlockedFile = nil

        // An approval shows all of it.
        let long = String(repeating: "x\n", count: 5000) + "END"
        func shown(_ tool: String, _ input: [String: Any]) -> String { ClaudeSession.approvalDetail(tool, input) }
        check("long changes are shown in full", shown("Edit", ["file_path": "/a", "old_string": long, "new_string": long + "2"]).hasSuffix("+ END2")
              && shown("Write", ["file_path": "/a", "content": long]).hasSuffix("END")
              && shown("MultiEdit", ["file_path": "/a", "edits": [["old_string": "one", "new_string": "two", "replace_all": true] as [String: Any]]])
                  == "/a\n- one\n+ two\n(everywhere in the file)")
        check("and what else belongs to it", shown("NotebookEdit", ["notebook_path": "/n", "new_source": "s", "cell_id": "c7"]).contains("c7")
              && shown("Bash", ["command": "ls", "run_in_background": true]).contains("run_in_background"))
        check("a cut is said first", ClaudeSession.approvalDetail("Write", ["content": long], limit: 100).hasPrefix("NOT SHOWN IN FULL"))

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
