import Foundation

/// One short line for a hover tooltip. Free text (a task request, a queued message, a board quote)
/// can be hundreds of words; its full text stays where it belongs, not in a tooltip over the window.
enum TooltipText {
    /// Most characters a tooltip line takes, including the ellipsis.
    static let limit = 90

    /// The first non-empty line, stripped of Markdown, on one line and clipped to `limit` characters.
    static func short(_ text: String, fallback: String = "", limit: Int = limit) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let words = clean(line).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return fallback }
        guard words.count > limit, limit > 1 else { return words }
        return String(words.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The board's quote of the owner's words, clipped for a tooltip.
    static func quote(_ said: String?) -> String? {
        guard let said else { return nil }
        let words = short(said)
        return words.isEmpty ? nil : "You said: “\(words)”"
    }

    /// A first line without its Markdown marks: heading, quote and list markers, link targets,
    /// emphasis and code ticks.
    static func clean(_ s: String) -> String {
        var t = s
        if let links = try? NSRegularExpression(pattern: #"!?\[([^\]]*)\]\([^)]*\)"#) {
            t = links.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1")
        }
        var trimmed = t.trimmingCharacters(in: .whitespaces)
        while true {
            if let c = trimmed.first, "#>".contains(c) {
                trimmed.removeFirst()
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                trimmed.removeFirst(2)
            } else if trimmed.hasPrefix("[ ] ") || trimmed.hasPrefix("[x] ") || trimmed.hasPrefix("[X] ") {
                trimmed.removeFirst(4)
            } else if let n = trimmed.first, n.isNumber {
                let rest = trimmed.drop { $0.isNumber }
                if let p = rest.first, p == "." || p == ")", rest.dropFirst().first == " " {
                    trimmed = String(rest.dropFirst())
                } else { break }
            } else { break }
            trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        }
        t = trimmed
        for mark in ["**", "__", "~~", "`", "*"] {
            t = t.replacingOccurrences(of: mark, with: "")
        }
        if let em = try? NSRegularExpression(pattern: #"(?<!\w)_([^_]+)_(?!\w)"#) {
            t = em.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1")
        }
        return t
    }
}
