import Foundation

/// How long the balance lasts. Money goes in bursts: in a week of real records 4 hours took half of
/// it. So it is counted in hours of work, not in days, as a range from a busy hour to an average one;
/// and while money goes fast right now, by that speed.
struct Outlook: Equatable {
    /// CNY per clock hour in which the model worked: on average, in a busy hour (one in ten is
    /// dearer), and in the dearest one.
    var average = 0.0
    var busy = 0.0
    var dearest = 0.0
    /// CNY per hour right now; nil when nothing was spent in the last minutes. A turn counts once it
    /// has ended, so this runs a little late.
    var current: Double?

    struct Text: Equatable {
        /// A few words, e.g. "≈ 5–17 h of work".
        let short: String
        let detail: String
        /// It could be gone within two hours.
        let low: Bool
    }

    static let days = 14.0
    /// Less than this in an hour was a title or a check, not work.
    private static let least = 0.05

    /// nil until there are a few hours of work to go by.
    init?(_ records: [TurnRecord], now: Date = Date()) {
        var hours: [Int: Double] = [:]
        var recent = 0.0
        let from = now.addingTimeInterval(-Self.days * 86400), window = 1800.0
        for r in records where r.deepSeek && r.end > from && r.end <= now.addingTimeInterval(60) {
            // A long turn did not cost everything in its last minute.
            let start = min(r.start, r.end).timeIntervalSince1970, end = r.end.timeIntervalSince1970
            let length = max(end - start, 1), first = end - length
            for h in Int(first / 3600)...Int(end / 3600) {
                let part = min(end, Double(h + 1) * 3600) - max(first, Double(h) * 3600)
                if part > 0 { hours[h, default: 0] += r.cost * part / length }
            }
            let late = now.timeIntervalSince1970 - window
            recent += r.cost * max(0, end - max(first, late)) / length
        }
        let work = hours.values.filter { $0 >= Self.least }.sorted()
        guard work.count >= 5, let last = work.last else { return nil }
        average = work.reduce(0, +) / Double(work.count)
        busy = work[Int((Double(work.count - 1) * 0.9).rounded())]
        dearest = last
        if recent >= Self.least { current = recent * 3600 / window }
    }

    func text(balance: Double) -> Text? {
        guard balance > 0, average > 0 else { return nil }
        let usual = String(format: "Only hours with work count. One costs about ¥%.2f on average and ¥%.2f when it is busy; the dearest of the last %.0f days cost ¥%.2f. An estimate, not a limit.",
                           average, busy, Self.days, dearest)
        if let current, current > average {
            let left = balance / current
            return Text(short: "≈ \(Self.time(left)) at this speed",
                        detail: String(format: "¥%.2f an hour in the last 30 minutes. ", current) + usual, low: left < 2)
        }
        let few = balance / max(busy, average), many = balance / average
        let a = Self.time(few), b = Self.time(many)
        let range = a == b ? a : few >= 3 ? "\(Int(few.rounded()))–\(b)" : "\(a) – \(b)"
        return Text(short: "≈ \(range) of work", detail: usual, low: few < 2)
    }

    private static func time(_ hours: Double) -> String {
        if hours < 1 { return "\(max(1, Int((hours * 60).rounded()))) min" }
        return hours < 3 ? String(format: "%.1f h", hours) : "\(Int(hours.rounded())) h"
    }
}

/// The outlook as it is now, read off the main thread.
@MainActor
final class OutlookModel: ObservableObject {
    static let shared = OutlookModel()
    @Published private(set) var outlook: Outlook?
    private var loading = false
    private var again = false

    private init() {
        NotificationCenter.default.addObserver(forName: TurnLog.changed, object: nil, queue: .main) { _ in
            Task { @MainActor in OutlookModel.shared.refresh() }
        }
        Task { @MainActor [weak self] in
            while let self {
                self.refresh()
                // "Right now" ends without a new record.
                try? await Task.sleep(nanoseconds: 300_000_000_000)
            }
        }
    }

    func text(balance: Double) -> Outlook.Text? { outlook?.text(balance: balance) }

    /// Several turns can end at once; one look a few seconds later is enough.
    private func refresh() {
        guard !loading else { again = true; return }
        loading = true
        Task { @MainActor in
            let now = Date()
            let new = await Task.detached {
                Outlook(TurnLog.read(from: now.addingTimeInterval(-Outlook.days * 86400), to: now.addingTimeInterval(60)), now: now)
            }.value
            if new != outlook { outlook = new }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            loading = false
            if again { again = false; refresh() }
        }
    }
}
