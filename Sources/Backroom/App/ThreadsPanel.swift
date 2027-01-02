import SwiftUI

/// The panel on the right of the project's chat: its threads by what they need, its board and its
/// page. In General, which has no chat of its own, it lists the conversations.
struct ThreadsPanel: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Binding var alert: String?
    @Binding var renaming: ContentView.RenameTarget?
    @Binding var renameText: String
    @FocusState private var focused: Bool
    @State private var discarding: WorkTask?
    /// The incognito session the Delete key would end.
    @State private var ending: UUID?
    @State private var allDone = false
    /// What is looked for in History.
    @State private var looking = ""

    private var theme: AppTheme { .of(colorScheme) }
    private var look: SidebarLook { SidebarLook(theme: theme) }
    private var project: Project { store.project(store.page) ?? AppStore.general }

    var body: some View {
        let p = project
        VStack(spacing: 0) {
            if p.id != AppStore.general.id {
                tabs(p)
                Divider()
            }
            if case .board(let id) = store.selection, id == p.id {
                BoardView(project: p).id(id)
            } else if case .home(let id) = store.selection, id == p.id {
                ProjectPage(project: p).id(id)
            } else {
                list(p)
            }
        }
        .background(theme.windowBG)
        .modifier(DiscardTaskDialog(task: $discarding))
        .confirmationDialog("End this incognito session?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
                            presenting: ending) { token in
            Button("End session", role: .destructive) { store.endIncognito(token) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its messages are not saved and cannot be brought back.")
        }
    }

    @ViewBuilder private func list(_ p: Project) -> some View {
        let general = p.id == AppStore.general.id
        let content = VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if general { generalTop(p) } else { threads(p) }
                    chats(p)
                }
                .padding(.horizontal, 10).padding(.top, general ? 10 : 4).padding(.bottom, 14)
            }
        }
        if general {
            // Arrow keys move through the conversations, Delete removes the selected one.
            content
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(.upArrow) { step(-1) }
                .onKeyPress(.downArrow) { step(1) }
                .onKeyPress(keys: [.delete, .deleteForward]) { _ in deleteSelected() }
        } else {
            content
        }
    }

    // MARK: Threads, board, page

    private func tabs(_ p: Project) -> some View {
        let board = store.selection == .board(project: p.id), page = store.selection == .home(project: p.id)
        return HStack(spacing: 4) {
            tab("Threads", selected: !board && !page) { store.showThreads(p.id) }
                .help("What is going on, by what it needs")
            tab("Board", selected: board) { store.selection = .board(project: p.id) }
                .help("The same threads in columns. Drag them.")
            tab("Project", selected: page, dot: store.teamDrafts[p.id] != nil) { store.selection = .home(project: p.id) }
                .help(store.teamDrafts[p.id] != nil ? "A suggested setup waits for you" : "How it is set up, and what every agent is told")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func tab(_ title: String, selected: Bool, dot: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).ui(13, selected ? .semibold : .regular)
                if dot { TaskDot(state: .needsYou) }
            }
            .foregroundStyle(selected ? theme.text : theme.secondary)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? look.sel : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func generalTop(_ p: Project) -> some View {
        newButton(p)
        row("New Incognito Session", icon: "eye.slash", selected: false) { store.newIncognito() }
            .help("A session that is not saved (⌥⌘N). Only in General.")
    }

    // MARK: Threads

    @ViewBuilder private func threads(_ p: Project) -> some View {
        let groups = ThreadGroup.all(store.boardRows(p.id), lanes: store.taskLanes(in: p.id))
        if groups.isEmpty {
            Text("No threads yet. Tell Triage what you want done; each piece of work gets a thread here.")
                .ui(13).foregroundStyle(theme.secondary)
                .padding(.horizontal, 10).padding(.top, 16)
        } else if groups.allSatisfy(\.folds) {
            Text("Nothing is going on right now.")
                .ui(13).foregroundStyle(theme.secondary)
                .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 2)
        }
        ForEach(groups) { group in
            if group.folds {
                let open = store.unfolded.contains(group.id)
                fold("\(group.name) · \(group.rows.count)", group.id)
                if open {
                    let shown = group.column == .done && !allDone ? Array(group.rows.prefix(20)) : group.rows
                    ForEach(shown) { thread($0, p) }
                    if shown.count < group.rows.count {
                        Button("Show all") { allDone = true }.buttonStyle(.link).padding(.leading, 34).padding(.vertical, 6)
                    }
                }
            } else {
                label("\(group.name) · \(group.rows.count)")
                ForEach(group.rows) { thread($0, p) }
            }
        }
    }

    @ViewBuilder private func thread(_ row: BoardRow, _ p: Project) -> some View {
        if let t = row.task { taskRow(t, row.state ?? store.taskState(t)) } else { laterRow(row, p) }
    }

    private func taskRow(_ t: WorkTask, _ state: TaskState) -> some View {
        let session = store.liveTaskSession(t)
        let asking = state == .needsYou ? session : nil
        let busy = store.taskBusy.contains(t.id)
        let line = busy ? "One moment…" : asking?.pending.isEmpty == false ? "" : store.threadLine(t, state: state)
        let blocked = !store.blockers(t).isEmpty
        return threadRow(t.title, mark: state, when: t.closedAt ?? session?.lastEvent ?? t.createdAt, line: line,
                         lines: state == .ready || state == .setupFailed ? 2 : 1) {
            if let asking { ThreadAsk(session: asking) { open(t) }.padding(.top, 2) }
            if !busy, TaskButtons.any(state, blocked: blocked) { TaskButtons(task: t, state: state).padding(.top, 5) }
        }
        .modifier(RowButton(selected: false) { open(t) })
        .help("\(state.label) · \(TooltipText.short(t.title, fallback: t.title))")
        .task(id: state) { if state == .ready { await store.loadChanges(t.id) } }
        .contextMenu {
            Button("Open") { open(t) }
            Button("Rename…") { renameText = t.title; renaming = .task(t.id) }
            if FileManager.default.fileExists(atPath: t.workdir) {
                Button("Show in Finder") { store.showInFinder(t.workdir) }
            }
            Divider()
            if t.isOpen {
                if state == .ready, store.taskChanges[t.id]?.files.isEmpty == false {
                    Button("Merge with a message…") { store.mergingTask = t.id }
                }
                Button("Discard…", role: .destructive) { discarding = t }
            } else {
                if t.phase == .discarded { Button("Reopen") { Task { await store.reopenTask(t.id) } } }
                Button("Remove from list", role: .destructive) { store.forgetTask(t.id) }
            }
        }
    }

    private func open(_ t: WorkTask) { store.selection = .task(project: t.projectID, id: t.id) }

    /// Something nobody has started: on the board for later, given to Triage, or done without a task.
    private func laterRow(_ row: BoardRow, _ p: Project) -> some View {
        let handed = row.column == .next
        return threadRow(row.title, mark: row.column == .done ? .done : .waiting, when: row.column == .done ? row.date : nil,
                         line: handed ? "With Triage" : store.threadLine(row), lines: 1) {
            if row.column == .later {
                Button("Start") { store.moveOnBoard(row, to: .now, in: p.id) }
                    .controlSize(.small).padding(.top, 5)
                    .help("Give it to Triage, who makes a thread of it")
            }
        }
        .modifier(RowButton(selected: false) { store.selection = .board(project: p.id) })
        .help("On the board")
        .contextMenu {
            if row.column == .later { Button("Mark done") { store.moveOnBoard(row, to: .done, in: p.id) } }
            if row.column == .done { Button("Not done") { store.moveOnBoard(row, to: .later, in: p.id) } }
            if !handed, let item = row.item { Button("Remove", role: .destructive) { store.removeFromBoard(item, in: p.id) } }
        }
    }

    private func threadRow(_ title: String, mark: TaskState, when: Date?, line: String, lines: Int,
                           @ViewBuilder below: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if mark == .working || mark == .settingUp { ProgressView().controlSize(.mini) } else { TaskDot(state: mark) }
            }
            .frame(width: 14, height: 17)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).ui(13, .semibold).foregroundStyle(theme.text).lineLimit(1)
                    Spacer(minLength: 0)
                    if let when {
                        TimelineView(.periodic(from: .now, by: 30)) { now in
                            Text(Self.ago(when, now: now.date)).ui(11.5).foregroundStyle(theme.secondary).monospacedDigit().fixedSize()
                        }
                    }
                }
                if !line.isEmpty {
                    Text(line).ui(12.5).foregroundStyle(theme.secondary).lineLimit(lines)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                below()
            }
        }
        .modifier(RowChrome(selected: false, look: look, leading: 10, vertical: 8))
    }

    /// "now", "6m", "3h", "2d": short enough to stand beside a title.
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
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
                .accessibilityLabel("End session")
        }
        .modifier(RowChrome(selected: store.selection == sel, look: look, leading: 10))
        .modifier(RowButton(selected: store.selection == sel) { store.selection = sel; focused = true })
        .contextMenu { Button("End", role: .destructive) { store.endIncognito(token) } }
    }

    private func label(_ text: String) -> some View {
        Text(text).ui(12).foregroundStyle(theme.secondary)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
    }

    private func row(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).ui(12).foregroundStyle(theme.secondary).frame(width: 16)
            Text(title).ui(13).foregroundStyle(theme.text)
            Spacer(minLength: 0)
        }
        .modifier(RowChrome(selected: selected, look: look, leading: 10))
        .modifier(RowButton(selected: selected) { action(); focused = true })
    }

    private func fold(_ title: String, _ id: String) -> some View {
        let open = store.unfolded.contains(id)
        return HStack(spacing: 6) {
            Text(title).ui(12).foregroundStyle(theme.secondary)
            Image(systemName: open ? "chevron.down" : "chevron.right").ui(8, .semibold).foregroundStyle(look.faint)
            Spacer(minLength: 0)
        }
        .modifier(RowChrome(selected: false, look: look, leading: 10))
        .modifier(RowButton(selected: false) { if open { store.unfolded.remove(id) } else { store.unfolded.insert(id) } })
        .accessibilityValue(open ? "expanded" : "collapsed")
        .padding(.top, 8)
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
        let finished = p.id == AppStore.general.id ? [] : store.boardRows(p.id).filter(\.isOld).sorted { $0.date > $1.date }
        if !history.isEmpty || !finished.isEmpty {
            fold("History · \(history.count + finished.count)", "History")
            if store.unfolded.contains("History") {
                if !finished.isEmpty {
                    TextField("", text: $looking, prompt: Text("Search what is done").foregroundStyle(theme.placeholder))
                        .textFieldStyle(.plain).ui(12.5)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(look.field))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                }
                let found = finished.filter { $0.matches(looking) }
                let words = looking.trimmingCharacters(in: .whitespaces)
                let talks = words.isEmpty || finished.isEmpty ? history : history.filter { $0.title.localizedCaseInsensitiveContains(words) }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found) { thread($0, p) }
                    ForEach(talks) { sessionRow($0, in: p) }
                }
                if found.isEmpty, talks.isEmpty {
                    Text("Nothing found").ui(12.5).foregroundStyle(theme.secondary).padding(.horizontal, 10).padding(.vertical, 6)
                }
            }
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
        .modifier(RowButton(selected: store.selection == sel) { store.selection = sel; focused = true })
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

    /// General's rows you can currently see that open something, top to bottom.
    private var visible: [Selection] {
        let p = project
        var out: [Selection] = store.incognito.map { .incognito(token: $0) }
        if let cur = store.selection, case .newTask = cur { out.append(cur) }
        out += store.openChats(in: p.id).map { selection(for: $0, in: p) }
        if store.unfolded.contains("History") { out += store.history(in: p.id).map { selection(for: $0, in: p) } }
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
        if case .incognito(let token) = store.selection {
            // Nothing brings it back, and the key is pressed easily. An empty one has nothing to lose.
            if store.sessions[.incognito(token: token)]?.items.isEmpty ?? true { store.endIncognito(token) } else { ending = token }
            return .handled
        }
        guard let sel = store.selection, let s = store.info(for: sel) else { return .ignored }
        store.delete(s, in: sel.projectID)
        return .handled
    }
}

