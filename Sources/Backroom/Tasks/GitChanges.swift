import Foundation

/// What a task changed, file by file, compared with the branch it goes back to.
struct TaskChanges: Equatable {
    struct Line: Identifiable, Equatable {
        enum Kind { case same, added, removed, gap }
        let id: Int
        let kind: Kind
        let old: Int?
        let new: Int?
        let text: String
    }
    struct File: Identifiable, Equatable {
        enum Status: String { case added = "A", deleted = "D", renamed = "R", modified = "M" }
        let path: String
        var oldPath: String?
        var status = Status.modified
        var added = 0
        var deleted = 0
        var binary = false
        var lines: [Line] = []
        /// Only the first `lineLimit` lines are kept.
        var cut = false
        var id: String { path }
    }
    static let lineLimit = 3000

    var files: [File] = []
    var added: Int { files.reduce(0) { $0 + $1.added } }
    var deleted: Int { files.reduce(0) { $0 + $1.deleted } }

    /// The changes as text, for Triage: every file with its lines, cut where it gets long.
    func excerpt(perFile: Int = 4000, total: Int = 14000, _ say: Say = .english) -> String {
        var out = "", left: [String] = []
        for f in files {
            let head = "=== \(f.path) (\(f.status.rawValue), +\(f.added) -\(f.deleted))\n"
            guard out.count < total else { left.append(f.path); continue }
            let room = min(perFile, total - out.count)
            var body = "", cut = f.cut
            for l in f.lines {
                let line: String
                switch l.kind {
                case .same: line = "  " + l.text
                case .added: line = "+ " + l.text
                case .removed: line = "- " + l.text
                case .gap: line = "  …"
                }
                guard body.count + line.count < room else { cut = true; break }
                body += line + "\n"
            }
            out += head + body + (cut ? say("(cut here; read the rest yourself)", "（到这里截断，其余的自己读）") + "\n" : "")
        }
        return out + (left.isEmpty ? "" : say("Not shown, read them yourself: ", "没有列出、需要自己读的：") + left.joined(separator: ", "))
    }

    /// `numstat` is the output of `git diff --numstat -z`, `patch` of `git diff`; both list the
    /// files in the same order, and only the first one has their exact names.
    static func parse(numstat: String, patch: String) -> TaskChanges {
        var files: [File] = []
        var fields = numstat.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let head = fields.popFirst(), !head.isEmpty {
            let parts = head.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { break }
            var f: File
            if parts[2].isEmpty, let old = fields.popFirst(), let new = fields.popFirst() {
                f = File(path: new, oldPath: old, status: .renamed)
            } else {
                f = File(path: parts[2])
            }
            f.binary = parts[0] == "-"
            f.added = Int(parts[0]) ?? 0
            f.deleted = Int(parts[1]) ?? 0
            files.append(f)
        }
        var i = -1, old = 0, new = 0, inHunk = false
        // By bytes: Swift counts "\r\n" as one character, so splitting the text would miss lines.
        for raw in patch.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            var line = String(decoding: raw, as: UTF8.self)
            if line.unicodeScalars.last == "\r" { line.unicodeScalars.removeLast() }
            if line.hasPrefix("diff --git ") { i += 1; inHunk = false; continue }
            guard files.indices.contains(i) else { continue }
            if line.hasPrefix("@@ ") {
                let p = line.split(separator: " ")
                guard p.count > 2 else { continue }
                old = Int(p[1].dropFirst().split(separator: ",")[0]) ?? 0
                new = Int(p[2].dropFirst().split(separator: ",")[0]) ?? 0
                if inHunk { files[i].lines.append(Line(id: files[i].lines.count, kind: .gap, old: nil, new: nil, text: "")) }
                inHunk = true
                continue
            }
            guard inHunk else {
                if line.hasPrefix("new file") { files[i].status = .added }
                if line.hasPrefix("deleted file") { files[i].status = .deleted }
                continue
            }
            guard files[i].lines.count < lineLimit else { files[i].cut = true; continue }
            let id = files[i].lines.count, text = String(line.dropFirst())
            switch line.first {
            case "+": files[i].lines.append(Line(id: id, kind: .added, old: nil, new: new, text: text)); new += 1
            case "-": files[i].lines.append(Line(id: id, kind: .removed, old: old, new: nil, text: text)); old += 1
            case " ": files[i].lines.append(Line(id: id, kind: .same, old: old, new: new, text: text)); old += 1; new += 1
            default: break   // "\ No newline at end of file"
            }
        }
        return TaskChanges(files: files)
    }
}

