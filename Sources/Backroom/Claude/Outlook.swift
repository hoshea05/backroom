import Foundation

/// How long the balance lasts. Money goes in bursts: in a week of real records 4 hours took half of
/// it. So it is counted in hours of work, not in days, as a range from a busy hour to an average one;
/// and when the last half hour of work was dearer than usual, by that speed.
///
/// The clock runs only while an agent works: time in which nothing was at work is taken out, also
/// between two turns of the same hour, so being idle never changes the numbers. Agents at work at
/// the same time share the clock.
struct Outlook: Equatable {
    /// CNY per hour of work: on average, in a busy hour (one in ten is dearer), and in the dearest one.
    var average = 0.0
    var busy = 0.0
    var dearest = 0.0
    /// CNY per hour in the last half hour of work, however long ago that was. A turn counts once it
    /// has ended, so this runs a little late.
    var current = 0.0

    struct Text: Equatable {
        /// A few words, e.g. "≈ 5–17 h of work".
        let short: String
        /// What that means, in one sentence.
        let note: String
        let detail: String
        /// It could be gone within two hours.
        let low: Bool
    }

    static let days = 14.0
    private static let hour = 3600.0
    /// What counts as the latest speed.
    private static let latest = 1800.0

    /// nil until there are a few hours of work to go by.
    init?(_ records: [TurnRecord], now: Date = Date()) {
        let from = now.addingTimeInterval(-Self.days * 86400)
        // Every turn adds its speed where it starts and takes it away where it ends.
        var marks: [(at: Double, speed: Double, turns: Int)] = []
        for r in records where r.deepSeek && r.end > from && r.end <= now.addingTimeInterval(60) {
            let end = r.end.timeIntervalSince1970, length = r.working
            marks.append((end - length, r.cost / length, 1))
            marks.append((end, -r.cost / length, -1))
        }
        marks.sort { $0.at < $1.at }
        // Stretches of work, oldest first, with what was idle between them left out.
        var stretches: [(seconds: Double, cost: Double)] = []
        var speed = 0.0, turns = 0
        for (i, m) in marks.enumerated() {
            if turns > 0 { stretches.append((m.at - marks[i - 1].at, speed * (m.at - marks[i - 1].at))) }
            turns += m.turns
            speed = turns == 0 ? 0 : speed + m.speed
        }
        let worked = stretches.reduce(0) { $0 + $1.seconds }
        guard worked >= 3 * Self.hour else { return nil }
        average = stretches.reduce(0) { $0 + $1.cost } / worked * Self.hour

        // From the newest back: the last half hour, and whole hours of work.
        func pieces(of size: Double) -> [Double] {
            var out: [Double] = [], seconds = 0.0, cost = 0.0
            for s in stretches.reversed() where s.seconds > 0 {
                var left = s.seconds
                while left > 0 {
                    let part = min(left, size - seconds)
                    seconds += part
                    cost += s.cost * part / s.seconds
                    left -= part
                    if seconds >= size - 0.001 { out.append(cost / size * Self.hour); seconds = 0; cost = 0 }
                }
            }
            return out
        }
        current = pieces(of: Self.latest).first ?? average
        let hours = pieces(of: Self.hour).sorted()
        guard let last = hours.last else { return nil }
        busy = hours[Int((Double(hours.count - 1) * 0.9).rounded())]
        dearest = last
    }

    func text(balance: Double) -> Text? {
        guard balance > 0, average > 0 else { return nil }
        let usual = String(format: "An hour of work costs about ¥%.2f on average and ¥%.2f when it is busy; the dearest of the last %.0f days cost ¥%.2f. An estimate, not a limit.",
                           average, busy, Self.days, dearest)
        // A hair above the average is not a burst.
        if current > average * 1.1 {
            let left = balance / current
            return Text(short: "≈ \(Self.time(left)) at this speed",
                        note: "Working time only, at the speed of your last 30 minutes of work. Idle time doesn’t count.",
                        detail: String(format: "¥%.2f an hour in the last 30 minutes of work. ", current) + usual, low: left < 2)
        }
        let few = balance / max(busy, average), many = balance / average
        let a = Self.time(few), b = Self.time(many)
        let range = a == b ? a : few >= 3 ? "\(Int(few.rounded()))–\(b)" : "\(a) – \(b)"
        return Text(short: "≈ \(range) of work", note: "Working time only: less when it is busy, more on average. Idle time doesn’t count.",
                    detail: usual, low: few < 2)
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
                // The oldest days drop out without a new record.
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
