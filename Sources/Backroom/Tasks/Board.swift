import Foundation

/// What a project's board knows besides the tasks themselves: things for later, and dates.
/// Kept in `~/.backroom/projects/<id>/board.json`.
struct Board: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        var id = UUID()
        var title: String
        var note: String?
        /// The task that does it; nil = nobody has started it.
        var task: UUID?
        /// Days as "2026-12-31", so they mean the same in every time zone. No `due`, no place in the timeline.
        var start: String?
        var due: String?
        /// The owner's own words the dates come from.
        var said: String?
        /// The owner set or removed the dates by hand.
        var byHand: Bool?
        var doneAt: Date?
        var createdAt = Date()

        var shortID: String { String(id.uuidString.lowercased().prefix(6)) }
    }

    /// One change by Triage.
    struct Change: Equatable {
        /// Id or title of an item or a task; nil = a new item.
        var item: String?
        var title: String?
        var note: String?
        var start: String?
        var due: String?
        var said: String?
        var done: Bool?
        var remove = false
        /// The list it goes to: now, soon, later or done.
        var move: String?
    }

    var items: [Item] = []
    /// The next card number to give out. Only ever grows, so a number is never used twice.
    var nextNumber = 1
    /// Card numbers by task or item UUID (lowercased). A task's linked item shares the task's number.
    var numbers: [String: Int] = [:]
    /// Where the owner put a card that is not being worked on ("soon" or "later"), by task or item UUID
    /// like `numbers`. Without one an item is in Later and a task where its state puts it.
    var places: [String: String] = [:]

    var hasDates: Bool { items.contains { $0.due != nil } }

    func item(for task: UUID) -> Item? { items.first { $0.task == task } }

    func find(_ name: String) -> Int? {
        let name = Board.trim(name)
        guard !name.isEmpty else { return nil }
        if let n = Board.number(name), let i = items.firstIndex(where: { number(item: $0) == n }) { return i }
        let id = Board.shortID(name)
        return items.firstIndex { $0.shortID == id || $0.id.uuidString.lowercased() == id }
            ?? items.lastIndex { $0.title.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Triage writes ids the way it was shown them: [a1b2c3]. Cards by number: #12.
    static func trim(_ name: String) -> String { name.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n")) }

    /// A short id in any way a model writes it: "a1b2c3", "#a1b2c3" or "#12 [a1b2c3]".
    static func shortID(_ name: String) -> String {
        var s = name[...]
        if let open = s.lastIndex(of: "["), open != s.startIndex { s = s[s.index(after: open)...] }
        if s.hasPrefix("#") { s = s.dropFirst() }
        return trim(String(s)).lowercased()
    }

    /// The number a card name carries, as "#12" or "12"; nil when it is not a number.
    static func number(_ name: String) -> Int? {
        let s = trim(name)
        let digits = s.hasPrefix("#") ? s.dropFirst() : s[...]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let n = Int(digits), n > 0 else { return nil }
        return n
    }

    /// Applies one change. `task`: the task it names, if it names one. `heard`: what the owner has said.
    /// Returns false when dates were left out because the owner has not said them.
    mutating func apply(_ c: Change, task: (id: UUID, title: String)?, heard: [String]) -> Bool {
        var i = c.item.flatMap(find) ?? task.flatMap { t in items.firstIndex { $0.task == t.id } }
        if c.remove {
            // A task is on the board as long as it exists.
            if let i, items[i].task == nil { items.remove(at: i) }
            return true
        }
        let wantsDates = c.start != nil || c.due != nil
        let due = c.due ?? c.start
        let dated = wantsDates && Day.date(due ?? "") != nil && Board.isSaid(c.said, in: heard)
        if i == nil {
            // An id nobody knows is no new item.
            guard c.item == nil || task != nil, let title = task?.title ?? c.title, !title.isEmpty else { return true }
            // A task's entry is made for a date the owner said, or for a note. A date the owner
            // has not said is dropped, but the note that came with it still takes.
            if task != nil, !dated, c.note == nil { return !wantsDates }
            if task == nil, let same = find(title) { i = same } else {
                items.append(Item(title: title, task: task?.id))
                i = items.count - 1
            }
        }
        guard let i else { return true }
        if let title = c.title, items[i].task == nil { items[i].title = title }
        if let note = c.note { items[i].note = note.isEmpty ? nil : note }
        if let done = c.done, items[i].task == nil { items[i].doneAt = done ? items[i].doneAt ?? Date() : nil }
        guard wantsDates else { return true }
        guard dated else { return false }
        // What the owner changed by hand stays, unless they have said something new since.
        if items[i].byHand == true, Board.plain(items[i].said ?? "") == Board.plain(c.said ?? "") { return true }
        items[i].setDates(start: c.start, due: due, said: c.said, byHand: false)
        return true
    }

    /// Why a change cannot be made, in words for the owner and Triage; nil when it can.
    func obstacle(_ c: Change, isTask: Bool) -> String? {
        let name = c.item ?? c.title ?? ""
        if let i = (c.item ?? c.title).flatMap(find), items[i].task == nil { return nil }
        if isTask {
            return c.done != nil || c.remove
                ? "“\(name)” was not closed: it is a task, and only the owner merges or discards it." : nil
        }
        // A title alone makes a new card; what is named has to be on the board.
        return c.item != nil ? "Nothing was changed: there is no card “\(name)” on the board." : nil
    }

    // MARK: Only dates the owner has talked about

    /// Triage has to quote the owner for every date. A quote counts when the owner really wrote it
    /// and it is about time; a model that makes up a date has nothing to quote.
    static func isSaid(_ quote: String?, in heard: [String]) -> Bool {
        let words = plain(quote ?? "")
        guard words.count >= 2, isAboutTime(quote ?? "") else { return false }
        return heard.contains { plain($0).contains(words) }
    }

    static func plain(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func isAboutTime(_ s: String) -> Bool {
        let s = s.lowercased()
        if s.contains(where: \.isNumber) { return true }
        if ["今天", "明天", "后天", "後天", "天内", "天後", "天后", "天前", "两天", "几天", "今日", "明日", "日前", "周", "週", "星期", "礼拜", "禮拜",
            "月", "今年", "明年", "年底", "年前", "年内", "今晚", "明晚", "节前", "节后"].contains(where: s.contains) { return true }
        let words = Set(s.split { !$0.isLetter }.map(String.init))
        return !words.isDisjoint(with: ["today", "tonight", "tomorrow", "week", "weeks", "weekend", "month", "months", "year", "day", "days", "end",
                                        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
                                        "april", "may", "june", "july", "august", "september", "october", "november", "december", "christmas"])
    }
}

extension Board {
    /// Reads a board file from before card numbers: it has no `nextNumber` or `numbers`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        nextNumber = try c.decodeIfPresent(Int.self, forKey: .nextNumber) ?? 1
        numbers = try c.decodeIfPresent([String: Int].self, forKey: .numbers) ?? [:]
        places = try c.decodeIfPresent([String: String].self, forKey: .places) ?? [:]
    }

    static func key(_ id: UUID) -> String { id.uuidString.lowercased() }

    func place(_ id: UUID) -> BoardRow.Place? { places[Board.key(id)].flatMap(BoardRow.Place.init) }

    /// Where the owner put an open task that is not at work. One at work is in Now whatever was said before.
    func parked(_ task: UUID, _ state: TaskState) -> BoardRow.Place? {
        switch state {
        case .working, .settingUp, .merged, .discarded, .done: return nil
        default: return place(task)
        }
    }

    /// The number on a card. A task's number is kept on the task, also when its item is made later.
    func number(task: UUID, item: Item?) -> Int? {
        numbers[Board.key(task)] ?? item.flatMap { numbers[Board.key($0.id)] }
    }

    func number(item: Item) -> Int? {
        item.task.flatMap { numbers[Board.key($0)] } ?? numbers[Board.key(item.id)]
    }

    /// Gives every card a number of its own: the tasks and the entries for later, in the order they
    /// were made. An entry linked to a task shares the task's number; one that had a number before
    /// its task existed keeps it for the task. Numbers are never given out twice.
    mutating func assignNumbers(tasks: [WorkTask]) {
        let known = Set(tasks.map(\.id))
        for item in items {
            guard let t = item.task, known.contains(t) else { continue }
            if let n = numbers[Board.key(item.id)] { numbers[Board.key(t)] = n }
            numbers[Board.key(item.id)] = nil
        }
        let highest = numbers.values.max() ?? 0
        nextNumber = max(nextNumber, highest + 1, 1)
        var entries: [(key: String, date: Date, item: Bool)] = tasks.map { (Board.key($0.id), $0.createdAt, false) }
        entries += items.filter { $0.task == nil }.map { (Board.key($0.id), $0.createdAt, true) }
        entries.sort { a, b in
            if a.date != b.date { return a.date < b.date }
            if a.item != b.item { return !a.item }
            return a.key < b.key
        }
        for e in entries where numbers[e.key] == nil {
            numbers[e.key] = nextNumber
            nextNumber += 1
        }
    }
}

extension Board.Item {
    /// Without a valid `due` there are no dates at all.
    mutating func setDates(start: String?, due: String?, said: String?, byHand hand: Bool) {
        let to = due.flatMap { Day.date($0) == nil ? nil : $0 }
        let from = start.flatMap { Day.date($0) == nil ? nil : $0 }
        self.due = to
        // A start after the end is a mistake.
        self.start = to.flatMap { end in from.flatMap { $0 <= end ? $0 : nil } }
        if !hand { self.said = to == nil ? nil : said }
        byHand = hand ? true : nil
    }
}

/// Days as text, e.g. "2026-12-31": they sort like dates.
enum Day {
    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        return f
    }()

    static func text(_ d: Date) -> String { format.string(from: d) }
    static func date(_ s: String) -> Date? {
        guard s.count == 10, let d = format.date(from: s), format.string(from: d) == s else { return nil }
        return d
    }
    static var today: String { text(Date()) }
    /// Whole days from one to the other, also over a change of the clocks.
    static func between(_ a: String, _ b: String) -> Int {
        guard let a = date(a), let b = date(b) else { return 0 }
        return Calendar.current.dateComponents([.day], from: a, to: b).day ?? 0
    }
    static func adding(_ days: Int, to s: String) -> String {
        date(s).flatMap { Calendar.current.date(byAdding: .day, value: days, to: $0) }.map(text) ?? s
    }
}

/// How much of the timeline is shown at once.
enum TimeSpan: String, CaseIterable, Identifiable {
    case fit, weeks, month, quarter
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fit: return "Everything"
        case .weeks: return "2 weeks"
        case .month: return "1 month"
        case .quarter: return "3 months"
        }
    }

    /// First and last day shown. The fixed ones begin a little before today.
    func range(_ items: [Board.Item], today: String = Day.today) -> (first: String, last: String) {
        switch self {
        case .weeks: return (Day.adding(-2, to: today), Day.adding(13, to: today))
        case .month: return (Day.adding(-4, to: today), Day.adding(30, to: today))
        case .quarter: return (Day.adding(-10, to: today), Day.adding(91, to: today))
        case .fit:
            let days = items.flatMap { [$0.start, $0.due].compactMap { $0 } } + [today]
            let first = days.min() ?? today, last = days.max() ?? today
            let room = max(1, Day.between(first, last) / 12)
            return (Day.adding(-room, to: first), Day.adding(room, to: last))
        }
    }
}

