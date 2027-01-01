import Foundation

extension SelfTest {
    /// What a task changed, and putting it on the base branch: with git's awkward file names and
    /// line endings, uncommitted work in the project folder, and a conflict the agent resolves.
    static func runMergeTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func finish() -> Never {
            print("MERGE:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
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

        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        git("init", "-q", "-b", "main")
        write((1...30).map { "line \($0)" }.joined(separator: "\n") + "\n", main + "/a.txt")
        write("x\r\n-- y\r\nz\r\n", main + "/crlf.txt")
        write((1...20).map { "same \($0)" }.joined(separator: "\n"), main + "/old name.txt")
        write("mine\n", main + "/mine.txt")
        git("add", "-A"); git("commit", "-q", "-m", "first")
        let store = AppStore()
        store.providers = [Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                         mainModel: "fake", proModel: "", fastModel: "")]
        let project = Project(name: "proj", path: main)
        store.projects = [project]
        func add(_ name: String) -> WorkTask? {
            var t = WorkTask(projectID: project.id, title: "Title " + name, request: name, projectPath: main, repo: main, subdir: "",
                             baseBranch: "main", branch: "backroom/" + name, worktree: root + "/wt/" + name, effort: "standard")
            t.phase = .active
            guard let commit = try? GitWorktree.add(t.worktree, branch: t.branch, base: "main", repo: main, path: path) else { return nil }
            t.baseCommit = commit
            store.allTasks.append(t)
            return t
        }
        func merge(_ t: WorkTask) async -> String {
            do {
                switch try await store.mergeTask(t.id, message: t.title) {
                case .merged: return "merged"
                case .nothing: return "nothing"
                case .conflicts(let f): return "conflicts " + f.joined(separator: ",")
                }
            } catch { return "error " + error.localizedDescription }
        }
        guard let a = add("a"), let b = add("b"), let c = add("c") else { check("worktrees", false); finish() }
        Task { @MainActor in
            // One commit by the agent, the rest not committed.
            write(read(a.worktree + "/a.txt").replacingOccurrences(of: "line 2\n", with: "LINE 2\n"), a.worktree + "/a.txt")
            git("commit", "-qam", "step", at: a.worktree)
            write(read(a.worktree + "/a.txt").replacingOccurrences(of: "line 29\n", with: "line 29\nline 29b\n"), a.worktree + "/a.txt")
            write("x\r\nz\r\n", a.worktree + "/crlf.txt")
            write("neu\n", a.worktree + "/ü new.txt")
            write("", a.worktree + "/empty.txt")
            try? fm.moveItem(atPath: a.worktree + "/old name.txt", toPath: a.worktree + "/renamed.txt")
            let status = git("status", "--porcelain", at: a.worktree)
            await store.loadChanges(a.id)
            let changes = store.taskChanges[a.id] ?? TaskChanges()
            func file(_ p: String) -> TaskChanges.File? { changes.files.first { $0.path == p } }
            check("all files", Set(changes.files.map(\.path)) == ["a.txt", "crlf.txt", "ü new.txt", "empty.txt", "renamed.txt"], "\(changes.files.map(\.path))")
            check("counts", changes.added == 3 && changes.deleted == 2, "+\(changes.added) -\(changes.deleted)")
            check("line numbers", file("a.txt")?.lines.first { $0.text == "line 29b" }?.new == 30
                  && file("a.txt")?.lines.first { $0.text == "line 2" }?.old == 2
                  && file("a.txt")?.lines.filter { $0.kind == .gap }.count == 1, "\(file("a.txt")?.lines ?? [])")
            check("windows line ends", file("crlf.txt")?.lines.map(\.text) == ["x", "-- y", "z"], "\(file("crlf.txt")?.lines ?? [])")
            check("kinds of change", file("renamed.txt")?.oldPath == "old name.txt" && file("renamed.txt")?.status == .renamed
                  && file("ü new.txt")?.status == .added && file("empty.txt")?.status == .added)
            check("the agent's staging area is untouched", git("status", "--porcelain", at: a.worktree) == status)

            // Uncommitted work in the project folder is never overwritten.
            write("owner\n", main + "/a.txt")
            let before = git("rev-parse", "HEAD")
            let refused = await merge(a)
            check("refuses over uncommitted work", refused.contains("Nothing was merged") && git("rev-parse", "HEAD") == before
                  && read(main + "/a.txt") == "owner\n" && store.task(a.id)?.phase == .active, refused)
            git("checkout", "-q", "--", "a.txt")
            write("still mine\n", main + "/mine.txt")
            let first = await merge(a)
            check("merges", first == "merged" && store.task(a.id)?.phase == .merged, first)
            check("as one commit", git("rev-list", "--count", "HEAD") == "2" && git("log", "-1", "--format=%s") == "Title a"
                  && store.task(a.id)?.mergedCommit == git("rev-parse", "HEAD"))
            check("the project folder has it", read(main + "/a.txt").contains("LINE 2\n") && read(main + "/ü new.txt") == "neu\n"
                  && !fm.fileExists(atPath: main + "/old name.txt"))
            check("other uncommitted work stays", read(main + "/mine.txt") == "still mine\n" && git("diff", "--name-only") == "mine.txt")
            check("folder and branch gone", !fm.fileExists(atPath: a.worktree)
                  && !GitWorktree.branchExists(a.branch, in: main, path: path) && store.notice == nil, store.notice ?? "")
            check("saved", TaskStore.load().first { $0.id == a.id }?.phase == .merged)

            // The other task changed the same line.
            write(read(b.worktree + "/a.txt").replacingOccurrences(of: "line 2\n", with: "two\n"), b.worktree + "/a.txt")
            let conflict = await merge(b)
            check("conflict is reported", conflict == "conflicts a.txt" && git("rev-list", "--count", "HEAD") == "2"
                  && store.task(b.id)?.phase == .active, conflict)
            _ = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t", "merge", "-q", "main"], in: b.worktree, path: path)
            let half = await merge(b)
            check("not in the middle of a conflict", half.contains("not resolved"), half)
            write(read(main + "/a.txt").replacingOccurrences(of: "LINE 2\n", with: "LINE two\n"), b.worktree + "/a.txt")
            git("add", "-A", at: b.worktree); git("commit", "-q", "-m", "resolved", at: b.worktree)
            await store.loadChanges(b.id)
            check("only its own changes remain", store.taskChanges[b.id]?.files.map(\.path) == ["a.txt"] && store.taskChanges[b.id]?.added == 1,
                  "\(store.taskChanges[b.id]?.files.map(\.path) ?? [])")
            // The base branch is not open anywhere.
            git("commit", "-qam", "owner's"); git("checkout", "-q", "-b", "elsewhere")
            let second = await merge(b)
            check("merges into a branch that is not open", second == "merged" && git("show", "main:a.txt").contains("LINE two")
                  && git("show", "main:mine.txt") == "still mine" && git("branch", "--show-current") == "elsewhere"
                  && git("status", "--porcelain").isEmpty, second)
            check("branch gone when the base is not open", !GitWorktree.branchExists(b.branch, in: main, path: path) && store.notice == nil,
                  store.notice ?? "")
            let nothing = await merge(c)
            check("nothing to merge", nothing == "nothing" && store.task(c.id)?.phase == .active, nothing)
            check("and its branch stays", GitWorktree.branchExists(c.branch, in: main, path: path))

            // The agent left the branch: what only the branch has is not merged, so it stays.
            if let d = add("d") {
                write("branch\n", d.worktree + "/branch-only.txt")
                git("add", "-A", at: d.worktree); git("commit", "-q", "-m", "branch step", at: d.worktree)
                git("checkout", "-q", "--detach", "HEAD~1", at: d.worktree)
                write("detached\n", d.worktree + "/detached.txt")
                git("add", "-A", at: d.worktree); git("commit", "-q", "-m", "detached step", at: d.worktree)
                let saved = d.branch + "-saved-" + String(git("rev-parse", "HEAD", at: d.worktree).prefix(7))
                let detached = await merge(d)
                check("merges the detached work", detached == "merged" && git("show", "main:detached.txt") == "detached", detached)
                check("a branch with more on it stays, and that is said", GitWorktree.branchExists(d.branch, in: main, path: path)
                      && store.notice?.contains(d.branch) == true, store.notice ?? "")
                check("the one made for the merged work is gone", !GitWorktree.branchExists(saved, in: main, path: path))
                store.notice = nil
            } else { check("detached worktree", false) }
            func refused(_ branch: String) -> Bool {
                do { try GitWorktree.deleteBranch(branch, from: "main", repo: main, path: path); return false } catch { return true }
            }
            git("branch", "feature/mine", "main")
            check("the owner's branches are never deleted", refused("feature/mine") && GitWorktree.branchExists("feature/mine", in: main, path: path))
            check("nor one that is open", refused(c.branch) && GitWorktree.branchExists(c.branch, in: main, path: path))

            // Dropped on Done while git cannot be read: an old "no files" must not close it.
            write("later\n", c.worktree + "/later.txt")
            store.taskChanges[c.id] = TaskChanges()
            let gitFile = read(c.worktree + "/.git")
            write("gitdir: /nowhere\n", c.worktree + "/.git")
            let ask = await store.finishFromBoard(c.id)
            check("unread changes do not close a task", !ask && store.task(c.id)?.phase == .active && store.mergingTask == nil && store.notice != nil)
            write(gitFile, c.worktree + "/.git")
            store.notice = nil
            _ = await store.finishFromBoard(c.id)
            check("read again, it is offered for merging", store.mergingTask == c.id && store.notice == nil, store.notice ?? "")

            let text = LineComment.message([LineComment(path: "a.txt", line: 2, removed: false, code: "  LINE two", text: "why?\nsay so")])
            check("comments name file and line", text.hasSuffix("- a.txt:2 `LINE two`\n  why?\n  say so"), text)
            finish()
        }
    }
}
