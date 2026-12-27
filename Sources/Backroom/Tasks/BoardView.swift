import SwiftUI
import UniformTypeIdentifiers

/// A project's board: a kanban of every task and everything that is still to do. Its columns
/// are the sidebar's lanes. The timeline is only there when there are dates, and dates come from
/// the owner alone.
struct BoardView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    let project: Project
    @State private var adding = ""
    @State private var showAll = false
    @State private var dating: UUID?

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        GeometryReader { geo in
            let rows = store.boardRows(project.id)
            let gap: CGFloat = 12, side: CGFloat = 24
            let columnWidth = max(170, (geo.size.width - side * 2 - gap * 4) / 5)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if let problem = store.boardProblems[project.id], !problem.isEmpty {
                        problemBanner(problem)
                    }
                    if rows.contains(where: { $0.item?.due != nil }) {
                        TimelineSection(rows: rows, theme: theme) { row in dateEditor(row) }
                    }
                    if rows.isEmpty {
                        Text("Nothing here yet. Tell Triage what you want done, or add something for later.")
                            .ui(13).foregroundStyle(theme.secondary)
                    }
                    columns(rows, width: columnWidth, gap: gap)
                }
                .padding(.horizontal, side).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(ThemedBackground(theme: theme))
        .modifier(PageToolbar(project: project))
    }

    private var header: some View {
        let busy = store.triageSelection(project.id).flatMap { store.chatState($0) } == .working
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Board").ui(24, .semibold).foregroundStyle(theme.text)
                Text("Triage keeps this list from the work and from what you say.").ui(12).foregroundStyle(theme.secondary)
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.small)
                Text("Triage is at work").ui(12).foregroundStyle(theme.secondary)
            }
            Button("Weekly Report") { openWindow(id: "week") }
                .help("A draft of the project's week on one page")
            Button("Bring up to date") { store.refreshBoard(project.id) }.disabled(busy)
                .help("Triage compares the list with your conversation, the tasks and the project's files. Costs one message.")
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

    private func columns(_ rows: [BoardRow], width: CGFloat, gap: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .top, spacing: gap) {
                ForEach(BoardRow.Column.allCases, id: \.self) { column in
                    let count = rows.filter { $0.column == column }.count
                    KanbanColumn(title: column.rawValue, count: count, theme: theme,
                                  accepts: column == .later || column == .done,
                                  drop: { drop($0, to: column) }) {
                        ForEach(list(column, rows)) { row in card(row) }
                    } footer: {
                        footer(column, count)
                    }
                    .frame(width: width)
                }
            }
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            TextField("", text: $adding, prompt: Text("Add something for later").foregroundStyle(theme.placeholder))
                .textFieldStyle(.plain).ui(12)
                .onSubmit { store.addToBoard(adding, in: project.id); adding = "" }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)))
    }

    private func card(_ row: BoardRow) -> some View {
        BoardCard(row: row, theme: theme, open: { open(row) }, setDates: { dating = row.id })
            .popover(isPresented: Binding(get: { dating == row.id }, set: { if !$0 { dating = nil } }), arrowEdge: .bottom) { dateEditor(row) }
            .contextMenu { menu(row) }
            .modifier(BoardDrag(item: row.task == nil ? row.item.map { BoardDragItem(id: $0.id) } : nil))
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
                Button("Mark as done") { store.setDone(item, true, in: project.id) }
            } else {
                Button("Not done yet") { store.setDone(item, false, in: project.id) }
            }
        }
        if row.column != .done { Button("Set dates…") { dating = row.id } }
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

/// One column of the board. Later and Done take cards dragged from the other.
private struct KanbanColumn<Content: View, Footer: View>: View {
    let title: String
    let count: Int
    let theme: AppTheme
    let accepts: Bool
    let drop: ([BoardDragItem]) -> Bool
    let content: Content
    let footer: Footer
    @State private var targeted = false

    init(title: String, count: Int, theme: AppTheme, accepts: Bool, drop: @escaping ([BoardDragItem]) -> Bool,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.count = count
        self.theme = theme
        self.accepts = accepts
        self.drop = drop
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        if accepts {
            column
                .dropDestination(for: BoardDragItem.self) { items, _ in drop(items) } isTargeted: { targeted = $0 }
        } else {
            column
        }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).ui(14, .semibold).foregroundStyle(theme.text)
                if count > 0 { Text("\(count)").ui(11).foregroundStyle(theme.secondary) }
                Spacer(minLength: 0)
            }
            content
            footer
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(theme.dark ? Color.white.opacity(0.035) : Color.black.opacity(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(targeted ? theme.accent : theme.dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07), lineWidth: targeted ? 2 : 1))
        .animation(.easeOut(duration: 0.12), value: targeted)
    }
}

