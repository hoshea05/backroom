import SwiftUI
import AppKit

/// A project's board: a kanban of every task and everything that is still to do. Its columns
/// are the sidebar's lanes. The timeline is always there (a slim hint until there are dates);
/// dates come from the owner alone.
struct BoardView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.textZoom) private var zoom
    let project: Project
    @State private var adding = ""
    @FocusState private var addingFocused: Bool
    @State private var showAll = false
    @State private var dating: UUID?
    @State private var detail: UUID?
    @State private var timelineCollapsed = false
    @AppStorage("timelineSpan") private var span = TimeSpan.fit
    /// The board's chat panel is open by default and remembered across launches.
    @AppStorage("boardChatOpen") private var boardChatOpen = true
    /// The width the owner dragged the docked board chat to, remembered across launches.
    @AppStorage("boardChatWidth") private var boardChatWidth = Double(BoardChatPane.defaultWidth)
    // Any card can be picked up anywhere on it. It follows the pointer, the column that takes it
    // lights up, and a drop is done at once. The pointer lives in `lift`, outside the view's state,
    // so moving the mouse redraws the lifted card and not the whole board.
    @State private var lift = BoardLift()
    @State private var drag: CardDrag?
    /// True while the mouse holds a card; it also resets when the system takes the drag away.
    @GestureState private var held = false
    @State private var dropTarget: BoardRow.Column?
    @State private var edgeTask: Task<Void, Never>?
    // Drops that need a word from the owner first.
    @State private var discarding: WorkTask?
    @State private var telling: WorkTask?

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        GeometryReader { geo in
            let below = boardChatOpen && geo.size.width < BoardChatPane.dockBelowWidth
            let sideWidth = BoardChatPane.clamp(CGFloat(boardChatWidth), available: geo.size.width)
            let boardWidth = boardChatOpen && !below
                ? geo.size.width - sideWidth - BoardChatPane.handleWidth : geo.size.width
            Group {
                if below {
                    VStack(spacing: 0) {
                        boardContent(store.boardRows(project.id), size: CGSize(width: boardWidth, height: geo.size.height))
                        Divider()
                        chatBelow
                    }
                } else {
                    HStack(spacing: 0) {
                        boardContent(store.boardRows(project.id), size: CGSize(width: boardWidth, height: geo.size.height))
                        if boardChatOpen {
                            BoardChatResizeHandle(theme: theme, width: sideWidth, available: geo.size.width,
                                                  onChange: { boardChatWidth = Double($0) })
                                .frame(width: BoardChatPane.handleWidth)
                                .frame(maxHeight: .infinity)
                            chatSide(width: sideWidth)
                        }
                    }
                }
            }
        }
        .background(ThemedBackground(theme: theme))
        .modifier(PageToolbar(project: project))
        .modifier(DiscardTaskDialog(task: $discarding))
        .sheet(isPresented: Binding(get: { store.mergingTask != nil }, set: { if !$0 { store.mergingTask = nil } })) {
            if let task = store.mergingTask.flatMap(store.task) { MergeSheet(task: task) }
        }
        .sheet(item: $telling) { TellTaskSheet(task: $0) }
        .onDisappear { cancelDrag() }
        .onChange(of: held) { _, now in
            // After a normal end `endDrag` has run by then.
            if !now { DispatchQueue.main.async { if !held { cancelDrag() } } }
        }
        .onChange(of: project.id) { _, _ in cancelDrag() }
    }

    /// The chat panel docks beside the board on wide windows, below it on narrow ones.
    private let chatBottomHeight: CGFloat = 190

    @ViewBuilder private func chatSide(width: CGFloat) -> some View {
        if let session = store.boardChatSession(project.id) {
            BoardChatPanel(session: session, project: project) { boardChatOpen = false }
                .frame(width: width)
                .id(project.id)
        }
    }

    @ViewBuilder private var chatBelow: some View {
        if let session = store.boardChatSession(project.id) {
            BoardChatPanel(session: session, project: project) { boardChatOpen = false }
                .frame(height: chatBottomHeight)
                .id(project.id)
        }
    }

    private func boardContent(_ rows: [BoardRow], size: CGSize) -> some View {
        let side = BoardLayout.sidePadding
        let gap = BoardLayout.gap
        let metrics = BoardLayout.metrics(width: size.width, zoom: CGFloat(zoom))
        let columnWidth = metrics.columnWidth
        let dated = rows.filter { $0.item?.due != nil }.count
        let timelineCap = size.height * 0.35
        return VStack(alignment: .leading, spacing: 10) {
            header
            if let problem = store.boardProblems[project.id], !problem.isEmpty {
                problemBanner(problem)
            }
            timeline(rows, dated: dated, cap: timelineCap)
            if rows.isEmpty { emptyBoard }
            columns(rows, width: columnWidth, gap: gap)
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, side).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: BoardSpace.board)
        .onPreferenceChange(CardFramesKey.self) { [lift] frames in MainActor.assumeIsolated { lift.cards = frames } }
        .overlay(alignment: .topLeading) {
            if let drag {
                LiftedCard(lift: lift) {
                    BoardCard(row: drag.row, theme: theme, openDetail: {}).frame(width: drag.size.width)
                }
            }
        }
    }

    @ViewBuilder private func timeline(_ rows: [BoardRow], dated: Int, cap: CGFloat) -> some View {
        if dated > 0 {
            let datedRows = rows.filter { $0.item?.due != nil }
            let range = span.range(datedRows.compactMap(\.item))
            let shown = datedRows.filter { r in
                (r.item?.due ?? "") >= range.first && (r.item?.start ?? r.item?.due ?? "") <= range.last
            }
            let tall = CGFloat(shown.count) * 26 + 70 > cap
            if timelineCollapsed || !tall {
                TimelineSection(rows: rows, theme: theme, collapsed: $timelineCollapsed) { row in dateEditor(row) }
            } else {
                ScrollView { TimelineSection(rows: rows, theme: theme, collapsed: $timelineCollapsed) { row in dateEditor(row) } }
                    .frame(height: cap)
            }
        } else {
            // The timeline is always there; with no dates it is a slim hint, so the section
            // is not mistaken for missing.
            HStack(spacing: 7) {
                Text("Timeline").ui(15, .semibold).foregroundStyle(theme.text)
                Text("— set dates on cards").ui(12).foregroundStyle(theme.secondary)
            }
        }
    }

    /// The board with nothing on it yet: one calm note above the columns.
    private var emptyBoard: some View {
        Text("Nothing here yet. Tell Triage what you want done, or add something for later.")
            .ui(13).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 14).padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 12).fill(theme.dark ? Color(hex: 0x131722) : Color.black.opacity(0.025)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.07)))
    }

    private var header: some View {
        let busy = store.triageSelection(project.id).flatMap { store.chatState($0) } == .working
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Board").ui(20, .bold).foregroundStyle(theme.text)
                Text("Drag cards between lists. Click a card for its details.").ui(12).foregroundStyle(theme.secondary)
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.small)
                Text("Triage is at work").ui(12).foregroundStyle(theme.secondary)
            }
            BoardActionButton(title: "Weekly Report", theme: theme) { openWindow(id: "week") }
                .help("A draft of the project's week on one page")
            BoardActionButton(title: "Bring up to date", theme: theme, disabled: busy) { store.refreshBoard(project.id) }
                .help("Triage compares the list with your conversation, the tasks and the project's files. Costs one message.")
            BoardActionButton(title: boardChatOpen ? "Board coordinator" : "Ask the coordinator", theme: theme,
                              icon: "bubble.left.and.bubble.right", chat: true, active: boardChatOpen) {
                boardChatOpen.toggle()
            }
            .help(boardChatOpen ? "Hide the board coordinator" : "Ask the board coordinator to arrange the board")
        }
    }

    /// A board file that could not be read, or a change that could not be saved, is said on the
    /// board itself and stays until it no longer applies.
    private func problemBanner(_ p: BoardStore.Problem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill").ui(12).foregroundStyle(theme.dark ? Color(hex: 0xFF9E5E) : .orange)
                Text(p.unreadable != nil && p.unsaved ? "Something is wrong with the board file"
                     : p.unreadable != nil ? "The board file could not be read" : "The board could not be saved")
                    .ui(13, .semibold).foregroundStyle(theme.text)
            }
            if let u = p.unreadable {
                let where_ = u.path.replacingOccurrences(of: Paths.home, with: "~")
                Text(u.moved ? "It was kept aside as \(where_). The board started empty."
                     : "It could not be read or moved aside. It is still at \(where_).")
                    .ui(12).foregroundStyle(theme.secondary).textSelection(.enabled)
            }
            if p.unsaved {
                Text("Your latest changes could not be saved. They stay on screen until Backroom quits; check that the disk has room and the folder can be written.")
                    .ui(12).foregroundStyle(theme.secondary)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.dark ? Color(hex: 0xFF9E5E).opacity(0.14) : Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.dark ? Color(hex: 0xFF9E5E).opacity(0.34) : Color.orange.opacity(0.5)))
        .accessibilityElement(children: .combine)
    }

    // MARK: Columns

    private func columns(_ rows: [BoardRow], width: CGFloat, gap: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(BoardRow.Column.allCases, id: \.self) { column in
                        let count = rows.filter { $0.column == column }.count
                        let cards = list(column, rows)
                        let move = drag.flatMap { BoardMove.of($0.row, to: column) }
                        KanbanColumn(title: column.rawValue, count: count, theme: theme,
                                     needs: column == .needsYou,
                                     hint: dropTarget == column ? move?.hint : nil) {
                            ForEach(cards) { card($0, proxy: proxy) }
                            if cards.isEmpty {
                                Text(move == nil ? "Nothing here" : "Drop here").ui(12).foregroundStyle(theme.secondary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 20)
                            }
                        } footer: {
                            footer(column, count)
                        }
                        // While a card is held, the columns that do not take it step back.
                        .opacity(drag == nil || move != nil || drag?.row.column == column ? 1 : 0.45)
                        .frame(width: width)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ColumnFramesKey.self,
                                                   value: [column: g.frame(in: .named(BoardSpace.board))])
                        })
                        .id(column)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.bottom, 8)
            }
            .background(GeometryReader { g in
                Color.clear.preference(key: ViewportFrameKey.self, value: g.frame(in: .named(BoardSpace.board)))
            })
            .onPreferenceChange(ColumnFramesKey.self) { [lift] frames in MainActor.assumeIsolated { lift.columns = frames } }
            .onPreferenceChange(ViewportFrameKey.self) { [lift] frame in MainActor.assumeIsolated { lift.viewport = frame } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A column's rows in the order it shows them.
    private func list(_ column: BoardRow.Column, _ rows: [BoardRow]) -> [BoardRow] {
        let list = rows.filter { $0.column == column }
        switch column {
        // The one that starts first on top.
        case .next: return Array(list.reversed())
        case .done:
            let sorted = list.sorted { $0.date > $1.date }
            return showAll ? sorted : Array(sorted.prefix(10))
        default: return list
        }
    }

    @ViewBuilder private func footer(_ column: BoardRow.Column, _ count: Int) -> some View {
        if column == .later { addField }
        if column == .done, !showAll, count > 10 {
            Button("Show all (\(count))") { showAll = true }.buttonStyle(.link).padding(.top, 4)
        }
    }

    private var addField: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus").ui(10).foregroundStyle(theme.secondary).frame(width: 7)
            TextField("", text: $adding, prompt: Text("Add for later").foregroundStyle(theme.placeholder))
                .textFieldStyle(.plain).ui(12)
                .focused($addingFocused)
                .onSubmit { store.addToBoard(adding, in: project.id); adding = "" }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(addingFocused ? (theme.dark ? Color(hex: 0x1A2030) : Color.white)
                                               : (theme.dark ? Color(hex: 0x131722) : Color.black.opacity(0.03))))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(addingFocused ? theme.accent : (theme.dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.08))))
    }

    private func card(_ row: BoardRow, proxy: ScrollViewProxy) -> some View {
        let source = drag?.id == row.id
        return BoardCard(row: row, theme: theme, openDetail: { dating = nil; detail = row.id })
            .accessibilityActions {
                moves(row)
                if row.column != .done { Button("Set dates") { detail = nil; dating = row.id } }
            }
            .popover(isPresented: Binding(get: { dating == row.id }, set: { if !$0 { dating = nil } }), arrowEdge: .bottom) { dateEditor(row) }
            .popover(isPresented: Binding(get: { detail == row.id }, set: { if !$0 { detail = nil } }), arrowEdge: .bottom) {
                BoardCardDetailPopover(detail: BoardCardDetail(row), theme: theme,
                                       saveNote: { text in saveNote(text, on: row) },
                                       close: { detail = nil },
                                       setDates: { detail = nil; DispatchQueue.main.async { dating = row.id } },
                                       openTask: { detail = nil; open(row) },
                                       setDone: { done in if let item = row.item { store.setDone(item, done, in: project.id); detail = nil } },
                                       remove: { if let item = row.item { store.removeFromBoard(item, in: project.id); detail = nil } })
            }
            .contextMenu { menu(row) }
            .background(GeometryReader { g in
                Color.clear.preference(key: CardFramesKey.self, value: [row.id: g.frame(in: .named(BoardSpace.board))])
            })
            .opacity(source ? 0.4 : 1)
            .onHover { inside in
                if drag == nil { (inside ? NSCursor.openHand : NSCursor.arrow).set() }
            }
            // Wins the pointer over the card's click and the scroll views around it.
            .highPriorityGesture(dragGesture(for: row, proxy: proxy))
    }

    private func saveNote(_ text: String, on row: BoardRow) {
        store.setNote(text, on: row, in: project.id)
    }

    // MARK: Dragging cards

    private func dragGesture(for row: BoardRow, proxy: ScrollViewProxy) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(BoardSpace.board))
            .updating($held) { _, held, _ in held = true }
            .onChanged { value in
                if drag == nil {
                    let frame = lift.cards[row.id] ?? CGRect(origin: value.startLocation, size: CGSize(width: 200, height: 40))
                    detail = nil
                    dating = nil
                    lift.grab = CGPoint(x: value.startLocation.x - frame.minX, y: value.startLocation.y - frame.minY)
                    lift.pointer = value.location
                    drag = CardDrag(row: row, size: frame.size)
                    NSCursor.closedHand.set()
                }
                guard drag?.id == row.id else { return }
                lift.pointer = value.location
                refreshTarget()
                refreshEdge(proxy: proxy)
            }
            .onEnded { value in
                guard drag?.id == row.id else { return }
                lift.pointer = value.location
                refreshTarget()
                let target = dropTarget
                cancelDrag()
                if let target { drop(row, on: target) }
            }
    }

    private func drop(_ row: BoardRow, on column: BoardRow.Column) {
        let move = store.moveOnBoard(row, to: column, in: project.id)
        guard let id = row.task?.id else { return }
        switch move {
        case .close: Task { if await store.finishFromBoard(id) { discarding = store.task(id) } }
        case .tellMore: telling = store.task(id)
        default: break
        }
    }

    /// The column the held card would go to right now, if it takes it.
    private func refreshTarget() {
        let target = drag.flatMap { BoardDrop.target(at: lift.pointer, frames: lift.columns, visible: lift.viewport, row: $0.row) }
        if target != dropTarget { dropTarget = target }
    }

    /// While a card is held at a side of the board, scrolls a column at a time toward it.
    private func refreshEdge(proxy: ScrollViewProxy) {
        guard lift.viewport.width > 0 else { return }
        let dir = BoardDrop.edge(x: lift.pointer.x - lift.viewport.minX, width: lift.viewport.width)
        guard dir != lift.edge else { return }
        lift.edge = dir
        edgeTask?.cancel()
        edgeTask = nil
        guard dir != 0 else { return }
        edgeTask = Task { @MainActor in
            while !Task.isCancelled, lift.edge == dir, drag != nil {
                stepScroll(dir, proxy: proxy)
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { return }
                refreshTarget()
            }
        }
    }

    private func stepScroll(_ dir: Int, proxy: ScrollViewProxy) {
        let all = BoardRow.Column.allCases, view = lift.viewport
        let target = dir > 0 ? all.first { (lift.columns[$0]?.maxX ?? 0) > view.maxX + 1 }
            : all.last { (lift.columns[$0]?.minX ?? .infinity) < view.minX - 1 }
        guard let target else { return }
        withAnimation(Motion.quick) { proxy.scrollTo(target, anchor: dir > 0 ? .trailing : .leading) }
    }

    private func cancelDrag() {
        edgeTask?.cancel()
        edgeTask = nil
        lift.edge = 0
        guard drag != nil else { return }
        drag = nil
        dropTarget = nil
        NSCursor.arrow.set()
    }

    private func open(_ row: BoardRow) {
        if let t = row.task { store.selection = .task(project: project.id, id: t.id) }
    }

    /// The same moves as dragging, for the menu and VoiceOver.
    @ViewBuilder private func moves(_ row: BoardRow) -> some View {
        ForEach(BoardRow.Column.allCases, id: \.self) { column in
            if let move = BoardMove.of(row, to: column) {
                Button("Move to \(column.rawValue) (\(move.hint))") { drop(row, on: column) }
            }
        }
    }

    @ViewBuilder private func menu(_ row: BoardRow) -> some View {
        if row.task != nil { Button("Open") { open(row) } }
        moves(row)
        Divider()
        if row.column != .done { Button("Set dates…") { detail = nil; dating = row.id } }
        if row.item?.due != nil { Button("Remove dates") { store.setDates(row, start: nil, due: nil, in: project.id) } }
        if let item = row.item, row.task == nil {
            Divider()
            Button("Remove", role: .destructive) { store.removeFromBoard(item, in: project.id) }
        }
    }

    private func dateEditor(_ row: BoardRow) -> some View {
        DateEditor(row: row) { start, due in
            store.setDates(row, start: start, due: due, in: project.id)
            dating = nil
        }
    }
}

