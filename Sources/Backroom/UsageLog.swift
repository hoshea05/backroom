import Foundation

/// Estimated daily spend history (local calendar day -> CNY, from Pricing) used only for
/// the balance ETA in the info panel. Display only: no limit or cap is enforced.
///
/// Spend from other Backrooms on the tailnet is merged in: every host/ping exposes its raw
/// local daily map (`days()`), each machine keeps the other machines' maps in
/// `backroom-usage-peers.json`, and `combinedDays()` sums local + peers so the pace/ETA is
/// one shared calculation whichever machine you look at. Peers never exchange merged totals
/// (that would double count).
enum UsageLog {
    static var file: String { Paths.configDir + "/backroom-usage.json" }
    static var peersFile: String { Paths.configDir + "/backroom-usage-peers.json" }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // Guarded by `lock`: /ping reads on the host connection queue while the app writes.
    private static let lock = NSLock()
    /// In-memory copy so the info panel does not read the file on every redraw.
    private static var cache: [String: Double]?
    private static var peerCache: [String: [String: Double]]?

    private static func loadUnlocked() -> [String: Double] {
        if let cache { return cache }
        guard let data = FileManager.default.contents(atPath: file),
              let d = try? JSONDecoder().decode([String: Double].self, from: data) else {
            cache = [:]
            return [:]
        }
        cache = d
        return d
    }

    private static func saveUnlocked(_ d: [String: Double]) {
        cache = d
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(d) else { return }
        try? FileManager.default.createDirectory(atPath: Paths.configDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file, contents: data)
    }

    private static func loadPeersUnlocked() -> [String: [String: Double]] {
        if let peerCache { return peerCache }
        guard let data = FileManager.default.contents(atPath: peersFile),
              let d = try? JSONDecoder().decode([String: [String: Double]].self, from: data) else {
            peerCache = [:]
            return [:]
        }
        peerCache = d
        return d
    }

    private static func savePeersUnlocked(_ d: [String: [String: Double]]) {
        peerCache = d
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(d) else { return }
        try? FileManager.default.createDirectory(atPath: Paths.configDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: peersFile, contents: data)
    }

    /// This machine's own daily spend (raw, never merged). Sent in /ping and host state.
    static func days() -> [String: Double] {
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked()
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

    /// Reads a peer's daily map from JSON (`{ "2026-12-18": 1.2 }`), dropping bad entries.
    static func parseDays(_ value: Any?) -> [String: Double]? {
        guard let raw = value as? [String: Any] else { return nil }
        var out: [String: Double] = [:]
        for (k, v) in raw {
            if let n = v as? Double { out[k] = n }
            else if let n = v as? Int { out[k] = Double(n) }
            else if let n = v as? NSNumber { out[k] = n.doubleValue }
        }
        return out
    }

    /// Stores the last seen raw daily map of another machine (keyed by its Tailscale id).
    /// No-op when unchanged so the file is not rewritten on every 15 s poll.
    @discardableResult
    static func mergePeer(_ id: String, days: [String: Double]) -> Bool {
        guard !id.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        var peers = loadPeersUnlocked()
        if let old = peers[id], old == days { return false }
        peers[id] = days
        savePeersUnlocked(peers)
        return true
    }

    /// Local daily spend plus every known peer's daily spend, summed per day.
    static func combinedDays() -> [String: Double] {
        lock.lock()
        defer { lock.unlock() }
        var sum = loadUnlocked()
        for (_, days) in loadPeersUnlocked() {
            for (day, cost) in days { sum[day] = (sum[day] ?? 0) + cost }
        }
        return sum
    }

    /// Average spend per calendar day over the last `window` days, counted from the oldest
    /// record in the window up to today (idle days count as ¥0, so the wall-clock ETA
    /// reflects real days). nil when nothing was recorded in the window.
    /// `days` defaults to this machine's own log; pass `combinedDays()` for the shared pace.
    static func dailyPace(now: Date = Date(), window: Int = 7, days: [String: Double]? = nil) -> (perDay: Double, days: Int)? {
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

    /// The shared pace across this machine and every known peer.
    static func combinedPace(now: Date = Date(), window: Int = 7) -> (perDay: Double, days: Int)? {
        dailyPace(now: now, window: window, days: combinedDays())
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
