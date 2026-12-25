import SwiftUI

/// A project's board: every task and everything that is still to do. The timeline is only there when
/// there are dates, and dates come from the owner alone.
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
        let rows = store.boardRows(project.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                if rows.contains(where: { $0.item?.due != nil }) {
                    TimelineSection(rows: rows, theme: theme) { row in dateEditor(row) }
                }
                if rows.isEmpty {
                    Text("Nothing here yet. Tell Triage what you want done, or add something for later.")
                        .ui(13).foregroundStyle(theme.secondary)
                }
                ForEach([BoardRow.Column.needsYou, .working, .next], id: \.self) { column in
                    let list = rows.filter { $0.column == column }
                    // The one that starts first on top.
                    if !list.isEmpty { section(column.rawValue, column == .next ? list.reversed() : list) }
                }
                later(rows.filter { $0.column == .later })
                done(rows.filter { $0.column == .done }.sorted { $0.date > $1.date })
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: .infinity)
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

    private func section(_ title: String, _ list: [BoardRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(title, list.count)
            ForEach(list) { row in line(row) }
        }
    }

    private func heading(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title).ui(15, .semibold).foregroundStyle(theme.text)
            if count > 0 { Text("\(count)").ui(12).foregroundStyle(theme.secondary) }
        }
        .padding(.bottom, 8)
    }

    private func later(_ list: [BoardRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Later", list.count)
            ForEach(list) { row in line(row) }
            rule
            HStack(spacing: 10) {
                Image(systemName: "plus").ui(10).foregroundStyle(theme.secondary).frame(width: 7)
                TextField("", text: $adding, prompt: Text("Add something for later").foregroundStyle(theme.placeholder))
                    .textFieldStyle(.plain).ui(13)
                    .onSubmit { store.addToBoard(adding, in: project.id); adding = "" }
            }
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder private func done(_ list: [BoardRow]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                heading("Done", list.count)
                ForEach(showAll ? list : Array(list.prefix(10))) { row in line(row) }
                if !showAll, list.count > 10 {
                    Button("Show all (\(list.count))") { showAll = true }.buttonStyle(.link).padding(.top, 8)
                }
            }
        }
    }

    private var rule: some View { Rectangle().fill(theme.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)).frame(height: 1) }

    private func line(_ row: BoardRow) -> some View {
        VStack(spacing: 0) {
            rule
            BoardLine(row: row, theme: theme, open: { open(row) }, setDates: { dating = row.id })
                .popover(isPresented: Binding(get: { dating == row.id }, set: { if !$0 { dating = nil } }), arrowEdge: .bottom) { dateEditor(row) }
                .contextMenu { menu(row) }
        }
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

private struct BoardLine: View {
    let row: BoardRow
    let theme: AppTheme
    let open: () -> Void
    let setDates: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let state = row.state {
                TaskDot(state: state, unread: true)
            } else {
                Image(systemName: row.column == .done ? "checkmark" : "circle").ui(9).foregroundStyle(theme.secondary).frame(width: 7)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).ui(13).foregroundStyle(theme.text).lineLimit(1)
                if !row.detail.isEmpty {
                    Text(row.detail).ui(12).foregroundStyle(theme.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 8)
            if let role = row.task?.role { RoleTag(role: role) }
            if let due = row.item?.due {
                Button(action: setDates) {
                    Text(DayText.due(row.item?.start, due)).ui(12).foregroundStyle(row.isLate ? .red : theme.secondary)
                }
                .buttonStyle(.plain)
                .help(row.item?.said.map { "You said: “\($0)”" } ?? "Set by you")
            } else if row.column != .done {
                Button(action: setDates) { Image(systemName: "calendar").ui(12).foregroundStyle(theme.secondary) }
                    .buttonStyle(.plain).opacity(hover ? 1 : 0).help("Set dates").accessibilityLabel("Set dates for \(row.title)")
            }
            if let state = row.state {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(state.label).ui(12).foregroundStyle(theme.secondary)
                    Text(row.date, format: .dateTime.month().day()).ui(11).foregroundStyle(theme.secondary)
                }
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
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
        .help(DayText.range(row.item?.start, due) + (row.item?.said.map { "\nYou said: “\($0)”" } ?? ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.title), \(DayText.range(row.item?.start, due))")
        .accessibilityAddTraits(.isButton)
    }
}
