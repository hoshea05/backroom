import Foundation

/// How long Triage waits before it speaks up by itself (tests use less).
struct FollowPace {
    /// How often Backroom looks at the tasks. That costs nothing.
    var tick = 20.0
    /// A task that goes on without anything special is worth a word this often.
    var progress = 600.0
    /// After a finished part Triage tells sooner, but not one part right after the other.
    var part = 180.0
    /// The owner gets this long to answer a question they see anyway.
    var question = 60.0
    /// No sign of life from a task that should be working.
    var quiet = 600.0
}

/// What the owner has heard about a task at work.
struct Followed: Equatable {
    var told: Date
    var words: String?
    var part: Int
    /// The question that waits, and since when.
    var question: String?
    var askedAt: Date?
    var toldQuestion = false
    var toldQuiet = false
}

// MARK: - Triage speaks up: progress, trouble and results, without being asked

extension AppStore {
    /// The owner came back to a project, or Backroom was started: what ended or stopped meanwhile?
    func catchUp(_ id: UUID) {
        for t in allTasks where t.projectID == id && t.isOpen { taskMoved(t.id) }
    }

    func watchTasks() {
        Task { @MainActor [weak self] in
            var last = Date()
            while let tick = self?.followPace.tick {
                try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
                guard let self else { return }
                // The Mac was asleep, and so was the work.
                if Date().timeIntervalSince(last) > tick * 3 { self.sessions.values.forEach { $0.lastEvent = Date() } }
                last = Date()
                for t in self.allTasks where t.fromChat == true && t.phase == .active { self.follow(t) }
            }
        }
    }

    /// Looks at one task and tells Triage when the owner should hear of it.
    func follow(_ t: WorkTask, now: Date = Date()) {
        guard let s = liveTaskSession(t) else { return }
        let words = lastWords(of: s), part = t.plan?.current ?? 0
        guard var f = followed[t.id] else {
            if [.working, .needsYou].contains(taskState(t)) { followed[t.id] = Followed(told: now, words: words, part: part) }
            return
        }
        defer { if followed[t.id] != nil { followed[t.id] = f } }
        let say = self.say(in: t.projectID)
        switch taskState(t) {
        case .needsYou:
            guard let ask = s.pending.first else { return }
            if f.question != ask.id { f.question = ask.id; f.askedAt = now; f.toldQuestion = false }
            guard !f.toldQuestion, now.timeIntervalSince(f.askedAt ?? now) >= followPace.question else { return }
            f.toldQuestion = true
            f.told = now
            tell(t, .stuck, say("waits for an answer of the owner, who sees the question below the chat:", "在等用户回答，问题就显示在对话下面：") + "\n" + Self.wording(ask, say))
        case .working:
            f.question = nil
            let since = now.timeIntervalSince(f.told), silent = now.timeIntervalSince(max(s.lastEvent, s.turnStart ?? s.lastEvent))
            if silent < followPace.quiet { f.toldQuiet = false }
            // The project's check says nothing until it has ended.
            if silent >= followPace.quiet, partJobs[t.id] == nil {
                guard !f.toldQuiet else { return }
                f.toldQuiet = true
                f.told = now
                let minutes = Int(silent / 60)
                let runs = String(s.processes.map { "\($0.name) \($0.summary)" }.joined(separator: "; ").prefix(300))
                var text = say("has shown no sign of life for \(minutes) minutes.", "已经 \(minutes) 分钟没有动静了。")
                if !runs.isEmpty { text += say(" Running since then: \(runs)", "这段时间在运行：\(runs)") }
                tell(t, .stuck, text + say(" The owner can stop it on the task's own page.", " 用户可以在任务自己的页面上停掉它。"))
            } else if part > f.part && since >= followPace.part || since >= followPace.progress && words != f.words {
                // Nobody would read it now; the end is told in any case.
                guard !ownerIsAway(t.projectID) else { return }
                f.told = now
                f.words = words
                f.part = part
                if let words { updateTask(t.id) { $0.lastWords = String(words.prefix(1500)) } }
                var text = say("is at work and has made progress.", "正在做，有了进展。")
                if let plan = t.plan, plan.parts.count > 1, let p = plan.part {
                    text += say(" It is at part \(plan.current + 1) of \(plan.parts.count): \(p.title).", "做到第 \(plan.current + 1) 部分，共 \(plan.parts.count) 部分：\(p.title)。")
                }
                if let words { text += "\n" + say("Its last words:", "它最后说的：") + "\n\(words.suffix(1200))" }
                tell(t, .progress, text)
            }
        default:
            followed[t.id] = nil
        }
    }

    /// The last thing an agent said, without the data in it.
    func lastWords(of s: ClaudeSession) -> String? {
        s.items.reversed().lazy.compactMap { item -> String? in
            guard case .assistant(_, let text) = item else { return nil }
            let shown = TaskPlan.visible(text)
            return shown.isEmpty ? nil : shown
        }.first
    }

    /// A question or a permission in words.
    private static func wording(_ ask: PermissionRequest, _ say: Say) -> String {
        guard ask.toolName == "AskUserQuestion" else {
            return say("It wants to use \(ask.toolName): ", "它想用 \(ask.toolName)：") + String(ask.detail.prefix(400))
                + (ask.reason.isEmpty ? "" : "\n" + say("Why Backroom asks: ", "Backroom 为什么要问：") + ask.reason)
        }
        return AskUserQuestion.parse(ask.input).map { q in
            "\(q.text)\n" + q.options.map { "- \($0.label)" + ($0.detail.isEmpty ? "" : ": \($0.detail)") }.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private func tell(_ t: WorkTask, _ kind: TaskReport.Kind, _ text: String) {
        // The owner is looking at the task itself.
        if selection == .task(project: t.projectID, id: t.id) { return }
        add(TaskReport(id: t.id, kind: kind, text: say(in: t.projectID)("Task [\(t.shortID)] “\(t.title)” ", "任务 [\(t.shortID)] “\(t.title)”") + text, state: taskState(t)), in: t.projectID)
    }

    /// Only the latest news about a task waits for Triage to be free.
    func add(_ report: TaskReport, in project: UUID) {
        reports[project, default: []].removeAll { $0.id == report.id && ($0.kind != .ended || report.kind == .ended) }
        reports[project, default: []].append(report)
        sendReports(project)
    }

    /// Triage has said something the owner did not ask for.
    func spokeUp(_ id: UUID, _ text: String) {
        guard !Dispatch.visible(text).isEmpty else { return }
        // Its chat is on screen on every page of the project.
        if page == id, !threadFull { return }
        triageUnread.insert(id)
    }
}
