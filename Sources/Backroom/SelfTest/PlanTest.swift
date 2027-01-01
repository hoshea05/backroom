import Foundation

extension SelfTest {
    /// A task from plan to last part: the check that fails once, a file outside the plan, undo, a
    /// part that gets too long, and hands-off. The fake `claude` answers by what it is told.
    static func runPlanTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func finish() -> Never {
            print("PLAN:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 20 { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "(missing)" }

        // Reading a proposal.
        let text = "I would do this.\n\n```backroom-plan\n{\"parts\":[{\"title\":\"One\",\"files\":[\"src/a.txt\",\"docs/\",\"t/*.md\"],\"effort\":\"high\"},{\"title\":\" \"},{\"title\":\"Two\"}]}\n```"
        let parts = TaskPlan.parse(text) ?? []
        let limit = WorkLimit()
        check("time counts only once a file has changed", limit.used(seconds: 600, lines: 0) < 0.8 && limit.used(seconds: 600, lines: 1) > 1
              && limit.used(seconds: 1800, lines: 0) >= 1 && limit.used(seconds: 0, lines: 400) >= 1)
        check("reads a plan", parts.map(\.title) == ["One", "Two"] && parts[0].effort == .max && parts[1].effort == .high, "\(parts)")
        check("a plan is not shown as data", TaskPlan.visible(text) == "I would do this." && TaskPlan.visible(String(text.dropLast(20))) == "I would do this."
              && TaskPlan.visible("```backroom-plan\n{oops\n```").contains("oops") && TaskPlan.visible("```swift\nx\n```") == "```swift\nx\n```")
        if let p = parts.first {
            check("files of a part", p.covers("/x/src/a.txt") && p.covers("docs/b/c.md") && p.covers("/x/t/n.md")
                  && !p.covers("/x/src/aa.txt") && !p.covers("lib/a.txt"))
        }
        var early = TaskPlan(parts: parts)
        check("nothing is edited before the start", early.objection(to: "/x/src/a.txt") != nil)
        early.begin(0, before: "t")
        check("only the part's files", early.objection(to: "/x/src/a.txt") == nil && early.objection(to: "/x/other") != nil)
        early.propose([.init(title: "New")])
        check("a new plan keeps what was done", early.parts.map(\.title) == ["One", "New"] && early.current == 1 && early.state == .proposed)

        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj"
        try? FileManager.default.createDirectory(atPath: main, withIntermediateDirectories: true)
        for a in [["init", "-q", "-b", "main"], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "first"]] {
            _ = GitWorktree.run(a, in: main, path: path)
        }
        let script = root + "/fake-claude-plan.sh"
        try? #"""
        #!/bin/sh
        if [ "$1" = "--help" ]; then echo "  --effort <level>  --replay-user-messages"; exit 0; fi
        log=../log-$(basename "$PWD").txt
        printf '%s ' "$@" | grep -o -- '--effort [a-z]*' >> $log
        echo "env ${CLAUDE_CODE_EFFORT_LEVEL:-none}" >> $log
        echo '{"type":"system","subtype":"init","session_id":"P-'$(basename "$PWD")'"}'
        # echo would turn \n into a line break here.
        say() { printf '%s\n' "$1"; }
        end() { echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'; }
        while read -r line; do
          case "$line" in
          *apply_flag_settings*) echo "$line" | grep -o '"effortLevel":"[a-z]*"' >> $log;;
          *'"interrupt"'*) echo interrupted >> $log; echo '{"type":"result","subtype":"error_during_execution","is_error":true,"modelUsage":{}}';;
          *backroom-hint*) echo wrap-up >> $log;;
          *"build it"*)
            say '{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"My plan.\n```backroom-plan\n{\"parts\":[{\"title\":\"First\",\"files\":[\"a.txt\"]},{\"title\":\"Second\",\"files\":[\"b.txt\"],\"effort\":\"high\"}]}\n```"}],"usage":{"input_tokens":1}}}'
            end;;
          *"Part 1 of 2"*) echo bad > a.txt; end;;
          *"The check failed"*) echo fix >> $log; echo good > a.txt; end;;
          *"Part 2 of 2"*) echo "$line" | grep -o 'undid' >> $log; echo two > b.txt; echo stray > c.txt; end;;
          *stop_task*) echo "$line" | grep -o '"task_id":"[a-z0-9]*"' >> $log;;
          *"two agents"*)
            for n in 1 2; do
              echo '{"type":"assistant","message":{"id":"g'$n'","content":[{"type":"tool_use","id":"ag'$n'","name":"Agent","input":{"description":"look","prompt":"p"}}],"usage":{"input_tokens":1}}}'
              echo '{"type":"system","subtype":"task_started","task_id":"k'$n'","tool_use_id":"ag'$n'","is_backgrounded":true}'
            done
            end;;
          *"not in the plan"*) echo outside >> $log; end;;
          *"Checkpoint from Backroom"*) echo checkpoint >> $log; end;;
          *"why"*) echo '{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"because"}],"usage":{"input_tokens":1}}}'; end;;
          *"go long"*)
            lines=$(printf 'x\\n%.0s' $(seq 1 900))
            say '{"type":"assistant","message":{"id":"m3","content":[{"type":"tool_use","id":"w1","name":"Write","input":{"file_path":"/x/b.txt","content":"'"$lines"'"}}],"usage":{"input_tokens":1}}}';;
          esac
        done
        """#.write(toFile: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        ClaudeFlags.probe(script, path: path)

        let store = AppStore()
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "", mainModel: "fake", proModel: "", fastModel: "")
        store.providers = [provider]
        let project = Project(name: "Parts", path: main)
        store.projects = [project]
        var team = ProjectTeam()
        team.check = "echo checking; grep good a.txt"
        store.teams[project.id] = team
        guard let repo = try? GitWorktree.inspect(main, path: path) else { check("inspect", false); finish() }
        func create(_ effort: Effort) -> UUID? {
            let error = store.createTask(in: project, repo: repo, request: "build it", base: "main", effort: effort, taken: [])
            check("create", error == nil, error ?? "")
            return store.allTasks.last?.id
        }
        Task { @MainActor in
            guard let id = create(.steps) else { finish() }
            @MainActor func plan() -> TaskPlan? { store.task(id)?.plan }
            @MainActor func idle() -> Bool { store.partJobs[id] == nil && store.taskSession(id)?.isThinking == false }
            await wait("the plan waits for the owner") { plan()?.state == .proposed && idle() }
            guard let t = store.task(id), let s = store.taskSession(id) else { finish() }
            let log = (t.worktree as NSString).deletingLastPathComponent + "/log-" + (t.worktree as NSString).lastPathComponent + ".txt"
            check("nothing was changed yet", read(t.worktree + "/a.txt") == "(missing)")
            check("the thinking depth is an option", read(log).hasPrefix("--effort high\nenv none"), read(log))

            store.startPart(id)
            await wait("a part ends in a review") { plan()?.state == .review && idle() }
            check("the check failed once and was repaired", read(log).contains("fix") && plan()?.result?.check?.ok == true
                  && plan()?.result?.check?.output.contains("checking") == true && plan()?.failures == 0, "\(String(describing: plan()))")
            check("the next part did not start", plan()?.current == 0 && read(t.worktree + "/b.txt") == "(missing)")
            check("a repair gets more thought", read(log).contains("\"effortLevel\":\"max\"\n") && s.thinking == .max, read(log))
            check("one process", read(log).components(separatedBy: "--effort").count == 2, read(log))
            let seen = plan()?.result
            s.send("why", effort: s.effort, provider: provider)
            await wait("a question goes back to the same review") { plan()?.state == .review && idle() && s.turnText.contains("because") }
            check("without a new check", plan()?.result == seen)

            store.startPart(id)
            await wait("the second part ends") { plan()?.current == 1 && plan()?.state == .review && idle() }
            check("a file outside the plan is named", plan()?.result?.outside == ["c.txt"] && plan()?.result?.files == 2, "\(String(describing: plan()?.result))")
            store.undoPart(id)
            await wait("undone") { plan()?.state == .proposed && idle() }
            check("only this part is undone", read(t.worktree + "/b.txt") == "(missing)" && read(t.worktree + "/c.txt") == "(missing)"
                  && read(t.worktree + "/a.txt") == "good\n", store.notice ?? "")
            let old = GitWorktree.run(["show", "HEAD~1:b.txt"], in: t.worktree, path: path)
            check("the undone work is in the history", old.out == "two\n", old.message)
            store.startPart(id)
            await wait("again") { plan()?.state == .review && idle() }
            check("the agent knows it was undone", read(log).contains("undid"))
            check("saved", TaskStore.load().first?.plan == plan())

            s.send("two agents", effort: s.effort, provider: provider)
            await wait("only the sub-agent over the limit is stopped") { idle() && read(log).hasSuffix("\"task_id\":\"k2\"\n") }

            s.limitTick = 0.1
            s.limitGrace = 0.5
            s.send("go long", effort: s.effort, provider: provider)
            await wait("a part that gets too long is stopped") { plan()?.state == .review && idle() && plan()?.result?.stopped?.contains("400 lines") == true }
            check("after it was asked to wrap up", read(log).hasSuffix("wrap-up\ninterrupted\n"), read(log))
            await s.stopAndWait()

            guard let free = create(.natural) else { finish() }
            @MainActor func plan2() -> TaskPlan? { store.task(free)?.plan }
            await wait("by default all parts run without a question") {
                plan2()?.current == 1 && plan2()?.state == .review && store.partJobs[free] == nil && store.taskSession(free)?.isThinking == false
            }
            check("asked once about a file outside the plan", plan2()?.explained == true && plan2()?.result?.stopped == nil)
            if let s = store.taskSession(free) {
                let log = store.task(free).map { ($0.worktree as NSString).deletingLastPathComponent + "/log-" + ($0.worktree as NSString).lastPathComponent + ".txt" } ?? ""
                check("asked about it", read(log).components(separatedBy: "outside").count == 2, read(log))
                store.updateTask(free) { $0.plan = nil }
                s.limitTick = 0.1
                s.limitGrace = 0.5
                s.fixThinking(.max)
                s.send("go long", effort: s.effort, provider: provider)
                await wait("after a long stretch it checks itself and goes on") { read(log).contains("checkpoint") && !s.isThinking }
                check("the owner's depth wins", s.thinking == .max && read(log).contains("\"effortLevel\":\"max\""), read(log))
                store.aloneMinutes = 0
                s.send("go long", effort: s.effort, provider: provider)
                await wait("but not forever") { s.items.contains { if case .note(_, let t) = $0 { return t.contains("waits for you") }; return false } }
                store.aloneMinutes = 30
            }
            await store.discardTask(free)
            check("closes", store.task(free)?.phase == .discarded, store.notice ?? "")
            finish()
        }
    }
}
