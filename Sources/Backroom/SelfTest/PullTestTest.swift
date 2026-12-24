import SwiftUI

extension SelfTest {
    /// Changes that the check holds, misses, or cannot say anything about, with a check that leaves
    /// files behind. With BACKROOM_SELFTEST_OUT=<folder> the page of changes is drawn.
    static func runPullTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        // Reading changes.
        let patch = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -3 +3,2 @@ f\n--- a\n+@@ -1 +1 @@\n+b\n@@ -9,2 +10,0 @@\n-c\n-d\ndiff --git a/y b/y\nnew file mode 100644\n"
        check("places in a patch", PullTest.runs(patch: patch) == [[.init(new: 2, newCount: 2, old: 2, oldCount: 1), .init(new: 10, newCount: 0, old: 8, oldCount: 2)], []],
              "\(PullTest.runs(patch: patch))")
        func blocks(_ text: String) -> [[String]] {
            let l = text.components(separatedBy: "\n")
            return PullTest.blocks(l).map { Array(l[$0]) }
        }
        check("functions are told apart", blocks("def a():\n    x\n\n    y\n\n@tag\ndef b():\n    z") == [["def a():", "    x", "", "    y"], ["@tag", "def b():", "    z"]],
              "\(blocks("def a():\n    x\n\n    y\n\n@tag\ndef b():\n    z"))")
        let type = "struct A {\n    let a = 1\n\n    func b() {\n        x\n    }\n    /// c\n    func c()\n    {\n        y\n    }\n}"
        check("and inside a type", blocks(type) == [["    let a = 1"], ["    func b() {", "        x", "    }"], ["    /// c", "    func c()", "    {", "        y", "    }"]]
              || blocks(type).count == 3, "\(blocks(type))")
        check("one statement is not split", blocks("if a {\n    b\n}\nelse {\n    c\n}").isEmpty, "\(blocks("if a {\n    b\n}\nelse {\n    c\n}"))")
        check("tests and texts are known", ["tests/run.sh", "Sources/App/SelfTest.swift", "a/b_test.go", "x.spec.ts", "AppTests/a.swift", "test_a.py"].allSatisfy(PullTest.isTest)
              && !["Sources/Contest.swift", "latest.py", "PullTestimony.swift", "src/attestation.ts"].contains(where: PullTest.isTest)
              && PullTest.isText("docs/a.md") && !PullTest.isText("a.json"))
        check("comments are known", PullTest.isComment(["  // a", "", "# b"]) && !PullTest.isComment(["// a", "x = 1"]) && !PullTest.isComment(["#include <a>"]) && !PullTest.isComment(["--i;"]))

        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj"
        @discardableResult func git(_ args: String..., at: String? = nil) -> String {
            let r = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, in: at ?? main, path: path)
            if !r.ok { print("git", args.joined(separator: " "), "->", r.message) }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "(missing)" }
        func write(_ text: String, _ p: String) {
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? text.write(toFile: p, atomically: true, encoding: .utf8)
        }
        let filler = (1...8).map { "# line \($0)" }.joined(separator: "\n") + "\n"
        write("add() { echo $(($1 + $2)); }\n" + filler + "name=calc\n" + filler + "last=1\n", main + "/calc.sh")
        write("greet() { echo hi; }\n" + filler, main + "/old.sh")
        write("tracked\n", main + "/state.txt")
        write("build/\n", main + "/.gitignore")
        write("#!/bin/sh\n. ./calc.sh\n[ \"$(add 1 2)\" = 3 ] || exit 1\n", main + "/tests/run.sh")
        git("init", "-q", "-b", "main"); git("add", "-A"); git("commit", "-q", "-m", "first")

        let script = root + "/fake-claude.sh"
        write("#!/bin/sh\necho '{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"PULL-TEST\",\"slash_commands\":[]}'\nwhile read -r line; do\n"
              + "  printf '%s\\n' \"$line\" >> '\(root)/said.txt'\n  echo '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"modelUsage\":{}}'\ndone\n", script)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)

        let store = AppStore()
        store.providers = [Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "", mainModel: "fake", proModel: "", fastModel: "")]
        let project = Project(name: "calc", path: main)
        store.projects = [project]
        func add(_ name: String) -> WorkTask {
            var t = WorkTask(projectID: project.id, title: "Subtract as well", request: name, projectPath: main, repo: main, subdir: "",
                             baseBranch: "main", branch: "backroom/" + name, worktree: root + "/wt/" + name, effort: "standard")
            t.phase = .active
            t.baseCommit = (try? GitWorktree.add(t.worktree, branch: t.branch, base: "main", repo: main, path: path)) ?? ""
            store.allTasks.append(t)
            return t
        }
        func useCheck(_ command: String) {
            var team = store.setup(project.id)
            team.check = command
            store.saveSetup(team, for: project.id)
        }
        func pull(_ t: WorkTask, protected: Bool = true) async -> PullTest? {
            store.updateTask(t.id) { $0.pull = nil }
            store.startPull(t.id, protected: protected)
            await store.pullRunners[t.id]?.task?.value
            return store.task(t.id)?.pull
        }
        func verdicts(_ p: PullTest?, _ file: String) -> String {
            let m = p?.marks(file) ?? .init()
            func list(_ d: [Int: PullTest.Verdict]) -> String { d.sorted { $0.key < $1.key }.map { "\($0.key)\($0.value.rawValue.prefix(1))" }.joined(separator: " ") }
            return list(m.added) + "|" + list(m.removed)
        }
        func clean() -> Bool {
            ((try? fm.contentsOfDirectory(atPath: AppStore.pullFolder)) ?? []).isEmpty && !git("worktree", "list").contains("pull-test")
        }

        Task { @MainActor in
            let a = add("a")
            // Tested, not tested, a setting nobody looks at, a comment, a new file nobody uses, a renamed one.
            let calc = "add() { echo $(($1 + $2)); }\n" + filler.replacingOccurrences(of: "# line 4\n", with: "# line four\n") + "name=Calculator\n" + filler + "last=1\n"
                + "\nsub() {\n  echo $(($1 - $2))\n}\n\nmul() {\n  echo $(($1 * $2))\n}\n"
            write(calc, a.worktree + "/calc.sh")
            write("div() {\n  echo $(($1 / $2))\n}\n", a.worktree + "/extra.sh")
            git("mv", "old.sh", "hello.sh", at: a.worktree)
            write("notes\n", a.worktree + "/README.md")
            write("#!/bin/sh\necho x >> state.txt; echo x > left.txt; mkdir -p build; echo x >> build/out\n[ -f build/ready ] || exit 7\n. ./calc.sh\n. ./hello.sh || exit 1\n"
                  + "[ \"$(add 1 2)\" = 3 ] || exit 1\n[ \"$(sub 5 2)\" = 3 ] || exit 1\n", a.worktree + "/tests/run.sh")
            // Ignored by git, but the check needs it: the copy has to have it.
            write("", a.worktree + "/build/ready")
            let status = git("status", "--porcelain", at: a.worktree)
            useCheck("sh tests/run.sh")
            // Left behind by an app that quit.
            write("x", AppStore.pullFolder + "/old/file")
            let p = await pull(a)
            check("it ends", p?.state == .done, "\(p?.state.rawValue ?? "none") \(p?.output ?? "")")
            // Lines 11... of calc.sh: name=, then after the filler and last= the two functions.
            check("tested lines are held, others are not", verdicts(p, "calc.sh") == "5s 10u 20h 21h 22h 23h 24h 25u 26u 27u|5s 10u", verdicts(p, "calc.sh"))
            check("a new file nobody uses", verdicts(p, "extra.sh") == "1u 2u 3u|", verdicts(p, "extra.sh"))
            check("tests and texts are left out", verdicts(p, "README.md") == "1s|" && p?.marks("tests/run.sh").count(.unnoticed) == 0)
            check("all of it at once is not missed either", p?.together == true && p?.shaky == false)
            check("the task's files are as they were", git("status", "--porcelain", at: a.worktree) == status && read(a.worktree + "/calc.sh") == calc
                  && read(a.worktree + "/state.txt") == "tracked\n" && !fm.fileExists(atPath: a.worktree + "/build/out"))
            check("the copy is gone", clean(), git("worktree", "list"))
            check("saved with the task", TaskStore.load().first { $0.id == a.id }?.pull == p)
            check("it belongs to these changes", store.pullTest(a) != nil)
            let text = p?.message() ?? ""
            check("the agent is told where", text.contains("- extra.sh: the whole change") && text.contains("- calc.sh: 25-27") && text.contains("- calc.sh: 10"), text)
            let page = { (width: CGFloat) in
                NSHostingView(rootView: ChangesView(task: store.task(a.id) ?? a) {}.environmentObject(store).frame(width: width)).fittingSize.height
            }
            check("the page fits a narrow window", page(1) < 600, "\(page(1))")
            draw(a, "pull")
            check("it is sent", store.sendPull(a.id))
            for _ in 0..<100 where store.taskSession(a.id)?.busy == true { try? await Task.sleep(nanoseconds: 50_000_000) }
            check("and arrives", read(root + "/said.txt").contains("extra.sh"))
            write(calc + "# more\n", a.worktree + "/calc.sh")
            await store.loadChanges(a.id)
            check("other changes, no result", store.pullTest(a) == nil && store.task(a.id)?.pull != nil)

            // The check does not look at the change at all: one run is enough.
            useCheck("true")
            let none = await pull(a)
            check("a check that sees nothing", none?.tried == 1 && none?.together == true && none?.counts[.held] == nil && (none?.counts[.unnoticed] ?? 0) > 5, "\(String(describing: none?.counts))")
            // Not possible in the copy.
            useCheck("echo broken; exit 3")
            let broken = await pull(a)
            check("a failing check says why", broken?.state == .checkFails && broken?.output.contains("broken") == true && broken?.output.contains("exit 3") == true, broken?.output ?? "")
            check("and leaves nothing", clean())

            // Build output that only works in its old folder: the copy is made again without it.
            useCheck("[ ! -d build ] && grep -q div extra.sh")
            let again = await pull(a)
            check("a clean copy is tried", again?.state == .done && again?.marks("extra.sh").count(.held) == 3, "\(again?.state.rawValue ?? "") \(again?.output ?? "")")

            // Either of two lines is enough: each can go, but not both.
            let b = add("b")
            write(read(b.worktree + "/calc.sh").replacingOccurrences(of: "name=calc", with: "name=calc; ready=1").replacingOccurrences(of: "last=1", with: "last=1; ready=1"), b.worktree + "/calc.sh")
            useCheck(". ./calc.sh; [ \"$ready\" = 1 ]")
            let both = await pull(b)
            check("each on its own, not together", both?.counts[.unnoticed] == 4 && both?.together == false, "\(verdicts(both, "calc.sh")) \(String(describing: both?.together))")

            // Only text.
            let c = add("c")
            write("text\n", c.worktree + "/README.md")
            let words = await pull(c)
            check("nothing to take out", words?.state == .nothingToPull, words?.state.rawValue ?? "")

            // Without the line it never ends.
            write(read(c.worktree + "/calc.sh") + "stop=1\n", c.worktree + "/calc.sh")
            let job = PullRunner.Job(worktree: c.worktree, subdir: "", projectPath: main, repo: main, baseBranch: "main", baseCommit: c.baseCommit,
                                     command: ". ./calc.sh; while [ \"$stop\" != 1 ]; do sleep 0.1; done", setupCommand: "", copyFiles: [],
                                     copy: AppStore.pullFolder + "/slow", path: path, grace: 1)
            let slow = await Task.detached { PullRunner(job) { _ in }.run() }.value
            check("one that never ends is held", slow.state == .done && slow.counts[.held] == 1, "\(slow.state) \(slow.counts)")

            // Stopping.
            useCheck("sleep 30")
            store.startPull(c.id)
            for _ in 0..<100 where store.pullProgress[c.id]?.stage.contains("everything in place") != true { try? await Task.sleep(nanoseconds: 50_000_000) }
            draw(c, "pull-running")
            let start = Date()
            await store.stopPull(c.id)
            check("stops at once", Date().timeIntervalSince(start) < 5 && store.pullRunners[c.id] == nil && store.pullProgress[c.id] == nil && clean())

            if fm.isExecutableFile(atPath: "/usr/bin/sandbox-exec") {
                let evil = main + "/evil"
                useCheck("! touch '\(evil)' && ! touch \"$HOME/backroom-evil\" && touch here && . ./calc.sh && [ \"$stop\" = 1 ]")
                let safe = await pull(c)
                check("the check cannot write outside the copy", safe?.state == .done && safe?.counts[.held] == 1 && !fm.fileExists(atPath: evil), safe?.output ?? "")
                useCheck("touch '\(evil)'")
                let free = await pull(c, protected: false)
                check("only when the owner allows it", free?.state == .done && free?.protected == false && fm.fileExists(atPath: evil))
                useCheck(". ./calc.sh && [ \"$stop\" = 1 ] && mkdir -p p/Sources/p && echo 'print(1)' > p/Sources/p/main.swift && printf '// swift-tools-version:5.9\\nimport PackageDescription\\nlet package = Package(name: \"p\", targets: [.executableTarget(name: \"p\")])\\n' > p/Package.swift && swift package --package-path p describe")
                let package = await pull(c)
                check("Swift packages work in it", package?.state == .done && package?.counts[.held] == 1, package?.output ?? "")
            }
            for s in store.sessions.values { await s.stopAndWait() }
            print("PULL:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }

        func draw(_ t: WorkTask, _ name: String) {
            guard let out = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"], let s = store.taskSession(t.id) else { return }
            store.selection = .task(project: project.id, id: t.id)
            for dark in [true, false] {
                store.showChangesOf = t.id
                let window = HStack(spacing: 0) {
                    SidebarView(alert: .constant(nil), renaming: .constant(nil), renameText: .constant("")).frame(width: 250)
                    ChatView(session: s, project: project, taskID: t.id)
                }
                .environmentObject(store).ui(13).frame(width: 1240, height: 780)
                snapshot(window, out + "/\(name)-\(dark ? "dark" : "light").png", dark: dark)
            }
        }
    }
}