enum BoardStore {
    /// What went wrong with a project's board file. The parts are kept apart: a later save can
    /// work while the file from before is still unreadable.
    struct Problem: Equatable {
        struct Unreadable: Equatable {
            /// Where the file is now: the backup when it was moved, else its own path.
            var path: String
            /// False when the file could not be moved out of the way.
            var moved: Bool
        }
        /// A file that could not be read.
        var unreadable: Unreadable?
        /// The last change could not be written; it is only in memory.
        var unsaved = false

        var isEmpty: Bool { unreadable == nil && !unsaved }
    }

    static func file(_ project: UUID) -> String { TeamStore.folder(project) + "/board.json" }

    static func load(_ project: UUID) -> Board? {
        if case .ok(let board) = SafeFile.outcome(Board.self, from: file(project)) { return board }
        return nil
    }

    /// Reads the board and says where an unreadable file went. No board and no problem means
    /// there is no file yet.
    static func loadChecked(_ project: UUID) -> (board: Board?, unreadable: Problem.Unreadable?) {
        switch SafeFile.outcome(Board.self, from: file(project)) {
        case .missing: return (nil, nil)
        case .ok(let board): return (board, nil)
        case .unreadable(let backup, let moved): return (nil, .init(path: backup, moved: moved))
        }
    }

