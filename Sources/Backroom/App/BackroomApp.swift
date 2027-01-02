import SwiftUI
import AppKit
import Combine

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
        .windowStyle(.hiddenTitleBar)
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
                Button(store.sideChatOpen ? "Close Side Chat" : "Side Chat") { store.toggleSideChat() }
                    .keyboardShortcut(";", modifiers: .command)
                Button(store.panelShown ? "Hide Threads" : "Show Threads") { store.togglePanel() }
                    .keyboardShortcut("0", modifiers: [.command, .option])
                    .disabled(store.page == AppStore.general.id)
            }
            CommandGroup(replacing: .newItem) {
                Button("New") { store.startNew(in: store.page) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Session in General") { store.newTask(in: AppStore.general.id) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Incognito Session in General") { store.newIncognito() }
                    .keyboardShortcut("n", modifiers: [.command, .option])
            }
            CommandMenu("Project") {
                Button("Switch Project…") { store.pickingProject = true }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Divider()
                ForEach(Array(store.allProjects.prefix(9).enumerated()), id: \.element.id) { i, p in
                    Button(p.name) { store.openProject(p.id) }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
            }
            CommandGroup(replacing: .help) {
                OpenManualButton()
                OpenFAQButton()
            }
        }
        Settings {
            SettingsView()
                .environmentObject(store)
        }
        Window(Manual.windowTitle, id: "manual") {
            ManualView()
        }
        .defaultSize(width: 980, height: 720)
        Window("Backroom FAQ", id: "faq") {
            FAQView()
                .environmentObject(store)
        }
        Window(CostsView.windowTitle, id: "costs") {
            CostsView()
                .environmentObject(store)
        }
        .defaultSize(width: 860, height: 720)
        Window(WeekReportView.windowTitle, id: "week") {
            WeekReportView()
                .environmentObject(store)
        }
        .defaultSize(width: 760, height: 820)
        MenuBarExtra(Paths.beta ? "Backroom Beta" : "Backroom", systemImage: Paths.beta ? "square.stack.3d.up" : "square.stack.3d.up.fill") {
            MenuBarMenu()
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Menu bar icon: closing the window keeps Backroom
/// running; Show Backroom brings it back, Exit really quits.
struct MenuBarMenu: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(Paths.beta ? "Show Backroom Beta" : "Show Backroom") {
            if let win = NSApp.windows.first(where: {
                $0.styleMask.contains(.titled) && $0.canBecomeMain
                    && !["Backroom FAQ", Manual.windowTitle, CostsView.windowTitle, WeekReportView.windowTitle].contains($0.title)
                    && !$0.title.contains("Settings")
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
        if let claude = MainActor.assumeIsolated({ ClaudeSession.claudePath() }) {
            DispatchQueue.global(qos: .userInitiated).async {
                ClaudeFlags.probe(claude, path: ClaudeSession.loginPath)
            }
        }
        IncognitoFiles.removeAll()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Work that is still going would be cut off.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let working = MainActor.assumeIsolated { AppStore.current?.workingCount ?? 0 }
        guard working > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = working == 1 ? "Claude is still working" : "Claude is still working in \(working) places"
        alert.informativeText = "Quitting stops it. You can continue there next time, but the step it is in is lost."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
    /// Stop Claude Code when the app quits, so nothing keeps working (or spending) unseen.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppStore.current?.stopTaskSetups()
            ClaudeSession.stopAll()
            AppStore.current?.killTaskSetups()
            IncognitoFiles.removeAll()
        }
    }
    /// Closing the window keeps Backroom running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct OpenFAQButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Backroom FAQ") { openWindow(id: "faq") }
    }
}