/// A board header button: plain, bordered and white like the mock; the chat one is accented.
private struct BoardActionButton: View {
    let title: String
    let theme: AppTheme
    var icon: String? = nil
    var chat = false
    var active = false
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).ui(12).accessibilityHidden(true) }
                Text(title).ui(12, chat ? .semibold : .regular).lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(stroke, lineWidth: 1))
            .opacity(disabled ? 0.5 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { hover = $0 && !disabled }
    }

    private var fill: Color {
        if chat {
            if active { return theme.accent }
            return hover ? theme.accent.opacity(theme.dark ? 0.22 : 0.26) : theme.accent.opacity(theme.dark ? 0.13 : 0.16)
        }
        return theme.dark ? Color(hex: 0x1A2030) : (hover ? Color(hex: 0xFAFAF9) : Color.white)
    }

    private var stroke: Color {
        if chat { return active || hover ? theme.accent : theme.accent.opacity(theme.dark ? 0.42 : 0.5) }
        if theme.dark { return hover ? theme.accent.opacity(0.42) : Color(hex: 0x303A50) }
        return hover ? Color(hex: 0xCFCFCB) : Color(hex: 0xE5E5E2)
    }

    private var foreground: Color {
        if chat {
            if active { return theme.dark ? Color(hex: 0x071021) : Color.white }
            return theme.dark ? theme.accent : Color(hex: 0x8A4A08)
        }
        return theme.dark && hover ? theme.accent : theme.text
    }
}

