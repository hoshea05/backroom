import SwiftUI
import UniformTypeIdentifiers

/// Every turn of a month with its tokens and cost, and next to DeepSeek's bill once that is imported.
struct CostsView: View {
    static let windowTitle = "Costs and Bill"

    /// What is read from disk for one month.
    struct Month: Equatable {
        var records: [TurnRecord] = []
        var bill: Bill?
        var began: Date?

        static func load(_ month: BillMonth) -> Month {
            // A turn that runs into the next month is written down there.
            let next = TurnLog.read(month.moved(1)).filter { $0.start < month.end }
            return Month(records: TurnLog.read(month) + next, bill: Bill.load(month), began: TurnLog.began())
        }
    }

    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TextZoom.key) private var textZoom = 1.0
    @State private var month: BillMonth
    @State private var data = Month()
    @State private var check: BillCheck?
    @State private var key: String?
    @State private var showBill = true
    @State private var open: Set<Date> = []
    @State private var importing = false
    @State private var problem: String?
    private var theme: AppTheme { .of(colorScheme) }

    init(month: BillMonth = BillMonth(Date()), open: Set<Date> = []) {
        _month = State(initialValue: month)
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let check, showBill { billRows(check) } else { turnRows }
                }
                .padding(.horizontal, 24).padding(.vertical, 12)
            }
        }
        .frame(minWidth: 700, minHeight: 420)
        .background(theme.windowBG)
        .foregroundStyle(theme.text)
        .environment(\.textZoom, textZoom)
        .task(id: month) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: TurnLog.changed).throttle(for: 2, scheduler: RunLoop.main, latest: true)) { _ in
            Task { await reload() }
        }
        .onChange(of: key) { compare() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .commaSeparatedText], allowsMultipleSelection: true) { r in
            switch r {
            case .success(let files): read(files)
            case .failure(let e): problem = e.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { files, _ in read(files); return true }
        .alert("The bill was not imported", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {} message: { Text(problem ?? "") }
    }

    // MARK: Data

    private func reload() async {
        let month = month
        let new = await Task.detached { Month.load(month) }.value
        guard month == self.month, new != data || check == nil else { return }
        data = new
        if let key, new.bill?.keys.contains(key) != true { self.key = nil }
        compare()
    }

    private func compare() { check = data.bill.map { BillCheck(data.records, $0, began: data.began, key: key) } }

    private func read(_ files: [URL]) {
        Task {
            do {
                let months = try await Task.detached {
                    // Files picked in the panel are only open to the app while it says so.
                    let opened = files.filter { $0.startAccessingSecurityScopedResource() }
                    defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }
                    return try Bill.read(files).save()
                }.value
                guard let last = months.last else { problem = "There is no use in this export."; return }
                showBill = true
                if months.contains(month) { await reload() } else { month = last }
            } catch { problem = error.localizedDescription }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button { month = month.moved(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous month")
                Text(month.id).ui(16, .semibold).monospacedDigit()
                Button { month = month.moved(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(month.end > Date()).accessibilityLabel("Next month")
                Spacer()
                if let keys = data.bill?.keys, keys.count > 1 {
                    Picker("API key", selection: $key) {
                        Text("All").tag(String?.none)
                        ForEach(keys, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    .fixedSize()
                    .help("Compare only what this key of the bill used")
                }
                if check != nil {
                    Picker("", selection: $showBill) {
                        Text("Compared with the bill").tag(true)
                        Text("All turns").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Button("Import Bill…") { importing = true }
            }
            HStack(alignment: .top, spacing: 36) {
                number("Recorded here (est.)", Self.money(data.records.filter(mine).reduce(0) { $0 + $1.cost }),
                       "\(data.records.filter { mine($0) && !$0.kind.isHelper }.count) turns, \(Self.count(data.records.filter(mine).reduce(0) { $0 + $1.tokens })) tokens")
                if let check {
                    number("On the bill", Self.money(check.bill), check.fees > 0 ? "\(Self.money(check.fees)) of it for tool calls" : " ")
                    number("Agrees with the bill", "\(check.agreeing) of \(check.turns)", "turns and small calls")
                }
                Spacer(minLength: 0)
            }
            Text(check == nil
                 ? "To compare: export the month on DeepSeek's usage page and import the ZIP file here, or drop it on this window. Times are Beijing time, like the bill."
                 : "The bill counts by the hour and does not list single turns. Hours that agree confirm every turn in them. Times are Beijing time.")
                .ui(12).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Next to the bill only DeepSeek's turns count.
    private func mine(_ t: TurnRecord) -> Bool { check == nil || t.deepSeek }

    private func number(_ name: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).ui(12).foregroundStyle(theme.secondary)
            Text(value).ui(22, .semibold).monospacedDigit()
            Text(detail).ui(11).foregroundStyle(theme.secondary)
        }
    }

    // MARK: Turns

    @ViewBuilder private var turnRows: some View {
        if data.records.isEmpty {
            Text(data.began == nil ? "Nothing yet. From now on every turn is written down here." : "No turns in this month.")
                .ui(13).foregroundStyle(theme.secondary).padding(.vertical, 12)
        }
        let days = Dictionary(grouping: data.records) { BillMonth.calendar.startOfDay(for: $0.end) }
        ForEach(days.keys.sorted(by: >), id: \.self) { day in
            HStack {
                Text(Self.day.string(from: day)).ui(13, .semibold)
                Spacer()
                Text(Self.money(days[day]!.reduce(0) { $0 + $1.cost })).ui(13).monospacedDigit().foregroundStyle(theme.secondary)
            }
            .padding(.top, 14).padding(.bottom, 4)
            list(days[day]!)
        }
    }

    /// Turns one by one, and Backroom's small calls together in one line.
    @ViewBuilder private func list(_ records: [TurnRecord]) -> some View {
        ForEach(records.filter { !$0.kind.isHelper }.reversed()) { t in
            row(Self.time.string(from: t.end), name(t), Set(t.use.map(\.model)).sorted().joined(separator: ", "), t.use, t.cost)
        }
        let helpers = records.filter(\.kind.isHelper)
        if !helpers.isEmpty {
            row("", "\(helpers.count) small call\(helpers.count == 1 ? "" : "s") of Backroom's own", Self.kinds(helpers), helpers.flatMap(\.use), helpers.reduce(0) { $0 + $1.cost })
        }
    }

    private func row(_ time: String, _ name: String, _ detail: String, _ use: [TurnRecord.Use], _ cost: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(time).ui(12).monospacedDigit().foregroundStyle(theme.secondary).frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).ui(13).lineLimit(1)
                Text(detail).ui(11).foregroundStyle(theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(Self.tokens(use)).ui(12).monospacedDigit().foregroundStyle(theme.secondary)
            Text(Self.money(cost)).ui(13).monospacedDigit().frame(width: 70, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.text.opacity(0.07)).frame(height: 1) }
    }

    private func name(_ t: TurnRecord) -> String {
        if t.kind == .incognito { return "Incognito session" }
        let project = t.project.flatMap(store.project)?.name
        guard let id = t.session else { return project ?? "Unknown" }
        let title = store.allTasks.first { $0.conversations.contains { $0.id == id } }?.title
            ?? (store.projects.contains { $0.triageSession == id } ? "Triage" : nil)
            ?? t.project.flatMap { p in store.sessionLists[p]?.first { $0.id == id }?.title } ?? "Deleted conversation"
        return project.map { "\($0): \(title)" } ?? title
    }

    // MARK: Compared with the bill

    @ViewBuilder private func billRows(_ check: BillCheck) -> some View {
        let odd = check.blocks.filter { $0.status != .agrees }, fine = check.blocks.filter { $0.status == .agrees }
        if odd.isEmpty {
            Label("Everything agrees.", systemImage: "checkmark.circle.fill").ui(13).foregroundStyle(.green).padding(.vertical, 8)
        } else {
            Text("Does not agree").ui(13, .semibold).padding(.top, 6).padding(.bottom, 4)
            ForEach(odd) { block($0) }
        }
        if !fine.isEmpty {
            Text("Agrees").ui(13, .semibold).padding(.top, 18).padding(.bottom, 4)
            ForEach(fine) { block($0) }
        }
    }

    @ViewBuilder private func block(_ b: BillCheck.Block) -> some View {
        let isOpen = open.contains(b.start)
        Button { if isOpen { open.remove(b.start) } else { open.insert(b.start) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right").ui(10).foregroundStyle(theme.secondary).frame(width: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.span(b)).ui(13).monospacedDigit()
                    Text(Self.reason(b.status)).ui(12).foregroundStyle(b.status == .agrees ? theme.secondary : theme.text)
                        .multilineTextAlignment(.leading).lineLimit(3)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Bill \(Self.money(b.bill))").ui(13).monospacedDigit()
                    Text("Here \(Self.money(b.here))").ui(12).monospacedDigit().foregroundStyle(theme.secondary)
                }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if isOpen {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(b.lines) { l in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(l.model).ui(12, .medium).frame(width: 150, alignment: .leading).lineLimit(1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Bill: \(Self.tokens([l.bill]))")
                            Text("Here: \(Self.tokens([l.here]))")
                        }
                        .ui(12).monospacedDigit().foregroundStyle(theme.secondary)
                    }
                    .padding(.vertical, 4)
                }
                list(b.turns)
            }
            .padding(.leading, 20).padding(.bottom, 10)
        }
        Rectangle().fill(theme.text.opacity(0.07)).frame(height: 1)
    }

    static func reason(_ s: BillCheck.Status) -> String {
        switch s {
        case .agrees: return "Tokens and price agree"
        case .price: return "The tokens agree, the price does not: a change between peak and off-peak during a turn, a public holiday, or old prices in Settings"
        case .billMore: return "The bill has more: use of the same account outside Backroom, or a turn that was cut off"
        case .hereMore: return "Backroom has more: another API key or account, or the bill was exported too early"
        case .onlyBill: return "Only on the bill: used outside Backroom, for example in a terminal"
        case .onlyHere: return "Only in Backroom: another API key or account"
        case .before: return "From before Backroom kept this record"
        case .later: return "The bill was exported before this"
        }
    }

    // MARK: Text

    private static func format(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = BillMonth.calendar.timeZone
        f.dateFormat = pattern
        return f
    }
    private static let day = format("MMM d, EEEE"), time = format("HH:mm"), dayTime = format("MMM d, HH:mm")

    private static func span(_ b: BillCheck.Block) -> String {
        let sameDay = BillMonth.calendar.isDate(b.start, inSameDayAs: b.end.addingTimeInterval(-1))
        let end = sameDay ? time.string(from: b.end) : dayTime.string(from: b.end)
        let n = b.turns.filter { !$0.kind.isHelper }.count
        return dayTime.string(from: b.start) + "–" + (end == "00:00" ? "24:00" : end) + (n > 0 ? "  ·  \(n) turn\(n == 1 ? "" : "s")" : "")
    }
    static func money(_ v: Double) -> String { v > 0 && v < 0.01 ? "<¥0.01" : String(format: "¥%.2f", v) }
    static func count(_ n: Double) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", n / 1_000_000) : n >= 1000 ? String(format: "%.1fK", n / 1000) : String(Int(n))
    }
    private static func tokens(_ use: [TurnRecord.Use]) -> String {
        func sum(_ key: KeyPath<TurnRecord.Use, Double>) -> String { count(use.reduce(0) { $0 + $1[keyPath: key] }) }
        return "in \(sum(\.miss))  cached \(sum(\.hit))  out \(sum(\.out))"
    }
    private static func kinds(_ records: [TurnRecord]) -> String {
        [(TurnRecord.Kind.check, "Auto mode check"), (.depth, "thinking depth"), (.title, "title"), (.handOff, "hand-off note")]
            .compactMap { kind, name in
                let n = records.filter { $0.kind == kind }.count
                return n > 0 ? "\(name) ×\(n)" : nil
            }.joined(separator: ", ")
    }
}
