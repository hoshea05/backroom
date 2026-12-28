import Foundation

/// A project's week on one page, put together from what Backroom and git know. No model writes it,
/// so nothing in it is made up; the owner edits the draft.
struct WeekReport: Sendable {
    struct Done: Sendable {
        let title: String
        let date: Date
        let commit: String?
        /// What the agent said last, if the commit says nothing more than the title.
        let words: String?
        let created: Date
        /// Its conversations, to find what it cost.
        let sessions: Set<String>
    }
    struct Open: Sendable { let title: String; let state: TaskState; let parts: (now: Int, all: Int)? }
    struct Change: Equatable {
        var files: [String] = []
        var added = 0, removed = 0
        var body = ""
    }

    let project: String
    let path: String
    let branch: String?
    let start: Date
    let end: Date
    let done: [Done]
    let open: [Open]
    /// Closed with an answer instead of changes, e.g. something that was looked up.
    let answered: [(title: String, words: String?)]
    let discarded: [String]
    /// Chinese when the project or one of its tasks has a Chinese name.
    let chinese: Bool
    let projectID: UUID

    private static let mostItems = 12

    /// The week `date` is in, Monday to Sunday.
    static func week(of date: Date) -> (start: Date, end: Date) {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .autoupdatingCurrent
        let w = cal.dateInterval(of: .weekOfYear, for: date)!
        return (w.start, w.end)
    }

    // MARK: The draft

    /// Asks git and reads the cost record; not for the main thread.
    func draft(git path: String) -> String {
        let zh = chinese
        func say(_ cn: String, _ en: String) -> String { zh ? cn : en }
        let changes = done.map { $0.commit.flatMap { Self.change($0, in: self.path, path: path) } }
        let others = otherCommits(git: path)
        let began = TurnLog.began()

        let all = TurnLog.read(from: min(start, done.map(\.created).min() ?? start), to: end)
        let costs = done.map { t in all.filter { $0.session.map(t.sessions.contains) == true }.reduce(0) { $0 + $1.cost } }

        var lines = ["# \(project) " + say("周报", "weekly report"), "", "\(day(start)) – \(day(end.addingTimeInterval(-1)))", ""]
        var sum = [say("完成 \(done.count) 个任务", "\(done.count) task\(done.count == 1 ? "" : "s") finished")]
        let known = changes.compactMap { $0 }
        if !known.isEmpty {
            let files = Set(known.flatMap(\.files)).count, added = known.reduce(0) { $0 + $1.added }, removed = known.reduce(0) { $0 + $1.removed }
            sum.append(say("改了 \(files) 个文件（+\(added) −\(removed) 行）", "\(files) file\(files == 1 ? "" : "s") changed (+\(added) −\(removed) lines)"))
        }
        if !open.isEmpty { sum.append(say("还有 \(open.count) 个开着", "\(open.count) still open")) }
        lines += [sum.joined(separator: say("，", ", ")) + say("。", "."), ""]

        lines += ["## " + say("做完的", "Finished"), ""]
        if done.isEmpty { lines.append(say("这一周没有合并任务。", "No task was merged this week.")) }
        for (i, t) in done.enumerated().prefix(Self.mostItems) {
            let change = changes[i]
            var facts = [day(t.date)]
            if let change {
                facts.append(say("\(change.files.count) 个文件，+\(change.added) −\(change.removed)", "\(change.files.count) file\(change.files.count == 1 ? "" : "s"), +\(change.added) −\(change.removed)"))
            }
            if costs[i] >= 0.01 { facts.append(say("约 ", "about ") + CostsView.money(costs[i])) }
            lines.append("- **\(t.title)** (\(facts.joined(separator: say("，", ", "))))")
            // Two spaces at the end of a line keep the next one apart.
            func more(_ line: String) { lines[lines.count - 1] += "  "; lines.append("  " + line) }
            if let change, !change.body.isEmpty { more(Self.short(change.body)) }
            else if let words = t.words.map(Self.short), !words.isEmpty { more(say("它最后说：", "Its last words: ") + words) }
            if let files = change?.files, !files.isEmpty {
                more(files.prefix(4).map { "`\($0)`" }.joined(separator: " ") + (files.count > 4 ? say(" 等", " and more") : ""))
            }
        }
        if done.count > Self.mostItems { lines.append(say("- 另外 \(done.count - Self.mostItems) 个", "- and \(done.count - Self.mostItems) more")) }

        if !open.isEmpty {
            // How things stood at the end of an earlier week is not known.
            lines += ["", "## " + (end > Date() ? say("还开着的", "Still open") : say("到今天还开着的", "Still open today")), ""]
            for t in open.prefix(Self.mostItems) {
                lines.append("- \(t.title) (\(state(t.state))\(t.parts.map { say("，第 \($0.now) 段，共 \($0.all) 段", ", part \($0.now) of \($0.all)") } ?? ""))")
            }
            if open.count > Self.mostItems { lines.append(say("- 另外 \(open.count - Self.mostItems) 个", "- and \(open.count - Self.mostItems) more")) }
        }
        if !answered.isEmpty {
            lines += ["", "## " + say("查清楚的", "Looked into"), ""] + answered.prefix(Self.mostItems).map { t in
                "- " + t.title + (t.words.map(Self.short).map { $0.isEmpty ? "" : say("：", ": ") + $0 } ?? "")
            }
        }
        if !discarded.isEmpty {
            lines += ["", "## " + say("放弃的", "Discarded"), ""] + discarded.prefix(Self.mostItems).map { "- " + $0 }
        }
        if !others.isEmpty {
            lines += ["", "## " + say("任务以外的提交", "Commits outside tasks"), ""] + others.prefix(8).map { "- " + $0 }
            if others.count > 8 { lines.append(say("- 另外 \(others.count - 8) 个", "- and \(others.count - 8) more")) }
        }
        let cost = all.filter { $0.project == projectID && $0.end >= start }.reduce(0) { $0 + $1.cost }
        if cost > 0 {
            var text = say("约 ", "About ") + CostsView.money(cost) + say("，按设置里的单价估算。", ", estimated with the prices in Settings.")
            if let began, began > start { text += say("从 \(day(began)) 才开始记录。", " Recorded only since \(day(began)).") }
            lines += ["", "## " + say("花费", "Cost"), "", text]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func state(_ s: TaskState) -> String {
        guard chinese else { return s.label.lowercased() }
        switch s {
        case .waiting: return "还没开始"
        case .proHold: return "等你选模型"
        case .working, .settingUp: return "正在做"
        case .needsYou: return "等你回答"
        case .ready: return "等你看"
        case .interrupted: return "中断了"
        case .setupFailed: return "没能开始"
        default: return s.label
        }
    }

    private func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: chinese ? "zh_CN" : "en_US")
        f.dateFormat = chinese ? "M月d日" : "MMM d"
        return f.string(from: d)
    }

