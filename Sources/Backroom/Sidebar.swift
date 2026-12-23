import SwiftUI

/// The left sidebar, drawn by hand to match `design/ui/type-scale.html`: plain project rows with
/// a small chevron, conversation rows with a quiet date line, a soft selection pill, a bordered
/// "New Session" button. (The system List + DisclosureGroup drew old and new rows over each
/// other while expanding or collapsing, so it is not used here.)
struct SidebarView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Binding var alert: String?
    @Binding var renaming: ContentView.RenameTarget?
    @Binding var renameText: String
    @FocusState private var focused: Bool
    /// Project the New Task sheet is open for.
    @State private var creatingIn: Project?
    @State private var discarding: WorkTask?
    @State private var showClosed: Set<UUID> = []

    private var theme: AppTheme { .of(colorScheme) }
    private var look: SidebarLook { SidebarLook(theme: theme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                newSessionButton
                ForEach(store.allProjects) { p in group(p) }
            }
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 12)
        }
        .background(theme.sidebarBG)
        .safeAreaInset(edge: .bottom, spacing: 0) { addProject }
        .navigationSplitViewColumnWidth(min: 210, ideal: 260)
        // Arrow keys move through the conversations, Delete removes the selected one.
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in deleteSelected() }
        .sheet(item: $creatingIn) { NewTaskSheet(project: $0) }
        .modifier(DiscardTaskDialog(task: $discarding))
    }

    // MARK: Pieces

    private var newSessionButton: some View {
        Button {
            store.newTask(in: AppStore.general.id)
            focused = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil").ui(12)
                Text("New Session").ui(13)
                Spacer(minLength: 0)
            }
            .foregroundStyle(theme.text)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(look.field))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(look.line))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .padding(.bottom, 12)
        .help("A new conversation not tied to a project (runs in your home folder). Move it to a project later.")
    }

    private var addProject: some View {
        Button { alert = store.addProject() } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus").ui(11, .semibold)
                Text("Add Project").ui(13)
                Spacer(minLength: 0)
            }
            .foregroundStyle(theme.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func group(_ p: Project) -> some View {
        let open = store.expanded.contains(p.id)
        VStack(alignment: .leading, spacing: 0) {
            ProjectRow(project: p, open: open, look: look, theme: theme,
                       onToggle: { toggle(p) }, onNew: { store.newTask(in: p.id) },
                       onNewTask: canHaveTasks(p) ? { creatingIn = p } : nil,
                       onDrop: { store.drop($0, onto: p.id) })
                .modifier(ProjectDrag(enabled: p.id != AppStore.general.id, id: AppStore.dragID(project: p.id)))
                .contextMenu {
                    if canHaveTasks(p) { Button("New Task…") { creatingIn = p } }
                    Button("New Session") { store.newTask(in: p.id) }
                    Button("Summarize All Titles") { store.summarizeAll(in: p.id) }
                    if p.id != AppStore.general.id {
                        Button("Rename…") { renameText = p.name; renaming = .project(p.id) }
                        Button("Show in Finder") {
                            store.showInFolder(p.path)
                        }
                        Divider()
                        Button("Remove from list", role: .destructive) { store.removeProject(p.id) }
                    }
                }
            if open {
                ForEach(store.tasks(in: p.id, open: true)) { taskRow($0) }
                if case .newTask(let pid, _) = store.selection, pid == p.id {
                    Text("New session").ui(13).foregroundStyle(theme.text)
                        .modifier(RowChrome(selected: true, look: look))
                }
                ForEach(store.conversations(in: p.id)) { s in sessionRow(s, in: p) }
                closedTasks(p)
            }
        }
    }

    // MARK: Tasks

    /// Tasks need a project folder on this Mac; General is the home folder.
    private func canHaveTasks(_ p: Project) -> Bool { !store.isRemote && p.id != AppStore.general.id }

    private func taskRow(_ t: WorkTask) -> some View {
        let sel = Selection.task(project: t.projectID, id: t.id)
        let state = store.taskStates[t.id] ?? store.taskState(t)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                TaskDot(state: state, unread: t.unread)
                Text(t.title).ui(13).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 4) {
                Text(WorkTask.Role.coder.label)
                Text("·")
                Text(state.label)
            }
            .ui(11).foregroundStyle(theme.secondary).padding(.leading, 13)
        }
        .modifier(RowChrome(selected: store.selection == sel, look: look, leading: 20))
        .onTapGesture { store.selection = sel; focused = true }
        .help(t.request)
        .contextMenu {
            Button("Rename…") { renameText = t.title; renaming = .task(t.id) }
            if FileManager.default.fileExists(atPath: t.workdir) {
                Button("Show in Finder") { store.showInFolder(t.workdir) }
            }
            Divider()
            if t.isOpen {
                Button("Discard…", role: .destructive) { discarding = t }
            } else {
                Button("Reopen") { Task { await store.reopenTask(t.id) } }
                Button("Remove from list", role: .destructive) { store.forgetTask(t.id) }
            }
        }
    }

    @ViewBuilder
    private func closedTasks(_ p: Project) -> some View {
        let closed = store.tasks(in: p.id, open: false)
        if !closed.isEmpty {
            let open = showClosed.contains(p.id)
            HStack(spacing: 6) {
                Image(systemName: open ? "chevron.down" : "chevron.right").ui(8, .semibold).foregroundStyle(look.faint)
                Text("Closed tasks (\(closed.count))").ui(12).foregroundStyle(theme.secondary)
                Spacer(minLength: 0)
            }
            .modifier(RowChrome(selected: false, look: look, leading: 20))
            .onTapGesture { if open { showClosed.remove(p.id) } else { showClosed.insert(p.id) } }
            if open { ForEach(closed) { taskRow($0) } }
        }
    }

    private func selection(for s: SessionInfo, in p: Project) -> Selection {
        s.fromClaude ? .claude(project: p.id, file: s.file) : .session(project: p.id, id: s.id)
    }

    private func sessionRow(_ s: SessionInfo, in p: Project) -> some View {
        let sel = selection(for: s, in: p)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(s.title).ui(13).foregroundStyle(theme.text).lineLimit(1)
                if s.fromClaude {
                    Text("Claude").ui(10).foregroundStyle(theme.secondary)
                        .padding(.horizontal, 5)
                        .overlay(Capsule().stroke(look.faint))
                        .fixedSize()
                        .help("From Claude Code. Opens read-only until you continue it.")
                }
                if store.titling.contains(s.id) { ProgressView().controlSize(.mini) }
                Spacer(minLength: 0)
            }
            Text(s.date, format: .relative(presentation: .named))
                .ui(11).foregroundStyle(theme.secondary)
        }
        .modifier(RowChrome(selected: store.selection == sel, look: look))
        .onTapGesture { store.selection = sel; focused = true }
        .draggable(AppStore.dragID(session: s, in: p.id))
        .contextMenu {
            Menu("Move to") {
                ForEach(store.allProjects.filter { $0.id != p.id }) { dest in
                    Button(dest.name) { alert = store.move(s, from: p.id, to: dest.id) }
                }
            }
            Button("Rename…") { renameText = s.title; renaming = .session(s, p.id) }
            Button("Summarize Title") { store.summarizeTitle(s, in: p.id) }
            Button(s.fromClaude ? "Hide" : "Delete", role: .destructive) { store.delete(s, in: p.id) }
        }
    }

    // MARK: Actions

    private func toggle(_ p: Project) {
        focused = true
        // No animation: rows appear and disappear in place.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            store.toggleProject(p.id)
        }
    }

    /// The conversations you can currently see, top to bottom.
    private var visible: [Selection] {
        var out: [Selection] = []
        for p in store.allProjects where store.expanded.contains(p.id) {
            out += store.tasks(in: p.id, open: true).map { .task(project: p.id, id: $0.id) }
            if case .newTask(let pid, _) = store.selection, pid == p.id, let cur = store.selection { out.append(cur) }
            for s in store.conversations(in: p.id) { out.append(selection(for: s, in: p)) }
            if showClosed.contains(p.id) { out += store.tasks(in: p.id, open: false).map { .task(project: p.id, id: $0.id) } }
        }
        return out
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        let all = visible
        guard !all.isEmpty else { return .ignored }
        let now = store.selection.flatMap { all.firstIndex(of: $0) }
        let next = now.map { min(max($0 + delta, 0), all.count - 1) } ?? (delta > 0 ? 0 : all.count - 1)
        store.selection = all[next]
        return .handled
    }

    private func deleteSelected() -> KeyPress.Result {
        if case .task(_, let id) = store.selection, let t = store.task(id) {
            if t.isOpen { discarding = t }
            return .handled
        }
        guard let sel = store.selection, let s = store.info(for: sel) else { return .ignored }
        store.delete(s, in: sel.projectID)
        return .handled
    }
}

