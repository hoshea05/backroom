import SwiftUI
import AppKit

/// The row of project tabs across the top of the window: one click turns the whole window to a
/// project. General and every project are listed in `AppStore.allProjects` order. A project tab
/// can be picked up and dragged sideways to a new place (General stays first). Drawn to match
/// `docs/design/project-tabs.html`.
struct ProjectTabsBar<Menu: View>: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder let menu: (Project) -> Menu
    let onAdd: () -> Void
    @State private var hovering: UUID?
    @State private var addHovering = false
    @State private var showMenu = false
    @State private var menuHovering = false
    // Pointer-driven tab dragging: the tab lifts out of the row and follows the pointer in the
    // overlay above the ScrollView, the other tabs slide aside around the open slot, and the bar
    // scrolls at its edges while a tab is held there.
    @State private var drag: TabDrag?
    @State private var dragX: CGFloat?
    /// Top-left of the lifted tab, in the bar's coordinates.
    @State private var lift: CGPoint?
    /// Where the lifted tab would be inserted among the other projects right now (0...count-1).
    @State private var dropSlot: Int?
    @State private var settling = false
    /// True while the mouse holds a tab. It also resets when the system takes the drag away, and
    /// then no end is reported.
    @GestureState private var held = false
    @State private var tabFrames: [UUID: CGRect] = [:]
    @State private var viewport: CGRect = .zero
    @State private var scrollEdge = 0
    @State private var edgeTask: Task<Void, Never>?

    private var theme: AppTheme { .of(colorScheme) }
    private var look: SidebarLook { SidebarLook(theme: theme) }
    private var tabs: TabsLook { TabsLook(theme: theme) }
    private static var barSpace: String { "projectTabsBar" }

    /// A short ease of our own, so Reduce Motion turns it off even when the system setting changed
    /// after launch.
    private var quick: Animation? { reduceMotion ? nil : .easeOut(duration: 0.15) }

    /// The tabs in the order they are shown: while one is dragged it sits at the live drop slot
    /// and the others close up around it.
    private var shown: [Project] {
        guard let d = drag, let s = dropSlot,
              store.projects.contains(where: { $0.id == d.id }) else { return store.allProjects }
        let ids = TabDrop.order(dragging: d.id, slot: s, projects: store.projects.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: store.projects.map { ($0.id, $0) })
        return [AppStore.general] + ids.compactMap { byID[$0] }
    }

    var body: some View {
        HStack(spacing: 6) {
            menuButton
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(shown) { p in
                            tab(p, proxy: proxy)
                                .background(GeometryReader { g in
                                    Color.clear.preference(key: TabFramesKey.self,
                                                           value: [p.id: g.frame(in: .named(Self.barSpace))])
                                })
                                .id(p.id)
                        }
                    }
                    .padding(.horizontal, 1)
                    .padding(.vertical, 2)
                    .animation(quick, value: dropSlot)
                }
                // The bar keeps its natural height no matter what a tab does while dragged.
                .fixedSize(horizontal: false, vertical: true)
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { g in
                    Color.clear.preference(key: TabViewportKey.self, value: g.frame(in: .named(Self.barSpace)))
                })
                .onPreferenceChange(TabFramesKey.self) { frames in
                    tabFrames = frames
                    if drag != nil { updateSlot() }
                }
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
        .coordinateSpace(name: Self.barSpace)
        .overlay(alignment: .topLeading) { dragOverlay }
        .onDisappear { cancelDrag() }
        .onChange(of: held) { _, now in
            // A drag that ended as usual is settling by then.
            if !now { DispatchQueue.main.async { if !held, !settling { cancelDrag() } } }
        }
    }

    /// One tab: its badge, name and needs-you dot in a hover/active pill. While it is being
    /// dragged the real spot shows a slot outline and the tab itself is drawn lifted in
    /// `dragOverlay`, above the ScrollView so the bar never clips it.
    private func tab(_ p: Project, proxy: ScrollViewProxy) -> some View {
        let active = store.page == p.id
        let hover = hovering == p.id && drag == nil
        let waiting = needsYou(p)
        let draggable = p.id != AppStore.general.id
        let lifting = drag?.id == p.id
        let gesture = DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.barSpace))
            .updating($held) { _, held, _ in held = true }
            .onChanged { value in dragChanged(p, value, proxy: proxy) }
            .onEnded { value in dragEnded(p, value) }
        // A plain view with a high-priority drag, not a Button: a Button tracks the mouse itself
        // and never hands the drag to the gesture, and `.highPriorityGesture` wins the pointer
        // over the ScrollView's pan, so a tab drag reorders instead of scrolling.
        return ZStack {
            tabLabel(p, active: active, waiting: waiting)
                .opacity(lifting ? 0 : 1)
            if lifting {
                // Fixed height like tabLabel: a Shape is greedy and would stretch the whole row
                // (and with the horizontal ScrollView the window) to fill the available height.
                RoundedRectangle(cornerRadius: 8)
                    .fill(tabs.blue.opacity(theme.dark ? 0.13 : 0.10))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(tabs.blue.opacity(theme.dark ? 0.42 : 0.55), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                    .frame(height: 30)
                    .opacity(settling ? 0 : 1)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: 30)
        .background {
            if !lifting {
                let shape = RoundedRectangle(cornerRadius: 8)
                if active {
                    if theme.dark {
                        shape.fill(tabs.pill)
                            .overlay(shape.strokeBorder(tabs.pillRing, lineWidth: 1))
                    } else {
                        shape.fill(tabs.pill)
                            .shadow(color: tabs.pillShadow, radius: 1.5, x: 0, y: 1)
                    }
                } else if hover {
                    shape.fill(tabs.hover)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if active && !lifting {
                Capsule().fill(tabs.blue).frame(height: 2)
                    .padding(.horizontal, 10)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { store.openProject(p.id) }
        .modifier(TabDragGesture(enabled: draggable, drag: gesture))
        .onHover { hoverChanged(p, inside: $0, draggable: draggable) }
        .help(tooltip(p))
        .accessibilityLabel("Project: " + p.name)
        .accessibilityHint(draggable ? "Drag to reorder" : "")
        .accessibilityAddTraits(active ? [.isSelected] : [.isButton])
        .contextMenu { menu(p) }
    }

    /// The contents of a tab, shared by the tab in the row and the lifted copy under the pointer.
    private func tabLabel(_ p: Project, active: Bool, waiting: Bool) -> some View {
        HStack(spacing: 7) {
            ProjectBadge(project: p, size: 18, look: look, theme: theme)
            Text(p.name)
                .ui(12.5, active ? .semibold : .medium)
                .foregroundStyle(active ? theme.text : tabs.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 150, alignment: .leading)
            if waiting {
                Circle().fill(theme.dark ? Color(hex: 0xFF9E5E) : .orange).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    private func hoverChanged(_ p: Project, inside: Bool, draggable: Bool) {
        if inside {
            if drag == nil { hovering = p.id }
            if draggable {
                if drag?.id == p.id { NSCursor.closedHand.set() } else if drag == nil { NSCursor.openHand.set() }
            }
        } else {
            if hovering == p.id { hovering = nil }
            if draggable && drag == nil { NSCursor.arrow.set() }
        }
    }

    // MARK: Drag to reorder

    /// The lifted tab, drawn above the whole bar so the ScrollView cannot clip it; it follows the
    /// pointer 1:1 and settles (without the lift) into the slot on release.
    @ViewBuilder private var dragOverlay: some View {
        if let d = drag, let p = store.projects.first(where: { $0.id == d.id }),
           let point = lift {
            let active = store.page == p.id
            let waiting = needsYou(p)
            tabLabel(p, active: active, waiting: waiting)
                .frame(width: d.width)
                .background(RoundedRectangle(cornerRadius: 8).fill(tabs.pill)
                    .shadow(color: Color.black.opacity(settling ? 0.10 : 0.22),
                            radius: settling ? 3 : 10, x: 0, y: settling ? 1 : 5))
                .overlay(alignment: .bottom) {
                    if active {
                        Capsule().fill(tabs.blue).frame(height: 2)
                            .padding(.horizontal, 10)
                    }
                }
                .scaleEffect(settling ? 1 : 1.03)
                .offset(x: point.x, y: point.y)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func dragChanged(_ p: Project, _ value: DragGesture.Value, proxy: ScrollViewProxy) {
        guard p.id != AppStore.general.id, !settling else { return }
        let x = value.location.x
        if drag == nil {
            let frame = tabFrames[p.id]
                ?? CGRect(x: value.startLocation.x - 40, y: value.startLocation.y - 15, width: 80, height: 30)
            drag = TabDrag(id: p.id, grabX: value.startLocation.x - frame.minX, width: frame.width, y: frame.minY)
            hovering = nil
            dropSlot = TabDrop.liveSlot(at: x, dragging: p.id, frames: tabFrames, projects: store.projects.map(\.id))
        }
        guard let d = drag, d.id == p.id else { return }
        dragX = x
        lift = CGPoint(x: x - d.grabX, y: d.y)
        NSCursor.closedHand.set()
        updateSlot()
        updateEdge(x, proxy: proxy)
    }

    private func dragEnded(_ p: Project, _ value: DragGesture.Value) {
        guard let d = drag, d.id == p.id, !settling else { return }
        let x = value.location.x
        dragX = x
        edgeTask?.cancel()
        edgeTask = nil
        scrollEdge = 0
        let target = TabDrop.liveSlot(at: x, dragging: p.id, frames: tabFrames, projects: store.projects.map(\.id))
        dropSlot = target
        let destination = tabFrames[p.id]?.origin ?? lift ?? CGPoint(x: x - d.grabX, y: d.y)
        if reduceMotion {
            finishDrag(id: p.id, to: target, pointer: value.location)
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                settling = true
                lift = destination
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                finishDrag(id: p.id, to: target, pointer: value.location)
            }
        }
    }

    /// Saves the new order and puts the real tab where the lifted one landed.
    private func finishDrag(id: UUID, to slot: Int, pointer: CGPoint) {
        guard let d = drag, d.id == id else { return }
        let from = store.projects.firstIndex(where: { $0.id == id }) ?? 0
        _ = store.moveProject(id, toSlot: TabDrop.moveSlot(from: from, restSlot: slot))
        drag = nil
        dragX = nil
        lift = nil
        dropSlot = nil
        settling = false
        scrollEdge = 0
        edgeTask?.cancel()
        edgeTask = nil
        if let f = tabFrames[id], f.minX <= pointer.x, pointer.x <= f.maxX,
           f.minY <= pointer.y, pointer.y <= f.maxY {
            hovering = id
            NSCursor.openHand.set()
        } else {
            hovering = nil
            NSCursor.arrow.set()
        }
    }

    private func cancelDrag() {
        edgeTask?.cancel()
        edgeTask = nil
        scrollEdge = 0
        guard drag != nil else { return }
        drag = nil
        dragX = nil
        lift = nil
        dropSlot = nil
        settling = false
        NSCursor.arrow.set()
    }

    /// Recomputes where the dragged tab would land from the pointer and the other tabs' frames.
    private func updateSlot() {
        guard let d = drag, let x = dragX else { return }
        let next = TabDrop.liveSlot(at: x, dragging: d.id, frames: tabFrames, projects: store.projects.map(\.id))
        if next != dropSlot { dropSlot = next }
    }

    /// While a tab is held near an edge of the bar, scroll toward that side so tabs out of view
    /// can be reached.
    private func updateEdge(_ x: CGFloat, proxy: ScrollViewProxy) {
        guard viewport.width > 0 else { return }
        let dir = TabDrop.edge(x: x - viewport.minX, width: viewport.width)
        guard dir != scrollEdge else { return }
        scrollEdge = dir
        edgeTask?.cancel()
        edgeTask = nil
        guard dir != 0 else { return }
        stepScroll(dir, proxy: proxy)
        edgeTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled, scrollEdge == dir, drag != nil else { break }
                stepScroll(dir, proxy: proxy)
                updateSlot()
            }
        }
    }

    private func stepScroll(_ dir: Int, proxy: ScrollViewProxy) {
        let ids = store.allProjects.map(\.id)
        let target: UUID?
        if dir > 0 {
            target = ids.first { id in
                guard let f = tabFrames[id] else { return false }
                return f.maxX > viewport.maxX + 1
            }
        } else {
            target = ids.last { id in
                guard let f = tabFrames[id] else { return false }
                return f.minX < viewport.minX - 1
            }
        }
        guard let target else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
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
                    Circle().fill(theme.dark ? Color(hex: 0xFF9E5E) : .orange).frame(width: 7, height: 7)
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
        theme.dark ? Color(hex: 0x7FB2FF) : Color(hex: 0x2F7DF6)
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

/// A tab being carried by the pointer: its size, the point in the tab where it was grabbed and
/// the row's vertical origin.
private struct TabDrag: Equatable {
    let id: UUID
    let grabX: CGFloat
    let width: CGFloat
    let y: CGFloat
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

    /// The live insertion slot among the other projects for a pointer at `x`: the number of
    /// other tabs whose midpoint the pointer has passed, 0...count-1.
    static func liveSlot(at x: CGFloat, dragging id: UUID, frames: [UUID: CGRect], projects: [UUID]) -> Int {
        projects.reduce(0) { count, p in
            guard p != id, let f = frames[p], x >= f.midX else { return count }
            return count + 1
        }
    }

    /// The project order shown while `id` is dragged to `slot` among the others.
    static func order(dragging id: UUID, slot: Int, projects: [UUID]) -> [UUID] {
        guard projects.contains(id) else { return projects }
        var rest = projects.filter { $0 != id }
        rest.insert(id, at: max(0, min(slot, rest.count)))
        return rest
    }

    /// The slot `moveProject` takes (in the original list's positions) for a live slot among the
    /// other projects.
    static func moveSlot(from: Int, restSlot slot: Int) -> Int { slot > from ? slot + 1 : slot }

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
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// Colours of the tab bar; the light ones are the ones in the HTML mockup.
private struct TabsLook {
    let theme: AppTheme
    var bar: Color { theme.dark ? Color(hex: 0x0D1017) : Color(hex: 0xECECEA) }
    var line: Color { theme.dark ? Color(hex: 0x222A3B) : .black.opacity(0.07) }
    var hover: Color { theme.dark ? .white.opacity(0.05) : .black.opacity(0.05) }
    var pill: Color { theme.dark ? Color(hex: 0x1A2233) : .white }
    var pillShadow: Color { theme.dark ? .clear : .black.opacity(0.12) }
    /// `--tab-shadow`: a 1px hairline ring around the active tab in Ink.
    var pillRing: Color { theme.dark ? Color(hex: 0x2A3448) : .clear }
    var text: Color { theme.dark ? Color(hex: 0xA5AFC4) : Color(hex: 0x4A4A4F) }
    var blue: Color { theme.dark ? Color(hex: 0x7FB2FF) : Color(hex: 0x2F7DF6) }
}
