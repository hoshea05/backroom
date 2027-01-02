import Foundation

/// A task's setup while it runs: makes the worktree, copies local files, runs the setup command.
final class TaskSetup: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopped = false
    /// Ends when nothing is touching the worktree any more.
    var job: Task<Void, Never>?

    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func stop() {
        lock.lock()
        stopped = true
        let p = process
        lock.unlock()
        guard let p else { return }
        signal(p, SIGTERM)
        // A command can ignore that, or have inherited a mask that blocks it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { self.signal(p, SIGKILL) }
    }

    /// The app is quitting and can't wait for it.
    func kill() {
        lock.lock()
        let p = process
        lock.unlock()
        if let p { signal(p, SIGKILL) }
    }

    /// What the shell started (npm, xcodebuild) has to stop too, or it keeps writing files.
    private func signal(_ p: Process, _ number: Int32) {
        guard p.isRunning else { return }
        let pid = p.processIdentifier
        _ = Foundation.kill(getpgid(pid) == pid ? -pid : pid, number)
    }

    /// Runs `command` in the user's login shell and reports its output (the last few thousand
    /// characters) as it comes. Blocks; returns the exit code.
    func runCommand(_ command: String, in dir: String, onOutput: @escaping @Sendable (String) -> Void) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", command]
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        let pipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        lock.lock()
        if stopped { lock.unlock(); return -1 }
        do { try p.run() } catch {
            lock.unlock()
            onOutput(error.localizedDescription)
            return -1
        }
        process = p
        lock.unlock()
        // The command's end counts, not the pipe's: a server it left in the background keeps the
        // pipe open for good.
        let tail = OutputTail(onOutput)
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { tail.add(data) }
        }
        p.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.1)   // the last output is still on its way
        pipe.fileHandleForReading.readabilityHandler = nil
        tail.flush()
        return p.terminationStatus
    }
}

/// Keeps the end of a command's output and passes it on a few times a second.
private final class OutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var sent = Date.distantPast
    private let report: @Sendable (String) -> Void

    init(_ report: @escaping @Sendable (String) -> Void) { self.report = report }

    func add(_ more: Data) {
        lock.lock()
        data.append(more)
        if data.count > 8000 { data = Data(data.suffix(6000)) }
        let due = Date().timeIntervalSince(sent) > 0.2
        if due { sent = Date() }
        lock.unlock()
        if due { flush() }
    }

    func flush() {
        lock.lock()
        let text = String(decoding: data, as: UTF8.self)
        lock.unlock()
        report(text)
    }
}

// MARK: - Tasks

/// Open tasks split into the lanes of the list of threads, in the order they are shown.
struct TaskLanes {
    /// Tasks that wait for the owner: a question, a stopped turn, a failed setup, then ready work.
    var needsYou: [WorkTask] = []
    /// Tasks an agent is working on now, including one whose copy of the code is being made.
    var working: [WorkTask] = []
    /// Queued tasks, oldest first.
    var next: [WorkTask] = []
    var isEmpty: Bool { needsYou.isEmpty && working.isEmpty && next.isEmpty }
    var all: [WorkTask] { needsYou + working + next }
    subscript(_ lane: TaskState.Lane) -> [WorkTask] {
        switch lane {
        case .needsYou: return needsYou
        case .working: return working
        case .next: return next
        }
    }
}

extension AppStore {
    func task(_ id: UUID) -> WorkTask? { allTasks.first { $0.id == id } }

    /// Tasks of a project, newest first.
    func tasks(in projectID: UUID, open: Bool) -> [WorkTask] {
        allTasks.filter { $0.projectID == projectID && $0.isOpen == open }
            .sorted { ($0.closedAt ?? $0.createdAt) > ($1.closedAt ?? $1.createdAt) }
    }

