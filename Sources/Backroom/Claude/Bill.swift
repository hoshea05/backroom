import Foundation

/// DeepSeek's own numbers, from the ZIP its usage page exports. The export has one row per hour (older
/// ones: per day), model and API key. It does not list single requests.
struct Bill: Codable, Equatable {
    struct Row: Codable, Equatable {
        let start: Date
        let end: Date
        /// Empty for fees that belong to no model, such as web searches.
        let model: String
        let key: String
        var miss = 0.0, hit = 0.0, out = 0.0
        /// CNY
        var cost = 0.0
        var tokens: Double { miss + hit + out }
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    var rows: [Row] = []
    var keys: [String] { Set(rows.map(\.key)).filter { !$0.isEmpty }.sorted() }

    // MARK: Reading the export

    /// The ZIP, or the two CSV files in it.
    static func read(_ files: [URL]) throws -> Bill {
        var texts: [String] = []
        for file in files {
            if file.pathExtension.lowercased() == "zip" { texts += try unzip(file) }
            else { texts.append(String(decoding: try Data(contentsOf: file), as: UTF8.self)) }
        }
        return try parse(texts)
    }

    private static func unzip(_ file: URL) throws -> [String] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("backroom-bill-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", file.path, dir.path]
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("This ZIP file cannot be opened.") }
        let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try all.filter { $0.pathExtension.lowercased() == "csv" && !$0.path.contains("__MACOSX") }
            .map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
    }

    private struct Slot: Hashable { let start: Date, end: Date, model: String }

    static func parse(_ texts: [String]) throws -> Bill {
        let tables = texts.map(table)
        let amounts = tables.filter { $0.first?["amount"] != nil }.flatMap { $0 }
        let costs = tables.filter { $0.first?["cost"] != nil }.flatMap { $0 }
        guard !amounts.isEmpty, !costs.isEmpty else {
            if amounts.isEmpty, costs.isEmpty { throw Failure("This is not a usage export of DeepSeek, or it is empty.") }
            throw Failure("Only \(amounts.isEmpty ? "the costs" : "the tokens") are in here. Choose the ZIP file, or both CSV files together.")
        }
        let iso = ISO8601DateFormatter()
        func slot(_ r: [String: String]) throws -> Slot {
            guard let a = r["start_time_iso"].flatMap(iso.date(from:)), let b = r["end_time_iso"].flatMap(iso.date(from:)), a < b
            else { throw Failure("The export has a form Backroom does not know: no start_time_iso and end_time_iso. Its columns: " + r.keys.sorted().joined(separator: ", ")) }
            return Slot(start: a, end: b, model: r["model"] ?? "")
        }

        var rows: [Slot: [String: Row]] = [:]
        // What each key's tokens are worth: the costs come per model only, and are shared out by it.
        var worth: [Slot: [String: Double]] = [:]
        for r in amounts {
            let s = try slot(r), key = r["api_key_name"] ?? "", type = r["type"] ?? "", n = Double(r["amount"] ?? "") ?? 0
            var row = rows[s]?[key] ?? Row(start: s.start, end: s.end, model: s.model, key: key)
            if type.contains("cache_hit") { row.hit += n }
            else if type.contains("cache_miss") { row.miss += n }
            else if type.contains("output") { row.out += n }
            rows[s, default: [:]][key] = row
            worth[s, default: [:]][key, default: 0] += n * (Double(r["price"] ?? "") ?? 0)
        }
        for r in costs {
            guard (r["currency"] ?? "CNY") == "CNY" else { throw Failure("This bill is in \(r["currency"]!). Backroom counts in CNY and cannot compare them.") }
            let s = try slot(r), cost = Double(r["cost"] ?? "") ?? 0
            if rows[s] == nil { rows[s] = ["": Row(start: s.start, end: s.end, model: s.model, key: "")] }
            let parts = rows[s]!, shares = worth[s] ?? [:], sum = shares.values.reduce(0, +)
            for key in parts.keys {
                rows[s]![key]!.cost += cost * (sum > 0 ? (shares[key] ?? 0) / sum : 1 / Double(parts.count))
            }
        }
        return Bill(rows: rows.values.flatMap(\.values).filter { $0.tokens > 0 || $0.cost > 0 }.sorted {
            ($0.start, $0.model, $0.key) < ($1.start, $1.model, $1.key)
        })
    }

    /// The lines of a CSV file by the names in its first line.
    private static func table(_ text: String) -> [[String: String]] {
        var lines: [[String]] = [[]], field = "", quoted = false
        // Scalars: Swift takes "\r\n" for one character.
        for c in text.unicodeScalars {
            switch c {
            case "\"": quoted.toggle()
            case "," where !quoted: lines[lines.count - 1].append(field); field = ""
            case "\n" where !quoted: lines[lines.count - 1].append(field); field = ""; lines.append([])
            case "\r" where !quoted, "\u{FEFF}": break
            default: field.unicodeScalars.append(c)
            }
        }
        lines[lines.count - 1].append(field)
        let names = (lines.first ?? []).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        return lines.dropFirst().filter { $0.count == names.count && $0 != [""] }.map { Dictionary(zip(names, $0)) { a, _ in a } }
    }

    // MARK: Keeping it

    static func file(_ month: BillMonth) -> String { TurnLog.folder + "/bill-\(month.id).json" }

    static func load(_ month: BillMonth) -> Bill? { SafeFile.read(Bill.self, from: file(month)) }

    /// Puts an export into its months. What an earlier one said about the same days is replaced.
    func save() -> [BillMonth] {
        guard let from = rows.map(\.start).min(), let to = rows.map(\.end).max() else { return [] }
        let months = Dictionary(grouping: rows) { BillMonth($0.start) }
        for (month, new) in months {
            let old = Bill.load(month)?.rows.filter { $0.end <= from || $0.start >= to } ?? []
            guard let data = try? JSONEncoder().encode(Bill(rows: (old + new).sorted { $0.start < $1.start })) else { continue }
            SafeFile.write(data, to: Bill.file(month))
        }
        return months.keys.sorted { $0.id < $1.id }
    }
}

