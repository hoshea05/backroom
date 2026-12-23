import Foundation

/// The last output of a command that runs in the background.
private final class LastOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    var text: String {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

// MARK: - A task's work in parts

extension AppStore {
    /// Without a started part only a small change is fine; anything larger needs a plan first.
    func workLimit(_ id: UUID) -> WorkLimit {
        var limit = WorkLimit(minutes: partMinutes, lines: partLines, agents: partAgents)
        if task(id)?.plan == nil || task(id)?.plan?.state == .proposed {
            limit.lines = min(40, partLines)
            limit.wrapUp = "This is more than a small change. Stop changing files now, leave the code in a working state, and end your turn with a plan block for what is still to do."
        }
        return limit
    }

    /// A turn starts: what the owner writes after a part belongs to that part.
    func partTurnStarted(_ id: UUID) {
        // The owner did not wait for the check.
        partJobs[id]?.stop()
        partJobs[id] = nil
        guard task(id)?.plan?.state == .review else { return }
        updateTask(id) { $0.plan?.state = .working }
    }

    /// Discarding: nothing may run in the worktree any more.
    func stopPartJob(_ id: UUID) async {
        guard let job = partJobs[id] else { return }
        job.stop()
        await job.job?.value
        partJobs[id] = nil
    }

    // MARK: The end of a part

    /// The agent has stopped: take its plan, or look at what the part did. Safe to call again.
    func settlePart(_ id: UUID) {
        guard let t = task(id), t.phase == .active, partJobs[id] == nil, !taskBusy.contains(id),
              let s = liveTaskSession(t), !s.isThinking else { return }
        if let parts = s.takePlan() {
            updateTask(id) { t in
                if t.plan == nil { t.plan = TaskPlan(parts: parts) } else { t.plan?.propose(parts) }
            }
            return
        }
        if t.plan?.state == .working { reviewPart(id) }
    }

