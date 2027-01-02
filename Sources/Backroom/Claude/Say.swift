import Foundation

/// What Backroom itself adds to a message for an agent is in the language the owner writes in, so that a
/// message is not half Chinese and half English. Names of files, commands and buttons stay as they are.
struct Say {
    var chinese = false

    static let english = Say()
    /// For when there are no words of the owner yet.
    static var system: Say { Say(chinese: (Locale.preferredLanguages.first ?? "").hasPrefix("zh")) }

    func callAsFunction(_ english: String, _ chinese: String) -> String { self.chinese ? chinese : english }
}

extension Say {
    /// As the owner wrote lately: one message in Chinese is enough, the others can be a log or an "ok".
    init(_ texts: [String]) { self.init(chinese: texts.contains(where: Say.isChinese)) }
    init(_ text: String) { self.init([text]) }

    /// The language of a conversation, by what the owner wrote last in it.
    init(_ items: [ChatItem]) {
        let words = items.reversed().lazy.compactMap { item -> String? in
            if case .user(_, let text, _, _) = item { return text.isEmpty ? nil : text }
            return nil
        }.prefix(5)
        self = words.isEmpty ? .system : Say(Array(words))
    }

    /// Chinese with names of code in it counts; English with a Chinese name, or Japanese, does not.
    static func isChinese(_ text: String) -> Bool {
        var han = 0, latin = 0
        for c in text.unicodeScalars.prefix(4000) {
            switch c.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
            case 0x3040...0x30FF: return false
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            default: break
            }
        }
        return han > 0 && han * 10 >= latin
    }
}
