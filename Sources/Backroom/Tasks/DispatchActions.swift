import Foundation

// MARK: - Triage, the project's chat, hands out work and hears how it ended

extension AppStore {
    /// Tasks from the chat that work at the same time in one project; the next ones wait.
    static let atOnce = 2
    /// New tasks from one answer; a longer list is a model that lost its way.
    static let maxNew = 8
    /// How often the chat may send a task back before the owner has said something.
    static let maxSentBack = 2
    /// How many tasks it may start by itself (a review, a missing step) before the owner has said something.
    static let maxAlone = 3

    // MARK: The chat

    /// The project's chat; a new, empty one when the project has none yet.
    func chatSelection(_ id: UUID) -> Selection {
        if let old = triageSelection(id) { return old }
        if let (token, _) = triageTokens.first(where: { $0.value == id }) { return .newTask(project: id, token: token) }
        let token = UUID()
        triageTokens[token] = id
        return .newTask(project: id, token: token)
    }

    /// Turns to the project's chat. `message` is sent there when given.
    func openChat(_ id: UUID, message: String? = nil) {
        guard project(id) != nil, id != Self.general.id else { return }
        let sel = chatSelection(id)
        selection = sel
        ownerIsHere(id)
        catchUp(id)
        guard let text = message, let s = session(for: sel) else { return }
        guard let provider = s.sendConfig?()?.provider else {
            notice = noKeyMessage
            return
        }
        s.sendWhenLoaded(text, provider: provider)
    }

    /// The owner did something in this project: waiting tasks may start.
    func ownerIsHere(_ id: UUID) {
        ownerSeen[id] = Date()
        startedAlone[id] = nil
        startWaiting(id)
    }

    func ownerIsAway(_ id: UUID) -> Bool {
        ownerSeen[id].map { Date().timeIntervalSince($0) > Double(aloneMinutes * 60) } ?? true
    }

    /// What the chat has to know with every message.
    func chatContext(_ id: UUID) -> String {
        func line(_ t: WorkTask) -> String {
            let badge = board(id).numbers[Board.key(t.id)].map { "#\($0) " } ?? ""
            var out = "- \(badge)[\(t.shortID)] \(t.title): \(taskState(t).label)"
            if let c = taskChanges[t.id], !c.files.isEmpty { out += ", \(c.files.count) files changed, not merged yet" }
            let first = blockers(t).map { "\u{201C}\($0.title)\u{201D}" }
            if t.queued == true, !first.isEmpty { out += ", waits until \(first.joined(separator: " and ")) is merged" }
            if t.proHold == true { out += ", waits for the owner's OK to use Pro" }
            return out
        }
        let open = tasks(in: id, open: true), closed = tasks(in: id, open: false).prefix(5)
        return (["Open tasks now:" + (open.isEmpty ? " none" : "")] + open.map(line)
                + (closed.isEmpty ? [] : ["Closed last:"] + closed.map(line))
                + boardContext(id)
                + (teamDrafts[id] == nil ? [] : ["The setup you proposed waits for the owner."])).joined(separator: "\n")
    }

    // MARK: Handing out