/// A remark on one line of a task's changes, until it is sent to the agent.
struct LineComment: Identifiable, Equatable {
    let id = UUID()
    let path: String
    let line: Int
    /// The line is in the old version only.
    let removed: Bool
    let code: String
    var text: String

    static func message(_ comments: [LineComment], _ say: Say = .english) -> String {
        say("Review comments on your changes. Address each one:", "对你改动的批注，每一条都要处理：") + "\n\n" + comments.map {
            "- \($0.path):\($0.line)\($0.removed ? say(" (removed line)", "（已删除的行）") : "") `\($0.code.trimmingCharacters(in: .whitespaces).prefix(120))`\n  "
                + $0.text.replacingOccurrences(of: "\n", with: "\n  ")
        }.joined(separator: "\n")
    }
}

enum MergeOutcome: Equatable {
    /// The new commit on the base branch.
    case merged(String)
    /// The task has nothing the base branch does not have.
    case nothing
    /// Both sides changed these files in ways git cannot combine. Nothing was changed.
    case conflicts([String])
}

extension GitWorktree {
    /// Everything the task changed since it left the base branch: commits, uncommitted edits and
    /// new files. Uses an index of its own, so the agent's staging area stays as it is.
    static func changes(_ worktree: String, baseBranch: String, baseCommit: String, path: String) throws -> TaskChanges {
        let start = run(["merge-base", "refs/heads/" + baseBranch, "HEAD"], in: worktree, path: path)
        let from = start.ok ? start.out.trimmingCharacters(in: .whitespacesAndNewlines) : baseCommit
        return try changes(worktree, from: from, to: snapshot(worktree, path: path), path: path)
    }

    /// The files as they are now, as a git tree. Touches neither the files nor the staging area.
    static func snapshot(_ worktree: String, path: String) throws -> String {
        let index = NSTemporaryDirectory() + "backroom-index-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: index) }
        let own = run(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: worktree, path: path)
        if own.ok { try? FileManager.default.copyItem(atPath: own.out.trimmingCharacters(in: .newlines), toPath: index) }
        let env = ["GIT_INDEX_FILE": index]
        let add = run(["add", "-A"], in: worktree, path: path, env: env)
        guard add.ok else { throw Failure(add.message) }
        let tree = run(["write-tree"], in: worktree, path: path, env: env)
        guard tree.ok else { throw Failure(tree.message) }
        return tree.out.trimmingCharacters(in: .newlines)
    }

    /// Puts the files back as they were in `tree`. What is there now is committed first, so it can
    /// always be found again on the task's branch.
    static func restore(_ worktree: String, to tree: String, name: String, path: String) throws {
        try commitAll(worktree, message: "Before undoing: \(name)", path: path)
        let r = run(["read-tree", "-u", "--reset", tree], in: worktree, path: path)
        guard r.ok else { throw Failure(r.message) }
        try commitAll(worktree, message: "Undo: \(name)", path: path)
    }

    static func changes(_ worktree: String, from: String, to tree: String, path: String) throws -> TaskChanges {
        let range = ["--no-color", "--no-ext-diff", "--no-textconv", "-M", from, tree, "--"]
        let stat = run(["diff", "--numstat", "-z"] + range, in: worktree, path: path)
        guard stat.ok else { throw Failure(stat.message) }
        let patch = run(["diff"] + range, in: worktree, path: path)
        guard patch.ok else { throw Failure(patch.message) }
        return TaskChanges.parse(numstat: stat.out, patch: patch.out)
    }

