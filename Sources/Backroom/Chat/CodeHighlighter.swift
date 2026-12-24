import Foundation

/// Colours for code blocks: a small scanner that knows comments, strings, numbers and keywords of
/// the usual languages. An unknown language stays plain.
enum CodeHighlighter {
    enum Kind { case keyword, string, number, comment, function, type, property, added, removed }

    private struct Rules {
        var line: [String] = []
        var block: (String, String)?
        var quotes = "\"'"
        var triple = false
        /// Strings that may run over several lines.
        var long = "`"
        var words: Set<String> = []
        var anyCase = false
        var types = true
        /// `name:` and `"name":` are properties.
        var keys = false
        var variables = false
    }

    static func name(_ language: String) -> String {
        switch language.lowercased() {
        case "js", "jsx", "mjs", "cjs", "node": return "javascript"
        case "ts", "tsx": return "typescript"
        case "py", "python3": return "python"
        case "sh", "zsh", "shell", "console", "shellsession", "fish": return "bash"
        case "yml": return "yaml"
        case "rs": return "rust"
        case "golang": return "go"
        case "kt": return "kotlin"
        case "cs", "c#": return "csharp"
        case "c++", "cc", "hpp", "cxx": return "cpp"
        case "h", "objc", "objective-c", "m": return "c"
        case "htm", "xml", "svg", "vue", "plist", "xhtml": return "html"
        case "jsonc", "json5", "jsonl": return "json"
        case "scss", "less": return "css"
        case "patch": return "diff"
        case "ps1", "pwsh": return "powershell"
        case "rb": return "ruby"
        case "text", "txt", "plaintext", "plain", "none": return ""
        case let other: return other
        }
    }

    private static func set(_ words: String) -> Set<String> { Set(words.split(separator: " ").map(String.init)) }

    private static let script = "break case catch class const continue debugger default delete do else export extends false finally for from function if import in instanceof let new null of return static super switch this throw true try typeof undefined var void while yield async await get set"
    private static let cLike = "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while bool true false NULL nil self id"

    private static let rules: [String: Rules] = {
        let slash = Rules(line: ["//"], block: ("/*", "*/"))
        func with(_ base: Rules, _ words: String, _ change: (inout Rules) -> Void = { _ in }) -> Rules {
            var r = base
            r.words = set(words)
            change(&r)
            return r
        }
        return [
            "swift": with(slash, "actor any as associatedtype async await break case catch class continue convenience default defer deinit didSet do else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let mutating nil nonisolated open operator optional override private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet") { $0.triple = true; $0.quotes = "\"" },
            "javascript": with(slash, script),
            "typescript": with(slash, script + " abstract any as boolean declare enum implements interface is keyof namespace never number private protected public readonly string type unknown satisfies"),
            "java": with(slash, "abstract boolean break byte case catch char class const continue default do double else enum extends false final finally float for if implements import instanceof int interface long native new null package private protected public record return short static super switch synchronized this throw throws transient true try var void volatile while"),
            "kotlin": with(slash, "as break by class companion constructor continue data do else enum false for fun if import in init interface internal is lateinit null object open override package private protected public return sealed super suspend this throw true try typealias val var when while") { $0.triple = true },
            "csharp": with(slash, "abstract as async await base bool break byte case catch char class const continue decimal default delegate do double else enum event false finally float for foreach get if in int interface internal is lock long namespace new null object out override params private protected public readonly record ref return sealed set short static string struct switch this throw true try typeof uint ulong using var virtual void while yield"),
            "go": with(slash, "break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var bool byte error float32 float64 int int32 int64 rune string uint"),
            "rust": with(slash, "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while bool char f32 f64 i32 i64 str u8 u32 u64 usize") { $0.quotes = "\"" },
            "c": with(slash, cLike),
            "cpp": with(slash, cLike + " catch class constexpr const_cast delete explicit export final friend mutable namespace new noexcept nullptr operator override private protected public template this throw try typename using virtual"),
            "php": with(Rules(line: ["//", "#"], block: ("/*", "*/")), "abstract array as break case catch class const continue default do echo else elseif extends false final finally fn for foreach function global if implements interface isset namespace new null private protected public require require_once return static switch this throw true try use var while") { $0.variables = true },
            "python": with(Rules(line: ["#"]), "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield") { $0.triple = true },
            "ruby": with(Rules(line: ["#"]), "alias and begin break case class def do else elsif end ensure false for if in module next nil not or redo require rescue retry return self super then true undef unless until when while yield"),
            "bash": with(Rules(line: ["#"], long: "\"'`"), "case do done elif else esac exit export fi for function if in local return set shift source then trap unset until while cd echo sudo eval exec read alias") { $0.types = false; $0.variables = true },
            "powershell": with(Rules(line: ["#"], block: ("<#", "#>")), "begin break catch continue do else elseif end exit filter finally for foreach function if in param process return switch throw trap try until while") { $0.variables = true; $0.anyCase = true; $0.types = false },
            "sql": with(Rules(line: ["--"], block: ("/*", "*/")), "add all alter and as asc begin between by case check column commit constraint create default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references right rollback select set table then transaction union unique update values view when where with integer text varchar") { $0.anyCase = true; $0.types = false },
            "json": with(slash, "true false null") { $0.keys = true; $0.types = false; $0.quotes = "\"" },
            "yaml": with(Rules(line: ["#"]), "true false null yes no on off") { $0.keys = true; $0.types = false },
            "toml": with(Rules(line: ["#"]), "true false") { $0.types = false; $0.triple = true },
            "css": with(slash, "important media import keyframes supports from to") { $0.keys = true; $0.types = false },
            "dockerfile": with(Rules(line: ["#"]), "FROM RUN CMD LABEL EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD HEALTHCHECK SHELL AS") { $0.types = false; $0.variables = true },
        ]
    }()

