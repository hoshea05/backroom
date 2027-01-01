import Foundation
import Combine

// MARK: - Conversations: opening, listing, naming, moving

extension AppStore {
    // MARK: Opening

    /// The conversation behind a row; made on first use.
    func session(for sel: Selection) -> ClaudeSession? {
        if let s = sessions[sel] { return s }
        guard let project = project(sel.projectID) else { return nil }
        let s: ClaudeSession
        switch sel {
        case .task(_, let id): return taskSession(id)
        case .incognito(let token): return incognitoSession(token)
        case .home, .board: return nil
        case .newTask: s = ClaudeSession(project: project)
        case .boardChat(let id):
            if let current = BoardChatStore.load(id).current {
                s = ClaudeSession(project: project, resume: saved(current, in: project))
            } else {
                s = ClaudeSession(project: project)
            }
        case .session(_, let id):
            s = ClaudeSession(project: project, resume: saved(id, in: project))
            attachSide(s, key: SideChatKey.conversation(id))
        case .claude(_, let file):
            guard let info = claudeLists[project.id]?.first(where: { $0.file == file }) else { return nil }
            s = ClaudeSession(project: project, resume: info, imported: true)   // read-only until continued
            attachSide(s, key: SideChatKey.conversation(info.id))
        }
        // Each conversation remembers its own way of working.
        s.effort = s.sessionID.flatMap { SessionIndex.efforts()[$0] }.flatMap(Effort.init(rawValue:)) ?? effort
        s.onEffortChange = { [weak self, weak s] e in
            if let id = s?.sessionID { SessionIndex.setEffort(e, for: id) }
            self?.objectWillChange.send()
        }
        let isChat = isTriage(sel)
        let isBoard = isBoardChat(sel)
        if isChat { setUpChat(s, project) } else if isBoard { setUpBoardChat(s, project) }
        s.agentSetup = { [weak self] in
            let role: WorkTask.Role = isChat ? .triage : (isBoard ? .board : .coder)
            return self?.agentSetup(project.id, role: role) ?? AgentSetup()
        }
        // The board coordinator stays on the main model at low effort; it never depth-judges.
        if isBoard { s.fixThinking(.low) } else { watchDepth(s) }
        s.onIdle = { [weak self, weak s] in
            guard let self, let s else { return }
            if !isBoard { self.checkpoint(s) }
            if isChat { self.sendReports(project.id) }
        }
        if isChat { s.onUnqueued = { [weak self] text in self?.takeBack(message: text, in: project.id) } }
        s.onTurnStart = { [weak self, weak s] in
            guard let self, let s else { return }
            if let id = s.sessionID, !isBoard { self.recentChats.insert(id) }
            // Reports and checkpoints go on without the owner.
            if isChat, !self.reportTurns.contains(project.id), s.aloneSeconds == 0 { self.ownerIsHere(project.id) }
        }
        s.onSessionID = { [weak self, weak s] id in
            guard let self, let s else { return }
            if isBoard {
                self.recordBoardChat(s, id: id, project: project)
            } else {
                self.listed(s, as: id, in: project, isChat: isChat)
            }
        }
        s.onTurnEnd = { [weak self, weak s] _ in
            guard let self, let s else { return }
            self.refresh(project.id)
            if isChat {
                self.loadTeam(project.id)
                self.takeWork(project.id, from: s)
            } else if isBoard {
                self.loadTeam(project.id)
                self.takeBoardWork(project.id, from: s)
            } else {
                self.nameConversation(s, in: project)
            }
            // After the session is done with the turn: a waiting message may start the next one.
            Task { @MainActor in
                if !isBoard { self.checkpoint(s) }
                if isChat { self.sendReports(project.id) }
            }
        }
        // The chat's answer to a report never came.
        if isChat { s.onBroken = { [weak self] in self?.reportTurns.remove(project.id) } }
        connect(s)
        attach(s, to: sel)
        return s
    }

    /// The project's chat hands work out instead of doing it.
    private func setUpChat(_ s: ClaudeSession, _ project: Project) {
        s.role = .triage
        // Claude Code does not make folders outside the project unasked.
        try? FileManager.default.createDirectory(atPath: TeamStore.folder(project.id), withIntermediateDirectories: true)
        // Without git there are no tasks, and the chat does the work itself.
        if GitWorktree.isRepository(project.path) { s.allowedFile = TeamStore.draftFile(project.id) }
        s.context = { [weak self] in self?.chatContext(project.id) }
    }

