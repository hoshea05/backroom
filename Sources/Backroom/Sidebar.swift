import SwiftUI

/// The left sidebar: a rail with one tile per project, and next to it the project the window
/// shows, with its team, tasks and conversations. Picking a tile turns the whole window.
/// Drawn by hand to match `design/ui/type-scale.html`. (The system List drew old and new rows
/// over each other while expanding or collapsing.)
struct SidebarView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Binding var alert: String?
    @Binding var renaming: ContentView.RenameTarget?
    @Binding var renameText: String
    @FocusState private var focused: Bool
    @State private var discarding: WorkTask?
    @State private var showClosed: Set<UUID> = []
    /// Projects whose old conversations are shown; folded away by default.
    @State private var showHistory: Set<UUID> = []

    private var theme: AppTheme { .of(colorScheme) }
    private var look: SidebarLook { SidebarLook(theme: theme) }
    private var project: Project { store.project(store.page) ?? AppStore.general }

    var body: some View {
        HStack(spacing: 0) {
            rail
            Rectangle().fill(look.line).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content(project) }
                    .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 12)
            }
        }
        .background(theme.sidebarBG)
        .navigationSplitViewColumnWidth(min: 270, ideal: 310)
        // Arrow keys move through the conversations, Delete removes the selected one.
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in deleteSelected() }
        .modifier(DiscardTaskDialog(task: $discarding))
    }

    // MARK: Projects

    private var rail: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(store.allProjects) { p in
                    ProjectTile(project: p, selected: p.id == project.id, state: store.projectState(p.id), look: look, theme: theme,
                                onOpen: { store.openProject(p.id); focused = true },
                                onDrop: { store.drop($0, onto: p.id) })
                        .modifier(ProjectDrag(enabled: p.id != AppStore.general.id, id: AppStore.dragID(project: p.id)))
                        .contextMenu { projectMenu(p) }
                }
                Button { alert = store.addProject() } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "plus").ui(14)
                            .frame(width: 34, height: 34)
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(look.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        Text("Add").ui(10)
                    }
                    .foregroundStyle(theme.secondary)
                    .frame(width: 60).padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add a project folder")
            }
            .padding(.vertical, 8)
        }
        .frame(width: 68)
    }

    @ViewBuilder
    private func projectMenu(_ p: Project) -> some View {
        Button("New Session") { store.newTask(in: p.id) }
        Button("Summarize All Titles") { store.summarizeAll(in: p.id) }
        if p.id != AppStore.general.id {
            if !store.isRemote { Button("Open Triage") { store.openTriage(p.id) } }
            Button("Rename…") { renameText = p.name; renaming = .project(p.id) }
            Button("Show in Finder") { store.showInFolder(p.path) }
            Divider()
            Button("Remove from list", role: .destructive) { store.removeProject(p.id) }
        }
    }

    // MARK: The project

    @ViewBuilder
    private func content(_ p: Project) -> some View {
        let local = !store.isRemote && p.id != AppStore.general.id
        Text(p.name).ui(15, .semibold).foregroundStyle(theme.text).lineLimit(1)
            .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 8)
            .contextMenu { projectMenu(p) }
        newButton(p)
        if local {
            row("Project", icon: "square.grid.2x2", selected: store.selection == .home(project: p.id)) { store.openProject(p.id) }
            label("Team")
            triageRow(p)
            roleRow(.coder, in: p, help: "Does the work of a task")
            ForEach(store.roles(in: p.id)) { roleRow($0.role, in: p, help: $0.description) }
            let tasks = store.tasks(in: p.id, open: true)
            label("Tasks")
            if tasks.isEmpty {
                Text("None yet").ui(12).foregroundStyle(theme.secondary).padding(.horizontal, 10).padding(.vertical, 3)
            }
            ForEach(tasks) { taskRow($0) }
            closedTasks(p)
        }
        chats(p)
    }

    private func newButton(_ p: Project) -> some View {
        let composing: Bool = { if case .compose = store.selection { return true }; return false }()
        return Button {
            store.startNew(in: p.id)
            focused = false
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil").ui(12)
                Text(store.isRemote || p.id == AppStore.general.id ? "New Session" : "New").ui(13)
                Spacer(minLength: 0)
            }
            .foregroundStyle(theme.text)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(composing ? look.sel : look.field))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(look.line))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .padding(.bottom, 8)
        .help(p.id == AppStore.general.id ? "A new conversation not tied to a project (runs in your home folder)"
              : "New work in \(p.name) (⌘N)")
    }

    private func label(_ text: String) -> some View {
        Text(text).ui(11, .semibold).foregroundStyle(theme.secondary)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
    }

    private func row(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).ui(12).foregroundStyle(theme.secondary).frame(width: 16)
            Text(title).ui(13).foregroundStyle(theme.text)
            Spacer(minLength: 0)
        }
        .modifier(RowChrome(selected: selected, look: look, leading: 10))
        .onTapGesture { action(); focused = true }
    }

    // MARK: Team

    private func triageRow(_ p: Project) -> some View {
        let sel = store.triageSelection(p.id)
        let state = sel.flatMap { store.chatState($0) }
        let note: String? = store.teamDrafts[p.id] != nil ? "Setup to review"
            : state?.label ?? (store.needsTriage(p) ? "Start here" : nil)
        return RoleRow(role: .triage, note: note, busy: state == .working, urgent: note != nil && state != .working,
                       selected: sel != nil && sel == store.selection, look: look, theme: theme)
            .onTapGesture {
                focused = true
                // A new conversation costs money: the project page explains it first.
                if store.teamDrafts[p.id] == nil, sel != nil { store.openTriage(p.id) } else { store.openProject(p.id) }
            }
            .help("Gets to know the project and sets up its team")
    }

    private func roleRow(_ role: WorkTask.Role, in p: Project, help: String) -> some View {
        let working = store.workingCount(role, in: p.id)
        return RoleRow(role: role, note: working == 0 ? nil : working == 1 ? "Working" : "\(working) working", busy: working > 0, urgent: false,
                       selected: store.selection == .compose(project: p.id, role: role) && role != .coder, look: look, theme: theme)
            .onTapGesture { store.startNew(in: p.id, role: role) }
            .help(help + "\nClick to give it a task.")
    }

    // MARK: Tasks

    private func taskRow(_ t: WorkTask) -> some View {
        let sel = Selection.task(project: t.projectID, id: t.id)
        let state = store.taskStates[t.id] ?? store.taskState(t)
        let role = store.activeRole(t)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                TaskDot(state: state, unread: t.unread)
                Text(t.title).ui(13).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 5) {
                RoleTag(role: role)
                Text(state.label).ui(11).foregroundStyle(theme.secondary)
            }
            .padding(.leading, 13)
        }
        .modifier(RowChrome(selected: store.selection == sel, look: look, leading: 10))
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
            fold("Closed tasks (\(closed.count))", $showClosed, p)
            if showClosed.contains(p.id) { ForEach(closed) { taskRow($0) } }
        }
    }

    private func fold(_ title: String, _ shown: Binding<Set<UUID>>, _ p: Project) -> some View {
        let open = shown.wrappedValue.contains(p.id)
        return HStack(spacing: 6) {
            Image(systemName: open ? "chevron.down" : "chevron.right").ui(8, .semibold).foregroundStyle(look.faint).frame(width: 8)
            Text(title).ui(12).foregroundStyle(theme.secondary)
            Spacer(minLength: 0)
        }
        .modifier(RowChrome(selected: false, look: look, leading: 10))
        .onTapGesture { if open { shown.wrappedValue.remove(p.id) } else { shown.wrappedValue.insert(p.id) } }
    }

    // MARK: Conversations

    @ViewBuilder
    private func chats(_ p: Project) -> some View {
        let open = store.openChats(in: p.id)
        let history = store.history(in: p.id)
        let fresh: Bool = {
            if let sel = store.selection, case .newTask(let pid, _) = sel { return pid == p.id && !store.isTriage(sel) }
            return false
        }()
        if fresh || !open.isEmpty || !history.isEmpty { label("Chats") }
        if fresh {
            Text("New session").ui(13).foregroundStyle(theme.text)
                .modifier(RowChrome(selected: true, look: look, leading: 10))
        }
        ForEach(open) { sessionRow($0, in: p) }
        if !history.isEmpty {
            fold("History (\(history.count))", $showHistory, p)
            if showHistory.contains(p.id) { ForEach(history) { sessionRow($0, in: p) } }
        }
    }

    private func selection(for s: SessionInfo, in p: Project) -> Selection {
        s.fromClaude ? .claude(project: p.id, file: s.file) : .session(project: p.id, id: s.id)
    }

    private func sessionRow(_ s: SessionInfo, in p: Project) -> some View {
        let sel = selection(for: s, in: p)
        let state = store.chatState(sel)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                if let state { TaskDot(state: state) }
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
        .modifier(RowChrome(selected: store.selection == sel, look: look, leading: 10))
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

    // MARK: Keys

    /// The rows you can currently see that open something, top to bottom.
    private var visible: [Selection] {
        let p = project
        var out: [Selection] = []
        if !store.isRemote, p.id != AppStore.general.id { out.append(.home(project: p.id)) }
        out += store.tasks(in: p.id, open: true).map { .task(project: p.id, id: $0.id) }
        if showClosed.contains(p.id) { out += store.tasks(in: p.id, open: false).map { .task(project: p.id, id: $0.id) } }
        if let cur = store.selection, case .newTask(let pid, _) = cur, pid == p.id { out.append(cur) }
        out += store.openChats(in: p.id).map { selection(for: $0, in: p) }
        if showHistory.contains(p.id) { out += store.history(in: p.id).map { selection(for: $0, in: p) } }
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

/// A project in the rail: its initials, its name, and a dot when something there needs a look.
private struct ProjectTile: View {
    let project: Project
    let selected: Bool
    let state: (state: TaskState, unread: Bool)?
    let look: SidebarLook
    let theme: AppTheme
    let onOpen: () -> Void
    let onDrop: ([String]) -> Bool
    @State private var hover = false
    @State private var targeted = false

    /// "TidalOffer" → TO, "my app" → MA, "roundabout" → R
    private var initials: String {
        let capitals = project.name.filter(\.isUppercase)
        if capitals.count > 1 { return String(capitals.prefix(2)) }
        return project.name.split(whereSeparator: { " -_".contains($0) }).prefix(2).map { $0.prefix(1).uppercased() }.joined()
    }

    /// The same colour every time, different for most projects.
    private var tint: Color { Color(hue: Double(project.id.uuid.0) / 256, saturation: 0.5, brightness: theme.dark ? 0.62 : 0.68) }

    var body: some View {
        let general = project.id == AppStore.general.id
        VStack(spacing: 3) {
            Group {
                if general { Image(systemName: "bubble.left.and.bubble.right").ui(13) } else { Text(initials).ui(13, .semibold) }
            }
            .foregroundStyle(general ? theme.text : .white)
            .frame(width: 34, height: 34)
            .background(RoundedRectangle(cornerRadius: 9).fill(general ? look.field : tint))
            .overlay(alignment: .topTrailing) {
                if let state {
                    TaskDot(state: state.state, unread: state.unread)
                        .padding(2).background(Circle().fill(theme.sidebarBG)).offset(x: 4, y: -4)
                }
            }
            Text(project.name).ui(10).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(selected ? theme.text : theme.secondary)
        }
        .padding(.vertical, 5).padding(.horizontal, 2)
        .frame(width: 60)
        .background(RoundedRectangle(cornerRadius: 9)
            .fill(targeted ? theme.accent.opacity(0.22) : selected ? look.sel : hover ? look.hover : .clear))
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { hover = $0 }
        .onTapGesture(perform: onOpen)
        .dropDestination(for: String.self, action: { items, _ in onDrop(items) }, isTargeted: { targeted = $0 })
        .help(project.name + "\n" + project.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(project.name + (state.map { ", " + $0.state.label } ?? ""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct RoleRow: View {
    let role: WorkTask.Role
    let note: String?
    let busy: Bool
    let urgent: Bool
    let selected: Bool
    let look: SidebarLook
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: role.icon).ui(11).foregroundStyle(role.tint).frame(width: 16)
            Text(role.label).ui(13).foregroundStyle(theme.text).lineLimit(1)
            Spacer(minLength: 4)
            if let note {
                Text(note).ui(11).foregroundStyle(urgent ? theme.accent : busy ? .blue : theme.secondary).lineLimit(1)
            }
        }
        .modifier(RowChrome(selected: selected, look: look, leading: 10, vertical: 4))
    }
}

/// A small label that says who works: "Coder", "Reviewer"…
struct RoleTag: View {
    let role: WorkTask.Role
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: role.icon).ui(9)
            Text(role.label).ui(11)
        }
        .foregroundStyle(role.tint)
        .padding(.horizontal, 5).padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4).fill(role.tint.opacity(0.14)))
        .lineLimit(1)
    }
}

extension WorkTask.Role {
    var icon: String {
        switch rawValue {
        case "coder": return "hammer"
        case "triage": return "signpost.right"
        case let n where n.contains("review") || n.contains("check"): return "checkmark.seal"
        case let n where n.contains("test"): return "testtube.2"
        case let n where n.contains("design") || n.contains("ui"): return "paintbrush"
        case let n where n.contains("doc") || n.contains("writ"): return "doc.text"
        case let n where n.lowercased().contains("explore") || n.contains("research"): return "magnifyingglass"
        default: return "person"
        }
    }
    var tint: Color {
        switch rawValue {
        case "coder": return .blue
        case "triage": return .orange
        case let n where n.contains("review") || n.contains("check"): return .purple
        case let n where n.contains("test"): return .green
        case let n where n.contains("design") || n.contains("ui"): return .pink
        default: return .teal
        }
    }
}