    /// The first line that says something, without Markdown marks and not longer than a sentence or two.
    static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("|") } ?? ""
        let plain = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "#>-* "))
        return plain.count > 140 ? plain.prefix(140) + "…" : plain
    }

    // MARK: Git

    static func change(_ commit: String, in dir: String, path: String) -> Change? {
        let r = GitWorktree.run(["-c", "core.quotePath=false", "show", "--no-renames", "--numstat", "--format=%b%x00", commit], in: dir, path: path)
        guard r.ok, let cut = r.out.firstIndex(of: "\0") else { return nil }
        var c = Change(body: r.out[..<cut].trimmingCharacters(in: .whitespacesAndNewlines))
        for line in r.out[cut...].dropFirst().split(separator: "\n") {
            let f = line.split(separator: "\t", maxSplits: 2)
            guard f.count == 3 else { continue }
            c.added += Int(f[0]) ?? 0; c.removed += Int(f[1]) ?? 0
            c.files.append(String(f[2]))
        }
        return c
    }

    /// Commits on the project's branch in this week that no task made, newest first.
    private func otherCommits(git path: String) -> [String] {
        let iso = ISO8601DateFormatter(), mine = Set(done.compactMap(\.commit))
        let r = GitWorktree.run(["log", branch ?? "HEAD", "--no-merges", "--since=" + iso.string(from: start), "--until=" + iso.string(from: end.addingTimeInterval(-1)),
                                 "--format=%H%x09%s", "--", "."], in: self.path, path: path)
        guard r.ok else { return [] }
        return r.out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 1)
            return f.count == 2 && !mine.contains(String(f[0])) ? String(f[1]) : nil
        }
    }
}

extension AppStore {
    /// What Backroom knows about a project's week.
    func weekReport(_ project: Project, of date: Date) -> WeekReport {
        let (start, end) = WeekReport.week(of: date)
        let all = allTasks.filter { $0.projectID == project.id }
        func closed(_ phase: WorkTask.Phase) -> [WorkTask] {
            all.filter { t in t.phase == phase && t.closedAt.map { $0 >= start && $0 < end } == true }.sorted { $0.closedAt! < $1.closedAt! }
        }
        let done = closed(.merged), open = all.filter { $0.isOpen && $0.createdAt < end }, discarded = closed(.discarded)
        let base = setup(project.id).baseBranch
        return WeekReport(
            project: project.name, path: project.path, branch: base.isEmpty ? nil : base, start: start, end: end,
            done: done.map { t in
                .init(title: t.title, date: t.closedAt!, commit: t.mergedCommit, words: t.lastWords,
                      created: t.createdAt, sessions: Set(t.conversations.map(\.id)))
            },
            open: open.map { t in .init(title: t.title, state: taskState(t), parts: t.plan.map { ($0.current + 1, $0.parts.count) }) },
            answered: discarded.filter { $0.answered == true }.map { ($0.title, $0.lastWords) },
            discarded: discarded.filter { $0.answered != true }.map(\.title),
            chinese: ([project.name] + all.map(\.title)).contains { $0.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } },
            projectID: project.id)
    }
}