    /// The Board page's coordinator: only the board, with the board context on every message.
    private func setUpBoardChat(_ s: ClaudeSession, _ project: Project) {
        s.role = .board
        try? FileManager.default.createDirectory(atPath: TeamStore.folder(project.id), withIntermediateDirectories: true)
        s.context = { [weak self] in self?.boardChatContext(project.id) }
    }

    /// What every kind of conversation gets from the settings.
    func connect(_ s: ClaudeSession) {
        s.mode = mode
        s.onModeChange = { [weak self] in self?.mode = $0 }
        s.workLimit = { [weak self] in
            guard let self else { return WorkLimit() }
            return WorkLimit(minutes: self.partMinutes, lines: self.partLines, agents: self.partAgents, quietMinutes: self.aloneMinutes)
        }
        s.sendConfig = { [weak self, weak s] in
            guard let self, let provider = self.usableProvider() else { return nil }
            return (effort: s?.effort ?? self.effort, provider: provider)
        }
    }

    /// Keeps a live conversation under its row and passes its changes on.
    func attach(_ s: ClaudeSession, to sel: Selection) {
        sessions[sel] = s
        s.watcher = s.objectWillChange.sink { [weak self, weak s] _ in
            // Many times a second; one look per round of the main loop is enough.
            guard let s, !s.watchScheduled else { return }
            s.watchScheduled = true
            Task { @MainActor in
                s.watchScheduled = false
                if case .task(_, let id) = sel { self?.refreshTaskState(id) }
                // The sidebar only hears about what it shows.
                var now = "\(s.pending.isEmpty)|\(s.isThinking)|\(s.activeRole ?? "")"
                if case .task(_, let id) = sel, let self, let t = self.task(id) {
                    // The row's progress line follows the task's last words while it streams.
                    let live = self.lastWords(of: s) ?? ""
                    now += "|\(t.lastWords ?? "")|\(live.count):\(live.hashValue)"
                }
                if s.shownActivity != now { s.shownActivity = now; self?.activity += 1 }
            }
        }
    }

    /// Claude Code has named a conversation (said again at the start of every turn).
    private func listed(_ s: ClaudeSession, as id: String, in project: Project, isChat: Bool) {
        // A read-only Claude Code row stays where it is; only Continue makes it editable.
        guard !s.imported else { return }
        let key = Selection.session(project: project.id, id: id)
        guard sessions[key] !== s else { return }
        SessionIndex.setEffort(s.effort, for: id)
        SessionIndex.setThinking(s.fixedThinking, for: id)
        SessionIndex.setModelChoice(s.modelChoice, for: id)
        recentChats.insert(id)
        if isChat, let i = projects.firstIndex(where: { $0.id == project.id }), projects[i].triageSession != id {
            projects[i].triageSession = id
            ProjectStore.save(projects)
        }
        // From now on it has one row, under its own name, and its own side-chat thread.
        if s.sideThreadKey == nil { attachSide(s, key: SideChatKey.conversation(id)) }
        let before = sessions.filter { $0.value === s }.map(\.key)
        sessions[key] = s
        if let selection, before.contains(selection) { self.selection = key }
        for old in before {
            sessions[old] = nil
            if case .newTask(_, let token) = old { triageTokens[token] = nil }
        }
        watchListing(s, id, in: project)
    }

    func info(for sel: Selection) -> SessionInfo? {
        switch sel {
        case .session(let p, let id): return sessionLists[p]?.first { $0.id == id }
        case .claude(let p, let file): return claudeLists[p]?.first { $0.file == file }
        case .newTask, .task, .home, .board, .boardChat, .incognito: return nil
        }
    }

    /// A saved conversation, also when the lists have not been read yet.
    private func saved(_ id: String, in project: Project) -> SessionInfo {
        sessionLists[project.id]?.first { $0.id == id }
            ?? SessionInfo(id: id, title: "", date: Date(),
                           file: SessionIndex.transcript(id, workdir: project.path) ?? SessionIndex.folder(for: project.path) + "/" + id + ".jsonl")
    }

    func newTask(in projectID: UUID) { selection = .newTask(project: projectID, token: UUID()) }

    /// Copies a Claude Code conversation into this project and opens it for continuing.
    func continueClaude(_ info: SessionInfo, in projectID: UUID) -> String? {
        guard let project = project(projectID) else { return nil }
        if Paths.isBlocked(project.path) { return "That folder is blocked." }
        guard ClaudeImport.copyForResume(info, into: project.path) else { return "Could not copy the conversation." }
        sessions[.claude(project: projectID, file: info.file)] = nil
        recentChats.insert(info.id)
        refresh(projectID)
        selection = .session(project: projectID, id: info.id)
        return nil
    }