/// One column of the board: its name, how many cards it has, and the cards. The whole column takes
/// a drop; `hint` says what the drop would do.
private struct KanbanColumn<Content: View, Footer: View>: View {
    let title: String
    let count: Int
    let theme: AppTheme
    var needs = false
    let hint: String?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title).ui(13, .semibold).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 0)
                Text(hint ?? "\(count)").ui(11, .medium).lineLimit(1)
                    .foregroundStyle(hint == nil ? theme.secondary : theme.accent)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(countFill))
            }
            .padding(.horizontal, 4)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(1)
            }
            .frame(maxHeight: .infinity)
            footer
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(fill))
        .overlay(shape.strokeBorder(border))
    }

    // Outside `body`: with these inside it, Swift 6.2 gives up on type-checking the expression.
    private var countFill: Color {
        if hint != nil { return theme.accent.opacity(0.14) }
        if theme.dark, needs { return Color(hex: 0xFF9E5E).opacity(0.14) }
        return theme.dark ? Color(hex: 0x1A2030) : Color.black.opacity(0.05)
    }

    private var fill: Color {
        if hint != nil { return theme.accent.opacity(theme.dark ? 0.13 : 0.06) }
        if theme.dark, needs { return Color(hex: 0xFF9E5E).opacity(0.14) }
        return theme.dark ? Color(hex: 0x10141E) : Color.black.opacity(0.025)
    }

    private var border: Color {
        if hint != nil { return theme.accent }
        if theme.dark, needs { return Color(hex: 0xFF9E5E).opacity(0.34) }
        return theme.dark ? Color(hex: 0x1C2231) : Color.black.opacity(0.07)
    }
}

