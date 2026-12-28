import SwiftUI
import UniformTypeIdentifiers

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
    @State private var dropColumn: BoardRow.Column?
    @State private var autoScrollEdge = 0
    @State private var columnFrames: [BoardRow.Column: CGRect] = [:]
    @State private var draggedID: UUID?
    /// The board's chat panel is open by default and remembered across launches.
    @AppStorage("boardChatOpen") private var boardChatOpen = true

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        GeometryReader { geo in
            let below = boardChatOpen && geo.size.width < 850
            let boardWidth = boardChatOpen && !below ? geo.size.width - chatSideWidth : geo.size.width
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
                            Divider()
                            chatSide
                        }
                    }
                }
            }
        }
        .background(ThemedBackground(theme: theme))
        .modifier(PageToolbar(project: project))
    }

    /// The chat panel docks beside the board on wide windows, below it on narrow ones.
    private let chatSideWidth: CGFloat = 320
    private let chatBottomHeight: CGFloat = 190

    @ViewBuilder private var chatSide: some View {
        if let session = store.boardChatSession(project.id) {
            BoardChatPanel(session: session, project: project) { boardChatOpen = false }
                .frame(width: chatSideWidth)
        }
    }

    @ViewBuilder private var chatBelow: some View {
        if let session = store.boardChatSession(project.id) {
            BoardChatPanel(session: session, project: project) { boardChatOpen = false }
                .frame(height: chatBottomHeight)
        }
    }

    /// The smallest width a column keeps before the board scrolls sideways instead of clipping.
    private var minColumn: CGFloat { 118 * CGFloat(zoom) }

    private func boardContent(_ rows: [BoardRow], size: CGSize) -> some View {
        let side: CGFloat = 16
        let gap: CGFloat = 8
        let viewport = size.width - side * 2
        let fit = (viewport - gap * 4) / 5
        let columnWidth = max(minColumn, fit)
        let scrolling = columnWidth * 5 + gap * 4 > viewport
        let dated = rows.filter { $0.item?.due != nil }.count
        let timelineCap = size.height * 0.35
        return VStack(alignment: .leading, spacing: 10) {
            header(scrolling: scrolling)
            if let problem = store.boardProblems[project.id], !problem.isEmpty {
                problemBanner(problem)
            }
            timeline(rows, dated: dated, cap: timelineCap)
            if rows.isEmpty { emptyBoard }
            columns(rows, width: columnWidth, gap: gap, viewportWidth: viewport)
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, side).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            .background(RoundedRectangle(cornerRadius: 12).fill(theme.dark ? Color.white.opacity(0.03) : Color.black.opacity(0.025)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07)))
    }

    private func header(scrolling: Bool) -> some View {
        let busy = store.triageSelection(project.id).flatMap { store.chatState($0) } == .working
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Board").ui(24, .semibold).foregroundStyle(theme.text)
                Text("Triage keeps this list from the work and from what you say.").ui(12).foregroundStyle(theme.secondary)
            }
            Spacer(minLength: 8)
            if scrolling {
                Label("Scroll sideways for all five columns", systemImage: "arrow.left.and.right")
                    .labelStyle(.titleAndIcon).ui(11).foregroundStyle(theme.secondary)
                    .help("The window is too narrow for five readable columns; the board scrolls sideways instead of clipping.")
            }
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
                Image(systemName: "exclamationmark.triangle.fill").ui(12).foregroundStyle(.orange)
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
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.5)))
        .accessibilityElement(children: .combine)
    }

    // MARK: Columns

    private func columns(_ rows: [BoardRow], width: CGFloat, gap: CGFloat, viewportWidth: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(BoardRow.Column.allCases, id: \.self) { column in
                        let count = rows.filter { $0.column == column }.count
                        KanbanColumn(title: column.rawValue, count: count, theme: theme,
                                     targeted: dropColumn == column) {
                            ForEach(list(column, rows)) { row in card(row) }
                        } footer: {
                            footer(column, count)
                        }
                        .frame(width: width)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ColumnFramesKey.self,
                                                   value: [column: g.frame(in: .named(BoardSpace.scroll))])
                        })
                        .id(column)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.bottom, 8)
            }
            .coordinateSpace(name: BoardSpace.scroll)
            .scrollIndicators(.visible)
            .onPreferenceChange(ColumnFramesKey.self) { columnFrames = $0 }
            .onDrop(of: [UTType.boardCard], delegate: BoardDropDelegate(
                viewportWidth: viewportWidth,
                frames: { columnFrames },
                setTarget: { dropColumn = $0 },
                edge: { dir in autoscroll(dir, proxy: proxy) },
                perform: { column in dropDragged(to: column) }))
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
        .background(RoundedRectangle(cornerRadius: 8).fill(addingFocused ? (theme.dark ? Color.white.opacity(0.10) : Color.white)
                                               : (theme.dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03))))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(addingFocused ? theme.accent : (theme.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))))
    }

    private func card(_ row: BoardRow) -> some View {
        BoardCard(row: row, theme: theme,
                  open: { open(row) },
                  openDetail: { dating = nil; detail = row.id },
                  toggle: { toggle(row) },
                  setDates: { detail = nil; dating = row.id },
                  saveNote: { saveNote($0, on: row) },
                  menu: { menu(row) })
            .popover(isPresented: Binding(get: { dating == row.id }, set: { if !$0 { dating = nil } }), arrowEdge: .bottom) { dateEditor(row) }
            .popover(isPresented: Binding(get: { detail == row.id }, set: { if !$0 { detail = nil } }), arrowEdge: .bottom) {
                BoardItemEditor(row: row, theme: theme,
                                saveNote: { text in saveNote(text, on: row); detail = nil },
                                setDone: { done in if let item = row.item { store.setDone(item, done, in: project.id); detail = nil } },
                                remove: { if let item = row.item { store.removeFromBoard(item, in: project.id); detail = nil } })
            }
            .contextMenu { menu(row) }
            .modifier(BoardDrag(item: row.task == nil ? row.item.map { BoardDragItem(id: $0.id) } : nil,
                                onBegin: { draggedID = row.item?.id }))
    }

    /// A thing on the list moves between Later and Done; a task opens.
    private func toggle(_ row: BoardRow) {
        guard row.task == nil else { return }
        store.moveOnBoard(row, to: row.column == .done ? .later : .done, in: project.id)
    }

    private func saveNote(_ text: String, on row: BoardRow) {
        store.setNote(text, on: row, in: project.id)
    }

    private func dropDragged(to column: BoardRow.Column) -> Bool {
        defer { draggedID = nil }
        guard let id = draggedID else { return false }
        return drop([BoardDragItem(id: id)], to: column)
    }

    /// While a card is held at the side of the board, brings the column it is dragged to into view.
    private func autoscroll(_ dir: Int, proxy: ScrollViewProxy) {
        guard dir != 0 else { autoScrollEdge = 0; return }
        guard autoScrollEdge != dir else { return }
        autoScrollEdge = dir
        let target: BoardRow.Column = dir > 0 ? .done : .later
        withAnimation(.easeInOut(duration: 0.22)) {
            proxy.scrollTo(target, anchor: dir > 0 ? .trailing : .leading)
        }
    }

    /// Takes a dropped card into Later or Done. Only things on the list move; a task's column
    /// follows its work.
    private func drop(_ items: [BoardDragItem], to column: BoardRow.Column) -> Bool {
        guard column == .later || column == .done, let id = items.first?.id,
              let row = store.boardRows(project.id).first(where: { $0.task == nil && $0.item?.id == id }),
              row.column != column else { return false }
        store.moveOnBoard(row, to: column, in: project.id)
        return true
    }

    private func open(_ row: BoardRow) {
        if let t = row.task { store.selection = .task(project: project.id, id: t.id) }
    }

    @ViewBuilder private func menu(_ row: BoardRow) -> some View {
        if row.task != nil { Button("Open") { open(row) } }
        if let item = row.item, row.task == nil {
            if item.doneAt == nil {
                Button("Have Triage do it now") { store.startItem(item, in: project.id) }
                Button("Move to Done") { store.moveOnBoard(row, to: .done, in: project.id) }
            } else {
                Button("Move to Later") { store.moveOnBoard(row, to: .later, in: project.id) }
            }
        }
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
                Text(title).ui(12, chat ? .semibold : .regular)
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
            return hover ? theme.accent.opacity(0.26) : theme.accent.opacity(0.16)
        }
        return hover ? (theme.dark ? Color.white.opacity(0.10) : Color(hex: 0xFAFAF9)) : (theme.dark ? Color.white.opacity(0.06) : Color.white)
    }

    private var stroke: Color {
        if chat { return active || hover ? theme.accent : theme.accent.opacity(0.5) }
        return hover ? (theme.dark ? Color.white.opacity(0.25) : Color(hex: 0xCFCFCB))
                     : (theme.dark ? Color.white.opacity(0.12) : Color(hex: 0xE5E5E2))
    }

    private var foreground: Color {
        if chat {
            if active { return theme.dark ? Color(hex: 0x221604) : Color.white }
            return theme.dark ? theme.accent : Color(hex: 0x8A4A08)
        }
        return theme.text
    }
}