/// Backroom's record of a month next to DeepSeek's bill.
///
/// The bill counts whole hours, so a turn is compared together with everything else in its hours.
/// Hours that a turn runs across are taken as one block; in a block that agrees, every turn does.
struct BillCheck {
    enum Status: Int {
        case agrees, price, billMore, hereMore, onlyBill, onlyHere, before, later
    }
    struct Line: Identifiable {
        let model: String
        var here = TurnRecord.Use(model: "")
        var bill = TurnRecord.Use(model: "")
        var id: String { model }

        var tokensAgree: Bool {
            // What only one side knows never agrees, however small it is.
            (here.tokens > 0) == (bill.tokens > 0)
                && [(here.miss, bill.miss), (here.hit, bill.hit), (here.out, bill.out)].allSatisfy { abs($0 - $1) <= max(50, $1 * 0.01) }
        }
        var costAgrees: Bool { abs(here.cost - bill.cost) <= max(0.01, bill.cost * 0.02) }
    }
    struct Block: Identifiable {
        let start: Date
        var end: Date
        var turns: [TurnRecord] = []
        var lines: [Line] = []
        var status = Status.agrees
        /// Not only the time: after another import a lazy list would go on showing the old row.
        struct ID: Hashable { let start: Date, end: Date, status: Status, turns: Int }
        var id: ID { ID(start: start, end: end, status: status, turns: turns.count) }
        var here: Double { lines.reduce(0) { $0 + $1.here.cost } }
        var bill: Double { lines.reduce(0) { $0 + $1.bill.cost } }
    }

    private(set) var blocks: [Block] = []
    /// Fees on the bill that belong to no model.
    private(set) var fees = 0.0

    var turns: Int { blocks.reduce(0) { $0 + $1.turns.count } }
    var agreeing: Int { blocks.filter { $0.status == .agrees }.reduce(0) { $0 + $1.turns.count } }
    var bill: Double { blocks.reduce(fees) { $0 + $1.bill } }
    var here: Double { blocks.reduce(0) { $0 + $1.here } }

    /// `began`: when Backroom started to keep records. `key`: only this API key of the bill.
    init(_ records: [TurnRecord], _ bill: Bill, began: Date?, key: String? = nil) {
        let all = bill.rows.filter { key == nil || $0.key == key }
        fees = all.filter(\.model.isEmpty).reduce(0) { $0 + $1.cost }
        let rows = all.filter { !$0.model.isEmpty }
        let mine = records.filter(\.deepSeek)

        func hour(_ d: Date, up: Bool) -> Date {
            let h = d.timeIntervalSince1970 / 3600
            return Date(timeIntervalSince1970: (up ? h.rounded(.up) : h.rounded(.down)) * 3600)
        }
        func span(_ t: TurnRecord) -> (Date, Date) {
            let a = hour(t.start, up: false)
            return (a, max(hour(t.end, up: true), a.addingTimeInterval(3600)))
        }
        for (a, b) in (rows.map { ($0.start, $0.end) } + mine.map(span)).sorted(by: { $0 < $1 }) {
            if let last = blocks.last, a < last.end { blocks[blocks.count - 1].end = max(last.end, b) }
            else { blocks.append(Block(start: a, end: b)) }
        }
        func index(_ d: Date) -> Int { blocks.lastIndex { $0.start <= d }! }

        var lines = Array(repeating: [String: Line](), count: blocks.count)
        for t in mine {
            let i = index(span(t).0)
            blocks[i].turns.append(t)
            for u in t.use {
                var l = lines[i][u.model] ?? Line(model: u.model)
                l.here.miss += u.miss; l.here.hit += u.hit; l.here.out += u.out; l.here.cost += u.cost
                lines[i][u.model] = l
            }
        }
        for r in rows {
            let i = index(r.start)
            var l = lines[i][r.model] ?? Line(model: r.model)
            l.bill.miss += r.miss; l.bill.hit += r.hit; l.bill.out += r.out; l.bill.cost += r.cost
            lines[i][r.model] = l
        }
        // The export is made at some moment; later hours are simply not in it yet.
        let billEnd = bill.rows.map(\.end).max() ?? .distantPast
        for i in blocks.indices {
            blocks[i].lines = lines[i].values.sorted { $0.model < $1.model }
            blocks[i].status = Self.status(blocks[i], began: began, billEnd: billEnd)
        }
    }

    private static func status(_ b: Block, began: Date?, billEnd: Date) -> Status {
        if b.lines.allSatisfy(\.tokensAgree) { return b.lines.allSatisfy(\.costAgrees) ? .agrees : .price }
        let bill = b.lines.reduce(0) { $0 + $1.bill.tokens }, here = b.lines.reduce(0) { $0 + $1.here.tokens }
        if bill > here, b.start < began ?? .distantFuture { return .before }
        if b.turns.isEmpty { return .onlyBill }
        if b.start >= billEnd { return .later }
        return bill == 0 ? .onlyHere : bill > here ? .billMore : .hereMore
    }
}