/// A card shows what it is and nothing else, unless there is something to know: a due date, a note,
/// or a state its column does not say. A click (or Return, Space, VoiceOver) opens the details.
private struct BoardCard: View {
    let row: BoardRow
    let theme: AppTheme
    let openDetail: () -> Void
    @State private var hover = false
    @FocusState private var focused: Bool

    private var done: Bool { row.column == .done }

    /// What the column's name leaves out.
    private var status: (text: String, color: Color)? {
        guard let state = row.state else { return row.column == .next ? ("With Triage", theme.secondary) : nil }
        switch state {
        case .waiting, .working, .needsYou, .done, .merged: break
        default: return (state.label, state == .discarded ? theme.secondary : TaskDot.color(state, theme: theme))
        }
        if state == .working, let plan = row.task?.plan, plan.parts.count > 1 {
            return ("Part \(min(plan.current + 1, plan.parts.count)) of \(plan.parts.count)", theme.secondary)
        }
        return nil
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.title).ui(13, .medium).foregroundStyle(done ? theme.secondary : theme.text)
                    .lineLimit(3).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let n = row.number {
                    Text("#\(n)").ui(11).monospacedDigit().foregroundStyle(theme.secondary.opacity(0.8)).fixedSize()
                }
            }
            if status != nil || (row.item?.due != nil && !done) || !row.note.isEmpty { extras }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(theme.dark ? (done ? Color(hex: 0x10141E) : Color(hex: 0x131722)) : Color.white))
        .overlay(shape.strokeBorder(border))
        .contentShape(shape)
        .onTapGesture(perform: openDetail)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.return) { openDetail(); return .handled }
        .onKeyPress(.space) { openDetail(); return .handled }
        .onHover { hover = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openDetail() }
    }

    private var border: Color {
        if focused || hover { return theme.accent.opacity(focused ? 1 : (theme.dark ? 0.45 : 0.6)) }
        return theme.dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.10)
    }

    private var extras: some View {
        HStack(spacing: 8) {
            if let status { Text(status.text).foregroundStyle(status.color) }
            if let due = row.item?.due, !done {
                Label(DayText.chip(row.item?.start, due), systemImage: "calendar")
                    .labelStyle(TightLabel())
                    .foregroundStyle(row.isLate ? (theme.dark ? Color(hex: 0xFF7E74) : Color.red) : theme.secondary)
            }
            if !row.note.isEmpty {
                Image(systemName: "text.alignleft").foregroundStyle(theme.secondary).help(TooltipText.short(row.note))
            }
        }
        .ui(11).lineLimit(1)
    }

    private var spoken: String {
        var parts = [String]()
        if let n = row.number { parts.append("#\(n)") }
        parts.append(row.title)
        if let role = row.task?.role { parts.append(role.label) }
        parts.append(row.state?.label ?? row.column.rawValue)
        if let due = row.item?.due { parts.append(DayText.due(row.item?.start, due) + (row.isLate ? ", late" : "")) }
        if !row.note.isEmpty { parts.append("Note: \(TooltipText.short(row.note))") } else if !row.detail.isEmpty { parts.append(row.detail) }
        return parts.joined(separator: ", ")
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

/// Where everything is while a card is held. Only the lifted card watches the pointer.
@MainActor private final class BoardLift: ObservableObject {
    @Published var pointer: CGPoint = .zero
    /// Where on the card it was picked up.
    var grab: CGPoint = .zero
    var edge = 0
    var cards: [UUID: CGRect] = [:]
    var columns: [BoardRow.Column: CGRect] = [:]
    var viewport: CGRect = .zero
}

/// The held card under the pointer.
private struct LiftedCard<Card: View>: View {
    @ObservedObject var lift: BoardLift
    @ViewBuilder let card: Card

    var body: some View {
        card
            .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
            .offset(x: lift.pointer.x - lift.grab.x, y: lift.pointer.y - lift.grab.y)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A finished task was dragged back to Working: the agent has to know what to do.
private struct TellTaskSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let task: WorkTask
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What should “\(task.title)” do next?").ui(16, .semibold).fixedSize(horizontal: false, vertical: true)
            TextField("For example: also cover the empty list", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).ui(13).lineLimit(2...6)
                .focused($typing)
                .onSubmit(send)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send", action: send).keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 420)
        .onAppear { typing = true }
    }

    private func send() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.tellTask(task.id, text)
        dismiss()
    }
}