    /// Starts over in the same project with a hand-off note in the input (not sent), so a long
    /// conversation stops resending its whole history. Returns false if it failed.
    func continueFresh(from s: ClaudeSession, project: Project) async -> Bool {
        guard let id = s.sessionID, let file = SessionIndex.transcript(id, workdir: project.path) else { return false }
        let title = SessionIndex.names()[id] ?? sessionLists[project.id]?.first { $0.id == id }?.title ?? "the previous session"
        guard let note = await HandOff.make(for: file, provider: activeProvider) else { return false }
        if s.role == .triage { startChatOver(project.id) } else { newTask(in: project.id) }
        selection.flatMap(session(for:))?.draft = "Continuing from \u{201C}\(title)\u{201D}:\n\(note)\n\n"
        return true
    }

    /// A project keeps one chat: an empty one takes over, the old one becomes history. Open tasks go on.
    func startChatOver(_ id: UUID) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        let old = projects[i].triageSession
        for (key, s) in sessions where key.projectID == id && isTriage(key) { s.stop(); sessions[key] = nil }
        triageTokens = triageTokens.filter { $0.value != id }
        if let old { recentChats.remove(old) }
        projects[i].triageSession = nil
        ProjectStore.save(projects)
        selection = chatSelection(id)
    }

    // MARK: Lists

    /// Backroom conversations plus matching Claude Code ones, newest first, no duplicates.
    func conversations(in projectID: UUID) -> [SessionInfo] {
        let own = sessionLists[projectID] ?? []
        guard let claude = claudeLists[projectID], !claude.isEmpty else { return own }
        let ownIDs = Set(own.map(\.id))
        return (own + claude.filter { !ownIDs.contains($0.id) }).sorted { $0.date > $1.date }
    }

    /// One project after the other: all at once would keep every core busy at launch.
    private static let reader = DispatchQueue(label: "backroom.lists", qos: .userInitiated)

    /// Reads a project's conversations from disk, off the main thread. Calls while it reads are
    /// answered by one more reading at the end.
    func refresh(_ projectID: UUID) {
        guard let path = project(projectID)?.path else { return }
        guard listing[projectID] == nil else { listing[projectID] = true; return }
        listing[projectID] = false
        Task { @MainActor in
            let list = await withCheckedContinuation { done in
                Self.reader.async { done.resume(returning: SessionIndex.list(projectPath: path)) }
            }
            if project(projectID) != nil, sessionLists[projectID] != list { sessionLists[projectID] = list }
            if listing.removeValue(forKey: projectID) == true { refresh(projectID) }
        }
    }

    /// Looks through Claude Code's own conversations for those that belong to a project.
    func reloadClaude() {
        guard claudeScan == nil else { claudeScan = true; return }
        claudeScan = false
        let list = projects
        Task { @MainActor in
            let found = await Task.detached(priority: .utility) { ClaudeImport.assign(projects: list) }.value
            if claudeLists != found { claudeLists = found }
            let again = claudeScan == true
            claudeScan = nil
            if again { reloadClaude() }
        }
    }

    /// A new conversation's transcript is written a moment after it starts; it gets its row as soon
    /// as it exists instead of at the end of the turn.
    private func watchListing(_ s: ClaudeSession, _ id: String, in project: Project) {
        Task { @MainActor [weak self, weak s] in
            for _ in 0..<50 {
                guard let self, let s, s.sessionID == id, self.info(for: .session(project: project.id, id: id)) == nil else { return }
                self.refresh(project.id)
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
    }

    // MARK: Conversations that rest

    /// Every conversation that was used has a Claude Code process, which takes a few hundred
    /// megabytes. One that rests is stopped; the next message starts it again where it was.
    private static let idleMinutes = 20.0

    func watchIdle() {
        Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self else { return }
                self.stopIdle(Date().addingTimeInterval(-Self.idleMinutes * 60))
            }
        }
    }

    func stopIdle(_ before: Date) {
        for (key, s) in sessions where key != selection && s.lastUsed < before && s.isResting {
            s.stop()
            // Nothing in a read-only one can get lost.
            if case .claude = key { sessions[key] = nil }
        }
    }

    // MARK: Names

    func rename(_ s: SessionInfo, in projectID: UUID, to title: String) {
        SessionIndex.rename(s.id, to: title)
        refresh(projectID)
        reloadClaude()
    }

    /// A new conversation gets a short title from the model after its first answer.
    private func nameConversation(_ s: ClaudeSession, in project: Project) {
        guard let id = s.sessionID, SessionIndex.names()[id] == nil,
              let file = SessionIndex.transcript(id, workdir: project.path) else { return }
        let s = SessionInfo(id: id, title: "", date: Date(), file: file)
        Task { if await makeTitle(s) { refresh(project.id) } }
    }

    /// Asks the provider's fast model for a short title (a few tenths of a cent) and saves it.
    func summarizeTitle(_ s: SessionInfo, in projectID: UUID) {
        Task { if await makeTitle(s, replacing: true) { refresh(projectID); if s.fromClaude { reloadClaude() } } }
    }

    /// Titles every conversation in the project that has no name of its own yet, a few at a time.
    func summarizeAll(in projectID: UUID) {
        let custom = SessionIndex.names()
        let open = conversations(in: projectID).filter { custom[$0.id] == nil }
        guard !open.isEmpty else { return }
        Task {
            for start in stride(from: 0, to: open.count, by: 4) {
                await withTaskGroup(of: Void.self) { group in
                    for s in open[start..<min(start + 4, open.count)] { group.addTask { _ = await self.makeTitle(s) } }
                }
                refresh(projectID)
            }
            if open.contains(where: \.fromClaude) { reloadClaude() }
        }
    }

    private func makeTitle(_ s: SessionInfo, replacing: Bool = false) async -> Bool {
        guard titling.insert(s.id).inserted else { return false }
        defer { titling.remove(s.id) }
        guard let title = await TitleMaker.make(for: s.file, provider: activeProvider) else { return false }
        // The owner may have named it in the meantime.
        guard replacing || SessionIndex.names()[s.id] == nil else { return false }
        SessionIndex.rename(s.id, to: title)
        return true
    }

    // MARK: Deleting and moving

    /// Backroom conversations go to the Trash; Claude Code ones are only hidden (never deleted).
    func delete(_ s: SessionInfo, in projectID: UUID) {
        guard !isTriage(s, in: projectID) else { return }
        removeSideThread(SideChatKey.conversation(s.id))
        if s.fromClaude {
            ClaudeImport.setOverride(file: s.file, project: nil)
            claudeLists[projectID]?.removeAll { $0.file == s.file }
            if selection == .claude(project: projectID, file: s.file) { startNew(in: projectID) }
            reloadClaude()
            return
        }
        let key = Selection.session(project: projectID, id: s.id)
        let live = sessions.removeValue(forKey: key)
        sessionLists[projectID]?.removeAll { $0.id == s.id }
        if selection == key { startNew(in: projectID) }
        Task {
            // Claude Code writes to the file until it has ended, and would bring it back.
            await live?.stopAndWait()
            SessionIndex.trash(s)
            refresh(projectID)
        }
    }

    /// Moves a conversation to another project (General included). Returns why it cannot.
    func move(_ s: SessionInfo, from: UUID, to: UUID) -> String? {
        guard from != to, let dest = project(to) else { return nil }
        if Paths.isBlocked(dest.path) { return "That folder is blocked." }
        if s.fromClaude {
            ClaudeImport.setOverride(file: s.file, project: to)
            claudeLists[from]?.removeAll { $0.file == s.file }
            sessions[.claude(project: from, file: s.file)] = nil
            if claudeLists[to]?.contains(where: { $0.file == s.file }) != true { claudeLists[to, default: []].append(s) }
            selection = .claude(project: to, file: s.file)
            reloadClaude()
            return nil
        }
        if isTriage(s, in: from) { return "The project's chat stays with its project." }
        let target = SessionIndex.folder(for: dest.path) + "/" + s.id + ".jsonl"
        if FileManager.default.fileExists(atPath: target) { return "\(dest.name) has this conversation already." }
        let live = sessions.removeValue(forKey: .session(project: from, id: s.id))
        Task {
            await live?.stopAndWait()
            do {
                try FileManager.default.createDirectory(atPath: SessionIndex.folder(for: dest.path), withIntermediateDirectories: true)
                try FileManager.default.moveItem(atPath: s.file, toPath: target)
            } catch {
                notice = "Could not move the conversation: \(error.localizedDescription)"
                refresh(from)
                return
            }
            ClaudeImport.linkMemory(projectPath: dest.path)
            recentChats.insert(s.id)
            refresh(from)
            refresh(to)
            selection = .session(project: to, id: s.id)
        }
        return nil
    }
}
