import Foundation
import Combine

/// Which part of a conversation is laid out: the newest rows, and earlier ones a page at a time.
/// Laying out a long conversation in full blocks the main thread on every scroll step, so the
/// window stops answering. A LazyVStack is no way out: its rows could stay blank (see git log).
final class ChatWindow: ObservableObject {
    /// Rows count by the space they take, about one per tool line or 400 bytes of text. A page is
    /// more than the tallest screen shows.
    static var page = 80

    /// The first row shown. It stays the same while a reply streams, so nothing moves under the
    /// reader.
    private var firstID: String?

    static func weight(_ text: String) -> Int { 1 + text.utf8.count / 400 }

    /// Index of the first row to show. `following`: the reader is at the newest message, so rows
    /// that have piled up above can go.
    func start<Row: Identifiable>(_ rows: [Row], following: Bool, weight: (Row) -> Int) -> Int where Row.ID == String {
        guard !rows.isEmpty else { firstID = nil; return 0 }
        var sum = 0
        for i in rows.indices.reversed() {
            sum += weight(rows[i])
            if following, sum > Self.page * 2, i < rows.count - 1 { break }
            if rows[i].id == firstID { return i }
        }
        let i = Self.pageStart(rows, end: rows.count, weight: weight)
        firstID = rows[i].id
        return i
    }

    /// Show one more page above row `start`.
    func showEarlier<Row: Identifiable>(_ rows: [Row], before start: Int, weight: (Row) -> Int) where Row.ID == String {
        guard start > 0, start <= rows.count else { return }
        objectWillChange.send()
        firstID = rows[Self.pageStart(rows, end: start, weight: weight)].id
    }

    /// Back to the newest page.
    func reset() {
        objectWillChange.send()
        firstID = nil
    }

    /// First row of the page that ends before `end`; at least one row, however long it is.
    private static func pageStart<Row>(_ rows: [Row], end: Int, weight: (Row) -> Int) -> Int {
        var i = end - 1
        var sum = weight(rows[i])
        while i > 0 {
            sum += weight(rows[i - 1])
            if sum > page { break }
            i -= 1
        }
        return i
    }
}
