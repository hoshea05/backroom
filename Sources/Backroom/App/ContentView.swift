import UniformTypeIdentifiers
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var titleBarMenu = TitleBarMenuHost()
    @State private var alert: String?
    @State private var renaming: RenameTarget?
    @State private var renameText = ""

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
            NavigationSplitView {
                SidebarView(alert: $alert, renaming: $renaming, renameText: $renameText)
                    .toolbar(removing: .sidebarToggle)
            } detail: {
                if case .task(_, let id) = store.selection, let task = store.task(id) {
                    TaskPane(task: task).id(id)
                } else if case .home(let id) = store.selection, let p = store.project(id) {
                    ProjectPage(project: p).id(id)
                } else if case .board(let id) = store.selection, let p = store.project(id) {
                    BoardView(project: p).id(id)
                } else if let sel = store.selection, case .incognito = sel, let session = store.session(for: sel) {
                    ChatView(session: session, project: AppStore.general).id(sel)
                } else if let sel = store.selection, let project = store.project(sel.projectID),
                   let session = store.session(for: sel) {
                    if case .claude = sel, let info = store.info(for: sel) {
                        HStack(spacing: 0) {
                            ImportedView(session: session, info: info, project: project) {
                                alert = store.continueClaude(info, in: project.id)
                            }
                            if store.sideChatOpen {
                                Divider()
                                SideChatView(session: session) { store.sideChatOpen = false }
                                    .frame(width: 300)
                            }
                        }
                        .id(sel)
                    } else {
                        ChatView(session: session, project: project)
                            .id(sel)
                    }
                } else {
                    ContentUnavailableView("Start a task", systemImage: "square.and.pencil",
                                           description: Text("Pick a project or General in the tabs above."))
                }
            }
            .tint(theme.accent)
            .sheet(isPresented: $store.pickingProject) {
                ProjectList(current: store.page, look: SidebarLook(theme: theme), theme: theme, menu: { projectMenu($0) }) {
                    store.pickingProject = false
                    // The folder panel cannot open while the sheet closes.
                    DispatchQueue.main.async { alert = store.addProject() }
                }
                .environmentObject(store)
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

struct ProjectDrag: ViewModifier {
    let enabled: Bool
    let id: String
    func body(content: Content) -> some View {
        if enabled { content.draggable(id) } else { content }
    }
}
