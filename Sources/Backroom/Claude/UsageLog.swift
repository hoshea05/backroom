import Foundation

/// Estimated daily spend history (local calendar day -> CNY, from Pricing) used only for
/// the balance ETA in the info panel. Display only: no limit or cap is enforced.
enum UsageLog {
    /// Self-tests keep their made-up costs away from the real ones.
    static var file: String {
        (ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] ?? Paths.configDir) + "/backroom-usage.json"
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        // The day changes with the owner's clock, also after a flight.
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Helper calls charge from other threads.
    private static let lock = NSLock()
    /// In-memory copy so the info panel does not read the file on every redraw.
    private static var cache: [String: Double]?

    private static func loadUnlocked() -> [String: Double] {
        if let cache { return cache }
        let d = SafeFile.read([String: Double].self, from: file) ?? [:]
        cache = d
        return d
    }

    private static func saveUnlocked(_ d: [String: Double]) {
        cache = d
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(d) else { return }
        SafeFile.write(data, to: file)
    }

    /// Adds an estimated turn cost (CNY) to today's bucket.
    static func add(_ cost: Double, at date: Date = Date()) {
        guard cost > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        var d = loadUnlocked()
        let key = dayFormat.string(from: date)
        d[key] = (d[key] ?? 0) + cost
        saveUnlocked(d)
    }

    /// One balance-ETA pace estimate: the faster of today's run rate and the recent daily
    /// average, so a burst of spending today shortens the estimate the same day.
    struct Pace {
        /// CNY/day the ETA uses.
        var perDay: Double
        /// Calendar days covered by the average window (today counts as one).
        var days: Int
        /// Today's spend per elapsed day; nil in the first hour of the day.
        var todayPerDay: Double? = nil
        /// Window average, today counted by the part that has passed.
        var averagePerDay: Double? = nil
        /// True when `perDay` is today's run rate rather than the window average.
        var usesToday: Bool = false
    }

    /// Earliest part of today that today's run rate may be extrapolated from (one hour).
    private static let minimumElapsedToday = 1.0 / 24

    /// Average spend per calendar day over the last `window` days, counted from the oldest
    /// record in the window up to today (idle days count as ¥0, so the wall-clock ETA
    /// reflects real days), plus today's own run rate. The returned `perDay` is the faster
    /// of the two so a burst of spending today shortens the estimate the same day. nil when
    /// nothing was recorded in the window. `days` defaults to the log.
    static func pace(now: Date = Date(), window: Int = 7, days: [String: Double]? = nil) -> Pace? {
        let d: [String: Double]
        if let days { d = days } else { lock.lock(); d = loadUnlocked(); lock.unlock() }
        guard !d.isEmpty else { return nil }
        let cal = Calendar.current
        var oldest: Int?
        for i in 0..<window {
            guard let day = cal.date(byAdding: .day, value: -i, to: now),
                  d[dayFormat.string(from: day)] != nil else { continue }
            oldest = i
        }
        guard let oldest else { return nil }
        var sum = 0.0
        for i in 0...oldest {
            guard let day = cal.date(byAdding: .day, value: -i, to: now) else { continue }
            sum += d[dayFormat.string(from: day)] ?? 0
        }
        let todaySpend = d[dayFormat.string(from: now)] ?? 0
        // Count today by the part that has passed, not as a whole day: at the start of a day
        // (or on the first day of use) averaging a nearly empty day with full ones would halve
        // the pace and make the ETA look optimistic.
        let elapsedToday = max(now.timeIntervalSince(cal.startOfDay(for: now)) / 86400, 1.0 / 1440)
        // First day only: in the first hour there is too little of the day to extrapolate from,
        // so return nil and let the session's own burn rate answer instead.
        if oldest == 0 && elapsedToday < minimumElapsedToday { return nil }
        let average = sum / (Double(oldest) + elapsedToday)
        // Today's run rate: today's spend over the elapsed part of today. In the first hour
        // that is too noisy, so it is skipped and the window average answers alone.
        let todayRate = elapsedToday >= minimumElapsedToday ? todaySpend / elapsedToday : nil
        let usesToday = (todayRate ?? 0) > average
        let perDay = usesToday ? (todayRate ?? 0) : average
        guard perDay > 0 else { return nil }
        return Pace(perDay: perDay, days: oldest + 1,
                    todayPerDay: todayRate,
                    averagePerDay: average > 0 ? average : nil,
                    usesToday: usesToday || oldest == 0)
    }

    /// ETA to an empty balance. Prefers the recorded daily pace (wall-clock), else the
    /// current session's burn rate over its active time. Pure; `pace` comes from pace().
    static func eta(balance: Double, sessionCost: Double, activeSeconds: Double,
                    pace: Pace?) -> (text: String, detail: String)? {
        guard balance > 0 else { return nil }
        if let p = pace, p.perDay > 0 {
            return (formatETA(balance / p.perDay), detail(for: p))
        }
        guard sessionCost > 0, activeSeconds >= 60 else { return nil }
        let perHour = sessionCost / (activeSeconds / 3600)
        guard perHour > 0 else { return nil }
        return (formatETA(balance / perHour / 24) + " active",
                String(format: "at this session's pace (¥%.2f/h active)", perHour))
    }

    /// Says which pace the ETA used; when today's run rate wins, the window average it beat
    /// is shown next to it so the shorter estimate is explained.
    private static func detail(for p: Pace) -> String {
        if p.days == 1 {
            return String(format: "at ¥%.2f/day (today's pace)", p.perDay)
        }
        if p.usesToday {
            if let avg = p.averagePerDay, avg > 0 {
                return String(format: "at ¥%.2f/day (today's pace) · ¥%.2f/day %d-day avg",
                              p.perDay, avg, p.days)
            }
            return String(format: "at ¥%.2f/day (today's pace)", p.perDay)
        }
        return String(format: "at ¥%.2f/day (%d-day avg)", p.perDay, p.days)
    }

    /// "~3d 4h" / "~5h 20m" for a remaining span given in days.
    static func formatETA(_ days: Double) -> String {
        if days * 1440 < 1 { return "~1m" }
        if days >= 1 {
            let whole = Int(days)
            let h = Int((days - Double(whole)) * 24)
            return h > 0 ? "~\(whole)d \(h)h" : "~\(whole)d"
        }
        let minutes = Int(days * 1440)
        let h = minutes / 60, m = minutes % 60
        if h > 0 { return m > 0 ? "~\(h)h \(m)m" : "~\(h)h" }
        return "~\(m)m"
    }
}