/// What clicking a card does: every card — a task in any column, or a thing on the list in Later
/// or Done — opens its detail popover on the board. The task page is a button inside it, not a
/// card click.
enum BoardCardRoute: Equatable {
    case detail

    static func primary(for row: BoardRow) -> BoardCardRoute {
        .detail
    }
}

/// What a card's detail popover shows, worked out from the row so the headless self-test can
/// check both kinds of card without a window.
struct BoardCardDetail: Equatable {
    enum Action: Equatable {
        case openTask, moveToDone, moveToLater, remove
    }

    let isTask: Bool
    let title: String
    /// "#12", when the card has a number.
    let badge: String?
    let role: WorkTask.Role?
    /// The task's state word, coloured like its dot; nil for a thing on the list.
    let state: TaskState?
    /// A thing on the list is Done; false for Later and for every task.
    let done: Bool
    /// "Due Dec 31" or the start–due range, the same wording as the card, when a due date is set.
    let dates: String?
    let late: Bool
    /// A task's latest progress or detail line (question, Pro hold, current part title, summary).
    let progress: String?
    /// "Part 2 of 3" when the task has a plan of several parts.
    let part: String?
    let partNumber: Int?
    let partCount: Int?
    /// The task's summary when it adds something the progress line does not already say.
    let summary: String?
    /// The card's current note, as the popover's field starts.
    let note: String
    let canSetDates: Bool
    let actions: [Action]

    init(_ row: BoardRow) {
        let task = row.task
        isTask = task != nil
        title = row.title
        badge = row.number.map { "#\($0)" }
        role = task?.role
        state = row.state
        done = task == nil && row.column == .done
        if let due = row.item?.due {
            dates = DayText.due(row.item?.start, due)
            late = row.isLate
        } else {
            dates = nil
            late = false
        }
        if let task {
            let line = row.detail
            progress = line.isEmpty ? nil : line
            if let plan = task.plan, plan.parts.count > 1 {
                let index = min(max(plan.current, 0), plan.parts.count - 1)
                partNumber = index + 1
                partCount = plan.parts.count
                part = "Part \(index + 1) of \(plan.parts.count)"
            } else {
                part = nil
                partNumber = nil
                partCount = nil
            }
            let s = task.summary
            summary = !s.isEmpty && s != line ? s : nil
        } else {
            progress = nil
            part = nil
            partNumber = nil
            partCount = nil
            summary = nil
        }
        note = row.note
        canSetDates = row.column != .done
        if task != nil {
            actions = [.openTask]
        } else if done {
            actions = [.moveToLater, .remove]
        } else {
            actions = [.moveToDone, .remove]
        }
    }
}

/// The popover every card opens on the board: its title, badge, role, state and dates, a task's
/// progress, part indicator and summary, an editable note with Save, and its actions — open the
/// task page, set dates, move between Later and Done, or remove.
private struct BoardCardDetailPopover: View {
    let detail: BoardCardDetail
    let theme: AppTheme
    let saveNote: (String) -> Void
    let close: () -> Void
    let setDates: () -> Void
    let openTask: () -> Void
    let setDone: (Bool) -> Void
    let remove: () -> Void
    @State private var note = ""
    /// The note as it is on the card, so closing saves only what the owner changed.
    @State private var kept = ""

