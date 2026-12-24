import Foundation

/// When to compact a long conversation automatically (checked after each finished turn).
/// "Auto" weighs what compacting costs against what it saves on the next turn:
///   compacting once ≈ re-reading the history (C, cached) + writing a summary (O, output price)
///   each later step saves re-reading (C − S) tokens, about N steps per turn.
/// It compacts when N·(C − S)·cached ≥ C·cached + O·output, i.e. C ≥ (N·S·cached + O·output) / ((N − 1)·cached).
/// Money alone says "compact early" on cheap cached input, so the result is kept between
/// 250K (summaries drop detail) and 400K or 60% of the window (long history slows every step
/// and the model loses track of early details).
enum AutoCompact {
    static let key = "autoCompact"
    static let choices: [(value: String, label: String)] = [
        ("auto", "Auto"), ("off", "Off"), ("250000", "250K"), ("400000", "400K"), ("600000", "600K"), ("800000", "800K"),
    ]
    static var setting: String { UserDefaults.standard.string(forKey: key) ?? "auto" }

    static func autoLimit(window: Int, stepsPerTurn: Double, price: Provider.Price) -> Int {
        let s = 25_000.0, o = 10_000.0
        let n = max(stepsPerTurn, 3)
        let cached = max(price.cacheHit, 0.0001)
        let breakEven = (n * s * cached + o * price.output) / ((n - 1) * cached)
        let upper = min(400_000.0, Double(window > 0 ? window : 1_000_000) * 0.6)
        return Int(min(max(breakEven, 250_000), upper))
    }

    /// nil = never compact automatically.
    static func limit(window: Int, stepsPerTurn: Double, price: Provider.Price) -> Int? {
        switch setting {
        case "off": return nil
        case "auto": return autoLimit(window: window, stepsPerTurn: stepsPerTurn, price: price)
        default: return Int(setting)
        }
    }
}
