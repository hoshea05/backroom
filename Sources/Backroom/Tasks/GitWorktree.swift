import Foundation

/// The git commands behind tasks: every task works in its own worktree and branch, so tasks and
/// the project folder never overwrite each other. Backroom runs git itself instead of using
/// Claude Code's `--worktree`, which always starts from the remote's default branch.
/// Nothing here forces a removal or touches the project folder's files. Only `deleteBranch` in
/// GitChanges.swift deletes a branch: a merged task's own, once the base branch has all of it.
enum GitWorktree {
    struct Failure: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }

    struct Output {
        let status: Int32
        let out: String
        let err: String
        var ok: Bool { status == 0 }
        /// What git said, for an error message.
        var message: String {
            let text = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "git failed (exit \(status))" : text
        }
    }

    /// What the New Task sheet needs to know about a project folder.
    struct Repo: Equatable {
        /// Top folder of the repository; the project may be a folder inside it.
        let top: String
        /// The project folder relative to `top` ("" when they are the same).
        let subdir: String
        /// Checked-out branch; "" when HEAD is detached.
        let current: String
        let branches: [String]
        /// Files with uncommitted changes in the project folder's checkout.
        let changed: Int
    }

    /// Where new work starts, and which other branches have something newer. nil without a repository.
    static func baseNews(_ dir: String, base: String?, path: String, _ say: Say = .english) -> String? {
        let list = run(["for-each-ref", "--sort=-committerdate", "--format=%(refname)%09%(refname:short)%09%(committerdate:unix)%09%(committerdate:short)%09%(subject)",
                        "refs/heads", "refs/remotes"], in: dir, path: path)
        guard list.ok else { return nil }
        let refs = list.out.split(separator: "\n").map { $0.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init) }
            .filter { $0.count == 5 }
        let current = run(["symbolic-ref", "--short", "-q", "HEAD"], in: dir, path: path).out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = [base, current].compactMap({ $0 }).lazy.compactMap({ n in refs.first { $0[0] == "refs/heads/" + n } }).first else { return nil }
        var newer: [String] = []
        // Only the newest few: an old repository can have hundreds.
        for r in refs.prefix(12) where newer.count < 3 && r[0] != start[0] && !r[1].hasPrefix("backroom/") && !r[0].hasSuffix("/HEAD")
            && (Int(r[2]) ?? 0) > (Int(start[2]) ?? 0) {
            let more = run(["rev-list", "--count", "\(start[0])..\(r[0])"], in: dir, path: path).out.trimmingCharacters(in: .whitespacesAndNewlines)
            if let n = Int(more), n > 0 { newer.append(say("\(r[1]) (\(r[3]), \(n) commits that are not in \(start[1]))",
                                                                 "\(r[1])（\(r[3])，有 \(n) 个提交不在 \(start[1]) 里）")) }
        }
        return say("New work starts from \(start[1]), last commit \(start[3]): \(start[4].prefix(100)).",
                   "新任务从 \(start[1]) 开始，最后一次提交 \(start[3])：\(start[4].prefix(100))。")
            + (newer.isEmpty ? "" : say(" Newer branches: ", "更新的分支：") + newer.joined(separator: say("; ", "；")) + say(".", "。"))
    }

    // MARK: Running git

    /// Git reads the entry of every worktree, and fails on one that another command is just writing.
    private static let worktrees = NSLock()

    /// Blocks until git exits; call it off the main thread.
    static func run(_ args: [String], in dir: String, path: String, env extra: [String: String] = [:]) -> Output {
        let alone = args.first == "worktree"
        if alone { worktrees.lock() }
        defer { if alone { worktrees.unlock() } }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["PATH"] = path
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env.merging(extra) { $1 }
        let out = Pipe(), err = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return Output(status: -1, out: "", err: error.localizedDescription) }
        // Both pipes are read at once: git blocks when one fills up while the other is waited for.
        // On a thread of its own: a dispatch queue gets none while as many calls as the Mac has
        // cores wait here, and then all of them would wait for ever.
        nonisolated(unsafe) var errData = Data()
        let read = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        read.wait()
        p.waitUntilExit()
        return Output(status: p.terminationStatus, out: String(decoding: outData, as: UTF8.self),
                      err: String(decoding: errData, as: UTF8.self))
    }

    private static func line(_ args: [String], in dir: String, path: String) -> String? {
        let r = run(args, in: dir, path: path)
        return r.ok ? r.out.trimmingCharacters(in: .newlines) : nil
    }

    private static func isFolder(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    // MARK: Looking at a project

    /// Throws the reason when tasks cannot be used in this folder.
    static func inspect(_ project: String, path: String) throws -> Repo {
        guard isFolder(project) else { throw Failure("The project folder does not exist.") }
        let top = run(["rev-parse", "--show-toplevel"], in: project, path: path)
        guard top.ok else {
            throw Failure(top.err.contains("not a git repository")
                          ? "Tasks need a git repository. Run git init and make a first commit here." : top.message)
        }
        let root = top.out.trimmingCharacters(in: .newlines)
        guard line(["rev-parse", "--verify", "-q", "HEAD^{commit}"], in: project, path: path) != nil else {
            throw Failure("Tasks need at least one commit in this repository.")
        }
        // git refuses to remove a worktree with submodules, so a task could never be closed.
        guard !FileManager.default.fileExists(atPath: root + "/.gitmodules") else {
            throw Failure("Tasks do not support repositories with submodules yet.")
        }
        var subdir = line(["rev-parse", "--show-prefix"], in: project, path: path) ?? ""
        if subdir.hasSuffix("/") { subdir.removeLast() }
        let branches = (line(["for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads"],
                             in: project, path: path) ?? "")
            .split(separator: "\n").map(String.init)
        let status = line(["--no-optional-locks", "status", "--porcelain"], in: root, path: path) ?? ""
        return Repo(top: root, subdir: subdir,
                    current: line(["symbolic-ref", "--short", "-q", "HEAD"], in: project, path: path) ?? "",
                    branches: branches, changed: status.split(separator: "\n").count)
    }

    /// The folder is in a repository. Looks at files only, so it is quick.
    static func isRepository(_ folder: String) -> Bool {
        var url = URL(fileURLWithPath: folder).standardizedFileURL
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.path + "/.git") { return true }
            url.deleteLastPathComponent()
        }
        return false
    }

    static func branchExists(_ branch: String, in repo: String, path: String) -> Bool {
        run(["show-ref", "--verify", "-q", "refs/heads/" + branch], in: repo, path: path).ok
    }

    /// True when `worktree` is a checkout of its own. A folder without its own git data must never
    /// count: git, and the agent, would then work on whatever repository lies around it.
    static func isWorktree(_ worktree: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: worktree + "/.git", isDirectory: &dir) && !dir.boolValue
    }

    // MARK: Creating

    /// Makes the worktree on a new branch, or on the task's branch if that already exists (after
    /// the folder was removed). Does nothing when the worktree is there. Returns its commit.
    static func add(_ worktree: String, branch: String, base: String, repo: String, path: String) throws -> String {
        if !isWorktree(worktree) {
            if FileManager.default.fileExists(atPath: worktree) {
                let rest = (try? FileManager.default.contentsOfDirectory(atPath: worktree)) ?? ["?"]
                guard rest.isEmpty else { throw Failure("\(worktree) already exists and is not a worktree.") }
            } else {
                // The folder was deleted by hand: git still lists it and would refuse the path.
                _ = run(["worktree", "remove", worktree], in: repo, path: path)
            }
            try FileManager.default.createDirectory(atPath: (worktree as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            let args = branchExists(branch, in: repo, path: path)
                ? ["worktree", "add", worktree, branch]
                : ["worktree", "add", "--no-track", "-b", branch, worktree, "refs/heads/" + base]
            let r = run(args, in: repo, path: path)
            guard r.ok else { throw Failure(r.message) }
        }
        guard let head = line(["rev-parse", "HEAD"], in: worktree, path: path) else {
            throw Failure("The new worktree cannot be read.")
        }
        return head
    }

    /// Copies local files such as `.env`, which a fresh checkout does not have. A file that git
    /// does not ignore is left out, so a key can never be committed by accident.
    /// Returns the files that were left out for that reason.
    static func copyLocalFiles(_ files: [String], from project: String, to workdir: String, path: String) -> [String] {
        let fm = FileManager.default
        var skipped: [String] = []
        for f in files where !f.isEmpty && !f.hasPrefix("/") && !f.split(separator: "/").contains("..") {
            let source = URL(fileURLWithPath: project + "/" + f).resolvingSymlinksInPath().path
            let target = workdir + "/" + f
            guard fm.fileExists(atPath: source), !fm.fileExists(atPath: target) else { continue }
            guard run(["check-ignore", "-q", "--", f], in: workdir, path: path).ok else { skipped.append(f); continue }
            try? fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: source, toPath: target)
        }
        return skipped
    }

    // MARK: Closing

    /// A commit needs a name; a machine without one must not block closing or merging a task.
    static func identity(_ dir: String, path: String) -> [String] {
        ["-c", "commit.gpgsign=false"] + (line(["config", "user.email"], in: dir, path: path) == nil
            ? ["-c", "user.name=Backroom", "-c", "user.email=backroom@localhost"] : [])
    }

    /// Commits everything that is not committed yet.
    static func commitAll(_ worktree: String, message: String, path: String) throws {
        let add = run(["add", "-A"], in: worktree, path: path)
        guard add.ok else { throw Failure(add.message) }
        guard !run(["diff", "--cached", "--quiet"], in: worktree, path: path).ok else { return }
        let r = run(identity(worktree, path: path) + ["commit", "--no-verify", "-q", "-m", message], in: worktree, path: path)
        guard r.ok else { throw Failure(r.message) }
    }

    /// Commits what is left in the worktree and removes the folder. The work stays on a branch,
    /// whose name is returned. Throws, and keeps the folder, whenever git is not sure.
    static func close(_ worktree: String, branch: String, message: String, repo: String, path: String) throws -> String {
        guard isWorktree(worktree) else {
            // Deleted by hand: only git's own entry is left.
            if !FileManager.default.fileExists(atPath: worktree) {
                _ = run(["worktree", "remove", worktree], in: repo, path: path)
            }
            return branch
        }
        try commitAll(worktree, message: message, path: path)
        // The agent may have left the task's branch, or HEAD detached (a stopped rebase): make
        // sure a branch holds this commit before the folder goes.
        var kept = line(["symbolic-ref", "--short", "-q", "HEAD"], in: worktree, path: path) ?? ""
        if kept.isEmpty {
            guard let head = line(["rev-parse", "HEAD"], in: worktree, path: path) else {
                throw Failure("The task's last commit cannot be read.")
            }
            if line(["rev-parse", "refs/heads/" + branch], in: repo, path: path) == head {
                kept = branch
            } else {
                kept = branch + "-saved-" + String(head.prefix(7))
                if !branchExists(kept, in: repo, path: path) {
                    let r = run(["branch", kept, head], in: repo, path: path)
                    guard r.ok else { throw Failure(r.message) }
                }
            }
        }
        let r = run(["worktree", "remove", worktree], in: repo, path: path)
        guard r.ok else { throw Failure(r.message) }
        return kept
    }

    // MARK: Auto mode

    /// Worktrees share one repository, so some git commands reach past the task: the stash and the
    /// settings are common to all, and other branches belong to other tasks. Returns why such a
    /// command needs the owner, or nil. Extra questions are fine here; a missed one is not, so the
    /// command is only searched, not parsed (the Auto check still looks at what passes).
    static func sharedRepoRisk(_ command: String) -> String? {
        let git = #"\bgit(?:\s+(?:-[cC]\s+\S+|--?[A-Za-z][\w-]*(?:=\S+)?))*\s+"#
        func has(_ pattern: String) -> Bool {
            command.range(of: git + pattern, options: .regularExpression) != nil
        }
        if has(#"stash\b(?!\s+(?:list|show)\b)"#) { return "the git stash is shared by all tasks" }
        if has(#"worktree\b(?!\s+list\b)"#) { return "changes the worktrees of other tasks" }
        if has(#"config\b(?!\s+(?:--get\b|--get-all\b|--list\b|-l\b|get\b|list\b))"#) {
            return "git settings are shared by all tasks"
        }
        if has(#"branch\b[^|;&\n]*\s(?:-[a-zA-Z]*[dDmMcCf][a-zA-Z]*|--delete|--move|--copy|--force)\b"#) {
            return "deletes or moves a branch"
        }
        if has(#"(?:update-ref|symbolic-ref|gc|prune|reflog\s+(?:expire|delete)|filter-branch|filter-repo)\b"#) {
            return "changes the shared repository"
        }
        return nil
    }
}