    /// Coloured pieces, in order and without overlaps. Ranges count UTF-16 units, like NSString.
    static func pieces(_ code: String, language: String) -> [(range: NSRange, kind: Kind)] {
        let s = Array(code.utf16)
        guard s.count < 200_000 else { return [] }
        let lang = name(language)
        if lang == "diff" { return diff(s) }
        if lang == "html" { return markup(s) }
        guard let r = rules[lang] else { return [] }

        var out: [(range: NSRange, kind: Kind)] = []
        func add(_ from: Int, _ to: Int, _ k: Kind) { if to > from { out.append((NSRange(location: from, length: to - from), k)) } }
        let lineMarks = r.line.map { Array($0.utf16) }
        let blockMarks = r.block.map { (Array($0.0.utf16), Array($0.1.utf16)) }
        let quotes = Set((r.quotes + r.long).utf16), long = Set(r.long.utf16)
        func at(_ i: Int, _ mark: [UInt16]) -> Bool {
            guard i + mark.count <= s.count else { return false }
            for k in mark.indices where s[i + k] != mark[k] { return false }
            return true
        }
        /// What follows, past spaces.
        func next(_ i: Int) -> UInt16 {
            var k = i
            while k < s.count, s[k] == 32 { k += 1 }
            return k < s.count ? s[k] : 0
        }

        var i = 0
        while i < s.count {
            let c = s[i]
            if let (open, close) = blockMarks, at(i, open) {
                var k = i + open.count
                while k < s.count, !at(k, close) { k += 1 }
                k = min(s.count, k + close.count)
                add(i, k, .comment); i = k; continue
            }
            // In shell and YAML a # inside a word is no comment.
            if lineMarks.contains(where: { at(i, $0) }), c != 35 || i == 0 || s[i - 1] <= 32 {
                var k = i
                while k < s.count, s[k] != 10 { k += 1 }
                add(i, k, .comment); i = k; continue
            }
            if quotes.contains(c) {
                let three = r.triple && at(i, [c, c, c])
                var k = i + (three ? 3 : 1)
                while k < s.count {
                    if s[k] == 92 { k += 2; continue }
                    if three ? at(k, [c, c, c]) : s[k] == c { k += three ? 3 : 1; break }
                    if !three, s[k] == 10, !long.contains(c) { break }
                    k += 1
                }
                k = min(k, s.count)
                add(i, k, r.keys && next(k) == 58 ? .property : .string); i = k; continue
            }
            if r.variables, c == 36, i + 1 < s.count {
                var k = i + 1
                if s[k] == 123 { while k < s.count, s[k] != 125, s[k] != 10 { k += 1 }; k = min(s.count, k + 1) }
                else { while k < s.count, isWord(s[k]) { k += 1 } }
                add(i, k, .property); i = max(k, i + 1); continue
            }
            if c == 64, i + 1 < s.count, isLetter(s[i + 1]), r.types {
                var k = i + 1
                while k < s.count, isWord(s[k]) { k += 1 }
                add(i, k, .keyword); i = k; continue
            }
            if isDigit(c) {
                var k = i
                while k < s.count, isWord(s[k]) || (s[k] == 46 && k + 1 < s.count && isDigit(s[k + 1])) { k += 1 }
                add(i, k, .number); i = k; continue
            }
            if isLetter(c) {
                var k = i
                while k < s.count, isWord(s[k]) || (r.keys && s[k] == 45) { k += 1 }
                let word = String(decoding: s[i..<k], as: UTF16.self)
                let member = i > 0 && s[i - 1] == 46
                if r.keys, next(k) == 58 { add(i, k, .property) }
                else if !member, r.words.contains(r.anyCase ? word.lowercased() : word) { add(i, k, .keyword) }
                else if k < s.count, s[k] == 40 { add(i, k, .function) }
                else if r.types, (65...90).contains(c), s[i..<k].contains(where: { (97...122).contains($0) }) { add(i, k, .type) }
                i = k; continue
            }
            i += 1
        }
        return out
    }

