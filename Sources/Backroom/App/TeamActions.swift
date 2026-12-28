import Foundation

// MARK: - Projects as pages, and their team

extension AppStore {
    // MARK: Pages

    /// The project the window shows.
    var page: UUID { selection?.projectID ?? Self.general.id }

    /// Turns the whole window to a project.
    func openProject(_ id: UUID) {
        refresh(id)
        // General has no chat of its own: it opens on a new conversation.
        if id == Self.general.id { newTask(in: id) } else { openChat(id) }
    }

    /// Where new work begins: the project's chat, or a new conversation in General.
    func startNew(in id: UUID) {
        if id == Self.general.id { newTask(in: id) } else { openChat(id) }
    }

    // MARK: What is going on

    /// State of a conversation that is open in the background; nil when nothing happens there.
    func chatState(_ sel: Selection) -> TaskState? {
        guard let s = sessions[sel] else { return nil }
        return s.pending.isEmpty ? (s.isThinking ? .working : nil) : .needsYou
    }

    /// The most urgent thing in a project, for its tile.
    func projectState(_ id: UUID) -> (state: TaskState, unread: Bool)? {
        let tasks = tasks(in: id, open: true)
        var states = tasks.map(taskState)
        for (sel, _) in sessions where sel.projectID == id && !sel.isTask && !isBoardChat(sel) { chatState(sel).map { states.append($0) } }
        for s in [TaskState.needsYou, .proHold, .interrupted, .setupFailed, .working, .settingUp, .waiting] where states.contains(s) { return (s, false) }
        return triageUnread.contains(id) || tasks.contains(where: \.unread) ? (.ready, true) : nil
    }

    /// Who is at work in a task right now: a sub-agent while one runs, else the task's own role.
    func activeRole(_ t: WorkTask) -> WorkTask.Role {
        liveTaskSession(t)?.activeRole.map { .init(rawValue: $0) } ?? t.agentRole
    }

    /// Conversations worth a row of their own; the rest is history.
    func openChats(in id: UUID) -> [SessionInfo] {
        conversations(in: id).filter { s in
            guard !isTriage(s, in: id), !isBoardChat(s, in: id) else { return false }
            let sel: Selection = s.fromClaude ? .claude(project: id, file: s.file) : .session(project: id, id: s.id)
            return sel == selection || recentChats.contains(s.id) || chatState(sel) != nil
        }
    }

    func history(in id: UUID) -> [SessionInfo] {
        let open = Set(openChats(in: id).map(\.id))
        return conversations(in: id).filter { !open.contains($0.id) && !isTriage($0, in: id) && !isBoardChat($0, in: id) }
    }

    // MARK: Team

    /// Reads the setups from disk; called at launch and whenever the project's chat ends a turn.
    func loadTeam(_ id: UUID) {
        guard let p = project(id), id != Self.general.id else { return }
        if boards[id] == nil {
            let loaded = BoardStore.loadChecked(id)
            if let board = loaded.board {
                var board = board
                board.assignNumbers(tasks: tasks(in: id, open: true) + tasks(in: id, open: false))
                boards[id] = board
                if var p = boardProblems[id] {
                    p.unreadable = nil
                    boardProblems[id] = p.isEmpty ? nil : p
                }
            } else if let unreadable = loaded.unreadable {
                boardProblems[id, default: .init()].unreadable = unreadable
            }
        }
        loadBoardChat(id)
        progress[id] = ProgressStore.load(id)
        teams[id] = try? TeamStore.read(TeamStore.file(id))?.get()
        teamDrafts[id] = TeamStore.read(TeamStore.draftFile(id)).map { r in
            switch r {
            case .success(let t): return TeamDraft(team: t, error: nil)
            case .failure(let e):
                let why = (e as? DecodingError).map(String.init(describing:)) ?? e.localizedDescription
                return TeamDraft(team: nil, error: why)
            }
        }
        ownAgents[id] = TeamStore.ownAgents(p.path)
    }

