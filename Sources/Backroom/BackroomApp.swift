import SwiftUI
import AppKit

@main
struct BackroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = AppStore()

    @AppStorage(TextZoom.key) private var textZoom = 1.0

    var body: some Scene {
        WindowGroup("Backroom", id: "main") {
            ContentView()
                .environmentObject(store)
                .environment(\.textZoom, textZoom)
                .ui(13)   // base size; chat text and notes set their own
                .frame(minWidth: 900, minHeight: 580)
        }
        .defaultSize(width: 1440, height: 920)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { textZoom = TextZoom.bigger(textZoom) }
                    .keyboardShortcut("=", modifiers: .command)
                Button("Zoom Out") { textZoom = TextZoom.smaller(textZoom) }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Actual Size") { textZoom = 1 }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
            CommandGroup(replacing: .newItem) {
                Button("New Session") { store.newTask(in: AppStore.general.id) }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                OpenFAQButton()
            }
        }
        Settings {
            SettingsView()
                .environmentObject(store)
        }
        Window("Backroom FAQ", id: "faq") {
            FAQView()
                .environmentObject(store)
        }
        MenuBarExtra("Backroom", systemImage: "square.stack.3d.up.fill") {
            MenuBarMenu()
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Menu bar icon (the Mac counterpart of the system tray): closing the window keeps Backroom
/// running; Show Backroom brings it back, Exit really quits.
struct MenuBarMenu: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Backroom") {
            if let win = NSApp.windows.first(where: {
                $0.styleMask.contains(.titled) && $0.canBecomeMain
                    && $0.title != "Backroom FAQ" && !$0.title.contains("Settings")
            }) {
                win.makeKeyAndOrderFront(nil)
            } else {
                openWindow(id: "main")
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Exit") { NSApp.terminate(nil) }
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
    /// Stop Claude Code when the app quits, so nothing keeps working (or spending) unseen.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { for s in ClaudeSession.live.allObjects { s.stop() } }
    }
    /// Closing the window keeps Backroom running in the menu bar (like the Windows tray).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Sidebar row identity: a fresh task, a saved Backroom conversation, or a Claude Code one.
enum Selection: Hashable {
    case newTask(project: UUID, token: UUID)
    case session(project: UUID, id: String)
    case claude(project: UUID, file: String)

    var projectID: UUID {
        switch self {
        case .newTask(let p, _), .session(let p, _), .claude(let p, _): return p
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    /// Conversations not tied to a project. They run in the home folder and can be moved later.
    static let general = Project(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                 name: "General", path: Paths.home)

    @Published var projects: [Project] = ProjectStore.load()
    @Published var providers: [Provider] = ProviderStore.load()
    @Published var sessionLists: [UUID: [SessionInfo]] = [:]
    @Published var claudeLists: [UUID: [SessionInfo]] = [:]
    @Published var selection: Selection? {
        didSet { if let p = selection?.projectID, !expanded.contains(p) { expanded.insert(p) } }
    }
    @Published var expanded: Set<UUID> = []
    /// Session ids whose title is being summarized right now.
    @Published var titling: Set<String> = []
    @AppStorage("effort") var effortRaw = Effort.standard.rawValue
    @AppStorage("permMode") var modeRaw = PermissionMode.auto.rawValue
    @AppStorage("activeProvider") var activeProviderRaw = ""
    private var sessions: [Selection: ClaudeSession] = [:]
    /// Sidebar-listing watchers for freshly started sessions (keyed by session object).
    private var listingWatch: [ObjectIdentifier: Task<Void, Never>] = [:]

    var mode: PermissionMode {
        get { PermissionMode(rawValue: modeRaw) ?? .auto }
        set { modeRaw = newValue.rawValue; objectWillChange.send() }
    }
    var effort: Effort {
        get { Effort(rawValue: effortRaw) ?? .standard }
        set { effortRaw = newValue.rawValue; objectWillChange.send() }
    }
    var activeProvider: Provider {
        get { providers.first { $0.id.uuidString == activeProviderRaw } ?? providers.first ?? .deepSeek }
        set { activeProviderRaw = newValue.id.uuidString; objectWillChange.send() }
    }

    /// General first, then the user's projects.
    var allProjects: [Project] { [Self.general] + projects }

    init() {
        if PermissionMode(rawValue: modeRaw) == nil { modeRaw = PermissionMode.auto.rawValue }
        for p in allProjects {
            ClaudeImport.linkMemory(projectPath: p.path)
            sessionLists[p.id] = SessionIndex.list(projectPath: p.path)
        }
        expanded.insert(Self.general.id)
        if let first = projects.first { expanded.insert(first.id) }
        selection = .newTask(project: projects.first?.id ?? Self.general.id, token: UUID())
        reloadClaude()
    }

    func project(_ id: UUID) -> Project? { allProjects.first { $0.id == id } }

    /// Backroom conversations plus matching Claude Code ones, newest first, no duplicates.
    func conversations(in projectID: UUID) -> [SessionInfo] {
        let own = sessionLists[projectID] ?? []
        let ownIDs = Set(own.map(\.id))
        let claude = (claudeLists[projectID] ?? []).filter { !ownIDs.contains($0.id) }
        return (own + claude).sorted { $0.date > $1.date }
    }

    func reloadClaude() {
        let list = projects
        Task.detached(priority: .utility) {
            let result = ClaudeImport.assign(projects: list)
            await MainActor.run { self.claudeLists = result }
        }
    }

    // MARK: Sessions

    func session(for sel: Selection) -> ClaudeSession? {
        if let s = sessions[sel] { return s }
        guard let project = project(sel.projectID) else { return nil }
        let s: ClaudeSession
        switch sel {
        case .newTask:
            s = ClaudeSession(project: project)
        case .session(_, let id):
            s = ClaudeSession(project: project, resume: sessionLists[project.id]?.first { $0.id == id }, background: true)
        case .claude(_, let file):
            guard let info = claudeLists[project.id]?.first(where: { $0.file == file }) else { return nil }
            s = ClaudeSession(project: project, resume: info, background: true)   // read-only until continued
        }
        s.onSessionID = { [weak self, weak s] sid in
            guard let self, let s else { return }
            let key = Selection.session(project: project.id, id: sid)
            if self.sessions[key] == nil {
                self.sessions[key] = s
                self.refresh(project.id)
                self.watchListing(s, in: project)
                if let cur = self.selection, case .newTask = cur, self.sessions[cur] === s { self.selection = key }
            }
        }
        s.onTurnEnd = { [weak self, weak s] in
            guard let self else { return }
            self.refresh(project.id)
            // Give new conversations a short AI title after their first answer.
            if let id = s?.sessionID, SessionIndex.names()[id] == nil,
               let info = self.sessionLists[project.id]?.first(where: { $0.id == id }) {
                self.summarizeTitle(info, in: project.id)
            }
        }
        s.mode = mode
        s.onModeChange = { [weak self] m in self?.mode = m }
        s.sendConfig = { [weak self] in
            guard let self else { return nil }
            let provider = self.activeProvider
            if provider.needsKey && !KeyStore.hasKey(provider.keychainService) { return nil }
            return (effort: self.effort, provider: provider)
        }
        sessions[sel] = s
        return s
    }

    func info(for sel: Selection) -> SessionInfo? {
        switch sel {
        case .session(let p, let id): return sessionLists[p]?.first { $0.id == id }
        case .claude(let p, let file): return claudeLists[p]?.first { $0.file == file }
        case .newTask: return nil
        }
    }

    /// Copy a Claude Code conversation into this project and open it for continuing.
    func continueClaude(_ info: SessionInfo, in projectID: UUID) -> String? {
        guard let project = project(projectID) else { return nil }
        if Paths.isBlocked(project.path) { return "That folder is blocked." }
        guard ClaudeImport.copyForResume(info, into: project.path) else { return "Could not copy the conversation." }
        sessions[.claude(project: projectID, file: info.file)] = nil
        refresh(projectID)
        selection = .session(project: projectID, id: info.id)
        return nil
    }

    func newTask(in projectID: UUID) {
        expanded.insert(projectID)
        selection = .newTask(project: projectID, token: UUID())
    }

    /// Start a fresh session in the same project with a hand-off note in the input (not sent),
    /// so a long conversation stops resending its whole history. Returns false if it failed.
    func continueFresh(from s: ClaudeSession, project: Project) async -> Bool {
        guard let id = s.sessionID else { return false }
        let file = SessionIndex.folder(for: project.path) + "/" + id + ".jsonl"
        let title = SessionIndex.names()[id] ?? sessionLists[project.id]?.first { $0.id == id }?.title ?? "the previous session"
        guard let note = await HandOff.make(for: file, provider: activeProvider) else { return false }
        newTask(in: project.id)
        if let sel = selection, let fresh = session(for: sel) {
            fresh.draft = "Continuing from \u{201C}\(title)\u{201D}:\n\(note)\n\n"
        }
        return true
    }

    func refresh(_ projectID: UUID) {
        guard let p = project(projectID) else { return }
        sessionLists[projectID] = SessionIndex.list(projectPath: p.path)
    }

    /// A new session's transcript is written a moment after it starts; list it in the
    /// sidebar as soon as it exists instead of waiting for the turn to end.
    private func watchListing(_ s: ClaudeSession, in project: Project) {
        let key = ObjectIdentifier(s)
        guard listingWatch[key] == nil, let id = s.sessionID else { return }
        listingWatch[key] = Task { @MainActor [weak self, weak s] in
            while !Task.isCancelled {
                guard let self, let s, s.sessionID == id, s.busy else { break }
                if (self.sessionLists[project.id] ?? []).contains(where: { $0.id == id }) { break }
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { break }
                self.refresh(project.id)
                if (self.sessionLists[project.id] ?? []).contains(where: { $0.id == id }) { break }
            }
            self?.listingWatch[key] = nil
        }
    }

    func rename(_ s: SessionInfo, in projectID: UUID, to title: String) {
        SessionIndex.rename(s.id, to: title)
        refresh(projectID)
        reloadClaude()
    }

    /// Ask the provider's fast model for a short title (a few tenths of a cent) and save it.
    func summarizeTitle(_ s: SessionInfo, in projectID: UUID) {
        guard !titling.contains(s.id) else { return }
        titling.insert(s.id)
        let provider = activeProvider
        Task {
            let title = await TitleMaker.make(for: s.file, provider: provider)
            titling.remove(s.id)
            if let title { rename(s, in: projectID, to: title) }
        }
    }

    /// Titles every conversation in the project that has no name of its own yet.
    func summarizeAll(in projectID: UUID) {
        let custom = SessionIndex.names()
        for s in conversations(in: projectID) where custom[s.id] == nil { summarizeTitle(s, in: projectID) }
    }

    /// Backroom conversations go to the Trash; Claude Code ones are only hidden (never deleted).
    func delete(_ s: SessionInfo, in projectID: UUID) {
        if s.fromClaude {
            ClaudeImport.setOverride(file: s.file, project: nil)
            if selection == .claude(project: projectID, file: s.file) { newTask(in: projectID) }
            reloadClaude()
            return
        }
        let key = Selection.session(project: projectID, id: s.id)
        sessions[key]?.stop()
        sessions[key] = nil
        SessionIndex.trash(s)
        if selection == key { newTask(in: projectID) }
        refresh(projectID)
    }

    /// Move a conversation to another project (General included).
    func move(_ s: SessionInfo, from: UUID, to: UUID) -> String? {
        guard from != to, let dest = project(to) else { return nil }
        if Paths.isBlocked(dest.path) { return "That folder is blocked." }
        if s.fromClaude {
            ClaudeImport.setOverride(file: s.file, project: to)
            reloadClaude()
            expanded.insert(to)
            selection = .claude(project: to, file: s.file)
            return nil
        }
        let key = Selection.session(project: from, id: s.id)
        sessions[key]?.stop()
        sessions[key] = nil
        let dir = SessionIndex.folder(for: dest.path)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        do {
            try FileManager.default.moveItem(atPath: s.file, toPath: dir + "/" + s.id + ".jsonl")
        } catch {
            return "Could not move: \(error.localizedDescription)"
        }
        ClaudeImport.linkMemory(projectPath: dest.path)
        refresh(from)
        refresh(to)
        expanded.insert(to)
        selection = .session(project: to, id: s.id)
        return nil
    }

    // MARK: Drag and drop

    static func dragID(project: UUID) -> String { "project:" + project.uuidString }
    static func dragID(session s: SessionInfo, in project: UUID) -> String {
        "session:" + project.uuidString + "|" + (s.fromClaude ? "c|" + s.file : "b|" + s.id)
    }

    /// Finder-like drop onto a project row: a project is placed before it, a conversation moves into it.
    func drop(_ items: [String], onto target: UUID) -> Bool {
        guard let item = items.first else { return false }
        if item.hasPrefix("project:"), let id = UUID(uuidString: String(item.dropFirst(8))) {
            guard id != target, let from = projects.firstIndex(where: { $0.id == id }) else { return false }
            let p = projects.remove(at: from)
            let to = projects.firstIndex(where: { $0.id == target }) ?? 0   // General → top
            projects.insert(p, at: target == Self.general.id ? 0 : to)
            ProjectStore.save(projects)
            return true
        }
        if item.hasPrefix("session:") {
            let parts = item.dropFirst(8).split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count == 3, let from = UUID(uuidString: parts[0]) else { return false }
            let s = parts[1] == "c"
                ? claudeLists[from]?.first { $0.file == parts[2] }
                : sessionLists[from]?.first { $0.id == parts[2] }
            guard let s else { return false }
            return move(s, from: from, to: target) == nil
        }
        return false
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
        if url.path == Paths.home { return "The home folder is already General." }
        if projects.contains(where: { $0.path == url.path }) { return nil }
        let p = Project(name: url.lastPathComponent, path: url.path)
        projects.append(p)
        ProjectStore.save(projects)
        ClaudeImport.linkMemory(projectPath: p.path)
        sessionLists[p.id] = SessionIndex.list(projectPath: p.path)
        newTask(in: p.id)
        reloadClaude()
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
        if selection?.projectID == id { newTask(in: Self.general.id) }
        reloadClaude()
    }

    // MARK: Providers

    func saveProviders() { ProviderStore.save(providers) }
}

struct OpenFAQButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Backroom FAQ") { openWindow(id: "faq") }
            .keyboardShortcut("?", modifiers: .command)
    }
}