/// One column of the board. Later and Done take cards dragged from the other.
private struct KanbanColumn<Content: View, Footer: View>: View {
    let title: String
    let count: Int
    let theme: AppTheme
    let targeted: Bool
    let content: Content
    let footer: Footer

    init(title: String, count: Int, theme: AppTheme, targeted: Bool,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.count = count
        self.theme = theme
        self.targeted = targeted
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).ui(13, .semibold).foregroundStyle(theme.text)
                if count > 0 { Text("\(count)").ui(11).foregroundStyle(theme.secondary) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            footer
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(theme.dark ? Color.white.opacity(0.035) : Color.black.opacity(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(targeted ? theme.accent : theme.dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07), lineWidth: targeted ? 2 : 1))
        .animation(.easeOut(duration: 0.12), value: targeted)
    }
}

/// A compact card: what it is, who works on it, where it stands, and its note or one line of
/// progress. The whole card is one button — a task opens, a Later item opens its details — and the
/// calendar, note affordance and drag handle are their own small buttons, so a click on them is not
/// taken for a card click and the drag still works.
private struct BoardCard<MenuContent: View>: View {
    let row: BoardRow
    let theme: AppTheme
    let open: () -> Void
    let openDetail: () -> Void
    let toggle: () -> Void
    let setDates: () -> Void
    let saveNote: (String) -> Void
    @ViewBuilder let menu: () -> MenuContent
    @State private var hover = false
    @State private var editingNote = false
    @State private var noteDraft = ""
    @FocusState private var focused: Bool
    @FocusState private var noteFocused: Bool

