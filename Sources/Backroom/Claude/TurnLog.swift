import Foundation

/// What one turn, or one small call of Backroom's own, used and cost. It holds no text: names are
/// looked up when it is shown, so nothing of a deleted or incognito conversation stays behind.
struct TurnRecord: Codable, Identifiable, Equatable {
    /// Why Backroom asked the model.
    enum Kind: String, Codable {
        case turn, incognito
        // Small calls of Backroom's own.
        case title, depth, check, handOff
        var isHelper: Bool { self != .turn && self != .incognito }
    }
    struct Use: Codable, Equatable {
        let model: String
        /// Tokens the provider had not cached, had cached, and wrote.
        var miss = 0.0, hit = 0.0, out = 0.0
        /// CNY, estimated with the prices in Settings at that moment.
        var cost = 0.0
        var tokens: Double { miss + hit + out }
    }

    var id = UUID()
    /// `start` is when the first request can have gone out, so all of the use lies in between.
    let start: Date
    let end: Date
    let kind: Kind
    var project: UUID?
    /// Claude Code session id; a task is found through its conversations.
    var session: String?
    let provider: String
    let deepSeek: Bool
    let use: [Use]
    /// Seconds an agent was really at work in it, without waiting for the owner; nil in older records.
    var worked: Double?

    /// The same for `Outlook`, never nothing: dividing by it has to work.
    var working: Double {
        let length = max(end.timeIntervalSince(start), 0)
        return max(min(worked ?? length, length), 1)
    }
    var cost: Double { use.reduce(0) { $0 + $1.cost } }
    var tokens: Double { use.reduce(0) { $0 + $1.tokens } }
}

/// Who a charge belongs to.
struct ChargeSource {
    var kind: TurnRecord.Kind
    var start = Date()
    var project: UUID?
    var session: String?
    /// See `TurnRecord.worked`.
    var worked: Double?
}

/// Every charge on a line of its own, one file per month of DeepSeek's bill (Beijing time).
enum TurnLog {
    static let changed = Notification.Name("BackroomTurnLogChanged")
    private static let lock = NSLock()

    /// Self-tests keep their records away from the real ones.
    static var folder: String {
        (ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] ?? Paths.configDir) + "/backroom-turns"
    }
    static func file(_ month: BillMonth) -> String { folder + "/\(month.id).jsonl" }

    static func add(_ record: TurnRecord) {
        guard record.tokens > 0, var line = try? encoder.encode(record) else { return }
        line.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        let path = file(BillMonth(record.end))
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // Appending, so that a long month costs no more than a short one, and a crash one line at most.
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }

    /// The records that ended in a month, oldest first. A line that cannot be read is left out.
    static func read(_ month: BillMonth) -> [TurnRecord] {
        guard let data = FileManager.default.contents(atPath: file(month)) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(TurnRecord.self, from: Data($0)) }.sorted { $0.end < $1.end }
    }

    /// The records that ended in a span of time.
    static func read(from: Date, to: Date) -> [TurnRecord] {
        var month = BillMonth(from), out: [TurnRecord] = []
        while month.start < to {
            out += read(month).filter { $0.end >= from && $0.end < to }
            month = month.moved(1)
        }
        return out
    }

    /// When recording began; nil before the first record.
    static func began() -> Date? {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".jsonl") }.sorted()
        for f in files {
            if let month = BillMonth(id: String(f.dropLast(6))), let first = read(month).map(\.start).min() { return first }
        }
        return nil
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = .sortedKeys
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}

/// A calendar month in Beijing, which is how DeepSeek bills.
struct BillMonth: Hashable, Identifiable {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    let year: Int
    let month: Int

    init(_ date: Date) {
        let c = Self.calendar.dateComponents([.year, .month], from: date)
        year = c.year!; month = c.month!
    }
    /// "2026-12"
    init?(id: String) {
        let parts = id.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
        year = parts[0]; month = parts[1]
    }

    var id: String { String(format: "%04d-%02d", year, month) }
    var start: Date { Self.calendar.date(from: DateComponents(year: year, month: month))! }
    var end: Date { moved(1).start }
    func moved(_ by: Int) -> BillMonth { BillMonth(Self.calendar.date(byAdding: .month, value: by, to: start)!) }
}