    /// However the popover closes, what was typed stays.
    private func keepNote() {
        guard note != kept else { return }
        kept = note
        saveNote(note)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if detail.progress != nil || detail.part != nil || detail.summary != nil { details }
            noteSection
            Divider()
            actions
        }
        .padding(14).frame(width: 380)
        .onAppear { note = detail.note; kept = detail.note }
        .onDisappear(perform: keepNote)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(detail.title).ui(14, .semibold).foregroundStyle(theme.text)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let badge = detail.badge {
                    Text(badge).ui(10, .semibold)
                        .foregroundStyle(theme.dark ? Color(hex: 0x8B95AA) : Color(hex: 0x8A8A90))
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4)
                            .fill(theme.dark ? Color(hex: 0x0E121B) : Color.black.opacity(0.045)))
                        .help("Card \(badge)")
                }
            }
            MetaFlow(spacing: 6) {
                if let role = detail.role { RoleTag(role: role) }
                if let state = detail.state {
                    Text(state.label).ui(11).lineLimit(1).fixedSize()
                        .foregroundStyle(state == .waiting || state == .discarded ? theme.secondary : TaskDot.color(state, theme: theme))
                } else {
                    Text(detail.done ? "Done" : "Later").ui(11).lineLimit(1).fixedSize()
                        .foregroundStyle(detail.done ? TaskDot.color(.done, theme: theme) : theme.secondary)
                }
                if let dates = detail.dates {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar").ui(11)
                        Text(dates).ui(11).lineLimit(1)
                    }
                    .foregroundStyle(detail.late ? (theme.dark ? Color(hex: 0xFF7E74) : Color.red) : theme.secondary)
                }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let progress = detail.progress {
                Text(progress).ui(12).foregroundStyle(theme.text)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let part = detail.part, let n = detail.partNumber, let count = detail.partCount {
                VStack(alignment: .leading, spacing: 4) {
                    Text(part).ui(11, .medium).foregroundStyle(theme.secondary)
                    ProgressView(value: Double(n), total: Double(max(count, 1)))
                        .progressViewStyle(.linear)
                        .tint(theme.accent)
                        .controlSize(.small)
                        .accessibilityLabel("Plan progress")
                        .accessibilityValue(part)
                }
            }
            if let summary = detail.summary {
                Text(summary).ui(11.5).foregroundStyle(theme.secondary)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Note").ui(11, .medium).foregroundStyle(theme.secondary)
            // An editor, not a field: Return starts a new line, and a long note scrolls.
            TextEditor(text: $note).ui(12.5).foregroundStyle(theme.text).scrollContentBackground(.hidden)
                .padding(.horizontal, 4).padding(.vertical, 7).frame(height: 180)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.dark ? Color(hex: 0x0E121B) : Color.black.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.09)))
                .onExitCommand(perform: close)
                .accessibilityLabel("Note for \(detail.title)")
            HStack(spacing: 8) {
                Button("Save") { keepNote(); close() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Save and close (⌘Return)")
                Spacer(minLength: 0)
                Text("Saved when you close this").ui(10.5).foregroundStyle(theme.secondary)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if detail.isTask {
                Button("Open task page") { keepNote(); openTask() }
                    .buttonStyle(.borderedProminent)
                    .help("Open the task's conversation and details")
                Spacer(minLength: 0)
                if detail.canSetDates { setDatesButton }
            } else {
                if detail.done {
                    Button("Move to Later") { keepNote(); setDone(false) }
                } else {
                    Button("Move to Done") { keepNote(); setDone(true) }
                }
                if detail.canSetDates { setDatesButton }
                Spacer(minLength: 0)
                Button("Remove", role: .destructive) { kept = note; remove() }
            }
        }
    }

    private var setDatesButton: some View {
        Button("Set dates…") { keepNote(); setDates() }
            .help("Choose the start and due dates for this card")
    }
}

/// A meta row that wraps.
private struct MetaFlow: Layout {
    var spacing: CGFloat = 6
    private struct Row { var indices: [Int]; var sizes: [CGSize]; var height: CGFloat }

