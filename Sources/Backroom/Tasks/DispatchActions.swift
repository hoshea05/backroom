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
    /// How often it is asked to write a block again that cannot be read.
    static let maxAgain = 2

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

    /// What Backroom adds to messages in this project is in the owner's language.
    /// `message` is one that is just being sent.
    func say(in id: UUID, with message: String = "") -> Say {
        let items = session(for: chatSelection(id))?.items ?? []
        let wrote = items.contains { if case .user(_, let text, _, _) = $0 { return !text.isEmpty }; return false }
        if !message.isEmpty, !OwnerText.isInternal(message), !wrote || Say.isChinese(message) { return Say(message) }
        let titles = tasks(in: id, open: true).map(\.title) + board(id).items.map(\.title)
        return wrote || titles.isEmpty ? Say(items) : Say(titles)
    }

    /// What the chat has to know with every message.
    func chatContext(_ id: UUID, with message: String = "") -> String {
        let say = self.say(in: id, with: message)
        func line(_ t: WorkTask) -> String {
            let badge = board(id).numbers[Board.key(t.id)].map { "#\($0) " } ?? ""
            var out = "- \(badge)[\(t.shortID)] \(t.title): \(taskState(t).label)"
            if let c = taskChanges[t.id], !c.files.isEmpty {
                let names = c.files.prefix(8).map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ")
                out += say(", \(c.files.count) files changed, not merged yet (\(names)\(c.files.count > 8 ? ", …" : ""))",
                           "，改了 \(c.files.count) 个文件，还没合并（\(names)\(c.files.count > 8 ? ", …" : "")）")
            }
            if t.queued == true, t.paused == true { out += say(", held by the owner", "，用户让它先停着") }
            let first = blockers(t).map { "\u{201C}\($0.title)\u{201D}" }
            if t.queued == true, !first.isEmpty { out += say(", waits until \(first.joined(separator: " and ")) is merged", "，等 \(first.joined(separator: "、")) 合并后才开始") }
            if let place = board(id).parked(t.id, taskState(t)) { out += say(", set aside in \(place.label)", "，放在 \(place.label) 里等着") }
            if t.proHold == true { out += say(", waits for the owner's OK to use Pro", "，等用户同意用 Pro") }
            return out
        }
        let open = tasks(in: id, open: true), closed = tasks(in: id, open: false).prefix(5)
        let trouble = handTrouble.removeValue(forKey: id) ?? []
        // The newest notes once more: in a long conversation the ones at its start are far away.
        var rules: [String] = [], room = 1200
        for line in setup(id).notes.split(separator: "\n").reversed() {
            room -= line.count
            guard room >= 0 else { break }
            rules.insert(String(line), at: 0)
        }
        var head: [String] = rules.isEmpty ? [] : [say("Rules and facts of this project that always hold:", "这个项目一直有效的规则和事实：")] + rules
        if let news = baseNews[id] { head.append(news) }
        if !trouble.isEmpty { head += [say("This went wrong with what you handed out last:", "你上次派出去的事里，这些没有成：")] + trouble.map { "- " + $0 } }
        head.append(say("Open tasks now:", "现在开着的任务：") + (open.isEmpty ? say(" none", "没有") : ""))
        head += open.map(line)
        if !closed.isEmpty { head += [say("Closed last:", "最近关掉的：")] + closed.map(line) }
        head += boardContext(id, say)
        if teamDrafts[id] != nil { head.append(say("The setup you proposed waits for the owner.", "你提议的项目设置在等用户确认。")) }
        return head.joined(separator: "\n")
    }

    // MARK: Handing out

    /// The chat has ended a turn: start what it handed out.
    func takeWork(_ id: UUID, from s: ClaudeSession) {
        let alone = reportTurns.remove(id) != nil
        // What it did not make a task of goes back to its list. Not a card whose message it has yet to read.
        let read = readCards(id, by: s), before = board(id)
        var creating = false
        defer { if !creating { takeBack(read, in: id) } }
        if alone { spokeUp(id, s.turnText) }
        // Stopped or failed: the owner did not want it to go on.
        guard s.turnOutcome == .finished || s.turnOutcome == .wrappedUp else { return }
        // Asked once to fill it; an empty board is an answer too.
        if boards[id] == nil { changeBoard(id) { _ in } }
        let broken = Dispatch.isBroken(s.turnText)
        let handed = s.takeWork()
        // All of it comes again, also what could be read: else that would be handed out twice.
        if broken { askAgain(id, alone: alone, from: s); return }
        if askedAgain.removeValue(forKey: id) != nil, handed == nil { trouble(Self.lost, in: id, s) }
        guard var work = handed else { tellUntouched(read, before: before, in: id, s); return }
        for note in work.forget { dropNote(note, in: id) }
        for note in work.notes { addNote(note, to: id) }
        let said = alone ? OwnerSaid() : ownerSaid(s)
        // Before anything new may start in its place. Only the owner stops a task.
        if !alone { for name in work.stop { hold(name, in: id, from: s) } }
        else if !work.stop.isEmpty { handTrouble[id, default: []].append("Nothing was stopped: you can stop a task only when the owner has asked for it.") }
        for m in work.messages { passOn(m, in: id, alone: alone, pictures: said.now, from: s) }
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
            if !work.tasks.isEmpty { await createTasks(work.tasks, in: id, said: said, from: s) }
            // Afterwards: it may set the date of a task that is new.
            if !work.board.isEmpty { takeBoard(work.board, in: id, alone: alone, from: s) }
            tellUntouched(read, before: before, in: id, s)
        }
    }

    /// The owner sees it in the chat, and Triage hears it with the next message.
    func trouble(_ text: String, in id: UUID, _ s: ClaudeSession) {
        s.items.append(.note(text: text))
        handTrouble[id, default: []].append(text)
    }

    private static let lost = "This work was not started: Triage wrote it in a form Backroom cannot read. Ask for it once more."

    /// A block that cannot be read: nobody would do the work, and Triage would think somebody does.
    private func askAgain(_ id: UUID, alone: Bool, from s: ClaudeSession) {
        let times = askedAgain[id] ?? 0
        guard times < Self.maxAgain, let provider = s.sendConfig?()?.provider else {
            askedAgain[id] = nil
            trouble(Self.lost, in: id, s)
            return
        }
        askedAgain[id] = times + 1
        s.items.append(.note(text: "The work could not be read, so nothing has started yet. Triage is writing it again."))
        // Later: this runs at the very end of its turn.
        Task { @MainActor in
            if alone, !s.isThinking { reportTurns.insert(id) }
            s.sendWhenLoaded(Dispatch.again(say(in: id)), provider: provider, stretch: .same)
        }
    }

    /// What the owner wrote last, word for word, for the agent who does not see the chat.
    struct OwnerSaid {
        var words: [String] = []
        /// Pictures of the newest message, and of the ones before it.
        var now: [Attachment] = []
        var before: [Attachment] = []
        var say = Say.english
    }

    private func ownerSaid(_ s: ClaudeSession) -> OwnerSaid {
        var out = OwnerSaid(say: Say(s.items))
        let last = s.items.compactMap { item -> (String, [Data])? in
            if case .user(_, let text, let pictures, _) = item { return (text, pictures) }
            return nil
        }.suffix(3)
        for (i, m) in last.enumerated() {
            var m = m
            if Self.isFromBoard(m.0) { m.0 = out.say(Self.fromBoard, Self.fromBoardChinese) + Self.withoutBoard(m.0) }
            if !m.0.isEmpty { out.words.append(m.0.count > 1500 ? m.0.prefix(1500) + " …" : m.0) }
            let pictures = m.1.map { Attachment(name: "Picture", data: $0, mediaType: TaskPictures.type($0)) }
            if i == last.count - 1 { out.now = pictures } else { out.before += pictures }
        }
        return out
    }

    /// The owner wants a task to stop: one at work is stopped, one that waits does not start by itself.
    func hold(_ name: String, in id: UUID, from s: ClaudeSession) {
        guard let t = openTask(name, in: id) else { return trouble("Not stopped: there is no open task “\(name)”.", in: id, s) }
        guard pauseTask(t) else { return trouble("“\(t.title)” is not at work, so there was nothing to stop.", in: id, s) }
        s.items.append(.note(text: "Stopped: “\(t.title)”. What it did so far stays."))
    }

    /// Looks up where new work starts and whether another branch is newer.
    func loadBaseNews(_ id: UUID) {
        guard let p = project(id), id != Self.general.id else { return }
        let say = self.say(in: id)
        Task { @MainActor [weak self] in
            let news = await Task.detached { GitWorktree.baseNews(p.path, base: p.baseBranch, path: ClaudeSession.loginPath, say) }.value
            self?.baseNews[id] = news
        }
    }

    private func createTasks(_ items: [Dispatch.Item], in id: UUID, said: OwnerSaid, from s: ClaudeSession) async {
        guard let project = project(id) else { return }
        let folder = project.path
        let result = await Task.detached { Result { try GitWorktree.inspect(folder, path: ClaudeSession.loginPath) } }.value
        guard case .success(let repo) = result else {
            if case .failure(let e) = result { trouble("The work could not be started: \(e.localizedDescription)", in: id, s) }
            return
        }
        guard let base = ([project.baseBranch, repo.current].compactMap { $0 }.first { repo.branches.contains($0) }) ?? repo.branches.first else {
            trouble("The work could not be started: this repository has no local branch to start from.", in: id, s)
            return
        }
        if items.count > Self.maxNew {
            trouble("Only the first \(Self.maxNew) of \(items.count) tasks were started. Ask for the others when these are done.", in: id, s)
        }
        for item in Dispatch.ordered(Array(items.prefix(Self.maxNew))) {
            let role = item.role.map { WorkTask.Role(rawValue: TeamRole.slug($0)) }
            let known = role.flatMap { r in helpers(in: id).first { $0.role == r }?.role } ?? .coder
            // Only what comes before it can hold it up, so two tasks cannot wait for each other.
            let after = item.after.compactMap { openTask($0, in: id)?.id }
            var request = item.request
            let say = Say(item.request)
            if let about = item.about.flatMap({ openTask($0, in: id) }), about.phase == .active {
                let seen = "git -C '\(about.worktree)' diff \(about.baseCommit)", new = "git -C '\(about.worktree)' status --short"
                request += "\n\n" + say("The work to look at is “\(about.title)”, not merged yet. It is in another folder, where you change nothing: \(about.worktree)",
                                       "要看的是“\(about.title)”，还没有合并。它在另一个文件夹里，那里什么都不要改：\(about.worktree)")
                request += "\n" + say("See it with: \(seen)\nFiles that are new and not committed: \(new)\nIt was asked: \(about.request)",
                                     "这样看改动：\(seen)\n新建、还没提交的文件：\(new)\n它的任务是：\(about.request)")
            }
            if !said.words.isEmpty {
                request += "\n\n" + say("The owner's last messages in the chat, word for word. They may also be about other things; your part is what is asked above.",
                                         "用户最近在对话里说的原话。里面可能也有别的事，你要做的是上面写的部分。") + "\n"
                    + said.words.map { "> " + $0.replacingOccurrences(of: "\n", with: "\n> ") }.joined(separator: "\n\n")
            }
            if let error = createTask(in: project, repo: repo, request: request, base: base, effort: s.effort, thinking: s.fixedThinking,
                                      model: item.model, role: known, taken: Set(repo.branches), fromChat: true,
                                      title: item.title, after: after, holdForPro: holdsForPro(item.model),
                                      commit: item.commit, pictures: Array((said.now + said.before.reversed()).prefix(TaskPictures.most))) {
                trouble("The work could not be started: \(error)", in: id, s)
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
        let short = Board.shortID(name)
        return open.first { $0.shortID == short || $0.id.uuidString.lowercased() == short }
            ?? open.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func passOn(_ m: Dispatch.Message, in id: UUID, alone: Bool, pictures: [Attachment], from s: ClaudeSession) {
        let t = openTask(m.task, in: id)
        // Not at work yet: it starts with the addition.
        if let t, t.phase == .setup {
            let saved = TaskPictures.save(pictures, task: t)
            updateTask(t.id) {
                $0.request += "\n\n" + Say(m.text)("Added later: ", "后来补充：") + m.text + TaskPictures.mention(saved, Say(m.text))
                if !saved.isEmpty { $0.pictures = ($0.pictures ?? []) + saved }
                $0.paused = nil
            }
            startWaiting(id)
            return
        }
        guard let t, let work = taskSession(t.id), let provider = work.sendConfig?()?.provider else {
            trouble("Not passed on: there is no open task “\(m.task)”.", in: id, s)
            return
        }
        if alone, (t.sentBack ?? 0) >= Self.maxSentBack {
            s.items.append(.note(text: "“\(t.title)” was sent back \(Self.maxSentBack) times already. It waits for you."))
            return
        }
        updateTask(t.id) { $0.sentBack = alone ? ($0.sentBack ?? 0) + 1 : 0 }
        let say = Say(m.text)
        let text = (alone ? say("From the project's chat, after a look at your work: ", "项目对话看过你做的之后说：")
                    : say("From the owner, through the project's chat: ", "用户通过项目对话说：")) + m.text
        work.sendWhenLoaded(text, images: t.modelChoice == .pro || !TaskPictures.seen(by: provider) ? [] : pictures, provider: provider, stretch: alone ? .next : .owner)
    }

    // MARK: Waiting tasks

    /// Open tasks that have to be closed before this one starts.
    func blockers(_ t: WorkTask) -> [WorkTask] { (t.after ?? []).compactMap { task($0) }.filter(\.isOpen) }

    /// Starts waiting tasks, oldest first, while there is room and the owner has been here lately.
    func startWaiting(_ id: UUID) {
        guard !ownerIsAway(id) else { return }
        let open = allTasks.filter { $0.projectID == id && $0.isOpen }
        var room = Self.atOnce - open.filter { $0.fromChat == true && [.working, .settingUp].contains(taskState($0)) }.count
        for t in open where t.queued == true && t.paused != true && taskSetups[t.id] == nil && t.proHold != true && room > 0 && blockers(t).isEmpty {
            room -= 1
            startNow(t.id)
        }
    }

    func startNow(_ id: UUID) {
        guard task(id)?.queued == true, taskSetups[id] == nil else { return }
        updateTask(id) { $0.queued = nil; $0.paused = nil }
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
        let say = self.say(in: t.projectID)
        var text = [say("Task [\(t.shortID)] “\(t.title)” has ended: \(state.label).", "任务 [\(t.shortID)] “\(t.title)”已结束：\(state.label)。"),
                    say("It was asked: ", "它的任务是：") + t.request]
        if t.role != nil { text.append(say("Who did it: ", "谁做的：") + t.agentRole.rawValue) }
        if state == .interrupted { text.append(say("It was stopped in the middle of its work. The owner can let it go on with Continue on its card.",
                                                    "它做到一半停下了。用户可以点卡片上的 Continue 让它接着做。")) }
        if state == .ready, s?.turnOutcome == .failed {
            let why = s?.items.reversed().lazy.compactMap { item -> String? in if case .note(_, let note) = item { return note }; return nil }.first
            text.append(say("Its last turn failed, so the work is probably not finished. ", "它最后一轮出错了，所以很可能没做完。") + (why ?? ""))
        }
        if let waits = t.plan?.waiting(say) {
            text.append(say("It is not finished. \(waits) The owner decides that on the task's own page; do not send it on.",
                            "它还没做完。\(waits)这由用户在任务自己的页面上决定，不要让它接着做。"))
        }
        if let error = t.setupError { text.append(say("Its copy of the code could not be prepared: ", "它那份代码副本没准备好：") + error) }
        if let changes, !changes.files.isEmpty {
            let count = changes.files.count, lines = "+\(changes.added) -\(changes.deleted)"
            let seen = "git -C '\(t.worktree)' diff \(t.baseCommit)", new = "git -C '\(t.worktree)' status --short"
            text.append(say("\(count) files changed, \(lines). See them with: \(seen) (new files that are not committed: \(new))",
                            "改了 \(count) 个文件，\(lines)。这样看改动：\(seen)（新建、还没提交的文件：\(new)）"))
            text.append(say("The changes:", "改动：") + "\n" + changes.excerpt(say))
        } else if state == .ready {
            text.append(say("It changed no files.", "它没有改任何文件。"))
        }
        if let r = t.plan?.result {
            if let c = r.check { text.append(say("Backroom ran \(c.command): \(c.ok ? "passed" : "failed")", "Backroom 运行了 \(c.command)：\(c.ok ? "通过" : "没有通过")")) }
        }
        if let words { text.append(say("Its last words:", "它最后说的：") + "\n\(words.suffix(answers ? 6000 : 1500))") }
        let changed = changes?.files.isEmpty == false
        let pictures = TaskPictures.named(in: words ?? "", by: t)
        if !pictures.isEmpty { text.append(say("The pictures with this message are in this order: ", "随这条消息的图片依次是：") + pictures.joined(separator: ", ")) }
        let others = allTasks.filter { $0.projectID == t.projectID && $0.id != id && $0.fromChat == true && $0.isOpen }
        if !others.contains(where: { [.working, .settingUp, .needsYou, .proHold].contains(taskState($0)) || $0.queued == true }) {
            text.append(say("No other task is at work or waiting to start.", "没有别的任务在做，也没有在等着开始的。"))
        }
        add(TaskReport(id: id, text: text.joined(separator: "\n"), pictures: pictures), in: t.projectID)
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
        let pictures = s.modelChoice == .pro || !TaskPictures.seen(by: provider) ? [] : TaskPictures.load(Array(news.flatMap(\.pictures).prefix(TaskPictures.most)))
        reportTurns.insert(id)
        if !s.send(TaskReport.message(news, say(in: id)), images: pictures, effort: s.effort, provider: provider, stretch: .next, depth: .usual) {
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

    /// Takes out the lines that say what is not true any more.
    func dropNote(_ note: String, in id: UUID) {
        var team = setup(id)
        func plain(_ s: some StringProtocol) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "-•* ")) }
        let lines = team.notes.components(separatedBy: "\n"), left = lines.filter { plain($0) != plain(note) }
        guard left.count < lines.count else { return }
        team.notes = left.joined(separator: "\n")
        saveSetup(team, for: id)
    }
}

extension WorkTask {
    /// How the chat names a task.
    var shortID: String { String(id.uuidString.lowercased().prefix(6)) }
}
