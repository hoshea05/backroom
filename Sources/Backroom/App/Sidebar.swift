import SwiftUI

/// The left sidebar: the project picker in the top left corner, and below it the project the
/// window shows: Triage, its board and page, and its tasks by what they need. Picking a project turns the whole window.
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
        VStack(spacing: 0) {
            picker.padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 8)
            Rectangle().fill(look.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content(project) }
                    .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 12)
            }
            BalanceLine().padding(.horizontal, 18).padding(.vertical, 10)
        }
        .background(theme.sidebarBG)
        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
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

    /// Like IntelliJ: the project's badge and name, with all projects behind a click.
    private var picker: some View {
        let elsewhere = store.allProjects.contains { p in
            guard p.id != project.id, let s = store.projectState(p.id) else { return false }
            return s.unread || ![.working, .settingUp].contains(s.state)
        }
        return Button { store.pickingProject.toggle() } label: {
            HStack(spacing: 8) {
                ProjectBadge(project: project, size: 24, look: look, theme: theme)
                Text(project.name).ui(14, .semibold).foregroundStyle(theme.text).lineLimit(1)
                Image(systemName: "chevron.down").ui(9, .semibold).foregroundStyle(theme.secondary)
                Spacer(minLength: 0)
                if elsewhere {
                    Circle().fill(.orange).frame(width: 7, height: 7).help("Another project has something for you")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(store.pickingProject ? look.sel : look.field))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(project.path + "\nSwitch project (⇧⌘P)")
        .accessibilityLabel("Project: " + project.name)
        .contextMenu { projectMenu(project) }
        .popover(isPresented: $store.pickingProject, arrowEdge: .bottom) {
            ProjectList(current: project.id, look: look, theme: theme, menu: { projectMenu($0) }) {
                store.pickingProject = false
                // The folder panel cannot open while the popover closes.
                DispatchQueue.main.async { alert = store.addProject() }
            }
            .environmentObject(store)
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

    // MARK: The project

    @ViewBuilder
    private func content(_ p: Project) -> some View {
        if p.id != AppStore.general.id {
            chatRow(p)
            row("Board", icon: "checklist", selected: store.selection == .board(project: p.id)) { store.selection = .board(project: p.id) }
                .help("What is done, under way and still to do")
            row("Project", icon: "folder", selected: store.selection == .home(project: p.id)) { store.selection = .home(project: p.id) }
            let lanes = store.taskLanes(in: p.id)
            lane("Needs you", lanes.needsYou)
            lane("Working", lanes.working)
            lane("Next", lanes.next)
        } else {
            newButton(p)
            row("New Incognito Session", icon: "eye.slash", selected: false) { store.newIncognito() }
                .help("A session that is not saved (⌥⌘N). Only in General.")
        }
        chats(p)
    }

    /// The conversation about this project, where all work begins.
    private func chatRow(_ p: Project) -> some View {
        let sel = store.triageSelection(p.id)
        let onTriage = store.selection.map { $0.projectID == p.id && store.isTriage($0) } ?? false
        let selected = store.selection.map { $0 == sel || $0.projectID == p.id && store.isTriage($0) } ?? false
        return HStack(spacing: 7) {
            Image(systemName: "bubble.left").ui(12).foregroundStyle(selected ? theme.accent : theme.secondary).frame(width: 16)
            Text("Triage").ui(13, .medium).foregroundStyle(theme.text)
            Spacer(minLength: 0)
            if let state = sel.flatMap({ store.chatState($0) }) { TaskDot(state: state).help(state.label) }
            else if store.triageUnread.contains(p.id) { TaskDot(state: .ready, unread: true).help("Something new from Triage") }
            else if store.teamDrafts[p.id] != nil { TaskDot(state: .needsYou).help("Setup to review") }
            SideBubble(active: onTriage && store.sideChatOpen) { store.openSideChat(of: p.id); focused = true }
        }
        .modifier(RowChrome(selected: selected, look: look, leading: 10))
        .onTapGesture { store.openChat(p.id); focused = true }
        .help("Tell Triage what you want done (⌘N). It hands out the work and keeps you posted.")
    }

    @ViewBuilder
    private func lane(_ title: String, _ tasks: [WorkTask]) -> some View {
        if !tasks.isEmpty {
            label(title)
            ForEach(tasks) { taskRow($0) }
        }
    }

    private func newButton(_ p: Project) -> some View {
        Button {
            store.startNew(in: p.id)
            focused = false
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
        .padding(.bottom, 8)
        .help(p.id == AppStore.general.id ? "A new conversation not tied to a project (runs in your home folder)"
              : "New conversation in \(p.name) (⌘N)")
    }

    private func incognitoRow(_ token: UUID) -> some View {
        let sel = Selection.incognito(token: token)
        let state = store.chatState(sel)
        return HStack(spacing: 6) {
            if let state { TaskDot(state: state) }
            Image(systemName: "eye.slash").ui(11).foregroundStyle(theme.secondary)
            Text(store.incognitoTitle(token)).ui(13).foregroundStyle(theme.text).lineLimit(1)
            Spacer(minLength: 0)
            SideBubble(active: store.selection == sel && store.sideChatOpen) { store.openSideChat(sel); focused = true }
            Button { store.endIncognito(token) } label: { Image(systemName: "xmark").ui(10, .medium) }
                .buttonStyle(.plain).foregroundStyle(theme.secondary)
                .help("End this session. Its messages cannot be brought back.")
        }
        .modifier(RowChrome(selected: store.selection == sel, look: look, leading: 10))
        .onTapGesture { store.selection = sel; focused = true }
        .contextMenu { Button("End", role: .destructive) { store.endIncognito(token) } }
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

    // MARK: Tasks

    private func taskRow(_ t: WorkTask) -> some View {
        let sel = Selection.task(project: t.projectID, id: t.id)
        let state = store.taskStates[t.id] ?? store.taskState(t)
        let role = store.activeRole(t)
        let progress = store.taskRowLine(t)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                TaskDot(state: state, unread: t.unread).frame(width: 16)
                Text(t.title).ui(13).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 0)
                if store.taskShowsChat(t.id) {
                    SideBubble(active: store.selection == sel && store.sideChatOpen) { store.openSideChat(sel); focused = true }
                }
            }
            HStack(spacing: 5) {
                RoleTag(role: role)
                Text(state.label).ui(11)
                    .foregroundStyle(state == .waiting ? theme.secondary : TaskDot.color(state, theme: theme))
                    .lineLimit(1)
            }
            .padding(.leading, 23)
            if !progress.isEmpty {
                Text(progress).ui(11).foregroundStyle(theme.secondary).lineLimit(1)
                    .padding(.leading, 23)
            }
        }
        .modifier(RowChrome(selected: store.selection == sel, look: look, leading: 10))
        .onTapGesture { store.selection = sel; focused = true }
        .help("\(state.label) · \(TooltipText.short(t.title, fallback: t.title))")
        .contextMenu {
            Button("Rename…") { renameText = t.title; renaming = .task(t.id) }
            if FileManager.default.fileExists(atPath: t.workdir) {
                Button("Show in Finder") { store.showInFinder(t.workdir) }
            }
            Divider()
            if t.isOpen {
                Button("Discard…", role: .destructive) { discarding = t }
            } else {
                if t.phase == .discarded { Button("Reopen") { Task { await store.reopenTask(t.id) } } }
                Button("Remove from list", role: .destructive) { store.forgetTask(t.id) }
            }
        }
    }

    @ViewBuilder
    private func closedTasks(_ p: Project) -> some View {
        let closed = store.tasks(in: p.id, open: false)
        if !closed.isEmpty {
            fold("Done (\(closed.count))", $showClosed, p)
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
        let incognito = p.id == AppStore.general.id ? store.incognito : []
        if fresh || !incognito.isEmpty || !open.isEmpty { label(p.id == AppStore.general.id ? "Chats" : "Separate chats") }
        ForEach(incognito, id: \.self) { incognitoRow($0) }
        if fresh {
            Text("New session").ui(13).foregroundStyle(theme.text)
                .modifier(RowChrome(selected: true, look: look, leading: 10))
        }
        ForEach(open) { sessionRow($0, in: p) }
        Color.clear.frame(height: 10)
        closedTasks(p)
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
                if !s.fromClaude {
                    SideBubble(active: store.selection == sel && store.sideChatOpen) { store.openSideChat(sel); focused = true }
                }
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
        if p.id != AppStore.general.id { out += [store.chatSelection(p.id), .board(project: p.id), .home(project: p.id)] }
        out += store.taskLanes(in: p.id).all.map { .task(project: p.id, id: $0.id) }
        if p.id == AppStore.general.id { out += store.incognito.map { .incognito(token: $0) } }
        if let cur = store.selection, case .newTask(let pid, _) = cur, pid == p.id, !store.isTriage(cur) { out.append(cur) }
        out += store.openChats(in: p.id).map { selection(for: $0, in: p) }
        if showClosed.contains(p.id) { out += store.tasks(in: p.id, open: false).map { .task(project: p.id, id: $0.id) } }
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
        if case .incognito(let token) = store.selection { store.endIncognito(token); return .handled }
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

/// The project's initials on its own colour.
struct ProjectBadge: View {
    let project: Project
    let size: CGFloat
    let look: SidebarLook
    let theme: AppTheme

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
        Group {
            if general { Image(systemName: "bubble.left.and.bubble.right").ui(10) } else { Text(initials).ui(11, .semibold) }
        }
        .foregroundStyle(general ? theme.text : .white)
        .frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: 6).fill(general ? look.field : tint))
    }
}

/// What the picker opens: type to find a project, ↑↓ and Return or a click to turn the window to
/// it. Rows can be dragged into another order.
struct ProjectList<Menu: View>: View {
    @EnvironmentObject var store: AppStore
    let current: UUID
    let look: SidebarLook
    let theme: AppTheme
    @ViewBuilder let menu: (Project) -> Menu
    let onAdd: () -> Void
    @State private var query = ""
    @State private var index = 0
    @FocusState private var typing: Bool

    private var found: [Project] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return store.allProjects.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        let found = found
        VStack(alignment: .leading, spacing: 6) {
            TextField("Find a project", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .onSubmit { if found.indices.contains(index) { open(found[index]) } }
                .onKeyPress(.downArrow) { index = min(index + 1, max(found.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                .onChange(of: query) { index = 0 }
            ViewThatFits(in: .vertical) {
                rows(found)
                ScrollView { rows(found) }
            }
            .frame(maxHeight: 420)
            Divider()
            Button(action: onAdd) {
                Label("Add a project folder…", systemImage: "plus").ui(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(width: 320)
        .onAppear {
            index = found.firstIndex { $0.id == current } ?? 0
            typing = true
        }
    }

    private func open(_ p: Project) {
        store.pickingProject = false
        store.openProject(p.id)
    }

    private func rows(_ list: [Project]) -> some View {
        VStack(spacing: 1) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, p in
                HStack(spacing: 9) {
                    ProjectBadge(project: p, size: 28, look: look, theme: theme)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).ui(13, p.id == current ? .semibold : .regular).lineLimit(1)
                        Text(p.id == AppStore.general.id ? "Conversations without a project" : p.path.replacingOccurrences(of: Paths.home, with: "~"))
                            .ui(11).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if let s = store.projectState(p.id) { TaskDot(state: s.state, unread: s.unread).help(s.state.label) }
                    if p.id == current { Image(systemName: "checkmark").ui(11, .semibold).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(i == index ? look.sel : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 7))
                .onHover { if $0 { index = i } }
                .onTapGesture { open(p) }
                .modifier(ProjectDrag(enabled: p.id != AppStore.general.id, id: AppStore.dragID(project: p.id)))
                .dropDestination(for: String.self) { items, _ in store.drop(items, onto: p.id) }
                .contextMenu { menu(p) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }
            if list.isEmpty { Text("No project with that name").ui(12).foregroundStyle(.secondary).padding(8) }
        }
    }
}

/// What is left on the account, at the bottom of the sidebar.
private struct BalanceLine: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @State private var balance: BalanceInfo?

    var body: some View {
        let provider = store.activeProvider
        Button { openWindow(id: "costs") } label: {
            Text(balance.map { "Balance \($0.text)" } ?? provider.name)
                .ui(12).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .help("What every turn cost, and the comparison with the bill")
            .task(id: provider.id) {
                balance = nil
                while !Task.isCancelled {
                    if let now = await Balance.fetch(provider) { balance = now }
                    try? await Task.sleep(nanoseconds: 180_000_000_000)
                }
            }
    }
}

/// The bubble on a conversation or task row that opens its own side chat.
private struct SideBubble: View {
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: active ? "text.bubble.fill" : "text.bubble")
                .ui(11, .medium)
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(active ? "Close side chat (⌘;)" : "Side chat about this conversation (⌘;)")
        .accessibilityLabel("Side chat")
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
        .fixedSize()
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