    private func rows(_ subviews: Subviews, width: CGFloat) -> ([Row], CGSize) {
        var rows: [Row] = []
        var current = Row(indices: [], sizes: [], height: 0)
        var x: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            let w = min(s.width, width)
            if !current.indices.isEmpty, x + w > width + 0.5 {
                rows.append(current)
                current = Row(indices: [], sizes: [], height: 0)
                x = 0
            }
            if !current.indices.isEmpty { x += spacing }
            current.indices.append(i)
            current.sizes.append(CGSize(width: w, height: s.height))
            current.height = max(current.height, s.height)
            x += w
        }
        if !current.indices.isEmpty { rows.append(current) }
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing
        let maxRow = rows.map { r in r.sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, r.sizes.count - 1)) * spacing }.max() ?? 0
        return (rows, CGSize(width: maxRow, height: height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let (_, size) = rows(subviews, width: width)
        return CGSize(width: width.isFinite ? width : size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (rows, _) = rows(subviews, width: bounds.width)
        var y = bounds.minY
        for row in rows {
            var xs: [CGFloat] = []
            var x = bounds.minX
            for s in row.sizes { xs.append(x); x += s.width + spacing }
            for (k, idx) in row.indices.enumerated() {
                let s = row.sizes[k]
                subviews[idx].place(at: CGPoint(x: xs[k], y: y + (row.height - s.height) / 2),
                                    anchor: .topLeading, proposal: ProposedViewSize(width: s.width, height: s.height))
            }
            y += row.height + spacing
        }
    }
}

private struct ColumnFramesKey: PreferenceKey {
    static let defaultValue: [BoardRow.Column: CGRect] = [:]
    static func reduce(value: inout [BoardRow.Column: CGRect], nextValue: () -> [BoardRow.Column: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct CardFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct ViewportFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private enum BoardSpace { static let board = "boardBoard" }

/// The board's column-width policy: five equal columns when there is room, and a readable minimum
/// width with sideways scrolling when the viewport (after the chat pane) is narrow.
enum BoardLayout {
    static let sidePadding: CGFloat = 16
    static let gap: CGFloat = 12
    static let columns = 5
    /// The narrowest a column gets before the board scrolls sideways: comfortable enough for a
    /// card's title and pill, so five columns still fit a wide window but scroll instead of
    /// squeezing into unreadable strips below it.
    static let minColumn: CGFloat = 160
    struct Metrics: Equatable {
        var columnWidth: CGFloat
        var scrolling: Bool
    }

    static func metrics(width: CGFloat, zoom: CGFloat) -> Metrics {
        let viewport = max(0, width - sidePadding * 2)
        let fit = (viewport - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let column = max(minColumn * zoom, fit)
        let needed = column * CGFloat(columns) + gap * CGFloat(columns - 1)
        return Metrics(columnWidth: column, scrolling: needed > viewport + 0.5)
    }

}

/// The Board coordinator pane beside the board: default and remembered width, its drag limits,
/// and where it docks below the board instead.
enum BoardChatPane {
    static let defaultWidth: CGFloat = 320
    static let minWidth: CGFloat = 260
    /// Hit target of the resize handle on the pane's left edge; its visible line is 1pt.
    static let handleWidth: CGFloat = 8
    /// Below this width the chat docks under the board instead of beside it.
    static let dockBelowWidth: CGFloat = 850

    /// Keeps the pane between `minWidth` and half the available width, so the board always has
    /// room beside it.
    static func clamp(_ width: CGFloat, available: CGFloat) -> CGFloat {
        min(max(width, minWidth), max(minWidth, available / 2))
    }

    /// Width after dragging the handle by `dx` points (positive = wider, pointer moved left).
    static func resized(from start: CGFloat, dx: CGFloat, available: CGFloat) -> CGFloat {
        clamp(start + dx, available: available)
    }
}

/// A card being dragged, and how big it is.
private struct CardDrag: Equatable {
    let row: BoardRow
    let size: CGSize
    var id: UUID { row.id }
}

/// The drag handle on the left edge of the docked board chat: its visible line is one point wide,
/// the grab area a few points wider. Dragging left widens the pane.
private struct BoardChatResizeHandle: View {
    let theme: AppTheme
    let width: CGFloat
    let available: CGFloat
    let onChange: (CGFloat) -> Void
    @State private var startWidth: CGFloat?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            Rectangle().fill(lineColor).frame(width: 1)
        }
        .frame(width: BoardChatPane.handleWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let start = startWidth ?? width
                    if startWidth == nil {
                        startWidth = start
                        NSCursor.resizeLeftRight.set()
                    }
                    let dx = value.startLocation.x - value.location.x
                    let next = BoardChatPane.resized(from: start, dx: dx, available: available).rounded()
                    if next != width { onChange(next) }
                }
                .onEnded { _ in
                    startWidth = nil
                    if hovering { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                }
        )
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if hovering { NSCursor.pop(); hovering = false }
        }
        .help("Drag to resize the board chat")
        .accessibilityLabel("Resize board chat")
        .accessibilityValue("\(Int(width)) points wide")
        .accessibilityAdjustableAction { direction in
            let step: CGFloat = direction == .increment ? 20 : -20
            onChange(BoardChatPane.resized(from: width, dx: step, available: available).rounded())
        }
    }

    private var lineColor: Color {
        if hovering || startWidth != nil { return theme.accent.opacity(0.7) }
        return theme.dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.08)
    }
}

/// Where a dragged card may land and how the board scrolls while it is dragged.
enum BoardDrop {
    /// `visible`: the part of the board on screen. A column scrolled out of it, under the chat, takes nothing.
    static func column(at point: CGPoint, frames: [BoardRow.Column: CGRect], visible: CGRect) -> BoardRow.Column? {
        guard visible.contains(point) else { return nil }
        return BoardRow.Column.allCases.first { frames[$0]?.contains(point) ?? false }
    }

    /// The column under the pointer, if it takes the card.
    static func target(at point: CGPoint, frames: [BoardRow.Column: CGRect], visible: CGRect, row: BoardRow) -> BoardRow.Column? {
        column(at: point, frames: frames, visible: visible).flatMap { BoardMove.of(row, to: $0) == nil ? nil : $0 }
    }

    /// -1 at the leading edge, +1 at the trailing edge, 0 elsewhere.
    static func edge(x: CGFloat, width: CGFloat, threshold: CGFloat = 44) -> Int {
        guard width > threshold * 2 else { return 0 }
        if x >= width - threshold { return 1 }
        if x <= threshold { return -1 }
        return 0
    }

}

enum DayText {
    static func short(_ day: String) -> String {
        Day.date(day).map { $0.formatted(.dateTime.month().day()) } ?? day
    }
    static func range(_ start: String?, _ due: String) -> String {
        guard let start, start != due else { return short(due) }
        return short(start) + " – " + short(due)
    }
    /// As in a row of the board, next to the day something last happened.
    static func due(_ start: String?, _ due: String) -> String {
        start == nil || start == due ? "Due " + short(due) : range(start, due)
    }
    /// The short form on a compact card: "Dec 30", or "Dec 28–30" inside one month.
    static func chip(_ start: String?, _ due: String) -> String {
        guard let start, start != due else { return short(due) }
        if start.prefix(7) == due.prefix(7), let d = Day.date(due) {
            return short(start) + "–" + "\(Calendar.current.component(.day, from: d))"
        }
        return short(start) + "–" + short(due)
    }
}

/// When something starts and has to be done.
private struct DateEditor: View {
    let row: BoardRow
    let save: (String?, String?) -> Void
    @State private var due = Date()
    @State private var start = Date()
    @State private var hasStart = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.title).ui(13, .semibold).lineLimit(1)
            if let said = row.item?.said { Text("You said: “\(said)”").ui(12).foregroundStyle(.secondary).lineLimit(3) }
            DatePicker("Done by", selection: $due, displayedComponents: .date)
            HStack(spacing: 6) {
                quick("Today", days: 0)
                quick("Tomorrow", days: 1)
                quick("+1 week", days: 7)
            }
            Toggle("Starts on a day of its own", isOn: $hasStart)
            if hasStart { DatePicker("Starts", selection: $start, in: ...due, displayedComponents: .date) }
            HStack(spacing: 8) {
                Button("Save") { save(hasStart ? Day.text(min(start, due)) : nil, Day.text(due)) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                if row.item?.due != nil { Button("Remove dates") { save(nil, nil) } }
                Text("Return saves · Esc cancels").ui(10.5).foregroundStyle(.secondary)
            }
        }
        .ui(13)
        .padding(16).frame(width: 300)
        .onAppear {
            due = row.item?.due.flatMap(Day.date) ?? Date()
            hasStart = row.item?.start != nil
            start = row.item?.start.flatMap(Day.date) ?? min(Date(), due)
        }
    }

    /// A quick due-date button; it lights up when the due date matches.
    private func quick(_ label: String, days: Int) -> some View {
        let target = Calendar.current.date(byAdding: .day, value: days, to: Date()).map { Day.text($0) }
        let on = target == Day.text(due)
        return Button(label) {
            due = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? due
            if hasStart && start > due { start = due }
        }
        .buttonStyle(.plain)
        .ui(11.5)
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(Capsule().fill(on ? theme.accent.opacity(0.16) : Color.clear))
        .overlay(Capsule().stroke(on ? theme.accent : theme.dark ? Color(hex: 0x303A50) : Color.black.opacity(0.2)))
        .foregroundStyle(on ? theme.accent : theme.text)
    }

    private var theme: AppTheme { .of(colorScheme) }
    @Environment(\.colorScheme) private var colorScheme
}