    @discardableResult
    static func save(_ board: Board, for project: UUID) -> Bool {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(board) else { return false }
        return SafeFile.write(data, to: file(project))
    }
}

/// One line of the board: a task, or something nobody has started yet.
struct BoardRow: Identifiable, Equatable {
    enum Column: String, CaseIterable {
        case needsYou = "Needs you", working = "Working", next = "Next", later = "Later", done = "Done"
    }
    /// The board's lists: what is being done, what comes after it, what can wait. Done is the strip below them.
    enum Place: String, CaseIterable {
        case now, soon, later, done
        var label: String { rawValue.capitalized }
        static let lists: [Place] = [.now, .soon, .later]
    }
    var item: Board.Item?
    var task: WorkTask?
    var state: TaskState?
    var column: Column
    /// The card's own number (#12), kept with the project's board.
    var number: Int?
    /// Soon or Later when the owner put it there.
    var parked: Place?

    var place: Place {
        switch column {
        case .done: return .done
        case .needsYou, .working: return .now
        // A queued task waits for its turn; a thing given to Triage is being looked at.
        case .next: return task == nil ? .now : .soon
        case .later: return parked ?? .later
        }
    }

    /// Done things leave the lists by themselves after a few days; History keeps them.
    static let daysKept = 3
    var isOld: Bool { column == .done && date < Date(timeIntervalSinceNow: -Double(Self.daysKept) * 86400) }