    private var draggable: Bool { row.task == nil && row.item != nil }
    private var done: Bool { row.column == .done }
    private var note: String { row.item?.note ?? "" }
    /// What fills the line under the meta: the owner's note, else a task's progress, else nothing.
    private var detailText: String {
        if !note.isEmpty { return note }
        return row.task != nil ? row.detail : ""
    }

    var body: some View {
        Group {
            if editingNote {
                cardBody
                    .background(RoundedRectangle(cornerRadius: 9).fill(theme.dark ? Color.white.opacity(0.06) : Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(theme.accent, lineWidth: 2))
                    .contentShape(RoundedRectangle(cornerRadius: 9))
            } else {
                cardBody
                    .background(RoundedRectangle(cornerRadius: 9).fill(theme.dark ? Color.white.opacity(0.06) : Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(borderColor, lineWidth: focused ? 2 : 1))
                    .shadow(color: hover ? Color.black.opacity(0.06) : .clear, radius: 2, y: 1)
                    .contentShape(RoundedRectangle(cornerRadius: 9))
                    .onTapGesture(perform: primary)
                    .focusable()
                    .focused($focused)
                    .focusEffectDisabled()
                    .onKeyPress(.return) { primary(); return .handled }
                    .onKeyPress(.space) { primary(); return .handled }
                    .modifier(BoardCardA11y(label: accessibilityText, activate: primary,
                                            row: row, toggle: toggle, setDates: setDates))
                    .modifier(BoardNoteAction(label: note.isEmpty ? "Write a note" : "Edit note", edit: startEditingNote))
            }
        }
        .onHover { hover = $0 }
        .help(helpText)
    }

    private var borderColor: Color {
        if focused { return theme.accent }
        if hover { return theme.accent.opacity(0.6) }
        return theme.dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09)
    }

    private func primary() {
        if row.task != nil { open() } else { openDetail() }
    }

    private func startEditingNote() {
        noteDraft = note
        editingNote = true
    }

    private func commitNote() {
        guard editingNote else { return }
        editingNote = false
        saveNote(noteDraft)
    }

    private func cancelNote() {
        editingNote = false
        noteDraft = ""
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            titleRow
            meta
            if editingNote {
                noteEditor
            } else if !detailText.isEmpty {
                Text(detailText).ui(11.5).foregroundStyle(theme.secondary).lineLimit(3).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(TooltipText.short(detailText))
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The dot on a task, a green check on a done item, a hollow ring on a Later item. The title
    /// takes the room that is left, so the number pill and the card's actions sit at the top right.
    private var titleRow: some View {
        HStack(alignment: .top, spacing: 6) {
            icon
            Text(row.title).ui(12.5, .medium).foregroundStyle(theme.text).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let n = row.number { numberBadge(n) }
            tools
        }
    }

    @ViewBuilder private var icon: some View {
        if let state = row.state {
            TaskDot(state: state, unread: true).padding(.top, 4)
        } else {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .ui(11)
                .foregroundStyle(done ? TaskDot.color(.done, theme: theme) : theme.dark ? Color.white.opacity(0.45) : Color(hex: 0xA8A8AD))
                .padding(.top, 4)
        }
    }

    /// The stable card number as a small pill, top right — as in the mock, kept out of the way.
    private func numberBadge(_ n: Int) -> some View {
        Text("#\(n)").ui(10, .semibold)
            .foregroundStyle(theme.dark ? Color.white.opacity(0.5) : Color(hex: 0x8A8A90))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(theme.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045)))
            .help("Card \(row.badge)")
    }

    /// The card's own actions — a note pencil, the ⋯ menu and the drag handle — are faint until the
    /// card is hovered, so the title row stays clean; the ⋯ stays just visible, like the mock.
    @ViewBuilder private var tools: some View {
        if !editingNote {
            HStack(spacing: 1) {
                noteButton
                Menu { menu() } label: {
                    Image(systemName: "ellipsis").ui(10).foregroundStyle(theme.secondary)
                        .frame(width: 16, height: 14)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .opacity(hover ? 1 : 0.55)
                .fixedSize()
                .help("Actions")
                .accessibilityLabel("Actions for \(row.title)")
                if draggable {
                    Image(systemName: "line.3.horizontal").ui(9)
                        .foregroundStyle(theme.secondary)
                        .opacity(hover ? 0.9 : 0)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    /// The meta row wraps onto another line when the column is too narrow for one.
    private var meta: some View {
        MetaFlow(spacing: 6) {
            if let role = row.task?.role { RoleTag(role: role) }
            if let state = row.state {
                Text(state.label).ui(11).lineLimit(1).fixedSize()
                    .foregroundStyle(state == .waiting || state == .discarded ? theme.secondary : TaskDot.color(state, theme: theme))
            } else {
                Text(done ? "Done" : "Later").ui(11).lineLimit(1).fixedSize()
                    .foregroundStyle(done ? TaskDot.color(.done, theme: theme) : theme.secondary)
            }
            dateChip
        }
    }

    /// The due date on every card that is not done: a pill with a calendar, red when late. A card
    /// without a date shows a subtle add-date chip on hover. Done cards have none.
    @ViewBuilder private var dateChip: some View {
        if let due = row.item?.due, !done {
            dueChip(due)
        } else if row.column != .done {
            addDateChip
        }
    }

    private func dueChip(_ due: String) -> some View {
        let late = row.isLate
        let fill = late ? Color.red.opacity(theme.dark ? 0.22 : 0.12) : (theme.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
        let stroke = late ? Color.red.opacity(0.4) : (theme.dark ? Color.white.opacity(0.12) : Color.black.opacity(0.12))
        let tip = (late ? "Late · " : "") + (TooltipText.quote(row.item?.said) ?? "Set by you") + " · Click to change"
        return Button(action: setDates) {
            HStack(spacing: 4) {
                Image(systemName: "calendar").ui(11)
                Text(DayText.due(row.item?.start, due)).ui(11).lineLimit(1)
            }
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(fill))
            .overlay(Capsule().stroke(stroke))
        }
        .buttonStyle(.plain)
        .foregroundStyle(late ? Color.red : theme.secondary)
        .fixedSize()
        .help(tip)
        .accessibilityLabel(DayText.due(row.item?.start, due) + (late ? ", late" : "") + ". Change dates for \(row.title)")
        .layoutValue(key: MetaTrailing.self, value: true)
    }

    private var addDateChip: some View {
        Button(action: setDates) {
            HStack(spacing: 4) {
                Image(systemName: "calendar").ui(11)
                Text("Add date").ui(11)
            }
            .padding(.horizontal, 7).padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3]))
                .foregroundColor(theme.secondary.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.secondary)
        .fixedSize()
        .opacity(hover ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: hover)
        .help("Set dates").accessibilityLabel("Set dates for \(row.title)")
        .layoutValue(key: MetaTrailing.self, value: true)
    }

    private var noteButton: some View {
        Button(action: startEditingNote) {
            Image(systemName: "square.and.pencil")
                .ui(9)
                .foregroundStyle(theme.secondary)
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(hover ? 1 : 0)
        .help(note.isEmpty ? "Write a note" : "Edit note")
    }

    private var noteEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Note", text: $noteDraft, axis: .vertical)
                .textFieldStyle(.plain)
                .ui(12)
                .lineLimit(2...5)
                .focused($noteFocused)
                .onSubmit(commitNote)
                .onKeyPress(.escape) { cancelNote(); return .handled }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(action: commitNote) { Image(systemName: "checkmark.circle.fill").ui(12).foregroundStyle(theme.accent) }
                    .buttonStyle(.plain).help("Save note (Return)")
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03)))
        .onChange(of: noteFocused) { _, now in if !now && editingNote { commitNote() } }
        .onAppear { DispatchQueue.main.async { noteFocused = true } }
    }

    private var accessibilityText: String {
        var parts = [String]()
        if let n = row.number { parts.append("#\(n)") }
        parts.append(row.title)
        if let role = row.task?.role { parts.append(role.label) }
        if let state = row.state {
            parts.append(state.label)
        } else {
            parts.append(done ? "Done" : "Later")
        }
        if let due = row.item?.due { parts.append(DayText.due(row.item?.start, due)) }
        if !note.isEmpty { parts.append("Note: \(note)") }
        else if !row.detail.isEmpty { parts.append(row.detail) }
        return parts.joined(separator: ", ")
    }

    private var helpText: String {
        if editingNote { return "Return to save, Escape to cancel" }
        if row.task != nil { return "Click to open the task (its column follows its work, so it is not dragged)" }
        return done ? "Drag to Later, or click to see details and write a note"
                    : "Drag to Done, or click to see details and write a note"
    }
}

/// The extra "write a note" action a card offers through VoiceOver or the keyboard.
private struct BoardNoteAction: ViewModifier {
    let label: String
    let edit: () -> Void
    func body(content: Content) -> some View {
        content.accessibilityAction(named: Text(label)) { edit() }
    }
}

/// The popover a Later item opens: its note, and the ways to move or remove it. Dates stay on the
/// card's calendar button and in the right-click menu.
private struct BoardItemEditor: View {
    let row: BoardRow
    let theme: AppTheme
    let saveNote: (String) -> Void
    let setDone: (Bool) -> Void
    let remove: () -> Void
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.title).ui(13, .semibold).foregroundStyle(theme.text).lineLimit(2)
            TextField("Note", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...6)
                .ui(12)
            HStack(spacing: 8) {
                Button("Save") { saveNote(note) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                if row.item?.doneAt == nil {
                    Button("Move to Done") { setDone(true) }
                } else {
                    Button("Move to Later") { setDone(false) }
                }
                Button("Remove", role: .destructive) { remove() }
            }
        }
        .padding(14).frame(width: 280)
        .onAppear { note = row.note }
    }
}