    /// The chat has ended a turn: start what it handed out.
    func takeWork(_ id: UUID, from s: ClaudeSession) {
        let alone = reportTurns.remove(id) != nil
        // What it did not make a task of goes back to Later. Not a card whose message it has yet to read.
        let read = readCards(id, by: s)
        var creating = false
        defer { if !creating { takeBack(read, in: id) } }
        if alone { spokeUp(id, s.turnText) }
        // Stopped or failed: the owner did not want it to go on.
        guard s.turnOutcome == .finished || s.turnOutcome == .wrappedUp else { return }
        // Asked once to fill it; an empty board is an answer too.
        if boards[id] == nil { changeBoard(id) { _ in } }
        guard var work = s.takeWork() else { return }
        for note in work.notes { addNote(note, to: id) }
        for m in work.messages { passOn(m, in: id, alone: alone, from: s) }
        if alone, !work.tasks.isEmpty {
            let room = max(0, Self.maxAlone - (startedAlone[id] ?? 0))
            if work.tasks.count > room {
                s.items.append(.note(text: "Not started without you: " + work.tasks.dropFirst(room).map { "“\($0.title)”" }.joined(separator: ", ")
                                     + ". Say “go on” if you want that."))
                work.tasks = Array(work.tasks.prefix(room))
            }
            startedAlone[id] = (startedAlone[id] ?? 0) + work.tasks.count
        }
        creating = true
        Task {
            defer { takeBack(read, in: id) }
            if !work.tasks.isEmpty { await createTasks(work.tasks, in: id, from: s) }
            // Afterwards: it may set the date of a task that is new.
            if !work.board.isEmpty { takeBoard(work.board, in: id, from: s) }
        }
    }

    private func createTasks(_ items: [Dispatch.Item], in id: UUID, from s: ClaudeSession) async {
        guard let project = project(id) else { return }
        let folder = project.path
        let result = await Task.detached { Result { try GitWorktree.inspect(folder, path: ClaudeSession.loginPath) } }.value
        guard case .success(let repo) = result else {
            if case .failure(let e) = result { s.items.append(.note(text: "The work could not be started: \(e.localizedDescription)")) }
            return
        }
        guard let base = ([project.baseBranch, repo.current].compactMap { $0 }.first { repo.branches.contains($0) }) ?? repo.branches.first else {
            s.items.append(.note(text: "The work could not be started: this repository has no local branch to start from."))
            return
        }
        if items.count > Self.maxNew {
            s.items.append(.note(text: "Only the first \(Self.maxNew) of \(items.count) tasks were started. Ask for the others when these are done."))
        }
        for item in Dispatch.ordered(Array(items.prefix(Self.maxNew))) {
            let role = item.role.map { WorkTask.Role(rawValue: TeamRole.slug($0)) }
            let known = role.flatMap { r in helpers(in: id).first { $0.role == r }?.role } ?? .coder
            // Only what comes before it can hold it up, so two tasks cannot wait for each other.
            let after = item.after.compactMap { openTask($0, in: id)?.id }
            var request = item.request
            if let about = item.about.flatMap({ openTask($0, in: id) }), about.phase == .active {
                request += "\n\nThe work to look at is “\(about.title)”, not merged yet. It is in another folder, where you change nothing: \(about.worktree)\n"
                    + "See it with: git -C '\(about.worktree)' diff \(about.baseCommit)\nFiles that are new and not committed: git -C '\(about.worktree)' status --short\n"
                    + "It was asked: \(about.request)"
            }
            if let error = createTask(in: project, repo: repo, request: request, base: base, effort: s.effort, thinking: s.fixedThinking,
                                      model: item.model, role: known, taken: Set(repo.branches), fromChat: true,
                                      title: item.title, after: after, holdForPro: holdsForPro(item.model)) {
                s.items.append(.note(text: "The work could not be started: \(error)"))
                return
            }
            if let t = allTasks.last { linkBoard(t) }
        }
        startWaiting(id)
    }

