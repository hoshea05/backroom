import Foundation

extension SelfTest {
    /// Tasks end to end in throwaway repositories, with a fake `claude` that writes into the folder
    /// it was started in: two tasks change one file at the same time, one is closed with unsaved
    /// work and reopened, and the project folder must stay exactly as it was.
    static func runTasksTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func finish() -> Never {
            print("TASKS:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj"
        @discardableResult func git(_ args: String..., at: String? = nil) -> String {
            let r = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, in: at ?? main, path: path)
            if !r.ok { print("git", args.joined(separator: " "), "->", r.message) }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "(missing)" }
        func write(_ text: String, _ p: String) { try? text.write(toFile: p, atomically: true, encoding: .utf8) }

        // Commands that reach past a task's own worktree.
        for c in ["git stash", "git stash pop", "cd x && git -C /a/b stash", "git worktree add ../x", "git config user.name x",
                  "git branch -D other", "git branch --delete other", "git -c a.b=c branch -f main HEAD", "git gc"] {
            check("asks: \(c)", GitWorktree.sharedRepoRisk(c) != nil)
        }
        for c in ["git status", "git stash list", "git worktree list", "git config --get user.name", "git branch",
                  "git branch --show-current", "git commit -am 'stash the config'", "git add -A && git diff", "npm run config"] {
            check("no question: \(c)", GitWorktree.sharedRepoRisk(c) == nil, GitWorktree.sharedRepoRisk(c) ?? "")
        }

        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        check("a plain folder is refused", (try? GitWorktree.inspect(main, path: path)) == nil)
        git("init", "-q", "-b", "trunk")
        check("a repository without commits is refused", (try? GitWorktree.inspect(main, path: path)) == nil)
        write("one\n", main + "/a.txt")
        write(".env\nbuild/\n", main + "/.gitignore")
        git("add", "-A"); git("commit", "-q", "-m", "first")
        write("KEY=1", main + "/.env")
        write("private", main + "/CLAUDE.local.md")   // not ignored: must not be copied
        write("owner's edit\n", main + "/a.txt")
        guard let repo = try? GitWorktree.inspect(main, path: path) else { check("inspect", false); finish() }
        check("repository", repo.current == "trunk" && repo.branches == ["trunk"] && repo.subdir.isEmpty && repo.changed == 2, "\(repo)")
        let before = git("status", "--porcelain") + git("rev-parse", "HEAD")

        // More git at once than the Mac has cores, as when several tasks change together.
        let many = DispatchGroup()
        for _ in 0..<ProcessInfo.processInfo.activeProcessorCount * 4 {
            many.enter()
            Task.detached {
                for _ in 0..<5 { _ = GitWorktree.run(["status", "--porcelain"], in: main, path: path) }
                many.leave()
            }
        }
        check("many git commands at once end", many.wait(timeout: .now() + 60) == .success)

        // Answers --help, says what it was started with, writes one file and ends the turn.
        let script = root + "/fake-claude-task.sh"
        write(#"""
        #!/bin/sh
        if [ "$1" = "--help" ]; then echo "  --system-prompt-snapshot <on|off>"; echo "  --replay-user-messages  x"; exit 0; fi
        printf '%s\n' "$@" > ../args-$(basename "$PWD").txt
        echo '{"type":"system","subtype":"init","session_id":"SESSION-'$(basename "$PWD")'","slash_commands":[]}'
        n=0; redir=0
        while read line; do
          n=$((n+1))
          case "$line" in
          *"/compact"*)
            echo '{"type":"assistant","message":{"id":"m'"$n"'-c","content":[{"type":"text","text":"compacted answer"}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            continue;;
          *clean-turn*)
            echo '{"type":"assistant","message":{"id":"m'"$n"'-ok","content":[{"type":"text","text":"Finished: cleaned the code."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            continue;;
          *failed-turn*)
            echo '{"type":"assistant","message":{"id":"m'"$n"'-fail","content":[{"type":"text","text":"half done then failed"}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"error_during_execution","is_error":true,"modelUsage":{}}'
            continue;;
          *hold-turn*) continue;;
          *redirect-me*) redir=1; continue;;
          *quiet-fail*)
            echo '{"type":"result","subtype":"error_during_execution","is_error":true,"modelUsage":{}}'
            continue;;
          *silent-turn*)
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            continue;;
          *narration-plan*)
            printf '%s\n' '{"type":"assistant","message":{"id":"m'"$n"'-n","content":[{"type":"text","text":"Looking at the code first."}],"usage":{"input_tokens":1}}}'
            printf '%s\n' '{"type":"assistant","message":{"id":"m'"$n"'-p","content":[{"type":"text","text":"```backroom-plan\n{\"parts\":[{\"title\":\"Only\",\"files\":[\"a.txt\"]}]}\n```"}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            continue;;
          *wrap-turn*)
            sleep 0.5
            printf '%s\n' '{"type":"assistant","message":{"id":"m'"$n"'-w","content":[{"type":"text","text":"Wrapped up early."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            continue;;
          *background-turn*)
            printf '%s\n' '{"type":"assistant","message":{"id":"m'"$n"'-b1","content":[{"type":"text","text":"Done on the request."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            sleep 0.3
            echo '{"type":"system","subtype":"init","session_id":"SESSION-'$(basename "$PWD")'","slash_commands":[]}'
            printf '%s\n' '{"type":"assistant","message":{"id":"m'"$n"'-b2","content":[{"type":"text","text":"Background job finished."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            continue;;
          *interrupt*)
            echo '{"type":"assistant","message":{"id":"m'"$n"'-cut","content":[{"type":"text","text":"cut off"}],"usage":{"input_tokens":1}}}'
            if [ "$redir" = 1 ]; then redir=0
              echo '{"type":"result","subtype":"error_during_execution","is_error":false,"modelUsage":{}}'
            else
              echo '{"type":"result","subtype":"error_during_execution","is_error":true,"modelUsage":{}}'
            fi
            continue;;
          esac
          echo "from $(basename "$PWD")" > a.txt
          echo new > new.txt
          case "$line" in *slow*) sleep 30;; esac
          echo '{"type":"assistant","message":{"id":"m'"$n"'","content":[{"type":"text","text":"done"}],"usage":{"input_tokens":1}}}'
          echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
        done
        """#, script)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        ClaudeFlags.probe(script, path: path)
        check("reads the options of Claude Code", ClaudeFlags.promptSnapshot)

        let store = AppStore()
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        store.providers = [provider]
        var project = Project(name: "Proj ü", path: main)
        project.setupCommand = "echo ready > build.log; mkdir -p build"
        store.projects = [project]
        func wait(_ what: String, _ seconds: Double = 15, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < seconds { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        func create(_ request: String) -> UUID? {
            let error = store.createTask(in: project, repo: repo, request: request, base: "trunk", effort: .natural, taken: [])
            check("create \(request)", error == nil, error ?? "")
            return store.allTasks.last?.id
        }
        Task { @MainActor in
            guard let one = create("first"), let two = create("second") else { finish() }
            await wait("both tasks finish a turn") {
                [one, two].allSatisfy { store.task($0)?.conversations.count == 1 && store.task($0)?.wasRunning == false
                    && store.task($0)?.phase == .active }
            }
            guard let a = store.task(one), let b = store.task(two) else { finish() }
            check("both were set up", a.setupError == nil && b.setupError == nil, "\(a.setupError ?? "") \(b.setupError ?? "")")
            let nameA = (a.worktree as NSString).lastPathComponent, nameB = (b.worktree as NSString).lastPathComponent
            check("each task has its own file", read(a.worktree + "/a.txt") == "from \(nameA)\n" && read(b.worktree + "/a.txt") == "from \(nameB)\n")
            check("project folder untouched", git("status", "--porcelain") + git("rev-parse", "HEAD") == before
                  && read(main + "/a.txt") == "owner's edit\n")
            check("ignored local file copied", read(a.worktree + "/.env") == "KEY=1")
            check("file git would commit not copied", !fm.fileExists(atPath: a.worktree + "/CLAUDE.local.md"))
            check("setup command ran", read(a.worktree + "/build.log") == "ready\n")
            let args = read((a.worktree as NSString).deletingLastPathComponent + "/args-\(nameA).txt")
            check("agent knows its worktree", args.contains("TASK WORKTREE") && args.contains(a.branch) && args.contains("THIS TASK IN PARTS"))
            check("every agent is asked to end with a short summary", args.contains("short summary") && args.contains("Progress"))
            check("prompt follows Effort", args.contains("--system-prompt-snapshot\noff"))
            check("unread only when not open", store.task(one)?.unread == true && store.task(two)?.unread == false)

            // Restart: the record is on disk and knows a turn that never ended.
            store.taskSession(one)?.send("slow", effort: .steps, provider: provider)
            await wait("working") { store.task(one).map { store.taskState($0) } == .working }
            check("saved tasks survive", TaskStore.load().count == 2)
            check("a cut-off turn is interrupted", TaskStore.load().first { $0.id == one }.map { TaskState.of($0, working: false, waiting: false) } == .interrupted)

            await store.discardTask(one)
            check("discarded", store.task(one)?.phase == .discarded && !fm.fileExists(atPath: a.worktree), store.notice ?? "")
            check("its branch stays", GitWorktree.branchExists(a.branch, in: repo.top, path: path))
            check("unsaved work is on the branch", git("show", a.branch + ":new.txt") == "new")
            check("ignored files are not", git("ls-tree", "--name-only", a.branch).contains(".env") == false)
            await store.reopenTask(one)
            check("reopened with its work", store.task(one)?.phase == .active && read(a.worktree + "/new.txt") == "new\n", store.notice ?? "")
            check("same conversation", store.taskSession(one)?.sessionID == "SESSION-\(nameA)")

            // The folder is deleted behind Backroom's back: nothing may run somewhere else.
            await store.taskSession(two)?.stopAndWait()
            try? fm.removeItem(atPath: b.worktree)
            check("refuses without the worktree", store.taskSession(two)?.send("x", effort: .steps, provider: provider) == false)
            await store.reopenTask(two)
            check("made again from its branch", GitWorktree.isWorktree(b.worktree), store.notice ?? "")

            // Work on a detached HEAD (a stopped rebase) must end up on a branch too.
            git("checkout", "-q", "--detach", at: b.worktree)
            write("detached", b.worktree + "/d.txt")
            await store.discardTask(two)
            check("detached work is saved", store.task(two).map { git("show", $0.branch + ":d.txt") } == "detached", store.notice ?? "")

            // A failing setup command, then on without it.
            store.projects[0].setupCommand = "echo broken; exit 3"
            guard let three = create("third") else { finish() }
            await wait("setup failure is reported") { store.task(three)?.setupError?.contains("exit 3") == true }
            check("setup output is shown", store.taskSetupLog[three]?.contains("broken") == true)
            store.setUpTask(three, skipCommand: true)
            await wait("starts without the command") { store.task(three)?.conversations.count == 1 && store.task(three)?.wasRunning == false }

            // Progress: only a clean turn records its own last answer; the others never overwrite it.
            func entry(_ id: UUID) -> ProgressEntry? { ProgressStore.load(project.id).entries.first { $0.taskID == id } }
            guard let threeSession = store.taskSession(three), let first = entry(three) else {
                check("progress entry is recorded", false); finish()
            }
            check("a clean turn records what the agent did", first.what == "done" && first.title == store.task(three)?.title
                  && first.role == WorkTask.Role.coder.rawValue, "\(first)")
            check("progress is stored in the project's own folder",
                  ProgressStore.file(project.id) == dir + "/projects/" + project.id.uuidString.lowercased() + "/progress.json"
                  && fm.fileExists(atPath: ProgressStore.file(project.id)))
            threeSession.send("clean-turn", effort: .steps, provider: provider)
            await wait("the next clean turn ends") { !threeSession.busy && store.task(three)?.wasRunning == false
                && threeSession.items.last.map { if case .assistant(_, let t) = $0 { return t.contains("Finished: cleaned") }; return false } == true }
            let clean = entry(three)
            check("a clean turn replaces it with only that turn's reply", clean?.what == "Finished: cleaned the code.", "\(String(describing: clean))")
            threeSession.send("failed-turn", effort: .steps, provider: provider)
            await wait("the failed turn ends") { !threeSession.busy && store.task(three)?.wasRunning == false }
            check("an errored turn leaves progress as it was", entry(three) == clean, "\(String(describing: entry(three)))")
            threeSession.send("hold-turn", effort: .steps, provider: provider)
            await wait("the held turn is working") { threeSession.busy }
            threeSession.interrupt()
            await wait("the stopped turn ends") { !threeSession.busy && store.task(three)?.wasRunning == false }
            check("a stopped turn leaves progress as it was", entry(three) == clean, "\(String(describing: entry(three)))")
            threeSession.send("quiet-fail", effort: .steps, provider: provider)
            await wait("an error without a reply ends") { !threeSession.busy && store.task(three)?.wasRunning == false }
            check("an error without a reply does not re-record an earlier answer", entry(three) == clean, "\(String(describing: entry(three)))")
            threeSession.send("silent-turn", effort: .steps, provider: provider)
            await wait("a clean turn without a reply ends") { !threeSession.busy && store.task(three)?.wasRunning == false }
            check("a clean turn without a reply does not reuse an earlier answer", entry(three) == clean, "\(String(describing: entry(three)))")
            threeSession.send("narration-plan", effort: .steps, provider: provider)
            await wait("a plan-only turn ends") { !threeSession.busy && store.task(three)?.wasRunning == false
                && threeSession.items.contains { if case .assistant(_, let t) = $0 { return t.contains("backroom-plan") }; return false } }
            check("a plan-only final reply does not reuse earlier narration", entry(three) == clean, "\(String(describing: entry(three)))")
            threeSession.send("/compact", effort: .steps, provider: provider)
            await wait("the compacting turn ends") { !threeSession.busy && store.task(three)?.wasRunning == false
                && threeSession.items.last.map { if case .assistant(_, let t) = $0 { return t.contains("compacted answer") }; return false } == true }
            check("a compacting turn leaves progress as it was", entry(three) == clean, "\(String(describing: entry(three)))")
            threeSession.send("wrap-turn", effort: .steps, provider: provider)
            threeSession.wrapUpAt = Date()
            await wait("the wrap-up turn ends") { !threeSession.busy && threeSession.turnOutcome == .wrappedUp }
            check("a wrap-up turn leaves progress as it was", threeSession.turnOutcome == .wrappedUp && entry(three) == clean,
                  "\(String(describing: entry(three)))")
            threeSession.send("background-turn", effort: .steps, provider: provider)
            await wait("the background turn ends") { !threeSession.busy && store.task(three)?.wasRunning == false
                && threeSession.items.contains { if case .assistant(_, let t) = $0 { return t.contains("Background job finished.") }; return false } }
            let latest = entry(three)
            check("the owner turn records its reply", latest?.what == "Done on the request.", "\(String(describing: latest))")
            check("a turn Claude Code started itself does not replace it", latest?.what != "Background job finished."
                  && latest?.what == "Done on the request.", "\(String(describing: latest))")
            threeSession.send("hold-turn", effort: .steps, provider: provider)
            await wait("the redirected turn holds") { threeSession.busy }
            threeSession.send("redirect-me", effort: .steps, provider: provider)
            threeSession.sendQueuedNow()
            await wait("the redirected turn ends") { !threeSession.busy && store.task(three)?.wasRunning == false
                && threeSession.queue.contains { $0.text == "redirect-me" } }
            check("a redirected turn leaves progress as it was", entry(three) == latest, "\(String(describing: entry(three)))")
            store.renameTask(three, to: "Renamed task")
            check("renaming the task updates its progress entry title", entry(three)?.title == "Renamed task"
                  && entry(three)?.what == "Done on the request.", "\(String(describing: entry(three)))")
            await store.discardTask(three)
            check("the recorded summary stays with a closed task", entry(three)?.what == "Done on the request."
                  && entry(three)?.title == "Renamed task")
            store.forgetTask(three)
            check("forgetting the task keeps its progress entry with the new title", entry(three)?.title == "Renamed task"
                  && entry(three)?.what == "Done on the request.", "\(String(describing: entry(three)))")

            // Closing while the setup command still runs stops it.
            store.projects[0].setupCommand = "sleep 60; echo late > late.txt"
            guard let four = create("fourth"), let d = store.task(four) else { finish() }
            await wait("setup runs") { GitWorktree.isWorktree(d.worktree) }
            let start = Date()
            await store.discardTask(four)
            check("discard stops the setup", store.task(four)?.phase == .discarded && Date().timeIntervalSince(start) < 20, store.notice ?? "")

            store.removeProject(project.id)
            check("a project with open tasks stays", store.projects.count == 1 && store.notice != nil)
            check("project folder untouched at the end", git("status", "--porcelain") + git("rev-parse", "HEAD") == before)
            for t in store.allTasks { await store.taskSession(t.id)?.stopAndWait() }

            // A file this version cannot read is kept, not overwritten.
            write("[{\"broken\":1}]", TaskStore.file)
            check("unreadable list is set aside", TaskStore.load().isEmpty
                  && ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).contains { $0.hasPrefix("backroom-tasks.json.unreadable") })
            finish()
        }
    }
}