private struct BoardCardA11y: ViewModifier {
    let label: String
    let activate: () -> Void
    let row: BoardRow
    let toggle: () -> Void
    let setDates: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate() }
            .modifier(BoardCardActions(row: row, toggle: toggle, setDates: setDates))
    }
}

/// The extra actions a card offers besides its main one.
private struct BoardCardActions: ViewModifier {
    let row: BoardRow
    let toggle: () -> Void
    let setDates: () -> Void

    func body(content: Content) -> some View {
        if row.task == nil, row.item != nil {
            content
                .accessibilityAction(named: Text(row.column == .done ? "Move to Later" : "Move to Done")) { toggle() }
                .modifier(BoardDateAction(row: row, setDates: setDates))
        } else {
            content.modifier(BoardDateAction(row: row, setDates: setDates))
        }
    }
}

private struct BoardDateAction: ViewModifier {
    let row: BoardRow
    let setDates: () -> Void

    func body(content: Content) -> some View {
        if row.column != .done {
            content.accessibilityAction(named: Text("Set dates")) { setDates() }
        } else {
            content
        }
    }
}

/// A meta row that wraps. The last item (a date or the calendar) stays at the trailing side when room allows.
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
            if let last = row.indices.last, subviews[last][MetaTrailing.self] {
                let w = row.sizes[row.sizes.count - 1].width
                let trailingX = bounds.maxX - w
                let prevEnd = row.sizes.count >= 2
                    ? xs[row.sizes.count - 2] + row.sizes[row.sizes.count - 2].width + spacing
                    : bounds.minX
                if trailingX >= prevEnd - 0.5 { xs[xs.count - 1] = trailingX }
            }
            for (k, idx) in row.indices.enumerated() {
                let s = row.sizes[k]
                subviews[idx].place(at: CGPoint(x: xs[k], y: y + (row.height - s.height) / 2),
                                    anchor: .topLeading, proposal: ProposedViewSize(width: s.width, height: s.height))
            }
            y += row.height + spacing
        }
    }
}

