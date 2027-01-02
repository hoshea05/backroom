import Foundation

/// Counts the time a conversation is at work: not while it waits for the owner's answer, and not
/// between a stopped turn and the next one.
struct WorkClock {
    private var total = 0.0
    private var since: Date?
    private var asking = false

    mutating func start(_ now: Date = Date()) { if since == nil, !asking { since = now } }

    mutating func stop(_ now: Date = Date()) {
        if let since { total += max(now.timeIntervalSince(since), 0) }
        since = nil
        asking = false
    }

    /// The owner has to answer first. Only a conversation at work goes on afterwards.
    mutating func ask(_ now: Date = Date()) {
        guard since != nil else { return }
        stop(now)
        asking = true
    }

    mutating func answer(_ now: Date = Date()) {
        guard asking else { return }
        asking = false
        since = now
    }

    /// The seconds so far, and begins again. `goesOn`: something is still at work.
    mutating func take(goesOn: Bool, _ now: Date = Date()) -> Double {
        stop(now)
        defer { total = 0 }
        if goesOn { since = now }
        return total
    }
}
