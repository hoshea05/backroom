import UniformTypeIdentifiers
import SwiftUI

/// The window: the project tabs, the project's chat on the left, and the panel with its threads,
/// board and page on the right, which folds away. A thread opens in the panel, so the chat stays in view.
struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var titleBarMenu = TitleBarMenuHost()
    @State private var alert: String?
    @State private var renaming: RenameTarget?
    @State private var renameText = ""
    /// The width the owner dragged the panel to; 0 = it follows the window.
    @AppStorage("panelWidth") private var panelWidth = 0.0

    enum RenameTarget: Identifiable {
        case project(UUID)
        case session(SessionInfo, UUID)
        case task(UUID)
        var id: String {
            switch self {
            case .project(let p): return "p" + p.uuidString
            case .session(let s, _): return "s" + s.id
            case .task(let t): return "t" + t.uuidString
            }
        }
    }

    @ViewBuilder
    private func projectMenu(_ p: Project) -> some View {
        Button(p.id == AppStore.general.id ? "New Session" : "New Separate Chat") { store.newTask(in: p.id) }
        Button("Summarize All Titles") { store.summarizeAll(in: p.id) }
        if p.id != AppStore.general.id {
            Button("Rename…") { renameText = p.name; renaming = .project(p.id) }
            Button("Show in Finder") { store.showInFinder(p.path) }
            Divider()
            Button("Remove from list", role: .destructive) { store.removeProject(p.id) }
        }
    }

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(menu: titleBarMenu)
            ProjectTabsBar(menu: { projectMenu($0) }) {
                store.pickingProject = true
            }
            GeometryReader { geo in split(geo.size.width) }
            .tint(theme.accent)
            .sheet(isPresented: $store.pickingProject) {
                ProjectList(current: store.page, look: SidebarLook(theme: theme), theme: theme, menu: { projectMenu($0) }) {
                    store.pickingProject = false
                    // The folder panel cannot open while the sheet closes.
                    DispatchQueue.main.async { alert = store.addProject() }
                }
                .environmentObject(store)
            }
            .sheet(isPresented: Binding(get: { store.mergingTask != nil }, set: { if !$0 { store.mergingTask = nil } })) {
                if let task = store.mergingTask.flatMap(store.task) { MergeSheet(task: task) }
            }
        }
        .background(WindowTheme(theme: theme))
        .environment(\.titleBarMenuHost, titleBarMenu)
        .ignoresSafeArea(.container, edges: .top)
        .alert(alert ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK") { alert = nil }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                switch renaming {
                case .project(let id): store.renameProject(id, to: renameText)
                case .session(let s, let pid): store.rename(s, in: pid, to: renameText)
                case .task(let id): store.renameTask(id, to: renameText)
                case nil: break
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert(store.notice ?? "", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("OK") { store.notice = nil }
        }
    }
}

extension ContentView {
    private var content: PanelLayout.Content {
        if store.isThread(store.selection) { return .thread }
        switch store.selection {
        case .board: return .board
        case .home: return .page
        default: return .list
        }
    }

    private func split(_ width: CGFloat) -> some View {
        let content = self.content
        let extra: CGFloat = store.hasSideChat(store.selection)
            && store.sideChatOpen ? PanelLayout.sideChat + 1 : 0
        let inPanel = content == .thread ? extra : 0
        let sizes = PanelLayout.sizes(width: width, content: content, wanted: CGFloat(panelWidth), chatExtra: extra - inPanel,
                                      panelExtra: inPanel, full: content == .thread && store.threadFull, folded: !store.panelShown)
        return HStack(spacing: 0) {
            if sizes.chat > 0 {
                mainChat.frame(width: sizes.chat)
                if sizes.panel == 0 {
                    EmptyView()
                } else if content == .list || content == .thread {
                    PanelHandle(theme: theme, panel: sizes.panel - inPanel) {
                        panelWidth = Double(PanelLayout.clamp($0, width: width, extras: extra))
                    }
                } else {
                    Rectangle().fill(theme.dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.08)).frame(width: 1)
                        .frame(width: PanelLayout.handle)
                }
            }
            if sizes.panel > 0 { panel(content).frame(width: sizes.panel) }
        }
        .background(ThemedBackground(theme: theme))
    }

    /// The project's chat, on every page of the project. In General: the conversation that is chosen.
    @ViewBuilder private var mainChat: some View {
        if let sel = store.selection, let project = store.project(sel.projectID) {
            let shown = project.id == AppStore.general.id ? sel : store.chatSelection(project.id)
            if let session = store.session(for: shown) {
                conversation(shown, session, project)
            } else {
                nothing
            }
        } else {
            nothing
        }
    }

    private var nothing: some View {
        ContentUnavailableView("Start a task", systemImage: "square.and.pencil",
                               description: Text("Pick a project or General in the tabs above."))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func conversation(_ sel: Selection, _ session: ClaudeSession, _ project: Project, inPanel: Bool = false) -> some View {
        if case .claude = sel, let info = store.info(for: sel) {
            ImportedView(session: session, info: info, project: project) {
                alert = store.continueClaude(info, in: project.id)
            }
            .id(sel)
        } else {
            // The same conversation keeps its view when it gets its id.
            ChatView(session: session, project: project, inPanel: inPanel).id(ObjectIdentifier(session))
        }
    }

    @ViewBuilder private func panel(_ content: PanelLayout.Content) -> some View {
        if content == .thread, let sel = store.selection {
            if case .task(_, let id) = sel, let task = store.task(id) {
                TaskPane(task: task).id(id)
            } else if let project = store.project(sel.projectID), let session = store.session(for: sel) {
                VStack(spacing: 0) {
                    PanelBar {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.info(for: sel)?.title ?? "New separate chat").ui(14, .semibold).lineLimit(1)
                            Text("Works in the project folder itself").ui(12).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } actions: {} more: {}
                    Divider()
                    conversation(sel, session, project, inPanel: true)
                }
            } else {
                // It is gone: the list is still right.
                ThreadsPanel(alert: $alert, renaming: $renaming, renameText: $renameText)
            }
        } else {
            ThreadsPanel(alert: $alert, renaming: $renaming, renameText: $renameText)
        }
    }
}

struct ProjectDrag: ViewModifier {
    let enabled: Bool
    let id: String
    func body(content: Content) -> some View {
        if enabled { content.draggable(id) } else { content }
    }
}