    /// An open task by its card number (#12), its short id or its title; the newest when two have the same.
    private func openTask(_ name: String, in id: UUID) -> WorkTask? {
        let name = name.trimmingCharacters(in: CharacterSet(charactersIn: "[] #"))
        let open = tasks(in: id, open: true)
        if let n = Board.number(name), let t = open.first(where: { board(id).numbers[Board.key($0.id)] == n }) { return t }
        return open.first { $0.shortID == name.lowercased() || $0.id.uuidString.lowercased() == name.lowercased() }
            ?? open.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func passOn(_ m: Dispatch.Message, in id: UUID, alone: Bool, from s: ClaudeSession) {
        let t = openTask(m.task, in: id)
        // Not at work yet: it starts with the addition.
        if let t, t.phase == .setup {
            updateTask(t.id) { $0.request += "\n\nAdded later: " + m.text }
            return
        }
        guard let t, let work = taskSession(t.id), let provider = work.sendConfig?()?.provider else {
            s.items.append(.note(text: "Not passed on: there is no open task “\(m.task)”."))
            return
        }
        if alone, (t.sentBack ?? 0) >= Self.maxSentBack {
            s.items.append(.note(text: "“\(t.title)” was sent back \(Self.maxSentBack) times already. It waits for you."))
            return
        }
        updateTask(t.id) { $0.sentBack = alone ? ($0.sentBack ?? 0) + 1 : 0 }
        let text = (alone ? "From the project's chat, after a look at your work: " : "From the owner, through the project's chat: ") + m.text
        work.sendWhenLoaded(text, provider: provider, stretch: alone ? .next : .owner)
    }

    // MARK: Waiting tasks

    /// Open tasks that have to be closed before this one starts.
    func blockers(_ t: WorkTask) -> [WorkTask] { (t.after ?? []).compactMap { task($0) }.filter(\.isOpen) }

    /// Starts waiting tasks, oldest first, while there is room and the owner has been here lately.
    func startWaiting(_ id: UUID) {
        guard !ownerIsAway(id) else { return }
        let open = allTasks.filter { $0.projectID == id && $0.isOpen }
        var room = Self.atOnce - open.filter { $0.fromChat == true && [.working, .settingUp].contains(taskState($0)) }.count
        for t in open where t.queued == true && t.proHold != true && room > 0 && blockers(t).isEmpty {
            room -= 1
            startNow(t.id)
        }
    }

    func startNow(_ id: UUID) {
        guard task(id)?.queued == true else { return }
        updateTask(id) { $0.queued = nil }
        setUpTask(id)
    }

    // MARK: Reports

    /// States in which a task does not go on by itself.
    static let resting: Set<TaskState> = [.ready, .interrupted, .setupFailed]

    /// A task's state changed: there may be room for the next one, and the chat has to hear of an end.
    func taskMoved(_ id: UUID) {
        guard let t = task(id) else { return }
        // Later: this can run in the middle of a change to the list of tasks.
        Task { @MainActor in self.startWaiting(t.projectID) }
        guard t.fromChat == true, Self.resting.contains(taskState(t)) else { return }
        // It may go on by itself, with the next part or a check.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(reportDelay * 1_000_000_000))
            await self.report(id)
        }
    }