    private static func isDigit(_ c: UInt16) -> Bool { (48...57).contains(c) }
    private static func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 95 || c > 127 }
    private static func isWord(_ c: UInt16) -> Bool { isLetter(c) || isDigit(c) }

    private static func diff(_ s: [UInt16]) -> [(range: NSRange, kind: Kind)] {
        var out: [(range: NSRange, kind: Kind)] = []
        var start = 0
        while start < s.count {
            let end = s[start...].firstIndex(of: 10) ?? s.count
            let range = NSRange(location: start, length: end - start)
            switch s[start] {
            case 43: out.append((range, .added))
            case 45: out.append((range, .removed))
            case 64: out.append((range, .function))
            default: break
            }
            start = end + 1
        }
        return out
    }

    private static func markup(_ s: [UInt16]) -> [(range: NSRange, kind: Kind)] {
        var out: [(range: NSRange, kind: Kind)] = []
        func add(_ from: Int, _ to: Int, _ k: Kind) { if to > from { out.append((NSRange(location: from, length: to - from), k)) } }
        var i = 0
        while i < s.count {
            guard s[i] == 60 else { i += 1; continue }
            if i + 3 < s.count, s[i + 1] == 33, s[i + 2] == 45, s[i + 3] == 45 {
                var k = i + 4
                while k < s.count, !(s[k] == 62 && s[k - 1] == 45 && s[k - 2] == 45) { k += 1 }
                k = min(s.count, k + 1)
                add(i, k, .comment); i = k; continue
            }
            var k = i + 1
            while k < s.count, s[k] == 47 || s[k] == 33 || s[k] == 63 { k += 1 }
            let tag = k
            while k < s.count, isWord(s[k]) || s[k] == 45 || s[k] == 58 { k += 1 }
            guard k > tag else { i += 1; continue }
            add(tag, k, .keyword)
            while k < s.count, s[k] != 62 {
                if s[k] == 34 || s[k] == 39 {
                    let from = k
                    k += 1
                    while k < s.count, s[k] != s[from] { k += 1 }
                    k = min(s.count, k + 1)
                    add(from, k, .string)
                } else if isLetter(s[k]) {
                    let from = k
                    while k < s.count, isWord(s[k]) || s[k] == 45 || s[k] == 58 { k += 1 }
                    add(from, k, .property)
                } else { k += 1 }
            }
            i = k
        }
        return out
    }
}
