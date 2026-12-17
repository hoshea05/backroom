import SwiftUI
import AppKit

@main
struct BackroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup("Backroom") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 900, minHeight: 580)
        }
        Settings {
            SettingsView()
                .environmentObject(store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let dir = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] {
            MainActor.assumeIsolated { SelfTest.run(dir: dir) }
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Sidebar row identity: a fresh task in a project, or a saved session.
enum Selection: Hashable {
    case newTask(project: UUID, token: UUID)
    case session(project: UUID, id: String)
    /// A conversation from Claude Code (~/.claude), shown read-only until continued.
    case claude(file: String)

    var projectID: UUID? {
        switch self {
        case .newTask(let p, _), .session(let p, _): return p
        case .claude: return nil
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var projects: [Project] = ProjectStore.load()
    @Published var providers: [Provider] = ProviderStore.load()
    @Published var sessionLists: [UUID: [SessionInfo]] = [:]
    @Published var selection: Selection?
    @Published var expanded: Set<UUID> = []
    @Published var claudeGroups: [ClaudeImport.Group] = []
    @Published var claudeExpanded: Set<String> = []
    @AppStorage("slowLevel") var slowLevelRaw = SlowLevel.medium.rawValue
    @AppStorage("thinking") var thinkingRaw = Thinking.high.rawValue
    @AppStorage("activeProvider") var activeProviderRaw = ""
    private var sessions: [Selection: ClaudeSession] = [:]

    var slowLevel: SlowLevel {
        get { SlowLevel(rawValue: slowLevelRaw) ?? .medium }
        set { slowLevelRaw = newValue.rawValue; objectWillChange.send() }
    }
    var thinking: Thinking {
        get { Thinking(rawValue: thinkingRaw) ?? .high }
        set { thinkingRaw = newValue.rawValue; objectWillChange.send() }
    }
    var activeProvider: Provider {
        get { providers.first { $0.id.uuidString == activeProviderRaw } ?? providers.first ?? .deepSeek }
        set { activeProviderRaw = newValue.id.uuidString; objectWillChange.send() }
    }

    init() {
        for p in projects {
            ClaudeImport.linkMemory(projectPath: p.path)
            sessionLists[p.id] = SessionIndex.list(projectPath: p.path)
        }
        if let first = projects.first {
            expanded.insert(first.id)
            selection = .newTask(project: first.id, token: UUID())
        }
    }

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    // MARK: Sessions

    func session(for sel: Selection) -> ClaudeSession? {
        if let s = sessions[sel] { return s }
        if case .claude(let file) = sel {
            guard let info = claudeInfo(file), let cwd = info.cwd else { return nil }
            let s = ClaudeSession(project: Project(name: URL(fileURLWithPath: cwd).lastPathComponent, path: cwd), resume: info)
            sessions[sel] = s
            return s
        }
        guard let pid = sel.projectID, let project = project(pid) else { return nil }
        let s: ClaudeSession
        switch sel {
        case .claude:
            return nil
        case .newTask:
            s = ClaudeSession(project: project)
        case .session(_, let id):
            let info = sessionLists[project.id]?.first { $0.id == id }
            s = ClaudeSession(project: project, resume: info)
        }
        s.onSessionID = { [weak self, weak s] sid in
            guard let self, let s else { return }
            let key = Selection.session(project: project.id, id: sid)
            if self.sessions[key] == nil {
                self.sessions[key] = s
                self.refresh(project.id)
                if case .newTask = self.selection, self.sessions[self.selection!] === s { self.selection = key }
            }
        }
        s.onTurnEnd = { [weak self] in self?.refresh(project.id) }
        sessions[sel] = s
        return s
    }

    func claudeInfo(_ file: String) -> SessionInfo? {
        for g in claudeGroups { if let s = g.sessions.first(where: { $0.file == file }) { return s } }
        return nil
    }

    func loadClaudeConversations() {
        claudeGroups = ClaudeImport.conversations()
    }

    /// Copy a Claude Code conversation into Backroom and open it for continuing.
    func continueClaude(_ info: SessionInfo) -> String? {
        guard let cwd = info.cwd else { return "Unknown folder." }
        if Paths.isBlocked(cwd) { return "That folder is blocked." }
        guard ClaudeImport.copyForResume(info) else { return "Could not copy the conversation." }
        var project = projects.first { $0.path == cwd }
        if project == nil {
            let p = Project(name: cwd == Paths.home ? "Home" : URL(fileURLWithPath: cwd).lastPathComponent, path: cwd)
            projects.append(p)
            ProjectStore.save(projects)
            ClaudeImport.linkMemory(projectPath: cwd)
            project = p
        }
        guard let project else { return nil }
        sessions[.claude(file: info.file)] = nil
        refresh(project.id)
        expanded.insert(project.id)
        selection = .session(project: project.id, id: info.id)
        return nil
    }

    func newTask(in projectID: UUID) {
        expanded.insert(projectID)
        selection = .newTask(project: projectID, token: UUID())
    }

    func refresh(_ projectID: UUID) {
        guard let p = project(projectID) else { return }
        sessionLists[projectID] = SessionIndex.list(projectPath: p.path)
    }

    func renameSession(_ s: SessionInfo, in projectID: UUID, to title: String) {
        SessionIndex.rename(s.id, to: title)
        refresh(projectID)
    }

    func deleteSession(_ s: SessionInfo, in projectID: UUID) {
        let key = Selection.session(project: projectID, id: s.id)
        sessions[key]?.stop()
        sessions[key] = nil
        SessionIndex.trash(s)
        if selection == key { newTask(in: projectID) }
        refresh(projectID)
    }

    // MARK: Projects

    @discardableResult
    func addProject() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add Project"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        if Paths.isBlocked(url.path) { return "That folder is blocked (see blocked-paths.txt)." }
        if projects.contains(where: { $0.path == url.path }) { return nil }
        let p = Project(name: url.lastPathComponent, path: url.path)
        projects.append(p)
        ProjectStore.save(projects)
        ClaudeImport.linkMemory(projectPath: p.path)
        sessionLists[p.id] = SessionIndex.list(projectPath: p.path)
        newTask(in: p.id)
        return nil
    }

    func renameProject(_ id: UUID, to name: String) {
        guard let i = projects.firstIndex(where: { $0.id == id }),
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        projects[i].name = name
        ProjectStore.save(projects)
    }

    func moveProject(_ id: UUID, by offset: Int) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard projects.indices.contains(j) else { return }
        projects.swapAt(i, j)
        ProjectStore.save(projects)
    }

    /// Removes from the list only; the folder and its transcripts stay on disk.
    func removeProject(_ id: UUID) {
        for (key, s) in sessions where key.projectID == id { s.stop(); sessions[key] = nil }
        projects.removeAll { $0.id == id }
        sessionLists[id] = nil
        ProjectStore.save(projects)
        if selection?.projectID == id {
            selection = projects.first.map { .newTask(project: $0.id, token: UUID()) }
        }
    }

    // MARK: Providers

    func saveProviders() { ProviderStore.save(providers) }
}
