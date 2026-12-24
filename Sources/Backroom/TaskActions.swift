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
        guard let p, p.isRunning else { return }
        // What the shell started (npm, xcodebuild) has to stop too, or it keeps writing files.
        let pid = p.processIdentifier
        if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { p.terminate() }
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

extension AppStore {
    func task(_ id: UUID) -> WorkTask? { localTasks.first { $0.id == id } }

    /// Tasks of a project, newest first.
    func tasks(in projectID: UUID, open: Bool) -> [WorkTask] {
        guard !isRemote else { return [] }
        return localTasks.filter { $0.projectID == projectID && $0.isOpen == open }
            .sorted { ($0.closedAt ?? $0.createdAt) > ($1.closedAt ?? $1.createdAt) }
    }

    func updateTask(_ id: UUID, _ change: (inout WorkTask) -> Void) {
        guard let i = localTasks.firstIndex(where: { $0.id == id }) else { return }
        var t = localTasks[i]
        change(&t)
        guard t != localTasks[i] else { return }
        localTasks[i] = t
        TaskStore.save(localTasks)
        refreshTaskState(id)
    }

    // MARK: State

    func liveTaskSession(_ t: WorkTask) -> ClaudeSession? { sessions[.task(project: t.projectID, id: t.id)] }

    func taskState(_ t: WorkTask) -> TaskState {
        let s = liveTaskSession(t)
        return TaskState.of(t, working: s?.isThinking ?? false || partJobs[t.id] != nil, waiting: !(s?.pending.isEmpty ?? true))
    }

    /// Conversations change many times a second; the sidebar only hears about a new state.
    func refreshTaskState(_ id: UUID) {
        let now = task(id).map(taskState)
        if taskStates[id] != now { taskStates[id] = now; taskMoved(id) }
    }

    func markTaskRead(_ id: UUID) {
        updateTask(id) { $0.unread = false }
    }

    // MARK: Creating

    /// Records the task, opens it and starts setting it up. One from the project's chat waits for its
    /// turn instead, and the chat stays open. Returns why it could not.
    func createTask(in project: Project, repo: GitWorktree.Repo, request: String, base: String, effort: Effort, thinking: Thinking? = nil,
                    role: WorkTask.Role = .coder, taken: Set<String>, fromChat: Bool = false, title: String? = nil,
                    after: [UUID] = []) -> String? {
        let provider = localActiveProvider
        if provider.needsKey && !KeyStore.hasKey(provider.keychainService) {
            return "No API key for \(provider.name). Add it in Settings → Providers."
        }
        let folder = TaskStore.folder(for: project)
        let used = Set(localTasks.map(\.branch)).union(taken)
        let name = TaskStore.shortName { used.contains("backroom/" + $0) || FileManager.default.fileExists(atPath: folder + "/" + $0) }
        let worktree = folder + "/" + name
        if Paths.isBlocked(project.path) || Paths.isBlocked(worktree) { return "That folder is blocked." }
        var t = WorkTask(projectID: project.id, title: TaskStore.title(from: request), request: request,
                         projectPath: project.path, repo: repo.top, subdir: repo.subdir, baseBranch: base,
                         branch: "backroom/" + name, worktree: worktree, effort: effort.rawValue)
        t.role = role == .coder ? nil : role
        t.thinking = thinking
        if let title { t.title = title; t.draftTitle = false }
        if fromChat {
            t.fromChat = true
            t.queued = true
            t.after = after.isEmpty ? nil : after
        }
        localTasks.append(t)
        TaskStore.save(localTasks)
        if fromChat { refreshTaskState(t.id); return nil }
        let sel = Selection.task(project: project.id, id: t.id)
        localSelection = sel
        setUpTask(t.id)
        return nil
    }

    /// Makes the worktree and runs the setup command, then sends the request. Safe to run again:
    /// what is already there is kept.
    func setUpTask(_ id: UUID, skipCommand: Bool = false) {
        guard let t = task(id), t.phase == .setup, t.queued != true, taskSetups[id] == nil else { return }
        updateTask(id) { $0.setupError = nil }
        taskSetupLog[id] = nil
        let project = localProject(t.projectID)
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
        guard !setup.isStopped, let t = task(id), t.phase == .setup else { return }
        switch result {
        case .failure(let error):
            updateTask(id) {
                $0.setupError = error.localizedDescription
                $0.unread = self.localSelection != .task(project: t.projectID, id: id)
            }
        case .success(let done):
            taskSetupLog[id] = nil
            updateTask(id) { $0.baseCommit = done.commit; $0.phase = .active }
            guard let s = taskSession(id) else { return }
            if !done.skipped.isEmpty {
                s.items.append(.note(text: "Not copied because git does not ignore them: \(done.skipped.joined(separator: ", "))"))
            }
            if !s.send(t.request, effort: s.effort, provider: localActiveProvider) { s.draft = t.request }
        }
    }