    /// For the search in History: words of the title or the note, or "#12".
    func matches(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || badge == text || title.localizedCaseInsensitiveContains(text) || note.localizedCaseInsensitiveContains(text)
    }

    var id: UUID { task?.id ?? item?.id ?? UUID() }
    var title: String { task?.title ?? item?.title ?? "" }
    /// As shown on the card and used in chat: "#12".
    var badge: String { number.map { "#\($0)" } ?? "" }
    /// When it ended, or began.
    var date: Date { task.map { $0.closedAt ?? $0.createdAt } ?? item?.doneAt ?? item?.createdAt ?? Date() }
    var isLate: Bool { column != .done && (item?.due).map { $0 < Day.today } ?? false }

    /// The owner's note on this card, if any.
    var note: String { item?.note ?? "" }

    /// One line on what it is, or how far it got.
    var detail: String {
        if let task {
            if state == .needsYou { return "It has a question for you." }
            if state == .proHold { return "Triage chose the Pro model; waiting for your OK." }
            if column == .working, let plan = task.plan, plan.parts.count > 1, let part = plan.part {
                return "Part \(plan.current + 1) of \(plan.parts.count): \(part.title)"
            }
            return task.summary
        }
        return item?.note ?? ""
    }

    /// A list's cards as it shows them. Now: what waits for the owner first, a question before finished
    /// work. The others: dates first. Done: the newest first, without the old ones.
    static func inOrder(_ rows: [BoardRow], _ place: Place) -> [BoardRow] {
        let list = rows.filter { $0.place == place && !$0.isOld }
        func rank(_ r: BoardRow) -> Int {
            switch r.column {
            case .needsYou: return r.state == .ready ? 1 : 0
            case .working: return 2
            default: return 3
            }
        }
        switch place {
        case .done: return list.sorted { $0.date > $1.date }
        case .now: return (0...3).flatMap { n in list.filter { rank($0) == n } }
        case .soon, .later:
            let dated = list.filter { $0.item?.due != nil }.sorted { ($0.item?.due ?? "", $0.title) < ($1.item?.due ?? "", $1.title) }
            return dated + list.filter { $0.item?.due == nil }
        }
    }

    static func rows(_ board: Board, tasks: [WorkTask], handed: Set<UUID> = [], state: (WorkTask) -> TaskState) -> [BoardRow] {
        var out = tasks.map { t in
            let s = state(t)
            let item = board.item(for: t.id)
            let parked = board.parked(t.id, s)
            return BoardRow(item: item, task: t, state: s, column: parked == nil ? column(s) : .later,
                            number: board.number(task: t.id, item: item), parked: parked)
        }
        let known = Set(tasks.map(\.id))
        for i in board.items where i.task.map { !known.contains($0) } ?? true {
            // Its task was taken off the list: what is left of it is history.
            if i.task != nil { continue }
            out.append(BoardRow(item: i, column: i.doneAt != nil ? .done : handed.contains(i.id) ? .next : .later,
                                number: board.number(item: i), parked: board.place(i.id)))
        }
        return out
    }

    /// The same lanes as the list of threads (`TaskState.lane`); closed work is Done.
    private static func column(_ s: TaskState) -> Column {
        switch s.lane {
        case .needsYou: return .needsYou
        case .working: return .working
        case .next: return .next
        case nil: return .done
        }
    }
}

extension WorkTask {
    /// The first paragraph of what the agent said last, or of the request.
    var summary: String {
        let line = (lastWords ?? request).split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return String(line.filter { !"*`#".contains($0) }.trimmingCharacters(in: .whitespaces).prefix(200))
    }
}