private struct MetaTrailing: LayoutValueKey { static let defaultValue = false }

private struct ColumnFramesKey: PreferenceKey {
    static let defaultValue: [BoardRow.Column: CGRect] = [:]
    static func reduce(value: inout [BoardRow.Column: CGRect], nextValue: () -> [BoardRow.Column: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private enum BoardSpace { static let scroll = "boardScroll" }

/// Where a dragged card may land and how the board scrolls while it is dragged.
enum BoardDrop {
    static func accepts(_ column: BoardRow.Column) -> Bool { column == .later || column == .done }

    static func column(at point: CGPoint, frames: [BoardRow.Column: CGRect]) -> BoardRow.Column? {
        BoardRow.Column.allCases.first { frames[$0]?.contains(point) ?? false }
    }

    /// -1 at the leading edge, +1 at the trailing edge, 0 elsewhere.
    static func edge(x: CGFloat, width: CGFloat, threshold: CGFloat = 44) -> Int {
        guard width > threshold * 2 else { return 0 }
        if x >= width - threshold { return 1 }
        if x <= threshold { return -1 }
        return 0
    }
}

private struct BoardDropDelegate: DropDelegate {
    let viewportWidth: CGFloat
    let frames: () -> [BoardRow.Column: CGRect]
    let setTarget: (BoardRow.Column?) -> Void
    let edge: (Int) -> Void
    let perform: (BoardRow.Column) -> Bool

    func validateDrop(info: DropInfo) -> Bool { true }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let point = info.location
        let column = BoardDrop.column(at: point, frames: frames())
        let target = column.flatMap { BoardDrop.accepts($0) ? $0 : nil }
        setTarget(target)
        edge(BoardDrop.edge(x: point.x, width: viewportWidth))
        return DropProposal(operation: target != nil ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        setTarget(nil)
        edge(0)
    }

    func performDrop(info: DropInfo) -> Bool {
        let column = BoardDrop.column(at: info.location, frames: frames())
        setTarget(nil)
        edge(0)
        guard let column, BoardDrop.accepts(column) else { return false }
        return perform(column)
    }
}

/// What a card of the list carries when dragged. A type of its own keeps it out of text fields.
private extension UTType {
    static let boardCard = UTType(exportedAs: "io.github.backroom.board-card")
}

private struct BoardDragItem: Codable {
    let id: UUID
}

/// Lets the owner drag the things on Later and Done from one column to the other.
private struct BoardDrag: ViewModifier {
    let item: BoardDragItem?
    let onBegin: () -> Void
    func body(content: Content) -> some View {
        if let item {
            content.onDrag {
                onBegin()
                let data = (try? JSONEncoder().encode(item)) ?? Data()
                let provider = NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: UTType.boardCard.identifier, visibility: .all) { completion in
                    completion(data, nil)
                    return nil
                }
                return provider
            }
        } else {
            content
        }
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
        .overlay(Capsule().stroke(on ? theme.accent : theme.dark ? Color.white.opacity(0.2) : Color.black.opacity(0.2)))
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
        let color: Color = row.column == .done ? .green : row.isLate ? .red : row.column == .later || row.column == .next ? theme.secondary : theme.accent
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