    /// The project's open tasks in their lanes.
    func taskLanes(in projectID: UUID) -> TaskLanes {
        var lanes = TaskLanes()
        let open = tasks(in: projectID, open: true)
        func state(_ t: WorkTask) -> TaskState { taskStates[t.id] ?? taskState(t) }
        for t in open {
            let s = state(t)
            // Set aside by the owner: it does not ask for anything.
            if board(projectID).parked(t.id, s) != nil { continue }
            switch s.lane {
            case .needsYou: lanes.needsYou.append(t)
            case .working: lanes.working.append(t)
            case .next, nil: break
            }
        }
        // What holds an agent up comes before finished work.
        lanes.needsYou = lanes.needsYou.filter { state($0) != .ready } + lanes.needsYou.filter { state($0) == .ready }
        // Queued tasks in the order they will start.
        for t in open.reversed() where state(t) == .waiting && board(projectID).parked(t.id, .waiting) == nil { lanes.next.append(t) }
        return lanes
    }

    /// The latest thing the agent said, as one plain line. Empty when there is none yet.
    func taskProgressLine(_ t: WorkTask) -> String {
        var line = Self.oneLine(liveTaskSession(t).flatMap { lastWords(of: $0) } ?? "")
        if line.isEmpty { line = Self.oneLine(progress[t.projectID]?.entries.first { $0.taskID == t.id }?.what ?? "") }
        if line.isEmpty { line = Self.oneLine(t.lastWords ?? "") }
        if line.isEmpty, let plan = t.plan, plan.parts.count > 1, let part = plan.part {
            let title = Self.oneLine(part.title)
            if !title.isEmpty { line = "Part \(plan.current + 1) of \(plan.parts.count): \(title)" }
        }
        return line
    }

    /// How far a task at work is: its part, when it has several, and the latest it said.
    func taskRowLine(_ t: WorkTask) -> String {
        guard t.isOpen else { return "" }
        let line = taskProgressLine(t)
        guard let plan = t.plan, plan.parts.count > 1, plan.part != nil, !line.hasPrefix("Part ") else { return line }
        return "Part \(plan.current + 1) of \(plan.parts.count)" + (line.isEmpty ? "" : " · " + line)
    }

    /// The line under a thread's title in the list.
    func threadLine(_ t: WorkTask, state: TaskState) -> String {
        switch state {
        case .waiting:
            let before = blockers(t).map { "“\($0.title)”" }
            if t.paused == true { return "On hold, as you asked. Start it here, or tell Triage to go on." }
            if !before.isEmpty { return "Starts after \(before.joined(separator: " and ")) is merged." }
            return ownerIsAway(t.projectID) ? "Waits for you: nobody was here for a while." : "Starts when another thread has ended."
        case .settingUp: return "Preparing its own copy of the code."
        case .working:
            let role = activeRole(t), line = taskRowLine(t)
            if role != t.agentRole { return "\(role.label) is looking at it" + (line.isEmpty ? "." : " · " + line) }
            return line.isEmpty ? "Just started." : line
        case .merged: return "Merged into \(t.baseBranch)"
        case .done: return "No files changed"
        case .discarded: return "Discarded"
        case .ready:
            // The buttons under it say how much changed.
            if let waits = t.plan?.waitsFor, !waits.isEmpty { return waits }
            let line = taskProgressLine(t)
            if !line.isEmpty { return line }
            return taskChanges[t.id]?.files.isEmpty == true ? "No files changed." : "Its work is ready for you."
        default: return taskCardLine(t, state: state)
        }
    }

    func threadLine(_ row: BoardRow) -> String { Self.oneLine(row.note) }

