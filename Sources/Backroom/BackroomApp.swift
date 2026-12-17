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
                .frame(minWidth: 860, minHeight: 560)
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

@MainActor
final class AppStore: ObservableObject {
    @Published var projects: [Project] = ProjectStore.load()
    @Published var selection: Project.ID?
    @AppStorage("slowLevel") var slowLevelRaw = SlowLevel.medium.rawValue
    @AppStorage("thinking") var thinkingRaw = Thinking.high.rawValue
    private var sessions: [Project.ID: ClaudeSession] = [:]

    var slowLevel: SlowLevel {
        get { SlowLevel(rawValue: slowLevelRaw) ?? .medium }
        set { slowLevelRaw = newValue.rawValue; objectWillChange.send() }
    }
    var thinking: Thinking {
        get { Thinking(rawValue: thinkingRaw) ?? .high }
        set { thinkingRaw = newValue.rawValue; objectWillChange.send() }
    }

    init() {
        selection = projects.first?.id
    }

    func session(for project: Project) -> ClaudeSession {
        if let s = sessions[project.id] { return s }
        let s = ClaudeSession(project: project)
        s.onSessionID = { [weak self] sid in self?.remember(sid, for: project.id) }
        sessions[project.id] = s
        return s
    }

    /// Drop the running process and start a fresh conversation.
    func newTask(for project: Project) {
        sessions[project.id]?.stop()
        sessions[project.id] = nil
        if let i = projects.firstIndex(where: { $0.id == project.id }) {
            projects[i].lastSessionID = nil
            ProjectStore.save(projects)
        }
        objectWillChange.send()
    }

    func remember(_ sid: String, for id: Project.ID) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[i].lastSessionID = sid
        ProjectStore.save(projects)
    }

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
        selection = p.id
        return nil
    }

    func remove(_ project: Project) {
        sessions[project.id]?.stop()
        sessions[project.id] = nil
        projects.removeAll { $0.id == project.id }
        ProjectStore.save(projects)
        if selection == project.id { selection = projects.first?.id }
    }
}
