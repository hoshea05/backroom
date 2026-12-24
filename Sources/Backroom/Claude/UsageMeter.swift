import Foundation

/// Turns Claude Code's running totals into what one turn used.
///
/// `modelUsage` in a `result` is a running total, and a resumed conversation goes on from the total
/// its transcript saved. That total is of earlier turns, so the first result after a resume must
/// not be charged as a whole. A process that was killed did not save, so its total can also start lower.
struct UsageMeter {
    typealias Usage = [String: [String: Any]]
    static let keys = ["inputTokens", "cacheReadInputTokens", "outputTokens"]

    /// The total of the last result, also when that came from an earlier process.
    private var last: Usage = [:]
    /// This process has not finished a turn yet.
    private var first = true

    mutating func processStarted() { first = true }

    /// What to charge for one result. `saved` reads the total the conversation was resumed with; it
    /// is only asked when Claude Code (before about 2.1.330) does not say what is new by itself.
    mutating func charge(_ result: [String: Any], saved: () -> Usage) -> Usage {
        guard let total = result["modelUsage"] as? Usage else { return [:] }
        // Claude Code may report nothing at all when it fails; the next total goes on from before.
        guard Self.keys.contains(where: { key in total.values.contains { Self.count($0, key) > 0 } }) else { return [:] }
        defer { last = total; first = false }
        let new: Usage
        if let said = result["model_usage_since_last_result"] as? Usage {
            new = said
        } else {
            new = Self.minus(total, first ? saved() : last)
        }
        guard first, !last.isEmpty else { return new }
        // The process before this one was stopped during a turn, which had no result: its use is
        // in the total this one started with, on top of the last result.
        let start = Self.minus(total, new)
        let goesOn = last.allSatisfy { model, u in
            Self.keys.allSatisfy { Self.count(start[model], $0) >= Self.count(u, $0) }
        }
        return goesOn ? Self.minus(total, last) : new
    }

    private static func count(_ u: [String: Any]?, _ key: String) -> Double { (u?[key] as? Double) ?? 0 }

    /// A total that is lower than before was started again, so all of it is new.
    private static func minus(_ total: Usage, _ before: Usage) -> Usage {
        var out: Usage = [:]
        for (model, u) in total {
            var d: [String: Any] = [:]
            for key in keys {
                let now = count(u, key), then = count(before[model], key)
                d[key] = now >= then ? now - then : now
            }
            out[model] = d
        }
        return out
    }

    /// The total Claude Code saved in a transcript when it last stopped; empty if there is none.
    static func savedTotal(_ file: String?) -> Usage {
        guard let file, let data = try? Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe),
              let start = data.range(of: Data(#"{"type":"cost-state""#.utf8), options: .backwards)?.lowerBound
        else { return [:] }
        let line = data[start...].prefix { $0 != 0x0A }
        let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
        return (o?["modelUsage"] as? Usage) ?? [:]
    }
}