/// Bars and deadlines on a scale the owner picks.
private struct TimelineSection<Editor: View>: View {
    let rows: [BoardRow]
    let theme: AppTheme
    @Binding var collapsed: Bool
    @ViewBuilder let editor: (BoardRow) -> Editor
    @AppStorage("timelineSpan") private var span = TimeSpan.fit
    @State private var editing: UUID?

    private let names: CGFloat = 190

    // `collapsed` is owned by the board so the section keeps its state when the scrolling
    // wrapper changes with the window height.
    var body: some View {
        let dated = rows.filter { $0.item?.due != nil }.sorted { ($0.item?.due ?? "", $0.title) < ($1.item?.due ?? "", $1.title) }
        let range = span.range(dated.compactMap(\.item))
        let shown = dated.filter { r in (r.item?.due ?? "") >= range.first && (r.item?.start ?? r.item?.due ?? "") <= range.last }
        VStack(alignment: .leading, spacing: 8) {
            header(dated: dated.count, range: range)
            if !collapsed {
                VStack(alignment: .leading, spacing: 0) {
                    scale(range).frame(height: 18)
                        .padding(.leading, names)
                        .background(alignment: .topLeading) { todayLine(range).padding(.leading, names).frame(height: 18) }
                    if shown.isEmpty {
                        Text("No dates inside these days.").ui(12).foregroundStyle(theme.secondary)
                            .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(shown) { row in
                        bar(row, range)
                            .popover(isPresented: Binding(get: { editing == row.id }, set: { if !$0 { editing = nil } }), arrowEdge: .bottom) { editor(row) }
                    }
                }
                if shown.count < dated.count {
                    Text("\(dated.count - shown.count) outside these days").ui(12).foregroundStyle(theme.secondary)
                }
            }
        }
        // Another date saved elsewhere closes the editor by itself.
        .onChange(of: rows.map(\.item)) { editing = nil }
    }

    /// The collapsible title: a chevron, "Timeline", the count, and — when folded — the span it covers.
    private func header(dated: Int, range: Range) -> some View {
        HStack(spacing: 7) {
            Button { collapsed.toggle() } label: {
                Image(systemName: "chevron.down").ui(12).foregroundStyle(theme.secondary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Show timeline" : "Collapse timeline")
            .accessibilityLabel(collapsed ? "Show timeline" : "Collapse timeline")
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            Text("Timeline").ui(15, .semibold).foregroundStyle(theme.text)
            Text(collapsed ? "\(dated) dated · \(DayText.short(range.first)) – \(DayText.short(range.last))" : "\(dated) dated")
                .ui(12).foregroundStyle(theme.secondary)
            Spacer(minLength: 8)
            if !collapsed {
                HStack(spacing: 6) {
                    Text("Show").ui(12).foregroundStyle(theme.secondary)
                    Picker("Show", selection: $span) { ForEach(TimeSpan.allCases) { Text($0.label).tag($0) } }
                        .labelsHidden().fixedSize()
                }
            }
        }
    }

    private typealias Range = (first: String, last: String)

    private func place(_ day: String, _ r: Range, _ width: CGFloat) -> CGFloat {
        width * CGFloat(Day.between(r.first, day)) / CGFloat(max(1, Day.between(r.first, r.last) + 1))
    }

    private func scale(_ r: Range) -> some View {
        let days = Day.between(r.first, r.last) + 1
        let step = [1, 2, 3, 7, 14, 30, 60, 90, 180, 365].first { days / $0 <= 6 } ?? days
        return GeometryReader { g in
            ForEach(Array(stride(from: 0, to: days, by: step)), id: \.self) { n in
                let day = Day.adding(n, to: r.first), x = place(day, r, g.size.width)
                if x < g.size.width - 30 {
                    Text(DayText.short(day)).ui(10).foregroundStyle(theme.secondary).fixedSize().offset(x: x)
                }
            }
        }
    }

    private func todayLine(_ r: Range) -> some View {
        GeometryReader { g in
            let x = place(Day.today, r, g.size.width)
            if x >= 0, x <= g.size.width {
                Rectangle().fill(theme.accent.opacity(0.78)).frame(width: 1)
                    .offset(x: x)
                    .help("Today")
            }
        }
    }

    private func bar(_ row: BoardRow, _ r: Range) -> some View {
        let due = row.item?.due ?? "", from = row.item?.start ?? due
        let color: Color = row.column == .done ? (theme.dark ? Color(hex: 0x63C98F) : .green)
            : row.isLate ? (theme.dark ? Color(hex: 0xFF7E74) : .red)
            : row.column == .later || row.column == .next ? theme.secondary : theme.accent
        return HStack(spacing: 0) {
            Text(row.title).ui(12).foregroundStyle(theme.text).lineLimit(1)
                .frame(width: names - 12, alignment: .leading).padding(.trailing, 12)
            GeometryReader { g in
                let a = max(0, place(from, r, g.size.width)), b = min(g.size.width, place(Day.adding(1, to: due), r, g.size.width))
                RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.82))
                    .frame(width: max(6, b - a), height: 10)
                    .offset(x: min(a, g.size.width - 6), y: 8)
            }
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .onTapGesture { editing = row.id }
        .help(DayText.range(row.item?.start, due) + (TooltipText.quote(row.item?.said).map { "\n" + $0 } ?? ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.title), \(DayText.range(row.item?.start, due))")
        .accessibilityAddTraits(.isButton)
    }
}