    /// The project's sub-agents: Backroom's setup first, then the ones in the repository.
    func roles(in id: UUID) -> [TeamRole] {
        let mine = teams[id]?.roles ?? []
        return mine + (ownAgents[id] ?? []).filter { a in !mine.contains { $0.name == a.name } }
    }

    /// Everyone Triage can give a task to, besides the coder.
    func helpers(in id: UUID) -> [TeamRole] {
        let own = roles(in: id)
        return own + TeamRole.builtIn.filter { b in !own.contains { $0.name == b.name } }
    }

    func acceptDraft(_ id: UUID) {
        guard let team = teamDrafts[id]?.team, let i = projects.firstIndex(where: { $0.id == id }) else { return }
        TeamStore.save(team, for: id)
        try? FileManager.default.removeItem(atPath: TeamStore.draftFile(id))
        projects[i].setupCommand = team.setupCommand.isEmpty ? nil : team.setupCommand
        projects[i].baseBranch = team.baseBranch.isEmpty ? nil : team.baseBranch
        ProjectStore.save(projects)
        loadTeam(id)
    }

    func dropDraft(_ id: UUID) {
        try? FileManager.default.removeItem(atPath: TeamStore.draftFile(id))
        loadTeam(id)
    }

    func removeRole(_ name: String, in id: UUID) {
        guard var team = teams[id] else { return }
        team.roles.removeAll { $0.name == name }
        TeamStore.save(team, for: id)
        loadTeam(id)
    }

    /// What a conversation in this project is started with, read again before every start.
    func agentSetup(_ id: UUID, role: WorkTask.Role) -> AgentSetup {
        guard let p = project(id), id != Self.general.id else { return AgentSetup() }
        if role == .triage {
            let file = TeamStore.file(id)
            return AgentSetup(prompt: Coordinator.prompt(
                project: p.path, isRepo: GitWorktree.isRepository(p.path), team: teams[id], roles: helpers(in: id),
                draft: TeamStore.draftFile(id), current: teams[id] == nil ? nil : file, language: Coordinator.language,
                provider: activeProvider))
        }
        if role == .board {
            return AgentSetup(prompt: BoardCoordinator.prompt(language: Coordinator.language))
        }
        var team = teams[id] ?? ProjectTeam()
        // One of Backroom's own, for a project without such a role.
        let mine = roles(in: id).contains { $0.role == role } ? nil : TeamRole.builtIn.first { $0.role == role }
        guard teams[id] != nil || mine != nil else { return AgentSetup() }
        if let mine { team.roles.append(mine) }
        guard mine == nil else { return AgentSetup(prompt: team.prompt(as: role), agents: teams[id]?.agentsJSON) }
        return AgentSetup(prompt: team.prompt(as: role), agents: team.agentsJSON)
    }

    // MARK: The project's chat (saved as "triage")

    func isTriage(_ s: SessionInfo, in id: UUID) -> Bool { project(id)?.triageSession == s.id }

    func isTriage(_ sel: Selection) -> Bool {
        switch sel {
        case .newTask(_, let token): return triageTokens[token] != nil
        case .session(let p, let id): return project(p)?.triageSession == id
        default: return false
        }
    }

    /// The project's chat, once something was said in it.
    func triageSelection(_ id: UUID) -> Selection? {
        if let p = project(id), let sid = p.triageSession,
           sessions[.session(project: id, id: sid)] != nil || sessionLists[id]?.contains(where: { $0.id == sid })
               // The list has not been read yet.
               ?? (SessionIndex.transcript(sid, workdir: p.path) != nil) {
            return .session(project: id, id: sid)
        }
        return sessions.keys.first { $0.projectID == id && isTriage($0) }
    }
}

/// The proposed setup as read from disk: a setup, or why it cannot be used.
struct TeamDraft: Equatable {
    var team: ProjectTeam?
    var error: String?
}
