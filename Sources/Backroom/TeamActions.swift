import Foundation

// MARK: - Projects as pages, their team, and Triage

extension AppStore {
    // MARK: Pages

    /// The project the window shows.
    var page: UUID {
        if isRemote, let p = remotePage, project(p) != nil { return p }
        return selection?.projectID ?? Self.general.id
    }

    /// Turns the whole window to a project.
    func openProject(_ id: UUID) {
        if isRemote { remotePage = id; return }
        refresh(id)
        // General has no tasks and no team: its page is a new conversation.
        if id == Self.general.id { newTaskLocal(in: id) } else { selectLocal(.home(project: id)) }
    }

    func openProject(at index: Int) {
        let list = allProjects
        if list.indices.contains(index) { openProject(list[index].id) }
    }

    /// The page for new work. General and other machines only have conversations.
    func startNew(in id: UUID, role: WorkTask.Role = .coder) {
        if isRemote || id == Self.general.id { newTask(in: id) } else { selectLocal(.compose(project: id, role: role)) }
    }

    // MARK: What is going on

    /// State of a conversation that is open in the background; nil when nothing happens there.
    func chatState(_ sel: Selection) -> TaskState? {
        guard !isRemote, let s = sessions[sel] else { return nil }
        return s.pending.isEmpty ? (s.isThinking ? .working : nil) : .needsYou
    }

    /// The most urgent thing in a project, for its tile.
    func projectState(_ id: UUID) -> (state: TaskState, unread: Bool)? {
        guard !isRemote else { return nil }
        let tasks = tasks(in: id, open: true)
        var states = tasks.map(taskState)
        for (sel, _) in sessions where sel.projectID == id && !sel.isTask { chatState(sel).map { states.append($0) } }
        for s in [TaskState.needsYou, .interrupted, .setupFailed, .working, .settingUp] where states.contains(s) { return (s, false) }
        return tasks.contains(where: \.unread) ? (.ready, true) : nil
    }

    /// Who is at work in a task right now: a sub-agent while one runs, else the task's own role.
    func activeRole(_ t: WorkTask) -> WorkTask.Role {
        liveTaskSession(t)?.activeRole.map { .init(rawValue: $0) } ?? t.agentRole
    }

    /// Tasks and conversations a role is working in.
    func workingCount(_ role: WorkTask.Role, in id: UUID) -> Int {
        guard !isRemote else { return 0 }
        let tasks = tasks(in: id, open: true).filter { taskState($0) == .working && activeRole($0) == role }.count
        // Chats: only their sub-agents count, a chat itself is nobody's task.
        let live = Set(sessions.filter { $0.key.projectID == id && !$0.key.isTask }.values.map(ObjectIdentifier.init))
        return tasks + sessions.values.reduce(into: Set<ObjectIdentifier>()) { seen, s in
            if live.contains(ObjectIdentifier(s)), s.activeRole == role.rawValue { seen.insert(ObjectIdentifier(s)) }
        }.count
    }

    /// Conversations worth a row of their own; the rest is history.
    func openChats(in id: UUID) -> [SessionInfo] {
        conversations(in: id).filter { s in
            guard !isTriage(s, in: id) else { return false }
            let sel: Selection = s.fromClaude ? .claude(project: id, file: s.file) : .session(project: id, id: s.id)
            return sel == selection || recentChats.contains(s.id) || chatState(sel) != nil
        }
    }

    func history(in id: UUID) -> [SessionInfo] {
        let open = Set(openChats(in: id).map(\.id))
        return conversations(in: id).filter { !open.contains($0.id) && !isTriage($0, in: id) }
    }

    // MARK: Team

    /// Reads the setups from disk; called at launch and whenever Triage finishes a turn.
    func loadTeam(_ id: UUID) {
        guard let p = localProject(id), id != Self.general.id else { return }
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

    /// Nobody has introduced this project yet.
    func needsTriage(_ p: Project) -> Bool {
        !isRemote && p.id != Self.general.id && teams[p.id] == nil && teamDrafts[p.id] == nil
            && (ownAgents[p.id] ?? []).isEmpty && p.triageSkipped != true
    }

    func acceptDraft(_ id: UUID) {
        guard let team = teamDrafts[id]?.team, let i = localProjects.firstIndex(where: { $0.id == id }) else { return }
        TeamStore.save(team, for: id)
        try? FileManager.default.removeItem(atPath: TeamStore.draftFile(id))
        localProjects[i].setupCommand = team.setupCommand.isEmpty ? nil : team.setupCommand
        if !team.baseBranch.isEmpty { localProjects[i].baseBranch = team.baseBranch }
        ProjectStore.save(localProjects)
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

    func skipTriage(_ id: UUID) {
        guard let i = localProjects.firstIndex(where: { $0.id == id }) else { return }
        localProjects[i].triageSkipped = true
        ProjectStore.save(localProjects)
    }

    /// What a conversation in this project is started with, read again before every start.
    func agentSetup(_ id: UUID, role: WorkTask.Role) -> AgentSetup {
        guard let p = localProject(id), id != Self.general.id else { return AgentSetup() }
        if role == .triage {
            let current = teams[id] == nil ? nil : TeamStore.file(id)
            return AgentSetup(prompt: Triage.prompt(project: p.path, draft: TeamStore.draftFile(id), current: current,
                                                    language: Triage.language))
        }
        guard let team = teams[id] else { return AgentSetup() }
        return AgentSetup(prompt: team.prompt(as: role), agents: team.agentsJSON)
    }

    // MARK: Triage

    func isTriage(_ s: SessionInfo, in id: UUID) -> Bool { !isRemote && localProject(id)?.triageSession == s.id }

    func isTriage(_ sel: Selection) -> Bool {
        switch sel {
        case .newTask(_, let token): return triageTokens.contains(token)
        case .session(let p, let id): return localProject(p)?.triageSession == id
        default: return false
        }
    }

    /// Triage's conversation in a project, if it has one.
    func triageSelection(_ id: UUID) -> Selection? {
        if let sid = localProject(id)?.triageSession,
           sessions[.session(project: id, id: sid)] != nil || localSessionLists[id]?.contains(where: { $0.id == sid }) == true {
            return .session(project: id, id: sid)
        }
        return sessions.keys.first { $0.projectID == id && isTriage($0) }
    }

    /// Opens Triage's conversation, or starts it. `message` is sent there when given.
    func openTriage(_ id: UUID, message: String? = nil) {
        guard !isRemote, localProject(id) != nil, id != Self.general.id else { return }
        let old = triageSelection(id)
        let provider = localActiveProvider
        guard old != nil && message == nil || !provider.needsKey || KeyStore.hasKey(provider.keychainService) else {
            notice = "No API key for \(provider.name). Add it in Settings → Providers."
            return
        }
        let sel: Selection
        if let old { sel = old } else {
            let token = UUID()
            triageTokens.insert(token)
            sel = .newTask(project: id, token: token)
        }
        selectLocal(sel)
        guard let text = message ?? (old == nil ? Triage.request : nil), let s = localSessionFor(sel) else { return }
        // Its draft goes there, and Claude Code does not make folders outside the project unasked.
        try? FileManager.default.createDirectory(atPath: TeamStore.folder(id), withIntermediateDirectories: true)
        if s.mode == .plan { s.setMode(.auto) }
        s.send(text, effort: s.effort, provider: provider)
    }
}

/// Triage's proposal as read from disk: a setup, or why it cannot be used.
struct TeamDraft: Equatable {
    var team: ProjectTeam?
    var error: String?
}