    private func report(_ id: UUID) async {
        func ended() -> (WorkTask, TaskState, Int)? {
            guard let t = task(id), partJobs[id] == nil, !taskBusy.contains(id) else { return nil }
            let state = taskState(t), turn = state == .setupFailed ? -1 : t.turns ?? 0
            return Self.resting.contains(state) && t.reported != turn ? (t, state, turn) : nil
        }
        guard ended() != nil else { return }
        await loadChanges(id)
        guard let (t, state, turn) = ended() else { return }
        // Stopped by hand: the chat must not send it back to work.
        if state == .ready, liveTaskSession(t)?.turnOutcome == .stopped { updateTask(id) { $0.reported = turn }; return }
        let s = liveTaskSession(t), words = s.flatMap(lastWords(of:)) ?? t.lastWords
        updateTask(id) {
            $0.reported = turn
            if let words { $0.lastWords = String(words.prefix(1500)) }
        }
        // The owner is looking at the task itself.
        if selection == .task(project: t.projectID, id: id) { return }
        let changes = taskChanges[id]
        let answers = TeamRole.answering.contains(t.agentRole.rawValue)
        var text = ["Task [\(t.shortID)] “\(t.title)” has ended: \(state.label).", "It was asked: \(t.request)"]
        if t.role != nil { text.append("Who did it: \(t.agentRole.rawValue)") }
        if state == .interrupted { text.append("It was stopped in the middle of its work. The owner can let it go on with Continue on its card.") }
        if state == .ready, s?.turnOutcome == .failed {
            let why = s?.items.reversed().lazy.compactMap { item -> String? in if case .note(_, let note) = item { return note }; return nil }.first
            text.append("Its last turn failed, so the work is probably not finished. \(why ?? "")")
        }
        if let waits = t.plan?.waitsFor { text.append("It is not finished. \(waits) The owner decides that on the task's own page; do not send it on.") }
        if let error = t.setupError { text.append("Its copy of the code could not be prepared: \(error)") }
        if let changes, !changes.files.isEmpty {
            text.append("\(changes.files.count) files changed, +\(changes.added) -\(changes.deleted). See them with: git -C '\(t.worktree)' diff \(t.baseCommit)"
                        + " (new files that are not committed: git -C '\(t.worktree)' status --short)")
        } else if state == .ready {
            text.append("It changed no files.")
        }
        if let r = t.plan?.result {
            if let c = r.check { text.append("Backroom ran \(c.command): \(c.ok ? "passed" : "failed")") }
        }
        if let words { text.append("Its last words:\n\(words.suffix(answers ? 6000 : 1500))") }
        let changed = changes?.files.isEmpty == false
        let others = allTasks.filter { $0.projectID == t.projectID && $0.id != id && $0.fromChat == true && $0.isOpen }
        if !others.contains(where: { [.working, .settingUp, .needsYou, .proHold].contains(taskState($0)) || $0.queued == true }) {
            text.append("No other task is at work or waiting to start.")
        }
        add(TaskReport(id: id, text: text.joined(separator: "\n"), changed: changed), in: t.projectID)
        // Its answer is all there is, and Triage passes that on.
        if answers, !changed, changes != nil, state == .ready, t.plan?.waitsFor == nil, s?.turnOutcome == .finished {
            await discardTask(id, answered: true, byOwner: false)
        }
    }

    /// Tells the chat what has ended, as soon as it is free. Called again when it ends a turn.
    func sendReports(_ id: UUID) {
        guard let list = reports[id], !list.isEmpty, let s = session(for: chatSelection(id)), !s.isThinking, s.pending.isEmpty,
              s.queue.isEmpty, let provider = s.sendConfig?()?.provider else { return }
        guard !s.loading else {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self.sendReports(id)
            }
            return
        }
        reports[id] = nil
        let news = list.filter { r in r.state == nil || r.state == task(r.id).map(taskState) }
        guard !news.isEmpty else { return }
        reportTurns.insert(id)
        if !s.send(TaskReport.message(news), effort: s.effort, provider: provider, stretch: .next, depth: news.contains(where: \.changed) ? .high : .low) {
            reportTurns.remove(id)
        }
    }

    // MARK: Setup and notes

    /// Saves what the owner changed on the project's page.
    func saveSetup(_ team: ProjectTeam, for id: UUID) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        TeamStore.save(team, for: id)
        projects[i].setupCommand = team.setupCommand.isEmpty ? nil : team.setupCommand
        projects[i].baseBranch = team.baseBranch.isEmpty ? nil : team.baseBranch
        ProjectStore.save(projects)
        loadTeam(id)
    }

    /// The setup as it is in use, also when only the project's own settings hold it.
    func setup(_ id: UUID) -> ProjectTeam {
        var team = teams[id] ?? ProjectTeam()
        if team.setupCommand.isEmpty { team.setupCommand = project(id)?.setupCommand ?? "" }
        if team.baseBranch.isEmpty { team.baseBranch = project(id)?.baseBranch ?? "" }
        return team
    }

    func addNote(_ note: String, to id: UUID) {
        var team = setup(id)
        guard !team.notes.contains(note) else { return }
        team.notes += (team.notes.isEmpty ? "" : "\n") + note
        saveSetup(team, for: id)
    }
}

extension WorkTask {
    /// How the chat names a task.
    var shortID: String { String(id.uuidString.lowercased().prefix(6)) }
}
