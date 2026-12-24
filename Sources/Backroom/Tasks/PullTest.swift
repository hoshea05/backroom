import Foundation

/// Takes the changes of a task out again, piece by piece, in a copy, and runs the project's check each
/// time. A piece the check misses is held by it; one it does not miss could be broken and nobody
/// would know. Costs no tokens.
struct PullTest: Codable, Equatable {
    enum Verdict: String, Codable {
        /// The check fails without it.
        case held
        /// The check passes without it.
        case unnoticed
        /// Not taken out: tests, texts and comments, which no check can miss.
        case skipped
        /// There was no time left for it.
        case untried
    }
    /// Changed lines that lie together, counted from 0. Taking them out puts the old ones back.
    struct Run: Codable, Equatable {
        var new: Int
        var newCount: Int
        var old: Int
        var oldCount: Int
        var size: Int { newCount + oldCount }
    }
    struct Piece: Codable, Equatable {
        let path: String
        /// The file as a whole, which also undoes a new, deleted or renamed one.
        var whole = false
        var runs: [Run]
        var verdict = Verdict.held
        var size: Int { runs.reduce(0) { $0 + $1.size } }
    }
    enum State: String, Codable {
        case running, done, stopped
        /// Some pieces were only taken out as part of a larger one.
        case outOfTime
        /// The check does not pass with everything in place, so it cannot say anything.
        case checkFails
        /// All that changed is tests or text.
        case nothingToPull
        case failed
    }

    var state = State.running
    /// What it does right now.
    var stage = ""
    /// The files it looked at, as a git tree: with another one the result is out of date.
    var tree = ""
    var command = ""
    /// Larger pieces come before what was found inside them, so the last one that has a line counts.
    var pieces: [Piece] = []
    var tried = 0
    /// Pieces that still wait to be taken out.
    var waiting = 0
    var seconds = 0.0
    /// Without all unnoticed pieces at once the check still passes. nil = not looked at.
    var together: Bool?
    /// The check failed at the end with everything in place: it does not always say the same.
    var shaky = false
    /// The check could not write outside the copy and the usual caches.
    var protected = true
    /// The end of the check's output when it fails, or what went wrong.
    var output = ""

    struct Marks: Equatable {
        /// By line number as shown, from 1.
        var added: [Int: Verdict] = [:]
        var removed: [Int: Verdict] = [:]
        func count(_ v: Verdict) -> Int { added.values.filter { $0 == v }.count + removed.values.filter { $0 == v }.count }
    }

    func marks(_ path: String) -> Marks {
        var m = Marks()
        for p in pieces where p.path == path {
            for r in p.runs {
                for i in 0..<r.newCount { m.added[r.new + i + 1] = p.verdict }
                for i in 0..<r.oldCount { m.removed[r.old + i + 1] = p.verdict }
            }
        }
        return m
    }

    /// Changed lines by verdict, over all files.
    var counts: [Verdict: Int] {
        Set(pieces.map(\.path)).map(marks).reduce(into: [:]) { sum, m in
            for v in m.added.values { sum[v, default: 0] += 1 }
            for v in m.removed.values { sum[v, default: 0] += 1 }
        }
    }

    var unnoticed: [Piece] { pieces.filter { $0.verdict == .unnoticed } }
    /// It says something about the changes.
    var hasResult: Bool { [.done, .stopped, .outOfTime].contains(state) && pieces.contains { $0.verdict == .held || $0.verdict == .unnoticed } }

    // MARK: What the agent is told

    func message() -> String {
        let places = unnoticed.prefix(20).map { p -> String in
            if p.whole { return "- \(p.path): the whole change" }
            let lines = p.runs.map { r in
                r.newCount == 0 ? "removed after line \(r.new)" : r.newCount == 1 ? "\(r.new + 1)" : "\(r.new + 1)-\(r.new + r.newCount)"
            }
            return "- \(p.path): " + (lines.count > 6 ? lines.prefix(6).joined(separator: ", ") + ", …" : lines.joined(separator: ", "))
        }
        let more = unnoticed.count - places.count
        return "Backroom took your changes out again, one piece at a time, and ran `\(command)` each time. It still passes without these lines, "
            + "so nothing would notice if they were wrong:\n" + places.joined(separator: "\n") + (more > 0 ? "\n- and \(more) more" : "")
            + "\n\nFor each place do one of these:\n"
            + "- It matters: add a test that fails without it. Take the lines out once to see it fail, then put them back.\n"
            + "- The owner did not ask for it and nothing needs it: remove it.\n"
            + "- A test cannot see it (layout, wording, logging): leave it and say in a few words how you checked it.\n"
            + "Do not remove something only because it is on this list. End with one line for each place."
    }