    /// What a task that waits for the owner says. What the task asks of the owner comes
    /// first (its question, a waiting plan, a failed setup's error, a stopped turn); ready work
    /// shows its latest progress and change summary.
    func taskCardLine(_ t: WorkTask, state: TaskState) -> String {
        switch state {
        case .needsYou:
            return "It has a question for you."
        case .proHold:
            let p = activeProvider
            let cost = p.proCostRange.map { "about \($0) the cost of" } ?? "much dearer than"
            return "Triage chose the Pro model (\(p.proName)), \(cost) \(p.mainName). Start it on Main, or allow Pro."
        case .ready:
            if let waits = t.plan?.waitsFor, !waits.isEmpty { return waits }
            let lines = [taskProgressLine(t), taskChangesLine(t)].filter { !$0.isEmpty }
            return lines.isEmpty ? "Its work is ready for you." : lines.joined(separator: "\n")
        case .interrupted:
            return "It was stopped in the middle of its work."
        case .setupFailed:
            let error = t.setupError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return error.isEmpty ? "Setting it up failed." : error
        default:
            return taskProgressLine(t)
        }
    }

    /// "3 files changed, +12 −4" for a ready task, once its changes have been read.
    private func taskChangesLine(_ t: WorkTask) -> String {
        guard let changes = taskChanges[t.id] else { return "" }
        let n = changes.files.count
        if n == 0 { return "No files changed." }
        let lines = [changes.added > 0 ? "+\(changes.added)" : "", changes.deleted > 0 ? "−\(changes.deleted)" : ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        return "\(n) file\(n == 1 ? "" : "s") changed" + (lines.isEmpty ? "" : ", " + lines)
    }

    /// The first real line of a text, without Markdown marks, cut to `limit`. Fenced code
    /// blocks are skipped.
    static func oneLine(_ text: String, limit: Int = 140) -> String {
        var inFence = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let probe = Self.unquoted(line)
            if probe.hasPrefix("```") || probe.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            var clean = line
            while let c = clean.first, "#*>-•` _".contains(c) { clean.removeFirst() }
            clean = Self.stripMarks(clean).trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty else { continue }
            return clean.count > limit
                ? String(clean.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
                : clean
        }
        return ""
    }

    /// A line without leading blockquote marks, so `> ```swift` is seen as a fence.
    private static func unquoted(_ line: String) -> String {
        var s = line
        while s.hasPrefix(">") {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    /// Drops the Markdown emphasis and code marks from one line of text.
    private static func stripMarks(_ line: String) -> String {
        line.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    func updateTask(_ id: UUID, _ change: (inout WorkTask) -> Void) {
        guard let i = allTasks.firstIndex(where: { $0.id == id }) else { return }
        var t = allTasks[i]
        change(&t)
        guard t != allTasks[i] else { return }
        allTasks[i] = t
        TaskStore.save(allTasks)
        refreshTaskState(id)
    }

    // MARK: State

    func liveTaskSession(_ t: WorkTask) -> ClaudeSession? { sessions[.task(project: t.projectID, id: t.id)] }

    func taskState(_ t: WorkTask) -> TaskState {
        let s = liveTaskSession(t)
        return TaskState.of(t, working: s?.isThinking ?? false || partJobs[t.id] != nil, waiting: !(s?.pending.isEmpty ?? true))
    }

    /// Conversations change many times a second; the list of threads only hears about a new state.
    func refreshTaskState(_ id: UUID) {
        let now = task(id).map(taskState)
        let before = taskStates[id]
        guard before != now else { return }
        taskStates[id] = now
        // Work began again, from wherever: the card is in Now and stays there when it ends. One being stopped was at work before.
        let atWork: [TaskState?] = [.working, .settingUp]
        if atWork.contains(now), !atWork.contains(before), let t = task(id), board(t.projectID).place(id) != nil { setPlace(id, nil, in: t.projectID) }
        taskMoved(id)
    }

    func markTaskRead(_ id: UUID) {
        updateTask(id) { $0.unread = false }
    }

    // MARK: Creating

    /// Records the task, opens it and starts setting it up. One from the project's chat waits for its
    /// turn instead, and the chat stays open. Returns why it could not.
    func createTask(in project: Project, repo: GitWorktree.Repo, request: String, base: String, effort: Effort, thinking: Thinking? = nil,
                    model: ModelChoice = .auto, role: WorkTask.Role = .coder, taken: Set<String>, fromChat: Bool = false,
                    title: String? = nil, after: [UUID] = [], holdForPro: Bool = false, commit: String? = nil,
                    pictures: [Attachment] = []) -> String? {
        guard usableProvider() != nil else { return noKeyMessage }
        let folder = TaskStore.folder(for: project)
        let used = Set(allTasks.map(\.branch)).union(taken)
        let name = TaskStore.shortName { used.contains("backroom/" + $0) || FileManager.default.fileExists(atPath: folder + "/" + $0) }
        let worktree = folder + "/" + name
        if Paths.isBlocked(project.path) || Paths.isBlocked(worktree) { return "That folder is blocked." }
        var t = WorkTask(projectID: project.id, title: TaskStore.title(from: request), request: request,
                         projectPath: project.path, repo: repo.top, subdir: repo.subdir, baseBranch: base,
                         branch: "backroom/" + name, worktree: worktree, effort: effort.rawValue)
        t.role = role == .coder ? nil : role
        t.thinking = thinking
        t.modelChoice = model
        if let title { t.title = title; t.draftTitle = false }
        t.commit = commit
        if !pictures.isEmpty {
            let saved = TaskPictures.save(pictures, task: t)
            t.pictures = saved
            t.request += TaskPictures.mention(saved, Say(t.request))
        }
        if fromChat {
            t.fromChat = true
            t.queued = true
            t.after = after.isEmpty ? nil : after
            if holdForPro { t.proHold = true }
        }
        allTasks.append(t)
        TaskStore.save(allTasks)
        ensureTaskNumber(t, in: project.id)
        if fromChat { refreshTaskState(t.id); return nil }
        let sel = Selection.task(project: project.id, id: t.id)
        selection = sel
        setUpTask(t.id)
        return nil
    }

    /// Makes the worktree and runs the setup command, then sends the request. Safe to run again:
    /// what is already there is kept.
    func setUpTask(_ id: UUID, skipCommand: Bool = false) {
        guard let t = task(id), t.phase == .setup, t.queued != true, taskSetups[id] == nil else { return }
        updateTask(id) { $0.setupError = nil }
        taskSetupLog[id] = nil
        let project = project(t.projectID)
        let files = project?.copyFiles ?? Project.defaultCopyFiles
        let command = skipCommand ? "" : (project?.setupCommand ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let setup = TaskSetup()
        taskSetups[id] = setup
        setup.job = Task { [weak self] in
            let result = await Task.detached { () -> Result<(commit: String, skipped: [String]), Error> in
                Result {
                    let path = ClaudeSession.loginPath
                    let commit = try GitWorktree.add(t.worktree, branch: t.branch, base: t.baseBranch, repo: t.repo, path: path)
                    guard FileManager.default.fileExists(atPath: t.workdir) else {
                        throw GitWorktree.Failure("The folder \(t.subdir) is not committed on \(t.baseBranch).")
                    }
                    let skipped = GitWorktree.copyLocalFiles(files, from: t.projectPath, to: t.workdir, path: path)
                    if !command.isEmpty {
                        let code = setup.runCommand(command, in: t.workdir) { text in
                            Task { @MainActor in self?.taskSetupLog[id] = text }
                        }
                        guard code == 0 else { throw GitWorktree.Failure("The setup command failed (exit \(code)): \(command)") }
                    }
                    return (commit, skipped)
                }
            }.value
            self?.finishSetup(id, setup, result)
        }
    }

    private func finishSetup(_ id: UUID, _ setup: TaskSetup, _ result: Result<(commit: String, skipped: [String]), Error>) {
        taskSetups[id] = nil
        // Stopped, and told to go on before it had ended.
        if setup.isStopped, let t = task(id), t.queued == true { startWaiting(t.projectID) }
        guard !setup.isStopped, let t = task(id), t.phase == .setup else { return }
        switch result {
        case .failure(let error):
            updateTask(id) {
                $0.setupError = error.localizedDescription
                $0.unread = self.selection != .task(project: t.projectID, id: id)
            }
        case .success(let done):
            taskSetupLog[id] = nil
            updateTask(id) { $0.baseCommit = done.commit; $0.phase = .active }
            guard let s = taskSession(id) else { return }
            if !done.skipped.isEmpty {
                s.items.append(.note(text: "Not copied because git does not ignore them: \(done.skipped.joined(separator: ", "))"))
            }
            // The Pro model sees no pictures; their paths are in the request.
            let pictures = t.modelChoice == .pro || !TaskPictures.seen(by: activeProvider) ? [] : TaskPictures.load(t.pictures ?? [])
            if !s.send(t.request, images: pictures, effort: s.effort, provider: activeProvider) { s.draft = t.request }
        }
    }

    /// The app is quitting: setup and check commands must not go on without it.
    func stopTaskSetups() {
        for s in Array(taskSetups.values) + Array(partJobs.values) { s.stop() }
    }
    func killTaskSetups() {
        for s in Array(taskSetups.values) + Array(partJobs.values) { s.kill() }
    }

    // MARK: Conversation

    /// The task's conversation, working in its worktree. nil while there is no worktree to work in.
    @discardableResult
    func taskSession(_ id: UUID) -> ClaudeSession? {
        guard let t = task(id), t.isOpen else { return nil }
        let key = Selection.task(project: t.projectID, id: id)
        if let s = sessions[key] { return s }
        // The same project, seen from the worktree: every check on `path` then means the worktree.
        var project = project(t.projectID) ?? Project(id: t.projectID, name: t.title, path: t.workdir)
        project.path = t.workdir
        var info: SessionInfo?
        if let last = t.conversations.last {
            let file = SessionIndex.transcript(last.id, workdir: t.workdir)
                ?? SessionIndex.folder(for: t.workdir) + "/" + last.id + ".jsonl"
            info = SessionInfo(id: last.id, title: t.title, date: last.startedAt, file: file)
        }
        let s = ClaudeSession(project: project, resume: info)
        s.task = TaskContext(t)
        s.role = t.agentRole
        s.agentSetup = { [weak self] in self?.agentSetup(t.projectID, role: t.agentRole) ?? AgentSetup() }
        s.effort = Effort(rawValue: info.flatMap { SessionIndex.efforts()[$0.id] } ?? t.effort) ?? effort
        connect(s)
        s.workLimit = { [weak self] in self?.workLimit(id) ?? WorkLimit() }   // a plan has its own
        s.editGate = { [weak self, weak s] file in s?.effort == .steps ? self?.task(id)?.plan?.objection(to: file) : nil }
        watchDepth(s)
        s.modelChoice = t.modelChoice
        // Chosen for a task that has no conversation yet.
        if info == nil { s.restoreThinking(t.thinking) }
        s.onIdle = { [weak self] in self?.settlePart(id) }
        s.onEffortChange = { [weak self, weak s] e in
            if let sid = s?.sessionID { SessionIndex.setEffort(e, for: sid) }
            self?.objectWillChange.send()
        }
        s.onSessionID = { [weak self, weak s] sid in
            guard let self, let s, self.task(id)?.conversations.contains(where: { $0.id == sid }) == false else { return }
            SessionIndex.setEffort(s.effort, for: sid)
            SessionIndex.setThinking(s.fixedThinking, for: sid)
            SessionIndex.setModelChoice(s.modelChoice, for: sid)
            self.updateTask(id) { $0.conversations.append(.init(id: sid, role: t.agentRole, startedAt: Date())) }
        }
        s.onTurnStart = { [weak self] in
            self?.partTurnStarted(id)
            self?.updateTask(id) { $0.wasRunning = true; $0.unread = false; $0.turns = ($0.turns ?? 0) + 1 }
        }
        s.onTurnEnd = { [weak self, weak s] end in
            guard let self else { return }
            self.updateTask(id) {
                $0.wasRunning = false
                $0.unread = self.selection != key
            }
            if let sid = s?.sessionID { self.nameTask(id, session: sid) }
            // Only a normally completed, owner-facing turn's own final reply: never a stopped,
            // failed, redirected, compacting, wrapped-up or background turn.
            if end.completed, !end.selfStarted, !end.answer.isEmpty {
                self.recordProgress(taskID: id, title: self.task(id)?.title ?? t.title,
                                    role: self.task(id)?.agentRole ?? t.agentRole, what: end.answer, in: t.projectID)
            }
            // After the session is done with the turn: a waiting message may start the next one.
            Task { @MainActor in self.settlePart(id) }
        }
        attachSide(s, key: SideChatKey.task(id))
        attach(s, to: key)
        return s
    }

    /// Continue after a quit or a crash in the middle of a turn.
    func continueTask(_ id: UUID, words: String = "") {
        guard let s = taskSession(id), !s.busy, !s.loading else { return }
        // Nothing reached Claude Code yet: the request itself is still open.
        let request = task(id)?.request ?? ""
        let text = s.sessionID == nil ? request
            : Say(request)("You were interrupted in the middle of your work. Check the state of your worktree, then continue where you stopped.",
                           "你做到一半被打断了。先看一下 worktree 现在的状态，再从停下的地方接着做。")
        s.send(words.isEmpty ? text : text + "\n\n" + Say(words)("The owner adds: ", "用户补充：") + words, effort: s.effort, provider: activeProvider)
    }

    func renameTask(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        updateTask(id) { $0.title = title; $0.draftTitle = false }
        if let t = task(id) { renameProgress(taskID: id, title: title, in: t.projectID) }
    }

    /// Changes the task's model choice (Auto / Main / Pro). A live idle conversation picks it
    /// up on its next start; a working turn keeps its model.
    func setTaskModel(_ id: UUID, to choice: ModelChoice) {
        guard let t = task(id), t.isOpen, t.modelChoice != choice else { return }
        updateTask(id) { $0.modelChoice = choice }
        guard let updated = task(id), let s = liveTaskSession(updated) else { return }
        s.setModelChoice(choice, provider: activeProvider)
    }

    /// The owner answered Triage's request to run a held task on Pro: start it on Main (pinned)
    /// or allow Pro. A task still waiting for another one stays queued until that one is merged.
    func answerProHold(_ id: UUID, usePro: Bool) {
        guard let t = task(id), t.proHold == true else { return }
        updateTask(id) {
            $0.proHold = nil
            if !usePro { $0.modelChoice = .main }
        }
        ownerIsHere(t.projectID)
        guard let t = task(id), t.queued == true, blockers(t).isEmpty else { return }
        startNow(id)
    }

    /// Give the task a short AI title after its first answer.
    private func nameTask(_ id: UUID, session: String) {
        guard let t = task(id), t.draftTitle, !titling.contains(session),
              let file = SessionIndex.transcript(session, workdir: t.workdir) else { return }
        titling.insert(session)
        let provider = activeProvider
        Task {
            let title = await TitleMaker.make(for: file, provider: provider)
            titling.remove(session)
            // The owner may have named it in the meantime.
            if let title, task(id)?.draftTitle == true { renameTask(id, to: title) }
        }
    }

    // MARK: Closing and reopening

    /// Stops the task, commits what is left to its branch and removes the worktree. `answered`: it had
    /// nothing to change, so it counts as done.
    func discardTask(_ id: UUID, answered: Bool = false, byOwner: Bool = true) async {
        guard let t = task(id), t.isOpen, !taskBusy.contains(id) else { return }
        taskBusy.insert(id)
        defer { taskBusy.remove(id) }
        if let setup = taskSetups[id] {
            setup.stop()
            await setup.job?.value
        }
        let key = Selection.task(project: t.projectID, id: id)
        await stopPartJob(id)
        await sessions[key]?.stopAndWait()
        let result = await Task.detached {
            Result {
                try GitWorktree.close(t.worktree, branch: t.branch, message: "Unfinished work: \(t.title)",
                                      repo: t.repo, path: ClaudeSession.loginPath)
            }
        }.value
        switch result {
        case .success(let branch):
            updateTask(id) {
                $0.phase = .discarded
                $0.answered = answered ? true : nil
                $0.branch = branch
                $0.closedAt = Date()
                $0.wasRunning = false
                $0.unread = false
            }
            taskSetupLog[id] = nil
            taskChanges[id] = nil
            taskComments[id] = nil
            sessions[key] = nil
            if byOwner { ownerIsHere(t.projectID) } else { startWaiting(t.projectID) }
        case .failure(let error):
            if t.phase == .setup { updateTask(id) { $0.setupError = $0.setupError ?? "Setting up was stopped." } }
            if byOwner { notice = "The task was stopped but not discarded, and its folder is still there.\n\n\(error.localizedDescription)" }
        }
    }

    // MARK: Changes and merging

    /// Reads what the task changed. While the agent writes this can fail; the last answer stays.
    /// False when git could not be read, so what is known may be old.
    @discardableResult
    func loadChanges(_ id: UUID) async -> Bool {
        guard let t = task(id), t.phase == .active, GitWorktree.isWorktree(t.worktree) else { return false }
        let now = await Task.detached {
            try? GitWorktree.changes(t.worktree, baseBranch: t.baseBranch, baseCommit: t.baseCommit, path: ClaudeSession.loginPath)
        }.value
        guard let now else { return false }
        if task(id)?.isOpen == true, taskChanges[id] != now { taskChanges[id] = now }
        return true
    }

    /// Hands the remarks on the changes to the agent. False when they could not be sent.
    func sendComments(_ id: UUID) -> Bool {
        guard let list = taskComments[id], !list.isEmpty, let s = taskSession(id), !s.loading,
              s.send(LineComment.message(list, Say(list.map(\.text))), effort: s.effort, provider: activeProvider) else { return false }
        taskComments[id] = nil
        return true
    }

    /// Puts the task's work on its base branch as one commit, closes the task and removes its
    /// folder and branch. A branch that may hold more stays, and the owner is told.
    /// Throws, and leaves both sides alone, when git cannot merge.
    func mergeTask(_ id: UUID, message: String) async throws -> MergeOutcome {
        guard let t = task(id), t.phase == .active, !taskBusy.contains(id) else {
            throw GitWorktree.Failure("The task is not open.")
        }
        guard taskState(t) != .working else { throw GitWorktree.Failure("The agent is still working.") }
        taskBusy.insert(id)
        defer { taskBusy.remove(id) }
        let key = Selection.task(project: t.projectID, id: id)
        await sessions[key]?.stopAndWait()
        let path = ClaudeSession.loginPath
        let outcome = try await Task.detached {
            try GitWorktree.merge(t.worktree, into: t.baseBranch, message: message, repo: t.repo, path: path)
        }.value
        guard case .merged(let commit) = outcome else { return outcome }
        TaskPictures.remove(t.pictures ?? [])
        updateTask(id) {
            $0.phase = .merged
            $0.mergedCommit = commit
            $0.closedAt = Date()
            $0.wasRunning = false
            $0.unread = false
        }
        sessions[key] = nil
        taskChanges[id] = nil
        taskComments[id] = nil
        ownerIsHere(t.projectID)
        let closed = await Task.detached {
            Result { try GitWorktree.close(t.worktree, branch: t.branch, message: message, repo: t.repo, path: path) }
        }.value
        switch closed {
        case .failure(let error):
            notice = "The task is merged, but its folder could not be removed: \(t.worktree)\n\n\(error.localizedDescription)"
        case .success(let kept):
            // Its own branch, and the one `close` made for work that was on no branch. Any other
            // branch the agent switched to is not the task's to delete.
            let own = Set([t.branch] + (kept.hasPrefix(t.branch + "-saved-") ? [kept] : []))
            let branches = own.filter { b in !allTasks.contains { $0.isOpen && $0.baseBranch == b } }.sorted()
            let problems = await Task.detached {
                branches.compactMap { b -> String? in
                    guard GitWorktree.branchExists(b, in: t.repo, path: path) else { return nil }
                    do { try GitWorktree.deleteBranch(b, from: t.baseBranch, repo: t.repo, path: path); return nil }
                    catch { return "\(b): \(error.localizedDescription)" }
                }
            }.value
            if !problems.isEmpty { notice = "The task is merged, but its branch was kept.\n\n" + problems.joined(separator: "\n\n") }
        }
        return outcome
    }

    /// One click: merges under the task's title. A conflict goes back to the agent, which combines both sides.
    func mergeNow(_ id: UUID) async {
        guard let t = task(id) else { return }
        do {
            switch try await mergeTask(id, message: t.commit ?? t.title) {
            case .merged: break
            case .nothing: notice = "\(t.baseBranch) already has everything “\(t.title)” changed. You can discard it."
            case .conflicts(let files): resolveConflicts(id, files: files)
            }
        } catch { notice = error.localizedDescription }
    }

    /// Lets the agent combine both sides on the task's own branch; the owner merges again afterwards.
    func resolveConflicts(_ id: UUID, files: [String]) {
        guard let t = task(id), let s = taskSession(id) else { return }
        let say = Say(t.request)
        s.sendWhenLoaded(say("Merging this task into \(t.baseBranch) conflicts in:", "把这个任务合并进 \(t.baseBranch) 时，这些文件有冲突：") + "\n"
               + files.map { "- " + $0 }.joined(separator: "\n") + "\n\n"
               + say("Merge \(t.baseBranch) into your branch, resolve the conflicts so that both sides keep working, check the result and commit.",
                     "把 \(t.baseBranch) 合并到你的分支，解决冲突，让两边的改动都能用，检查结果，然后提交。"), provider: activeProvider)
    }

    /// Brings back the worktree of a discarded task, or of one whose folder was deleted.
    func reopenTask(_ id: UUID) async {
        guard let t = task(id), t.phase == .active || t.phase == .discarded, !taskBusy.contains(id) else { return }
        taskBusy.insert(id)
        defer { taskBusy.remove(id) }
        let files = project(t.projectID)?.copyFiles ?? Project.defaultCopyFiles
        let result = await Task.detached {
            Result {
                let path = ClaudeSession.loginPath
                guard GitWorktree.branchExists(t.branch, in: t.repo, path: path) else {
                    throw GitWorktree.Failure("The branch \(t.branch) no longer exists.")
                }
                _ = try GitWorktree.add(t.worktree, branch: t.branch, base: t.baseBranch, repo: t.repo, path: path)
                _ = GitWorktree.copyLocalFiles(files, from: t.projectPath, to: t.workdir, path: path)
            }
        }.value
        switch result {
        case .success:
            updateTask(id) { $0.phase = .active; $0.closedAt = nil; $0.answered = nil }
            objectWillChange.send()
        case .failure(let error):
            notice = error.localizedDescription
        }
    }

    /// Takes a closed task off the list. Its transcript stays, and the branch of one that was not merged.
    func forgetTask(_ id: UUID) {
        guard let t = task(id), !t.isOpen, !taskBusy.contains(id) else { return }
        // Its progress entry stays; keep the title it has now.
        renameProgress(taskID: id, title: t.title, in: t.projectID)
        removeSideThread(SideChatKey.task(id))
        allTasks.removeAll { $0.id == id }
        taskStates[id] = nil
        TaskStore.save(allTasks)
        if case .task(_, id) = selection { openChat(t.projectID) }
    }
}