/// Colours of the sidebar; the dark values are the ones in the HTML draft.
struct SidebarLook {
    let theme: AppTheme
    var sel: Color { theme.dark ? .white.opacity(0.10) : .black.opacity(0.07) }
    var hover: Color { theme.dark ? .white.opacity(0.05) : .black.opacity(0.04) }
    var field: Color { theme.dark ? .white.opacity(0.06) : .black.opacity(0.04) }
    var line: Color { theme.dark ? .white.opacity(0.08) : .black.opacity(0.10) }
    var faint: Color { theme.dark ? Color(hex: 0x6F7C9E) : Color(hex: 0xA0A0A8) }
}

/// Padding, rounded selection / hover pill for a sidebar row.
private struct RowChrome: ViewModifier {
    let selected: Bool
    let look: SidebarLook
    var leading: CGFloat = 26
    var vertical: CGFloat = 5
    var targeted = false
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .padding(.leading, leading).padding(.trailing, 8).padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(targeted ? look.theme.accent.opacity(0.22) : selected ? look.sel : (hover ? look.hover : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .onHover { hover = $0 }
    }
}

/// Project row: chevron, name, and a + on hover for a new session in it.
private struct ProjectRow: View {
    let project: Project
    let open: Bool
    let look: SidebarLook
    let theme: AppTheme
    let onToggle: () -> Void
    let onNew: () -> Void
    /// nil = no tasks in this project.
    let onNewTask: (() -> Void)?
    let onDrop: ([String]) -> Bool
    @State private var hover = false
    @State private var targeted = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .ui(9, .semibold).foregroundStyle(look.faint).frame(width: 10)
            Text(project.name).ui(13).foregroundStyle(theme.text).lineLimit(1)
            Spacer(minLength: 4)
            if let onNewTask {
                Button(action: onNewTask) {
                    Image(systemName: "arrow.triangle.branch").ui(11, .semibold)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.secondary)
                .opacity(hover ? 1 : 0)
                .help("New task in \(project.name), in its own copy of the code")
            }
            Button(action: onNew) {
                Image(systemName: "plus").ui(11, .semibold)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.secondary)
            .opacity(hover ? 1 : 0)
            .help("New session in \(project.name)")
        }
        .modifier(RowChrome(selected: false, look: look, leading: 8, vertical: 6, targeted: targeted))
        .onHover { hover = $0 }
        .onTapGesture(perform: onToggle)
        .dropDestination(for: String.self, action: { items, _ in onDrop(items) }, isTargeted: { targeted = $0 })
        .help(project.path)
    }
}