/// A group of the list. Its rows are the board's cards, so both always say the same.
struct ThreadGroup: Identifiable {
    let column: BoardRow.Column
    let rows: [BoardRow]
    var id: String { column.rawValue }
    var name: String { column.rawValue }
    var folds: Bool { column == .later || column == .done }

    /// In the order they are shown, without the empty ones.
    static func all(_ rows: [BoardRow], lanes: TaskLanes) -> [ThreadGroup] {
        BoardRow.Column.allCases.compactMap { column in
            var list = rows.filter { $0.column == column && !$0.isOld }
            switch column {
            case .needsYou:
                // What holds an agent up comes before finished work.
                let order = lanes.needsYou.map(\.id)
                list.sort { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
            case .next: list.reverse()
            case .done: list.sort { $0.date > $1.date }
            case .working, .later: break
            }
            return list.isEmpty ? nil : ThreadGroup(column: column, rows: list)
        }
    }
}

/// Colours of the panel and its rows; the dark values are the ones in the HTML draft.
struct SidebarLook {
    let theme: AppTheme
    var sel: Color { theme.dark ? Color(hex: 0x1A2233) : .black.opacity(0.07) }
    var hover: Color { theme.dark ? .white.opacity(0.045) : .black.opacity(0.04) }
    var field: Color { theme.dark ? Color(hex: 0x1A2030) : .black.opacity(0.04) }
    var line: Color { theme.dark ? Color(hex: 0x1A1F2B) : .black.opacity(0.10) }
    var faint: Color { theme.dark ? Color(hex: 0x58627B) : Color(hex: 0xA0A0A8) }
}

/// Padding, rounded selection / hover pill for a row.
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

/// A click opens the row, and VoiceOver calls it a button. What can be clicked inside it, such as
/// the side chat bubble, becomes one of its actions.
private struct RowButton: ViewModifier {
    let selected: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .onTapGesture(perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, action)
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

/// The quick-switch list (⇧⌘P): type to find a project, ↑↓ and Return or a click to turn the
/// window to it. Rows can be dragged into another order.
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
                    if let s = store.projectState(p.id) { TaskDot(state: s.state).help(s.state.label) }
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