/// A compact card: what it is, who works on it, where it stands and one line of progress.
private struct BoardCard: View {
    let row: BoardRow
    let theme: AppTheme
    let open: () -> Void
    let setDates: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let state = row.state {
                    TaskDot(state: state, unread: true)
                } else {
                    Image(systemName: row.column == .done ? "checkmark.circle.fill" : "circle")
                        .ui(10).foregroundStyle(theme.secondary)
                }
                Text(row.title).ui(13, .medium).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if let role = row.task?.role { RoleTag(role: role) }
                if let state = row.state {
                    Text(state.label).ui(11)
                        .foregroundStyle(state == .waiting || state == .discarded ? theme.secondary : TaskDot.color(state, theme: theme))
                } else {
                    Text(row.column == .done ? "Done" : "Later").ui(11).foregroundStyle(theme.secondary)
                }
                Spacer(minLength: 0)
                if let due = row.item?.due {
                    Button(action: setDates) {
                        Text(DayText.due(row.item?.start, due)).ui(11).foregroundStyle(row.isLate ? .red : theme.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(TooltipText.quote(row.item?.said) ?? "Set by you")
                } else if row.column != .done {
                    Button(action: setDates) { Image(systemName: "calendar").ui(11).foregroundStyle(theme.secondary) }
                        .buttonStyle(.plain).opacity(hover ? 1 : 0).help("Set dates").accessibilityLabel("Set dates for \(row.title)")
                }
            }
            if !row.detail.isEmpty {
                Text(row.detail).ui(12).foregroundStyle(theme.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(theme.dark ? Color.white.opacity(0.06) : Color.white))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .stroke(hover && row.task != nil ? theme.accent.opacity(0.6) : theme.dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09)))
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .help(row.task != nil ? "Click to open the task"
              : row.column == .done ? "Drag to Later when it is not done yet" : "Drag to Done when it is done")
    }
}

/// What a card of the list carries when dragged. A type of its own keeps it out of text fields.
private extension UTType {
    static let boardCard = UTType(exportedAs: "io.github.backroom.board-card")
}

private struct BoardDragItem: Codable, Transferable {
    let id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .boardCard)
    }
}

/// Lets the owner drag the things on Later and Done from one column to the other.
private struct BoardDrag: ViewModifier {
    let item: BoardDragItem?
    func body(content: Content) -> some View {
        if let item { content.draggable(item) } else { content }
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
            Toggle("Starts on a day of its own", isOn: $hasStart)
            if hasStart { DatePicker("Starts", selection: $start, in: ...due, displayedComponents: .date) }
            HStack(spacing: 8) {
                Button("Save") { save(hasStart ? Day.text(min(start, due)) : nil, Day.text(due)) }.buttonStyle(.borderedProminent)
                if row.item?.due != nil { Button("Remove dates") { save(nil, nil) } }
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
}

/// Bars and deadlines on a scale the owner picks.
private struct TimelineSection<Editor: View>: View {
    let rows: [BoardRow]
    let theme: AppTheme
    @ViewBuilder let editor: (BoardRow) -> Editor
    @AppStorage("timelineSpan") private var span = TimeSpan.fit
    @State private var editing: UUID?

    private let names: CGFloat = 190

    var body: some View {
        let dated = rows.filter { $0.item?.due != nil }.sorted { ($0.item?.due ?? "", $0.title) < ($1.item?.due ?? "", $1.title) }
        let range = span.range(dated.compactMap(\.item))
        let shown = dated.filter { r in (r.item?.due ?? "") >= range.first && (r.item?.start ?? r.item?.due ?? "") <= range.last }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Timeline").ui(15, .semibold).foregroundStyle(theme.text)
                Spacer()
                Picker("Show", selection: $span) { ForEach(TimeSpan.allCases) { Text($0.label).tag($0) } }
                    .labelsHidden().fixedSize()
            }
            VStack(spacing: 0) {
                scale(range).frame(height: 18).padding(.leading, names)
                ForEach(shown) { row in
                    bar(row, range)
                        .popover(isPresented: Binding(get: { editing == row.id }, set: { if !$0 { editing = nil } }), arrowEdge: .bottom) { editor(row) }
                }
            }
            .background(alignment: .topLeading) { todayLine(range).padding(.leading, names).padding(.top, 18) }
            if shown.count < dated.count {
                Text("\(dated.count - shown.count) outside these days").ui(12).foregroundStyle(theme.secondary)
            }
        }
        // Another date saved elsewhere closes the editor by itself.
        .onChange(of: rows.map(\.item)) { editing = nil }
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
            Rectangle().fill(theme.accent.opacity(0.7)).frame(width: 1)
                .offset(x: place(Day.today, r, g.size.width))
                .help("Today")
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
                RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.75))
                    .frame(width: max(6, b - a), height: 12)
                    .offset(x: min(a, g.size.width - 6), y: 7)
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
