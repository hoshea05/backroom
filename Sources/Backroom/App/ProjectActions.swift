import SwiftUI
import AppKit

// MARK: - The list of projects

extension AppStore {
    /// Asks for a folder and turns to it. Returns why it cannot be used.
    func addProject() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add Project"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return addProject(at: url.path)
    }

    /// Turns to the folder, also when it is in the list already.
    func addProject(at path: String) -> String? {
        let path = URL(fileURLWithPath: path).standardizedFileURL.path
        if Paths.isBlocked(path) { return "That folder is blocked (see blocked-paths.txt)." }
        if path == Paths.home { return "The home folder is already General." }
        if let old = projects.first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == path }) {
            openProject(old.id)
            return nil
        }
        let p = Project(name: URL(fileURLWithPath: path).lastPathComponent, path: path)
        projects.append(p)
        ProjectStore.save(projects)
        ClaudeImport.linkMemory(projectPath: path)
        loadTeam(p.id)
        openProject(p.id)
        reloadClaude()
        return nil
    }

    func renameProject(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = projects.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        projects[i].name = name
        ProjectStore.save(projects)
    }

    /// Removes from the list only; the folder and its transcripts stay on disk.
    func removeProject(_ id: UUID) {
        // Its worktrees would stay behind with no way to reach them from the app.
        let open = tasks(in: id, open: true).count
        if open > 0 {
            notice = "This project has \(open) open task\(open == 1 ? "" : "s"). Discard \(open == 1 ? "it" : "them") first."
            return
        }
        // The side-chat threads of its tasks and conversations go with the project.
        var sideKeys = Set(allTasks.filter { $0.projectID == id }.map { SideChatKey.task($0.id) })
        for s in (sessionLists[id] ?? []) + (claudeLists[id] ?? []) { sideKeys.insert(SideChatKey.conversation(s.id)) }
        if let t = projects.first(where: { $0.id == id })?.triageSession { sideKeys.insert(SideChatKey.conversation(t)) }
        for key in sessions.keys where key.projectID == id {
            switch key {
            case .session(_, let sid): sideKeys.insert(SideChatKey.conversation(sid))
            case .claude(_, let file):
                if let sid = claudeLists[id]?.first(where: { $0.file == file })?.id {
                    sideKeys.insert(SideChatKey.conversation(sid))
                }
            default: break
            }
        }
        removeSideThreads(sideKeys)
        allTasks.removeAll { $0.projectID == id }
        TaskStore.save(allTasks)
        for (key, s) in sessions where key.projectID == id { s.stop(); sessions[key] = nil }
        projects.removeAll { $0.id == id }
        ProjectStore.save(projects)
        sessionLists[id] = nil
        claudeLists[id] = nil
        teams[id] = nil
        teamDrafts[id] = nil
        progress[id] = nil
        ownAgents[id] = nil
        ownerSeen[id] = nil
        reports[id] = nil
        boardChatIDs[id] = nil
        boardChats[id] = nil
        boardChatDrafts[id] = nil
        try? FileManager.default.removeItem(atPath: BoardChatStore.file(id))
        triageTokens = triageTokens.filter { $0.value != id }
        if selection?.projectID == id { newTask(in: Self.general.id) }
        reloadClaude()
    }

    /// Moves a project to a place in the list by drag: `slot` 0 puts it before the first project
    /// after General, `projects.count` at the end. General stays first and never moves.
    @discardableResult
    func moveProject(_ id: UUID, toSlot slot: Int) -> Bool {
        guard id != Self.general.id, let from = projects.firstIndex(where: { $0.id == id }) else { return false }
        let s = max(0, min(slot, projects.count))
        let to = s > from ? s - 1 : s
        guard to != from else { return false }
        let p = projects.remove(at: from)
        projects.insert(p, at: to)
        ProjectStore.save(projects)
        return true
    }

    // MARK: Drag and drop

    static func dragID(project: UUID) -> String { "project:" + project.uuidString }
    static func dragID(session s: SessionInfo, in project: UUID) -> String {
        "session:" + project.uuidString + "|" + (s.fromClaude ? "c|" + s.file : "b|" + s.id)
    }

    /// Finder-like drop onto a project row: a project takes its place, a conversation moves into it.
    func drop(_ items: [String], onto target: UUID) -> Bool {
        guard let item = items.first else { return false }
        if item.hasPrefix("project:"), let id = UUID(uuidString: String(item.dropFirst(8))) {
            guard id != target, let from = projects.firstIndex(where: { $0.id == id }) else { return false }
            // General is always first. A project dragged down lands behind the row, else the last place could not be reached.
            let to = projects.firstIndex { $0.id == target } ?? 0
            let p = projects.remove(at: from)
            projects.insert(p, at: to)
            ProjectStore.save(projects)
            return true
        }
        if item.hasPrefix("session:") {
            let parts = item.dropFirst(8).split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count == 3, let from = UUID(uuidString: parts[0]) else { return false }
            let list = parts[1] == "c" ? claudeLists[from] : sessionLists[from]
            guard let s = list?.first(where: { parts[1] == "c" ? $0.file == parts[2] : $0.id == parts[2] }) else { return false }
            if let problem = move(s, from: from, to: target) { notice = problem; return false }
            return true
        }
        return false
    }

    // MARK: Files

    func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func editBlocked() {
        if !FileManager.default.fileExists(atPath: Paths.blockedFile) {
            SafeFile.write(Data("# One folder per line. Backroom never runs inside these.\n".utf8), to: Paths.blockedFile)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: Paths.blockedFile))
    }
}