    /// The app is quitting: setup commands must not go on without it.
    func stopTaskSetups() {
        for s in Array(taskSetups.values) + Array(partJobs.values) { s.stop() }
    }

    // MARK: Conversation

    /// The task's conversation, working in its worktree. nil while there is no worktree to work in.
    @discardableResult
    func taskSession(_ id: UUID) -> ClaudeSession? {
        guard let t = task(id), t.isOpen else { return nil }
        let key = Selection.task(project: t.projectID, id: id)
        if let s = sessions[key] { return s }
        // The same project, seen from the worktree: every check on `path` then means the worktree.
        var project = localProject(t.projectID) ?? Project(id: t.projectID, name: t.title, path: t.workdir)
        project.path = t.workdir
        var info: SessionInfo?
        if let last = t.conversations.last {
            let file = SessionIndex.transcript(last.id, workdir: t.workdir)
                ?? SessionIndex.folder(for: t.workdir) + "/" + last.id + ".jsonl"
            info = SessionInfo(id: last.id, title: t.title, date: last.startedAt, file: file)
        }
        let s = ClaudeSession(project: project, resume: info, background: true)
        s.task = TaskContext(t)
        s.role = t.agentRole
        s.agentSetup = { [weak self] in self?.agentSetup(t.projectID, role: t.agentRole) ?? AgentSetup() }
        s.effort = Effort(rawValue: info.flatMap { SessionIndex.efforts()[$0.id] } ?? t.effort) ?? localEffort
        s.mode = localMode
        s.workLimit = { [weak self] in self?.workLimit(id) ?? WorkLimit() }
        s.editGate = { [weak self, weak s] file in s?.effort == .steps ? self?.task(id)?.plan?.objection(to: file) : nil }
        watchDepth(s)
        // Chosen for a task that has no conversation yet.
        if info == nil { s.restoreThinking(t.thinking) }
        s.onIdle = { [weak self] in self?.settlePart(id) }
        s.onEffortChange = { [weak self, weak s] e in
            if let sid = s?.sessionID { SessionIndex.setEffort(e, for: sid) }
            self?.objectWillChange.send()
        }
        s.onModeChange = { [weak self] m in
            self?.modeRaw = m.rawValue
            self?.objectWillChange.send()
        }
        s.onSessionID = { [weak self, weak s] sid in
            guard let self, let s else { return }
            SessionIndex.setEffort(s.effort, for: sid)
            SessionIndex.setThinking(s.fixedThinking, for: sid)
            self.updateTask(id) { t in
                if !t.conversations.contains(where: { $0.id == sid }) {
                    t.conversations.append(.init(id: sid, role: t.agentRole, startedAt: Date()))
                }
            }
        }
        s.onTurnStart = { [weak self] in
            self?.partTurnStarted(id)
            self?.updateTask(id) { $0.wasRunning = true; $0.unread = false; $0.turns = ($0.turns ?? 0) + 1 }
        }
        s.onTurnEnd = { [weak self, weak s] in
            guard let self else { return }
            self.updateTask(id) {
                $0.wasRunning = false
                $0.unread = self.localSelection != key
            }
            if let sid = s?.sessionID { self.nameTask(id, session: sid) }
            // After the session is done with the turn: a waiting message may start the next one.
            Task { @MainActor in self.settlePart(id) }
        }
        s.sendConfig = { [weak self, weak s] in
            guard let self else { return nil }
            let provider = self.localActiveProvider
            if provider.needsKey && !KeyStore.hasKey(provider.keychainService) { return nil }
            return (effort: s?.effort ?? self.localEffort, provider: provider)
        }
        attach(s, to: key)
        return s
    }

    /// Continue after a quit or a crash in the middle of a turn.
    func continueTask(_ id: UUID) {
        guard let s = taskSession(id), !s.busy, !s.loading else { return }
        // Nothing reached Claude Code yet: the request itself is still open.
        let text = s.sessionID == nil ? (task(id)?.request ?? "")
            : "You were interrupted in the middle of your work. Check the state of your worktree, then continue where you stopped."
        s.send(text, effort: s.effort, provider: localActiveProvider)
    }

