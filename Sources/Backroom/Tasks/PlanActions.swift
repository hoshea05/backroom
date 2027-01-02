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
    /// Thinking depth: the owner's choice if there is one, else judged for each message.
    func watchDepth(_ s: ClaudeSession) {
        if let id = s.sessionID {
            s.restoreThinking(SessionIndex.thinking(id))
            if let choice = SessionIndex.modelChoice(id) { s.modelChoice = choice }
        }
        s.onThinkingChange = { [weak s] t in if let id = s?.sessionID { SessionIndex.setThinking(t, for: id) } }
        s.onModelChoiceChange = { [weak s] choice in
            if let id = s?.sessionID { SessionIndex.setModelChoice(choice, for: id) }
        }
        s.judgeDepth = { [weak self] text in
            guard let provider = self?.activeProvider else { return .usual }
            return await DepthJudge.judge(text, provider: provider)
        }
    }

    /// Going on without the owner is fine: nobody waits to be heard, and it has not been long.
    private func mayGoOn(_ s: ClaudeSession) -> Bool {
        s.effort == .natural && s.queue.isEmpty && s.pending.isEmpty && s.aloneSeconds < Double(aloneMinutes * 60)
    }

    /// Work without a plan that got long: Claude checks itself and goes on, or the owner has a look.
    func checkpoint(_ s: ClaudeSession) {
        guard !s.isThinking, s.effort == .natural, s.takeLimit() else { return }
        if mayGoOn(s), let provider = s.sendConfig?()?.provider {
            s.send(TaskPlan.checkpoint(nil, Say(s.items)), effort: s.effort, provider: provider, stretch: .next)
        } else if s.queue.isEmpty {
            s.items.append(.note(text: "It worked \(aloneMinutes) minutes on its own and waits for you."))
        }
    }

    /// With a stop after every part, only a small change is fine without a plan.
    func workLimit(_ id: UUID) -> WorkLimit {
        var limit = WorkLimit(minutes: partMinutes, lines: partLines, quietMinutes: aloneMinutes, agents: partAgents)
        guard let t = task(id), liveTaskSession(t)?.effort == .steps else { return limit }
        if t.plan == nil || t.plan?.state == .proposed {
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
            if mayGoOn(s), s.turnOutcome == .finished || s.turnOutcome == .wrappedUp { startPart(id, by: .next) }
            return
        }
        if t.plan?.state == .working { reviewPart(id) } else if t.plan == nil { checkpoint(s) }
    }

    /// Compares the files with the state before the part and runs the project's check.
    func reviewPart(_ id: UUID) {
        guard let t = task(id), let plan = t.plan, plan.state == .working, let part = plan.part, let before = plan.before,
              let s = taskSession(id), !s.isThinking, partJobs[id] == nil else { return }
        let outcome = s.turnOutcome
        let command = (teams[t.projectID]?.check ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let runs: Bool
        switch outcome {
        case .finished, .wrappedUp, .limit: runs = !command.isEmpty
        case .stopped, .failed: runs = false
        }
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
                    if runs, r.files > 0 {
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
        let summary = lastWords(of: s).map { String($0.prefix(1200)) }
        guard case .success(var r) = found else {
            if case .failure(let e) = found { notice = "The changes of this part cannot be read.\n\n\(e.localizedDescription)" }
            updateTask(id) { $0.plan?.state = .review; $0.plan?.result = nil }
            return
        }
        let changed = plan.result?.tree != r.tree
        // An answer to Backroom counts too, even if no file had to change.
        let looked = changed || plan.asked
        // What the agent said about the work stays on the part for the plan card.
        if looked, let summary, plan.parts.indices.contains(plan.current) { plan.parts[plan.current].summary = summary }
        plan.asked = false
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
        let onTrack = looked && plan.failures < 2 && mayGoOn(s)
        let provider = s.sendConfig?()?.provider
        /// Backroom answers instead of the owner, and the part goes on.
        func reply(_ text: String, _ stretch: ClaudeSession.Stretch, depth: Thinking? = nil) -> Bool {
            guard let provider else { return false }
            updateTask(id) { $0.plan = plan; $0.plan?.state = .working; $0.plan?.asked = true }
            return s.send(text, effort: s.effort, provider: provider, stretch: stretch, depth: depth)
        }

        // Too long for one go: Claude looks at its own work before it goes on.
        if onTrack, changed, r.stopped != nil, outcome != .stopped, outcome != .failed {
            if reply(TaskPlan.checkpoint(r.check, Say(t.request)), .next) { return }
        }
        // One try to repair it, with more thought, if there is time left.
        if looked, r.stopped == nil, r.check?.ok == false, plan.failures == 1, let check = r.check,
           workLimit(id).used(seconds: s.stretchSeconds, lines: s.stretchLines) < 0.8 {
            if reply(TaskPlan.fixMessage(check, Say(t.request)), .same, depth: .max) { return }
        }
        let fine = r.stopped == nil && r.check?.ok != false
        if onTrack, fine, !r.outside.isEmpty, !plan.explained {
            plan.explained = true
            if reply(TaskPlan.outsideMessage(r.outside, Say(t.request)), .same) { return }
        }
        if looked, fine, s.effort == .natural, !plan.isLast, !onTrack, s.queue.isEmpty {
            plan.result?.stopped = "it worked \(aloneMinutes) minutes on its own"
        }
        updateTask(id) {
            $0.plan = plan
            $0.unread = self.selection != .task(project: t.projectID, id: id)
        }
        if onTrack, fine, !plan.isLast { startPart(id, by: .next) }
    }

    // MARK: The owner's choices

    /// Starts the proposed part, or the one after the part that was just looked at.
    func startPart(_ id: UUID, by stretch: ClaudeSession.Stretch = .owner) {
        guard let t = task(id), t.phase == .active, let plan = t.plan, plan.state != .working, partJobs[id] == nil,
              !taskBusy.contains(id), let s = taskSession(id), !s.isThinking, !s.loading else { return }
        let index = plan.state == .review ? plan.current + 1 : plan.current
        guard plan.parts.indices.contains(index) else { return }
        guard let provider = s.sendConfig?()?.provider else {
            notice = noKeyMessage
            return
        }
        partJob(id, { try GitWorktree.snapshot(t.worktree, path: ClaudeSession.loginPath) }) { [weak self] tree in
            guard let self, self.task(id)?.plan == plan, !s.isThinking else { return }
            self.updateTask(id) { $0.plan?.begin(index, before: tree) }
            let text = plan.message(for: index, agents: self.partAgents, undone: plan.undone, Say(t.request))
            if !s.send(text, effort: s.effort, provider: provider, stretch: stretch, depth: plan.parts[index].effort) { self.updateTask(id) { $0.plan = plan } }
        }
    }

    /// The part ended early: go on with it, with a new limit.
    func resumePart(_ id: UUID) {
        guard let t = task(id), let plan = t.plan, plan.state == .review, partJobs[id] == nil, let s = taskSession(id),
              !s.isThinking, !s.loading else { return }
        s.send(Say(t.request)("Go on with part \(plan.current + 1) where you stopped. Finish this part only, then stop.",
                               "从停下的地方接着做第 \(plan.current + 1) 部分。只做完这一部分，然后停下。"),
               effort: s.effort, provider: activeProvider, depth: plan.part?.effort)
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
