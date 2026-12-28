import SwiftUI

/// The row of project tabs across the top of the window: one click turns the whole window to a
/// project. General and every project are listed in `AppStore.allProjects` order. A project tab
/// can be dragged sideways to a new place (General stays first). Drawn to match
/// `docs/design/project-tabs.html`.
struct ProjectTabsBar<Menu: View>: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let menu: (Project) -> Menu
    let onAdd: () -> Void
    @State private var hovering: UUID?
    @State private var addHovering = false
    @State private var showMenu = false
    @State private var menuHovering = false
    /// The project being dragged along the bar, and where the pointer is in the scroll view.
    @State private var dragging: UUID?
    @State private var dragX: CGFloat?
    @State private var tabFrames: [UUID: CGRect] = [:]
    @State private var viewport: CGFloat = 0
    @State private var scrollEdge = 0
    @State private var edgeTask: Task<Void, Never>?

    private var theme: AppTheme { .of(colorScheme) }
    private var look: SidebarLook { SidebarLook(theme: theme) }
    private var tabs: TabsLook { TabsLook(theme: theme) }
    private static var scrollSpace: String { "projectTabsScroll" }

    var body: some View {
        HStack(spacing: 6) {
            menuButton
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(store.allProjects) { p in
                            tab(p, proxy: proxy)
                                .background(GeometryReader { g in
                                    Color.clear.preference(key: TabFramesKey.self,
                                                           value: [p.id: g.frame(in: .named(Self.scrollSpace))])
                                })
                                .id(p.id)
                        }
                    }
                    .padding(.horizontal, 1)
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .coordinateSpace(name: Self.scrollSpace)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { g in
                    Color.clear.preference(key: TabViewportKey.self, value: g.size.width)
                })
                .overlay(alignment: .leading) { insertionBar }
                .onPreferenceChange(TabFramesKey.self) { tabFrames = $0 }
                .onPreferenceChange(TabViewportKey.self) { viewport = $0 }
                .onAppear { proxy.scrollTo(store.page, anchor: .center) }
                .onChange(of: store.page) { _, id in
                    withAnimation(Motion.quick) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            addButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tabs.bar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(tabs.line).frame(height: 1)
        }
        .onDisappear {
            edgeTask?.cancel()
            edgeTask = nil
            dragging = nil
            dragX = nil
        }
    }

    private func tab(_ p: Project, proxy: ScrollViewProxy) -> some View {
        let active = store.page == p.id
        let hover = hovering == p.id
        let waiting = needsYou(p)
        let draggable = p.id != AppStore.general.id
        let drag = DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.scrollSpace))
            .onChanged { value in dragChanged(p, value, proxy: proxy) }
            .onEnded { value in dragEnded(p, value) }
        // A plain view with a high-priority drag, not a Button: a Button tracks the mouse itself
        // and never hands the drag to the gesture, and `.highPriorityGesture` wins the pointer
        // over the ScrollView's pan, so a tab drag reorders instead of scrolling.
        return HStack(spacing: 7) {
            ProjectBadge(project: p, size: 18, look: look, theme: theme)
            Text(p.name)
                .ui(12.5, active ? .semibold : .medium)
                .foregroundStyle(active ? theme.text : tabs.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 150, alignment: .leading)
            if waiting {
                Circle().fill(.orange).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8)
            if active {
                shape.fill(tabs.pill)
                    .shadow(color: tabs.pillShadow, radius: 1.5, x: 0, y: 1)
            } else if hover {
                shape.fill(tabs.hover)
            }
        }
        .overlay(alignment: .bottom) {
            if active {
                Capsule().fill(tabs.blue).frame(height: 2)
                    .padding(.horizontal, 10)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { store.openProject(p.id) }
        .opacity(dragging == p.id ? 0.55 : 1)
        .modifier(TabDragGesture(enabled: draggable, drag: drag))
        .onHover { hovering = $0 ? p.id : nil }
        .help(tooltip(p))
        .accessibilityLabel("Project: " + p.name)
        .accessibilityHint(draggable ? "Drag to reorder" : "")
        .accessibilityAddTraits(active ? [.isSelected] : [.isButton])
        .contextMenu { menu(p) }
    }

    // MARK: Drag to reorder

    private func dragChanged(_ p: Project, _ value: DragGesture.Value, proxy: ScrollViewProxy) {
        guard p.id != AppStore.general.id else { return }
        if dragging != p.id { dragging = p.id }
        dragX = value.location.x
        updateEdge(value.location.x, proxy: proxy)
    }

    private func dragEnded(_ p: Project, _ value: DragGesture.Value) {
        defer {
            edgeTask?.cancel()
            edgeTask = nil
            scrollEdge = 0
            dragging = nil
            dragX = nil
        }
        guard p.id != AppStore.general.id else { return }
        let ids = store.projects.map(\.id)
        let slot = TabDrop.slot(at: value.location.x, frames: tabFrames, projects: ids)
        withAnimation(Motion.quick) { _ = store.moveProject(p.id, toSlot: slot) }
    }

    /// The slot the dragged tab would land in right now; hidden while that is where it already is.
    private var liveSlot: Int? {
        guard let dragX, let dragging, let from = store.projects.firstIndex(where: { $0.id == dragging }) else { return nil }
        let slot = TabDrop.slot(at: dragX, frames: tabFrames, projects: store.projects.map(\.id))
        return TabDrop.moves(from: from, to: slot) ? slot : nil
    }

    /// Where the blue insert line sits, in the scroll view's coordinates; nil when nothing moves.
    private var insertionX: CGFloat? {
        guard let slot = liveSlot else { return nil }
        let ids = store.projects.map(\.id)
        if slot < ids.count, let f = tabFrames[ids[slot]] { return f.minX - 1.5 }
        if let last = ids.last, let f = tabFrames[last] { return f.maxX + 1.5 }
        return nil
    }

    private var insertionBar: some View {
        Group {
            if let x = insertionX {
                Capsule()
                    .fill(tabs.blue)
                    .frame(width: 3, height: 22)
                    .shadow(color: tabs.blue.opacity(0.35), radius: 2)
                    .offset(x: x - 1.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// While a tab is held near an edge of the bar, scroll toward that side so tabs out of view
    /// can be reached.
    private func updateEdge(_ x: CGFloat, proxy: ScrollViewProxy) {
        let dir = TabDrop.edge(x: x, width: viewport)
        guard dir != scrollEdge else { return }
        scrollEdge = dir
        edgeTask?.cancel()
        edgeTask = nil
        guard dir != 0 else { return }
        stepScroll(dir, proxy: proxy)
        edgeTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled, scrollEdge == dir else { break }
                stepScroll(dir, proxy: proxy)
            }
        }
    }

    private func stepScroll(_ dir: Int, proxy: ScrollViewProxy) {
        let ids = store.allProjects.map(\.id)
        let target: UUID?
        if dir > 0 {
            target = ids.first { id in
                guard let f = tabFrames[id] else { return false }
                return f.minX >= viewport - 1
            }
        } else {
            target = ids.last { id in
                guard let f = tabFrames[id] else { return false }
                return f.maxX <= 1
            }
        }
        guard let target else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(target, anchor: dir > 0 ? .trailing : .leading)
        }
    }

    /// The ☰ button on the far left: a dropdown list of every project, General first.
    private var menuButton: some View {
        Button {
            showMenu.toggle()
        } label: {
            Image(systemName: "line.3.horizontal").ui(13.5, .semibold)
                .foregroundStyle(showMenu || menuHovering ? tabs.text : theme.secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(showMenu || menuHovering ? tabs.hover : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { menuHovering = $0 }
        .help("All projects")
        .accessibilityLabel("All projects")
        .accessibilityAddTraits(showMenu ? [.isSelected] : [])
        .popover(isPresented: $showMenu, arrowEdge: .top) {
            ProjectMenuContent(current: store.page, look: look, theme: theme, menu: { menu($0) }, onClose: { showMenu = false }, onAdd: {
                showMenu = false
                // The picker sheet cannot open while the popover is closing.
                DispatchQueue.main.async { onAdd() }
            })
            .environmentObject(store)
        }
    }

    private var addButton: some View {
        Button(action: onAdd) {
            Image(systemName: "plus").ui(12, .semibold)
                .foregroundStyle(addHovering ? tabs.text : theme.secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(addHovering ? tabs.hover : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { addHovering = $0 }
        .help("Add a project folder…")
        .accessibilityLabel("Add a project folder")
    }

    /// Something in the project waits for the owner: unread news, or anything but plain work.
    private func needsYou(_ p: Project) -> Bool {
        guard let s = store.projectState(p.id) else { return false }
        return s.unread || ![.working, .settingUp].contains(s.state)
    }

    /// The project name, where it lives (shortened), and its quick-switch key when it has one.
    private func tooltip(_ p: Project) -> String {
        let place = p.id == AppStore.general.id
            ? "Conversations without a project"
            : p.path.replacingOccurrences(of: Paths.home, with: "~")
        let line = TooltipText.short(place, fallback: p.name)
        if let i = store.allProjects.firstIndex(where: { $0.id == p.id }), i < 9 {
            return "\(p.name)\n\(line) · ⌘\(i + 1)"
        }
        return "\(p.name)\n\(line)"
    }
}

/// The dropdown under the ☰ button: every project in `AppStore.allProjects` order, with its badge,
/// name, shortened path, needs-you dot and a checkmark on the current one. A click switches the
/// window to it; right-clicking a row opens its menu; the bottom adds a project folder.
private struct ProjectMenuContent<Menu: View>: View {
    @EnvironmentObject var store: AppStore
    let current: UUID
    let look: SidebarLook
    let theme: AppTheme
    @ViewBuilder let menu: (Project) -> Menu
    let onClose: () -> Void
    let onAdd: () -> Void
    @State private var hovering: UUID?
    @State private var addHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
            .frame(maxHeight: 420)
            Divider()
            Button {
                onClose()
                onAdd()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").ui(11, .semibold).frame(width: 14)
                    Text("Add a project folder…").ui(13)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(theme.text)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(addHovering ? look.hover : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .onHover { addHovering = $0 }
            .help("Add a project folder…")
        }
        .padding(6)
        .frame(width: 300)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("All projects")
    }

    private var rows: some View {
        VStack(spacing: 1) {
            ForEach(store.allProjects) { p in row(p) }
        }
    }

    private func row(_ p: Project) -> some View {
        let active = p.id == current
        let hover = hovering == p.id
        let waiting = needsYou(p)
        return Button {
            onClose()
            store.openProject(p.id)
        } label: {
            HStack(spacing: 9) {
                ProjectBadge(project: p, size: 22, look: look, theme: theme)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).ui(13, active ? .semibold : .regular)
                        .foregroundStyle(theme.text).lineLimit(1)
                    Text(place(p)).ui(11).foregroundStyle(theme.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if waiting {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                Color.clear.frame(width: 14, height: 14)
                    .overlay {
                        if active {
                            Image(systemName: "checkmark").ui(11, .semibold).foregroundStyle(tabsBlue)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(hover ? look.sel : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 ? p.id : nil }
        .help("\(p.name)\n\(TooltipText.short(place(p), fallback: p.name))")
        .accessibilityLabel((waiting ? "Needs you: " : "") + p.name)
        .accessibilityHint(place(p))
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .contextMenu { menu(p) }
    }

    private var tabsBlue: Color {
        theme.dark ? Color(hex: 0x5A9BFF) : Color(hex: 0x2F7DF6)
    }

    /// Something in the project waits for the owner: unread news, or anything but plain work.
    private func needsYou(_ p: Project) -> Bool {
        guard let s = store.projectState(p.id) else { return false }
        return s.unread || ![.working, .settingUp].contains(s.state)
    }

    /// Where the project lives, shortened; General has no folder.
    private func place(_ p: Project) -> String {
        p.id == AppStore.general.id
            ? "Conversations without a project"
            : p.path.replacingOccurrences(of: Paths.home, with: "~")
    }
}

/// Adds the tab drag gesture only to project tabs; General stays put. `.highPriorityGesture` lets
/// the drag win over the ScrollView's own pan, so a press-and-drag reorders the tab instead of
/// scrolling the bar.
private struct TabDragGesture<G: Gesture>: ViewModifier {
    let enabled: Bool
    let drag: G
    func body(content: Content) -> some View {
        if enabled { content.highPriorityGesture(drag) } else { content }
    }
}

/// Where a dragged project tab lands in the bar, and how the bar scrolls while a tab is held
/// at an edge.
enum TabDrop {
    /// The slot for a pointer at `x` in the scroll view's coordinates: 0 is before the first
    /// project after General, `projects.count` is at the end.
    static func slot(at x: CGFloat, frames: [UUID: CGRect], projects: [UUID]) -> Int {
        for (i, id) in projects.enumerated() {
            if let f = frames[id], x < f.midX { return i }
        }
        return projects.count
    }

    /// Whether dropping a project at `slot` would change its place in the list.
    static func moves(from: Int, to slot: Int) -> Bool { slot != from && slot != from + 1 }

    /// -1 at the leading edge, +1 at the trailing edge, 0 elsewhere.
    static func edge(x: CGFloat, width: CGFloat, threshold: CGFloat = 44) -> Int {
        guard width > threshold * 2 else { return 0 }
        if x >= width - threshold { return 1 }
        if x <= threshold { return -1 }
        return 0
    }
}

private struct TabFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct TabViewportKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Colours of the tab bar; the light ones are the ones in the HTML mockup.
private struct TabsLook {
    let theme: AppTheme
    var bar: Color { theme.dark ? Color(hex: 0x0F1830) : Color(hex: 0xECECEA) }
    var line: Color { theme.dark ? .white.opacity(0.08) : .black.opacity(0.07) }
    var hover: Color { theme.dark ? .white.opacity(0.06) : .black.opacity(0.05) }
    var pill: Color { theme.dark ? .white.opacity(0.12) : .white }
    var pillShadow: Color { theme.dark ? .black.opacity(0.35) : .black.opacity(0.12) }
    var text: Color { theme.dark ? Color(hex: 0xB8C3DE) : Color(hex: 0x4A4A4F) }
    var blue: Color { theme.dark ? Color(hex: 0x5A9BFF) : Color(hex: 0x2F7DF6) }
}