    func renameTask(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        updateTask(id) { $0.title = title; $0.draftTitle = false }
    }

    /// Give the task a short AI title after its first answer.
    private func nameTask(_ id: UUID, session: String) {
        guard let t = task(id), t.draftTitle, !localTitling.contains(session),
              let file = SessionIndex.transcript(session, workdir: t.workdir) else { return }
        localTitling.insert(session)
        let provider = localActiveProvider
        Task {
            let title = await TitleMaker.make(for: file, provider: provider)
            localTitling.remove(session)
            // The owner may have named it in the meantime.
            if let title, task(id)?.draftTitle == true { renameTask(id, to: title) }
        }
    }

    // MARK: Closing and reopening

    /// Stops the task, commits what is left to its branch and removes the worktree.
    func discardTask(_ id: UUID) async {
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
                $0.branch = branch
                $0.closedAt = Date()
                $0.wasRunning = false
                $0.unread = false
            }
            taskSetupLog[id] = nil
            taskChanges[id] = nil
            taskComments[id] = nil
            sessions[key] = nil
            ownerIsHere(t.projectID)
        case .failure(let error):
            if t.phase == .setup { updateTask(id) { $0.setupError = $0.setupError ?? "Setting up was stopped." } }
            notice = "The task was stopped but not discarded, and its folder is still there.\n\n\(error.localizedDescription)"
        }
    }

    // MARK: Changes and merging

    /// Reads what the task changed. While the agent writes this can fail; the last answer stays.
    func loadChanges(_ id: UUID) async {
        guard let t = task(id), t.phase == .active, GitWorktree.isWorktree(t.worktree) else { return }
        let now = await Task.detached {
            try? GitWorktree.changes(t.worktree, baseBranch: t.baseBranch, baseCommit: t.baseCommit, path: ClaudeSession.loginPath)
        }.value
        if let now, task(id)?.isOpen == true, taskChanges[id] != now { taskChanges[id] = now }
    }

    /// Hands the remarks on the changes to the agent. False when they could not be sent.
    func sendComments(_ id: UUID) -> Bool {
        guard let list = taskComments[id], !list.isEmpty, let s = taskSession(id), !s.loading,
              s.send(LineComment.message(list), effort: s.effort, provider: localActiveProvider) else { return false }
        taskComments[id] = nil
        return true
    }

    /// Puts the task's work on its base branch as one commit and closes the task. The task's
    /// branch stays. Throws, and leaves both sides alone, when git cannot do it.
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
        if case .failure(let error) = closed {
            notice = "The task is merged, but its folder could not be removed: \(t.worktree)\n\n\(error.localizedDescription)"
        }
        return outcome
    }

    /// Lets the agent combine both sides on the task's own branch; the owner merges again afterwards.
    func resolveConflicts(_ id: UUID, files: [String]) {
        guard let t = task(id), let s = taskSession(id) else { return }
        s.send("Merging this task into \(t.baseBranch) conflicts in:\n" + files.map { "- " + $0 }.joined(separator: "\n")
               + "\n\nMerge \(t.baseBranch) into your branch, resolve the conflicts so that both sides keep working, check the result and commit.",
               effort: s.effort, provider: localActiveProvider)
    }

    /// Brings back the worktree of a discarded task, or of one whose folder was deleted.
    func reopenTask(_ id: UUID) async {
        guard let t = task(id), t.phase == .active || t.phase == .discarded, !taskBusy.contains(id) else { return }
        taskBusy.insert(id)
        defer { taskBusy.remove(id) }
        let files = localProject(t.projectID)?.copyFiles ?? Project.defaultCopyFiles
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
            updateTask(id) { $0.phase = .active; $0.closedAt = nil }
            objectWillChange.send()
        case .failure(let error):
            notice = error.localizedDescription
        }
    }

    /// Takes a closed task off the list. Its branch and transcript stay.
    func forgetTask(_ id: UUID) {
        guard let t = task(id), !t.isOpen, !taskBusy.contains(id) else { return }
        localTasks.removeAll { $0.id == id }
        taskStates[id] = nil
        TaskStore.save(localTasks)
        if case .task(_, id) = localSelection { openChat(t.projectID) }
    }
}