    /// Puts the task's work on its base branch as one commit. Nothing is changed when both sides
    /// conflict or when files in the owner's checkout are in the way; git checks both.
    static func merge(_ worktree: String, into base: String, message: String, repo: String, path: String) throws -> MergeOutcome {
        guard isWorktree(worktree) else { throw Failure("The task's folder is missing.") }
        let unmerged = run(["ls-files", "-u"], in: worktree, path: path)
        guard unmerged.ok, unmerged.out.isEmpty else {
            throw Failure("The task has conflicts that are not resolved yet. Ask the agent to finish that first.")
        }
        for name in ["rebase-merge", "rebase-apply"] {
            let r = run(["rev-parse", "--path-format=absolute", "--git-path", name], in: worktree, path: path)
            if r.ok, FileManager.default.fileExists(atPath: r.out.trimmingCharacters(in: .newlines)) {
                throw Failure("The agent stopped in the middle of a rebase. Ask it to finish that first.")
            }
        }
        try commitAll(worktree, message: message, path: path)

        func value(_ args: [String]) throws -> String {
            let r = run(args, in: repo, path: path)
            guard r.ok else { throw Failure(r.message) }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let ref = "refs/heads/" + base
        let head = run(["rev-parse", "HEAD"], in: worktree, path: path)
        guard head.ok else { throw Failure(head.message) }
        guard branchExists(base, in: repo, path: path) else { throw Failure("The branch \(base) no longer exists.") }
        let tip = try value(["rev-parse", ref])
        let combined = run(["-c", "core.quotePath=false", "merge-tree", "--write-tree", "--name-only", "--no-messages",
                            tip, head.out.trimmingCharacters(in: .newlines)], in: repo, path: path)
        let lines = combined.out.split(separator: "\n").map(String.init)
        if combined.status == 1, lines.count > 1 { return .conflicts(Array(lines.dropFirst())) }
        guard combined.ok, let tree = lines.first else {
            throw Failure(combined.err.contains("usage:") ? "Merging needs git 2.38 or later. Update the Xcode command line tools." : combined.message)
        }
        if try value(["rev-parse", tip + "^{tree}"]) == tree { return .nothing }
        let commit = try value(identity(repo, path: path) + ["commit-tree", tree, "-p", tip, "-m", message])

        // The branch is usually checked out in the project folder: git then has to bring the
        // files along, and refuses if that would overwrite uncommitted work.
        if let checkout = checkout(of: ref, repo: repo, path: path) {
            let r = run(["-c", "merge.autoStash=false", "merge", "--ff-only", "--no-overwrite-ignore", "-q", commit], in: checkout, path: path)
            guard r.ok else {
                throw Failure("Nothing was merged: \(base) is open in \(checkout), and git could not update it.\n\n\(r.message)")
            }
        } else {
            _ = try value(["update-ref", "-m", "Backroom: merge task", ref, commit, tip])
        }
        return .merged(commit)
    }

    /// Deletes a task's branch after its work is on `base`. Only Backroom's own branches
    /// (`backroom/…`), never one that is checked out, and only when merging it into `base` again
    /// would change nothing: a task becomes one new commit, so git's own `branch -d` cannot tell.
    /// Throws, and leaves the branch, when anything is not sure.
    static func deleteBranch(_ branch: String, from base: String, repo: String, path: String) throws {
        guard branch.hasPrefix("backroom/") else { throw Failure("\(branch) is not a branch of a Backroom task.") }
        func value(_ args: [String]) throws -> String {
            let r = run(args, in: repo, path: path)
            guard r.ok else { throw Failure(r.message) }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let ref = "refs/heads/" + branch
        let list = try value(["worktree", "list", "--porcelain"])
        guard !list.split(separator: "\n").contains(where: { $0 == "branch " + ref }) else {
            throw Failure("\(branch) is still checked out.")
        }
        let tip = try value(["rev-parse", "--verify", ref])
        let onto = try value(["rev-parse", "--verify", "refs/heads/" + base])
        let combined = run(["merge-tree", "--write-tree", "--no-messages", onto, tip], in: repo, path: path)
        guard combined.ok, try value(["rev-parse", onto + "^{tree}"]) == combined.out.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw Failure("\(branch) has changes that are not in \(base).")
        }
        // Only if it is still at the commit that was looked at.
        _ = try value(["update-ref", "-d", ref, tip])
    }

    /// The folder in which a branch is checked out.
    private static func checkout(of ref: String, repo: String, path: String) -> String? {
        let list = run(["worktree", "list", "--porcelain"], in: repo, path: path).out
        for entry in list.components(separatedBy: "\n\n") {
            let lines = entry.split(separator: "\n")
            guard lines.contains(where: { $0 == "branch " + ref }), let first = lines.first, first.hasPrefix("worktree ") else { continue }
            let folder = String(first.dropFirst(9))
            if FileManager.default.fileExists(atPath: folder) { return folder }
        }
        return nil
    }
}