    // MARK: What is taken out

    static func isTest(_ path: String) -> Bool {
        path.range(of: #"(^|[^A-Za-z])(tests?|specs?|fixtures?|snapshots?|conftest|e2e)([^A-Za-z]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
            || path.range(of: #"[a-z0-9](Tests?|Spec)([./]|$)"#, options: .regularExpression) != nil
    }

    static func isText(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        let ext = (name as NSString).pathExtension
        return ["md", "markdown", "txt", "rst", "adoc", "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "icns", "pdf", "lock", "resolved", "sum"].contains(ext)
            || ["license", "notice", "changelog", "authors", ".gitignore", ".gitattributes", ".editorconfig", "package-lock.json", "pnpm-lock.yaml"].contains(name)
    }

    /// Nothing a program does depends on these lines.
    static func isComment(_ lines: some Sequence<String>) -> Bool {
        lines.allSatisfy { l in
            let t = l.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty || t == "#" || t == "*" || ["//", "/*", "*/", "* ", "<!--", "# ", "#!", "-- "].contains { t.hasPrefix($0) }
        }
    }

    /// Smaller pieces of one that is held, or none when it cannot be split in a useful way.
    static func split(_ p: Piece, new: [String]) -> [Piece] {
        func piece(_ runs: [Run]) -> Piece { Piece(path: p.path, runs: runs) }
        if p.runs.count > 1 {
            // What is close together usually belongs together.
            var groups: [[Run]] = []
            for r in p.runs {
                if let last = groups.last?.last, r.new - (last.new + last.newCount) <= 3 { groups[groups.count - 1].append(r) } else { groups.append([r]) }
            }
            if groups.count == 1 { groups = p.runs.map { [$0] } }
            // Many places: halves first, so that one run can settle several of them.
            guard groups.count > 6 else { return groups.map(piece) }
            let half = groups.count / 2
            return [piece(groups[..<half].flatMap { $0 }), piece(groups[half...].flatMap { $0 })]
        }
        guard let r = p.runs.first, r.oldCount == 0, r.newCount >= 6, r.new + r.newCount <= new.count else { return [] }
        return blocks(Array(new[r.new..<r.new + r.newCount])).map { b in
            piece([Run(new: r.new + b.lowerBound, newCount: b.count, old: r.old, oldCount: 0)])
        }
    }

    /// Functions, or statements that stand on their own, told apart by their indentation. When the
    /// lines are one block, the blocks inside it.
    static func blocks(_ lines: [String]) -> [Range<Int>] {
        func indent(_ i: Int) -> Int? {
            lines[i].allSatisfy(\.isWhitespace) ? nil : lines[i].prefix { $0 == " " || $0 == "\t" }.count
        }
        let closing = #"^\s*([})\]]|(end|else|elif|except|finally|catch|then|fi|done|esac)\b)"#
        func continues(_ i: Int) -> Bool { lines[i].range(of: closing, options: .regularExpression) != nil }

        var span = 0..<lines.count
        while span.count >= 2 {
            guard let least = span.compactMap(indent).min() else { return [] }
            var out: [Range<Int>] = []
            var start: Int?
            var single = true
            for i in span where indent(i) == least && !continues(i) {
                // Lines such as `let a = 1`, attributes and comments stay with what follows them.
                let joins = single && start.map { s in !(s..<i).contains { indent($0) == nil } } ?? false
                if !joins {
                    if let s = start { out.append(s..<i) }
                    start = i
                }
                // One line, unless something deeper or a closing bracket follows it.
                let next = (i + 1..<span.upperBound).first { indent($0) != nil }
                single = next.map { indent($0) == least && !continues($0) } ?? true
            }
            if let s = start { out.append(s..<span.upperBound) }
            out = out.map { r in
                var end = r.upperBound
                while end > r.lowerBound + 1, indent(end - 1) == nil { end -= 1 }
                return r.lowerBound..<end
            }
            if out.count > 1 { return out }
            let inside = span.filter { (indent($0) ?? 0) > least }
            guard let first = inside.first, let last = inside.last, last - first >= 3, last - first + 1 < span.count else { return [] }
            span = first..<last + 1
        }
        return []
    }

    /// Where the changed lines of each file are, from `git diff -U0`, in the order of its files.
    static func runs(patch: String) -> [[Run]] {
        var out: [[Run]] = []
        // The rest of a hunk's lines, which can look like a header themselves.
        var body = 0
        for raw in patch.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            if body > 0, let c = raw.first, c == UInt8(ascii: "+") || c == UInt8(ascii: "-") { body -= 1; continue }
            if raw.starts(with: "diff --git ".utf8) { out.append([]); continue }
            guard raw.starts(with: "@@ ".utf8), !out.isEmpty else { continue }
            let parts = String(decoding: raw, as: UTF8.self).split(separator: " ")
            guard parts.count > 2 else { continue }
            func range(_ s: Substring) -> (Int, Int) {
                let n = s.dropFirst().split(separator: ",").compactMap { Int($0) }
                let count = n.count > 1 ? n[1] : 1
                // With no lines on this side git names the line before.
                return (count == 0 ? n.first ?? 0 : (n.first ?? 1) - 1, count)
            }
            let (old, oldCount) = range(parts[1]), (new, newCount) = range(parts[2])
            out[out.count - 1].append(Run(new: new, newCount: newCount, old: old, oldCount: oldCount))
            body = oldCount + newCount
        }
        return out
    }
}

/// One pull test at work. `run` blocks; `stop` may be called from anywhere.
final class PullRunner: @unchecked Sendable {
    struct Job {
        let worktree: String
        /// The project folder relative to the worktree.
        let subdir: String
        let projectPath: String
        let repo: String
        let baseBranch: String
        let baseCommit: String
        let command: String
        let setupCommand: String
        let copyFiles: [String]
        /// Its own folder for the copy; removed at the end.
        let copy: String
        let path: String
        var protected = true
        /// No new piece is started after this time (nil = depends on how long the check takes).
        var limit: Double?
        /// Seconds a run may take on top of four times the first one.
        var grace = 20.0
    }

    private let job: Job
    private let report: @Sendable (PullTest) -> Void
    private let lock = NSLock()
    private var stopped = false
    private var command: TaskSetup?
    private var result = PullTest()
    /// Lines of the changed files, now and before, as they are on disk.
    private var now: [String: [Data]] = [:]
    private var before: [String: [Data]] = [:]
    private var oldPaths: [String: String] = [:]
    private var isNew: Set<String> = []
    /// Written since the last reset. The clock keeps tools that go by the time of a file from
    /// taking two versions for the same.
    private var touched: Set<String> = []
    private var clock = Date()
    private var baseIndex: String { job.copy + ".index" }
    private var started = Date()

    /// Ends when the copy is gone.
    var task: Task<Void, Never>?

    init(_ job: Job, report: @escaping @Sendable (PullTest) -> Void) {
        self.job = job
        self.report = report
    }

    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func stop() {
        lock.lock()
        stopped = true
        let c = command
        lock.unlock()
        c?.stop()
    }

    /// The app is quitting and can't wait for it.
    func kill() {
        lock.lock()
        stopped = true
        let c = command
        lock.unlock()
        c?.kill()
    }

    func run() -> PullTest {
        started = Date()
        result.command = job.command
        result.protected = job.protected
        defer { removeCopy() }
        do { try work() } catch {
            result.state = isStopped ? .stopped : .failed
            result.output = error.localizedDescription
        }
        result.stage = ""
        result.waiting = 0
        result.seconds = Date().timeIntervalSince(started)
        return result
    }

    private struct Stopped: Error {}

    private func say(_ stage: String) {
        result.stage = stage
        result.seconds = Date().timeIntervalSince(started)
        report(result)
    }

    @discardableResult
    private func git(_ args: [String], in dir: String, env: [String: String] = [:]) throws -> String {
        let r = GitWorktree.run(["-c", "core.hooksPath=/dev/null"] + args, in: dir, path: job.path, env: env)
        guard r.ok else { throw GitWorktree.Failure(r.message) }
        return r.out
    }

    // MARK: The test

    private func work() throws {
        say("Reading the changes")
        let mergeBase = GitWorktree.run(["merge-base", "refs/heads/" + job.baseBranch, "HEAD"], in: job.worktree, path: job.path)
        let base = mergeBase.ok ? mergeBase.out.trimmingCharacters(in: .whitespacesAndNewlines) : job.baseCommit
        let tree = try GitWorktree.snapshot(job.worktree, path: job.path)
        result.tree = tree
        let files = try GitWorktree.changes(job.worktree, from: base, to: tree, path: job.path).files
        let runs = PullTest.runs(patch: try git(["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-M", "-U0", base, tree, "--"], in: job.worktree))
        guard runs.count == files.count else { throw GitWorktree.Failure("The changes could not be read.") }

        var queue: [PullTest.Piece] = []
        for (f, runs) in zip(files, runs) {
            var p = PullTest.Piece(path: f.path, whole: true, runs: runs)
            if let old = f.oldPath { oldPaths[f.path] = old }
            if f.status == .added { isNew.insert(f.path) }
            // Only its mode or its name changed, or it is empty.
            let bare = runs.isEmpty && !f.binary
            if bare || PullTest.isTest(f.path) || PullTest.isText(f.path) { p.verdict = .skipped; result.pieces.append(p) } else { queue.append(p) }
        }
        guard !queue.isEmpty else { result.state = .nothingToPull; return }

        try prepare(tree: tree, base: base)
        // What only changes comments is not taken out.
        queue = queue.compactMap { p in
            read(p.path)
            let (code, text) = parts(p)
            if !text.isEmpty { result.pieces.append(PullTest.Piece(path: p.path, runs: text, verdict: .skipped)) }
            guard !p.runs.isEmpty else { return p }
            return code.isEmpty ? nil : PullTest.Piece(path: p.path, whole: p.whole, runs: code)
        }
        guard !queue.isEmpty else { result.state = .nothingToPull; return }

        guard let first = try baseline() else { return }
        let limit = job.limit ?? min(1800, max(600, first * 15))
        let begin = Date()
        var outOfTime: Bool { Date().timeIntervalSince(begin) >= limit || result.tried >= 100 }

        if queue.count > 1 {
            say("Taking out all of it at once")
            if try passes(without: queue, after: first) {
                result.pieces += queue.map { p in var p = p; p.verdict = .unnoticed; return p }
                result.together = true
                result.state = .done
                return
            }
        }
        var held = false
        while !queue.isEmpty, !outOfTime {
            queue.sort { $0.size > $1.size }
            var p = queue.removeFirst()
            result.waiting = queue.count + 1
            say("Taking out \((p.path as NSString).lastPathComponent)" + (p.whole ? "" : ", \(p.size) line\(p.size == 1 ? "" : "s")"))
            if try passes(without: [p], after: first) {
                p.verdict = .unnoticed
                result.pieces.append(p)
            } else {
                held = true
                p.verdict = .held
                result.pieces.append(p)
                let lines = (now[p.path] ?? []).map { String(decoding: $0, as: UTF8.self) }
                queue += PullTest.split(p, new: lines).filter { parts($0).code.isEmpty == false }
            }
        }
        // A piece that was taken out as part of a larger one is held already.
        result.pieces += queue.filter(\.whole).map { p in var p = p; p.verdict = .untried; return p }
        let left = !queue.isEmpty
        result.waiting = 0

        if result.unnoticed.count > 1 {
            say("Taking out everything that was not missed")
            result.together = try passes(without: result.unnoticed, after: first)
        } else if !result.unnoticed.isEmpty { result.together = true }
        if held {
            say("Running the check once more with everything in place")
            result.shaky = try !passes(without: [], after: first)
        }
        result.state = left ? .outOfTime : .done
    }

    /// The changed lines that do something, and those that are only comments or empty.
    private func parts(_ p: PullTest.Piece) -> (code: [PullTest.Run], text: [PullTest.Run]) {
        let new = now[p.path] ?? [], old = before[p.path] ?? []
        func lines(_ all: [Data], _ start: Int, _ count: Int) -> [String] {
            start + count <= all.count ? all[start..<start + count].map { String(decoding: $0, as: UTF8.self) } : ["?"]
        }
        let isText = p.runs.map { PullTest.isComment(lines(new, $0.new, $0.newCount) + lines(old, $0.old, $0.oldCount)) }
        return (zip(p.runs, isText).filter { !$1 }.map(\.0), zip(p.runs, isText).filter(\.1).map(\.0))
    }

    /// Runs the check with everything in place, and says how long it takes. nil = it does not pass.
    private func baseline() throws -> Double? {
        for fresh in [false, true] {
            if fresh {
                // Build output that was copied may only work in its old folder.
                say("The check fails in the copy. Making a clean one")
                try startOver()
            }
            say("Running the check with everything in place")
            let start = Date()
            let (ok, output) = check(timeout: 900)
            if isStopped { throw Stopped() }
            if ok {
                try reset()
                return Date().timeIntervalSince(start)
            }
            result.output = output
        }
        result.state = .checkFails
        return nil
    }

    private func passes(without pieces: [PullTest.Piece], after first: Double) throws -> Bool {
        for (path, list) in Dictionary(grouping: pieces, by: \.path) { try takeOut(path, list) }
        // Without a piece the program may never end.
        let (ok, _) = check(timeout: job.grace + first * 4)
        if isStopped { throw Stopped() }
        if !pieces.isEmpty { result.tried += 1 }
        try reset()
        return ok
    }

    private func check(timeout: Double) -> (ok: Bool, output: String) {
        run(job.command, timeout: timeout)
    }

    private func run(_ text: String, timeout: Double) -> (ok: Bool, output: String) {
        let c = TaskSetup()
        lock.lock()
        if stopped { lock.unlock(); return (false, "") }
        command = c
        lock.unlock()
        let late = DispatchWorkItem { c.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
        let output = LastOutput()
        let code = c.runCommand(job.protected ? guarded(text) : text, in: folder) { output.text = $0 }
        late.cancel()
        let end = c.isStopped ? "\n(stopped after \(Int(timeout)) seconds)" : "\n(exit \(code))"
        return (code == 0 && !c.isStopped, String(output.text.suffix(3000)) + end)
    }

    /// The part that is missing may be the one that keeps the program from deleting something, so
    /// the check can only write to the copy, to temporary files and to the caches of build tools.
    private func guarded(_ text: String) -> String {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") else { return text }
        // Not `resolvingSymlinksInPath`: that leaves out /private, and the rule would match nothing.
        func real(_ p: String) -> String {
            guard let r = realpath(p, nil) else { return p }
            defer { free(r) }
            return String(cString: r)
        }
        func rule(_ p: String) -> String { "(subpath \"" + p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\")" }
        let home = real(NSHomeDirectory())
        let caches = ["Library/Caches", "Library/Developer", "Library/Logs", "Library/org.swift.swiftpm", ".cache", ".npm", ".swiftpm", ".gradle", ".cargo/registry"]
        let profile = "(version 1)(allow default)(deny file-write* \([home, real(job.repo), real(job.projectPath), real(job.worktree)].map(rule).joined()))"
            + "(allow file-write* \(([real(job.copy)] + caches.map { home + "/" + $0 }).map(rule).joined()))"
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        // Swift packages start a sandbox of their own, which macOS does not allow inside another one.
        let tools = job.copy + ".bin"
        try? FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: true)
        let swift = """
        #!/bin/sh
        PATH=$BACKROOM_PATH
        case $1 in build|test|run|package) command=$1; shift; exec swift "$command" --disable-sandbox "$@";; esac
        exec swift "$@"

        """
        try? swift.write(toFile: tools + "/swift", atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tools + "/swift")
        let start = "export BACKROOM_PATH=\"$PATH\"; PATH=\(quoted(tools)):\"$PATH\"\n"
        return "/usr/bin/sandbox-exec -p \(quoted(profile)) /bin/zsh -c \(quoted(start + text))"
    }

    // MARK: The copy

    private var folder: String { job.subdir.isEmpty ? job.copy : job.copy + "/" + job.subdir }

    /// A second worktree with the same files, also those git ignores, such as dependencies and
    /// build output. The task's own folder is only read.
    private func prepare(tree: String, base: String) throws {
        say("Making a copy")
        removeCopy()
        try addCopy()
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: job.worktree) where name != ".git" {
            if isStopped { throw Stopped() }
            // On a Mac this shares the data until one side changes it.
            try? fm.copyItem(atPath: job.worktree + "/" + name, toPath: job.copy + "/" + name)
        }
        try git(["read-tree", tree], in: job.copy)
        try git(["read-tree", base], in: job.copy, env: ["GIT_INDEX_FILE": baseIndex])
        _ = GitWorktree.run(["update-index", "-q", "--refresh"], in: job.copy, path: job.path)
        try reset()
    }

    private func addCopy() throws {
        try FileManager.default.createDirectory(atPath: (job.copy as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try git(["worktree", "add", "--detach", "--no-checkout", job.copy, "HEAD"], in: job.worktree)
    }

    /// The copy without anything git ignores, set up like a new task.
    private func startOver() throws {
        try git(["clean", "-fdxq"], in: job.copy)
        try reset()
        _ = GitWorktree.copyLocalFiles(job.copyFiles, from: job.projectPath, to: folder, path: job.path)
        guard !job.setupCommand.isEmpty else { return }
        let (ok, output) = run(job.setupCommand, timeout: 900)
        if isStopped { throw Stopped() }
        guard ok else { throw GitWorktree.Failure("The setup command failed in the copy: \(job.setupCommand)\n\n\(output)") }
        try reset()
    }

    private func removeCopy() {
        let fm = FileManager.default
        try? fm.removeItem(atPath: baseIndex)
        try? fm.removeItem(atPath: job.copy + ".bin")
        try? fm.removeItem(atPath: job.copy)
        // The folder is gone; this only takes it off git's list.
        _ = GitWorktree.run(["worktree", "remove", job.copy], in: job.repo, path: job.path)
    }

    private func read(_ path: String) {
        func lines(_ file: String) -> [Data] {
            guard (try? FileManager.default.attributesOfItem(atPath: file))?[.type] as? FileAttributeType == .typeRegular,
                  let data = FileManager.default.contents(atPath: file) else { return [] }
            return Self.lines(data)
        }
        now[path] = lines(job.copy + "/" + path)
        guard !isNew.contains(path) else { return }
        let old = oldPaths[path] ?? path, folder = job.copy + ".old/"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        _ = try? git(["checkout-index", "-f", "--prefix=" + folder, "--", old], in: job.copy, env: ["GIT_INDEX_FILE": baseIndex])
        before[path] = lines(folder + old)
    }

    /// With their line ends, so that joining them gives the same file.
    static func lines(_ data: Data) -> [Data] {
        var out: [Data] = [], start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A).map { $0 + 1 } ?? data.endIndex
            out.append(Data(data[start..<end]))
            start = end
        }
        return out
    }

    private func takeOut(_ path: String, _ pieces: [PullTest.Piece]) throws {
        let fm = FileManager.default, file = job.copy + "/" + path
        // A file as a whole keeps its changed comments, unless it is new, renamed or not text.
        if pieces.contains(where: \.whole), isNew.contains(path) || oldPaths[path] != nil || (now[path] ?? []).isEmpty || (before[path] ?? []).isEmpty {
            touched.insert(path)
            try? fm.removeItem(atPath: file)
            guard !isNew.contains(path) else { return }
            let old = oldPaths[path] ?? path
            touched.insert(old)
            try git(["checkout-index", "-f", "--", old], in: job.copy, env: ["GIT_INDEX_FILE": baseIndex])
            tick(old)
            return
        }
        var lines = now[path] ?? []
        let old = before[path] ?? []
        for r in pieces.flatMap(\.runs).sorted(by: { $0.new > $1.new }) {
            guard r.new + r.newCount <= lines.count, r.old + r.oldCount <= old.count else { throw GitWorktree.Failure("\(path) could not be read.") }
            lines.replaceSubrange(r.new..<r.new + r.newCount, with: old[r.old..<r.old + r.oldCount])
        }
        touched.insert(path)
        // Into the same file: it keeps its permissions.
        guard let handle = FileHandle(forWritingAtPath: file) else { throw GitWorktree.Failure("\(path) could not be written.") }
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: lines.reduce(into: Data()) { $0.append($1) })
        tick(path)
    }

    private func tick(_ path: String) {
        clock = max(Date(), clock.addingTimeInterval(1))
        try? FileManager.default.setAttributes([.modificationDate: clock], ofItemAtPath: job.copy + "/" + path)
    }

    /// Puts everything back, also what the check itself changed. Files git ignores stay.
    private func reset() throws {
        let fm = FileManager.default
        let known = touched.isEmpty ? [] : Set(try git(["ls-files", "-z", "--"] + touched.sorted(), in: job.copy).split(separator: "\0").map(String.init))
        for p in touched where !known.contains(p) { try? fm.removeItem(atPath: job.copy + "/" + p) }
        try git(["checkout-index", "-q", "-u", "-f", "-a"], in: job.copy)
        try git(["clean", "-fdq"], in: job.copy)
        for p in touched where known.contains(p) { tick(p) }
        if !touched.isEmpty { _ = GitWorktree.run(["update-index", "-q", "--refresh"], in: job.copy, path: job.path) }
        touched = []
    }
}
