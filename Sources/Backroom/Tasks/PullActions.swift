import Foundation

// MARK: - Pull test of a task's changes

extension AppStore {
    /// The copies pull tests work in; each is removed when its test ends.
    static var pullFolder: String { TaskStore.worktreeRoot + "/pull-test" }

    /// What the last test found, as long as the files are the same.
    func pullTest(_ t: WorkTask) -> PullTest? {
        guard let p = task(t.id)?.pull, let now = taskChanges[t.id]?.tree else { return nil }
        return p.tree == now ? p : nil
    }

    func checkCommand(_ projectID: UUID) -> String {
        setup(projectID).check.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func startPull(_ id: UUID, protected: Bool = true) {
        guard let t = task(id), t.phase == .active, pullRunners[id] == nil, !taskBusy.contains(id), GitWorktree.isWorktree(t.worktree) else { return }
        let command = checkCommand(t.projectID)
        guard !command.isEmpty else { return }
        let project = self.project(t.projectID)
        let job = PullRunner.Job(worktree: t.worktree, subdir: t.subdir, projectPath: t.projectPath, repo: t.repo, baseBranch: t.baseBranch,
                                 baseCommit: t.baseCommit, command: command,
                                 setupCommand: (project?.setupCommand ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                 copyFiles: project?.copyFiles ?? Project.defaultCopyFiles,
                                 copy: Self.pullFolder + "/" + id.uuidString.lowercased(), path: ClaudeSession.loginPath, protected: protected)
        let runner = PullRunner(job) { [weak self] now in
            Task { @MainActor in
                // A late word from a test that has ended must not bring it back.
                if self?.pullRunners[id] != nil { self?.pullProgress[id] = now }
            }
        }
        // Copies are left behind when the app quits in the middle of a test.
        let old = pullRunners.isEmpty ? (try? FileManager.default.contentsOfDirectory(atPath: Self.pullFolder)) ?? [] : []
        let stale = old.map { Self.pullFolder + "/" + $0 }
        pullRunners[id] = runner
        pullProgress[id] = PullTest()
        runner.task = Task { [weak self] in
            let result = await Task.detached {
                for path in stale { try? FileManager.default.removeItem(atPath: path) }
                return runner.run()
            }.value
            guard let self else { return }
            self.pullRunners[id] = nil
            self.pullProgress[id] = nil
            // Stopped before it knew anything: what was there stays.
            if result.state == .stopped, !result.hasResult { return }
            self.updateTask(id) { $0.pull = result }
            await self.loadChanges(id)
        }
    }

    /// Stops it and waits until its copy is gone.
    func stopPull(_ id: UUID) async {
        guard let r = pullRunners[id] else { return }
        r.stop()
        await r.task?.value
    }

    /// Asks the agent for a test, or to remove what is not needed. False when it could not be sent.
    func sendPull(_ id: UUID) -> Bool {
        guard let t = task(id), let p = pullTest(t), !p.unnoticed.isEmpty, let s = taskSession(id), !s.loading,
              let provider = s.sendConfig?()?.provider else { return false }
        return s.send(p.message(), effort: s.effort, provider: provider)
    }
}