    /// Compares the files with the state before the part and runs the project's check.
    func reviewPart(_ id: UUID) {
        guard let t = task(id), let plan = t.plan, plan.state == .working, let part = plan.part, let before = plan.before,
              let s = taskSession(id), !s.isThinking, partJobs[id] == nil else { return }
        let outcome = s.turnOutcome
        let command = (teams[t.projectID]?.check ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let job = TaskSetup()
        partJobs[id] = job
        refreshTaskState(id)
        job.job = Task { [weak self] in
            let found = await Task.detached { () -> Result<TaskPlan.Result, Error> in
                Result {
                    let path = ClaudeSession.loginPath
                    var r = TaskPlan.Result()
                    r.tree = try GitWorktree.snapshot(t.worktree, path: path)
                    // Only talked about: the last check still counts.
                    if let last = plan.result, last.tree == r.tree { return last }
                    let changes = try GitWorktree.changes(t.worktree, from: before, to: r.tree, path: path)
                    r.files = changes.files.count
                    r.added = changes.added
                    r.deleted = changes.deleted
                    r.outside = changes.files.map(\.path).filter { !part.covers($0) }
                    if outcome == .finished || outcome == .wrappedUp, !command.isEmpty, r.files > 0 {
                        r.check = Self.runCheck(command, in: t.workdir, job)
                        // The check may leave files behind; they are not the agent's next change.
                        r.tree = try GitWorktree.snapshot(t.worktree, path: path)
                    }
                    return r
                }
            }.value
            self?.finishReview(id, job, outcome, found)
        }
    }

    nonisolated private static func runCheck(_ command: String, in dir: String, _ job: TaskSetup) -> TaskPlan.Check {
        let output = LastOutput()
        let late = DispatchWorkItem { job.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 600, execute: late)
        let code = job.runCommand(command, in: dir) { output.text = $0 }
        late.cancel()
        let end = job.isStopped ? "\nStopped before it was finished (a check may take 10 minutes)." : code == 0 ? "" : "\n(exit \(code))"
        return .init(command: command, ok: code == 0 && !job.isStopped, output: String(output.text.suffix(4000)) + end)
    }

    private func finishReview(_ id: UUID, _ job: TaskSetup, _ outcome: ClaudeSession.TurnOutcome, _ found: Result<TaskPlan.Result, Error>) {
        // Someone went on in the meantime: a message, or the task was closed.
        guard partJobs[id] === job else { return }
        partJobs[id] = nil
        defer { refreshTaskState(id) }
        guard let t = task(id), t.phase == .active, var plan = t.plan, plan.state == .working, let s = liveTaskSession(t),
              !s.isThinking, !taskBusy.contains(id) else { return }
        guard case .success(var r) = found else {
            if case .failure(let e) = found { notice = "The changes of this part cannot be read.\n\n\(e.localizedDescription)" }
            updateTask(id) { $0.plan?.state = .review; $0.plan?.result = nil }
            return
        }
        let looked = plan.result?.tree != r.tree
        switch outcome {
        case .finished: if looked { r.stopped = nil }
        case .stopped: r.stopped = "you stopped it"
        case .failed: r.stopped = "the last request failed"
        case .limit(let why): r.stopped = why
        case .wrappedUp: r.stopped = "it got close to the limit"
        }
        if looked, let check = r.check { plan.failures = check.ok ? 0 : plan.failures + 1 }
        plan.result = r
        plan.state = .review
        let last = plan

        // One try to repair it, with more thought, if there is time left.
        if looked, r.stopped == nil, r.check?.ok == false, plan.failures == 1, let check = r.check,
           workLimit(id).used(seconds: s.stretchSeconds, lines: s.stretchLines) < 0.8, let provider = s.sendConfig?()?.provider {
            updateTask(id) { $0.plan = last; $0.plan?.state = .working }
            s.thinking = (plan.part?.effort ?? .low).raised
            if s.send(TaskPlan.fixMessage(check), effort: s.effort, provider: provider, sameStretch: true) { return }
        }
        updateTask(id) {
            $0.plan = last
            $0.unread = self.localSelection != .task(project: t.projectID, id: id)
        }
        // Hands-off goes on only with proof.
        if s.effort == .run, looked, r.stopped == nil, r.check?.ok == true, r.outside.isEmpty, !plan.isLast, s.queue.isEmpty {
            startPart(id)
        }
    }

    // MARK: The owner's choices

    /// Starts the proposed part, or the one after the part that was just looked at.
    func startPart(_ id: UUID) {
        guard let t = task(id), t.phase == .active, let plan = t.plan, plan.state != .working, partJobs[id] == nil,
              !taskBusy.contains(id), let s = taskSession(id), !s.isThinking, !s.loading else { return }
        let index = plan.state == .review ? plan.current + 1 : plan.current
        guard plan.parts.indices.contains(index) else { return }
        guard let provider = s.sendConfig?()?.provider else {
            notice = "No API key for \(localActiveProvider.name). Add it in Settings → Providers."
            return
        }
        partJob(id, { try GitWorktree.snapshot(t.worktree, path: ClaudeSession.loginPath) }) { [weak self] tree in
            guard let self, self.task(id)?.plan == plan, !s.isThinking else { return }
            self.updateTask(id) { $0.plan?.begin(index, before: tree) }
            s.thinking = plan.parts[index].effort
            let text = plan.message(for: index, review: s.effort == .run, agents: self.partAgents, undone: plan.undone)
            if !s.send(text, effort: s.effort, provider: provider) { self.updateTask(id) { $0.plan = plan } }
        }
    }

    /// The part ended early: go on with it, with a new limit.
    func resumePart(_ id: UUID) {
        guard let plan = task(id)?.plan, plan.state == .review, partJobs[id] == nil, let s = taskSession(id),
              !s.isThinking, !s.loading else { return }
        s.send("Go on with part \(plan.current + 1) where you stopped. Finish this part only, then stop.",
               effort: s.effort, provider: localActiveProvider)
    }

    /// Puts the files back as they were before the part. The undone work stays in the branch's history.
    func undoPart(_ id: UUID) {
        guard let t = task(id), t.phase == .active, let plan = t.plan, plan.state == .review, let before = plan.before,
              let part = plan.part, partJobs[id] == nil, !taskBusy.contains(id), liveTaskSession(t)?.isThinking != true else { return }
        partJob(id, { try GitWorktree.restore(t.worktree, to: before, name: part.title, path: ClaudeSession.loginPath) }) { [weak self] _ in
            guard let self else { return }
            self.updateTask(id) {
                $0.plan?.state = .proposed
                $0.plan?.result = nil
                $0.plan?.undone = true
            }
            Task { await self.loadChanges(id) }
        }
    }

    /// Git work between two parts. An error is shown and nothing else happens.
    private func partJob<T: Sendable>(_ id: UUID, _ work: @escaping @Sendable () throws -> T, then: @escaping @MainActor (T) -> Void) {
        let job = TaskSetup()
        partJobs[id] = job
        refreshTaskState(id)
        job.job = Task { [weak self] in
            let result = await Task.detached { Result { try work() } }.value
            guard let self, self.partJobs[id] === job else { return }
            self.partJobs[id] = nil
            switch result {
            case .success(let value): if !job.isStopped { then(value) }
            case .failure(let error): self.notice = error.localizedDescription
            }
            self.refreshTaskState(id)
        }
    }
}
