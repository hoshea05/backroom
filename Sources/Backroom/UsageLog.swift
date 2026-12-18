import Foundation

/// Estimated daily spend history (local calendar day -> CNY, from Pricing) used only for
/// the balance ETA in the info panel. Display only: no limit or cap is enforced.
enum UsageLog {
    static var file: String { Paths.configDir + "/backroom-usage.json" }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// In-memory copy so the info panel does not read the file on every redraw.
    private static var cache: [String: Double]?

    private static func load() -> [String: Double] {
        if let cache { return cache }
        guard let data = FileManager.default.contents(atPath: file),
              let d = try? JSONDecoder().decode([String: Double].self, from: data) else {
            cache = [:]
            return [:]
        }
        cache = d
        return d
    }

    private static func save(_ d: [String: Double]) {
        cache = d
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(d) else { return }
        try? FileManager.default.createDirectory(atPath: Paths.configDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file, contents: data)
    }

    /// Adds an estimated turn cost (CNY) to today's bucket.
    static func add(_ cost: Double, at date: Date = Date()) {
        guard cost > 0 else { return }
        var d = load()
        let key = dayFormat.string(from: date)
        d[key] = (d[key] ?? 0) + cost
        save(d)
    }

    /// Average spend per calendar day over the last `window` days, counted from the oldest
    /// record in the window up to today (idle days count as ¥0, so the wall-clock ETA
    /// reflects real days). nil when nothing was recorded in the window.
    static func dailyPace(now: Date = Date(), window: Int = 7) -> (perDay: Double, days: Int)? {
        let d = load()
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
        // Count today by the part that has passed, not as a whole day: at the start of a day
        // (or on the first day of use) averaging a nearly empty day with full ones would halve
        // the pace and make the ETA look optimistic.
        let elapsedToday = max(now.timeIntervalSince(cal.startOfDay(for: now)) / 86400, 1.0 / 1440)
        // First day only: in the first hour there is too little of the day to extrapolate from,
        // so return nil and let the session's own burn rate answer instead.
        if oldest == 0 && elapsedToday < 1.0 / 24 { return nil }
        let perDay = sum / (Double(oldest) + elapsedToday)
        return perDay > 0 ? (perDay, oldest + 1) : nil
    }

    /// ETA to an empty balance. Prefers the recorded daily pace (wall-clock), else the
    /// current session's burn rate over its active time. Pure; `pace` comes from dailyPace().
    static func eta(balance: Double, sessionCost: Double, activeSeconds: Double,
                    pace: (perDay: Double, days: Int)?) -> (text: String, detail: String)? {
        guard balance > 0 else { return nil }
        if let p = pace, p.perDay > 0 {
            let label = p.days == 1 ? "today's pace" : "\(p.days)-day avg"
            return (formatETA(balance / p.perDay), String(format: "at ¥%.2f/day (%@)", p.perDay, label))
        }
        guard sessionCost > 0, activeSeconds >= 60 else { return nil }
        let perHour = sessionCost / (activeSeconds / 3600)
        guard perHour > 0 else { return nil }
        return (formatETA(balance / perHour / 24) + " active",
                String(format: "at this session's pace (¥%.2f/h active)", perHour))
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
