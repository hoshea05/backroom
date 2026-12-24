import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// GitHub Markdown as a small tree, parsed with cmark (the parser GitHub uses).
indirect enum MDBlock: Equatable {
    case paragraph([MDInline])
    case heading(Int, [MDInline])
    case code(language: String, String)
    case quote([MDBlock])
    /// `start` is nil for bullets.
    case list(start: Int?, tight: Bool, [MDItem])
    /// The first row is the header.
    case table([MDAlign], [[[MDInline]]])
    case rule
}

struct MDItem: Equatable {
    var checked: Bool?
    var blocks: [MDBlock]
}

enum MDAlign { case left, center, right }

indirect enum MDInline: Equatable {
    case text(String), code(String), lineBreak
    case strong([MDInline]), emphasis([MDInline]), strike([MDInline])
    case link(String, [MDInline])
    case image(String, alt: String)
}

enum MarkdownParser {
    static func parse(_ text: String) -> [MDBlock] { topLevel(text).map(\.block) }

    /// The blocks and the lines they start on, counted from 0.
    static func topLevel(_ text: String) -> [(line: Int, block: MDBlock)] {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return [] }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink", "tasklist"] {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        let text = helpStrong(text)
        cmark_parser_feed(parser, text, text.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return [] }
        defer { cmark_node_free(document) }
        return children(document).compactMap { node in block(node).map { (line: Int(cmark_node_get_start_line(node)) - 1, block: $0) } }
    }

    private typealias Node = UnsafeMutablePointer<cmark_node>

    private static func children(_ node: Node) -> [Node] {
        var out: [Node] = []
        var next = cmark_node_first_child(node)
        while let n = next { out.append(n); next = cmark_node_next(n) }
        return out
    }

    private static func kind(_ node: Node) -> String { String(cString: cmark_node_get_type_string(node)) }
    private static func literal(_ node: Node) -> String { cmark_node_get_literal(node).map(clean) ?? "" }
    private static func url(_ node: Node) -> String { cmark_node_get_url(node).map(clean) ?? "" }

    private static func blocks(in node: Node) -> [MDBlock] { children(node).compactMap(block) }

    private static func block(_ node: Node) -> MDBlock? {
        switch kind(node) {
        case "paragraph": return .paragraph(inlines(in: node))
        case "heading": return .heading(Int(cmark_node_get_heading_level(node)), inlines(in: node))
        case "code_block":
            let info = cmark_node_get_fence_info(node).map { String(cString: $0) } ?? ""
            var code = literal(node)
            while code.hasSuffix("\n") { code.removeLast() }
            return .code(language: info.split(whereSeparator: { $0 == " " || $0 == "{" || $0 == "," }).first.map(String.init) ?? "", code)
        case "html_block": return .paragraph([.text(literal(node).trimmingCharacters(in: .whitespacesAndNewlines))])
        case "block_quote": return .quote(blocks(in: node))
        case "thematic_break": return .rule
        case "list":
            let ordered = cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
            let items = children(node).map { item in
                task(MDItem(checked: kind(item) == "tasklist" ? cmark_gfm_extensions_get_tasklist_item_checked(item) : nil,
                            blocks: blocks(in: item)))
            }
            return .list(start: ordered ? Int(cmark_node_get_list_start(node)) : nil,
                         tight: cmark_node_get_list_tight(node) != 0, items)
        case "table":
            let count = Int(cmark_gfm_extensions_get_table_columns(node))
            let marks = cmark_gfm_extensions_get_table_alignments(node)
            let aligns = (0..<count).map { i -> MDAlign in
                switch marks?[i] {
                case UInt8(ascii: "c"): return .center
                case UInt8(ascii: "r"): return .right
                default: return .left
                }
            }
            return .table(aligns, children(node).map { row in children(row).map { inlines(in: $0) } })
        default: return nil
        }
    }

    /// cmark misses the box of a task that starts inside another list item.
    private static func task(_ item: MDItem) -> MDItem {
        guard item.checked == nil, case .paragraph(let content)? = item.blocks.first,
              case .text(let s)? = content.first else { return item }
        for (mark, checked) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where s.hasPrefix(mark) {
            let rest = [MDInline.text(String(s.dropFirst(4)))] + content.dropFirst()
            return MDItem(checked: checked, blocks: [.paragraph(rest)] + item.blocks.dropFirst())
        }
        return item
    }

    private static func inlines(in node: Node) -> [MDInline] {
        var out: [MDInline] = []
        for n in children(node) {
            switch kind(n) {
            case "text": append(literal(n), to: &out)
            case "softbreak": softBreak(before: cmark_node_next(n).map(literal) ?? "", in: &out)
            case "linebreak": out.append(.lineBreak)
            case "code": out.append(.code(literal(n)))
            case "html_inline":
                let tag = literal(n)
                if tag.lowercased().hasPrefix("<br") { out.append(.lineBreak) } else { append(tag, to: &out) }
            case "emph": out.append(.emphasis(inlines(in: n)))
            case "strong": out.append(.strong(inlines(in: n)))
            case "strikethrough": out.append(.strike(inlines(in: n)))
            case "link": out.append(.link(url(n), inlines(in: n)))
            case "image": out.append(.image(url(n), alt: plain(inlines(in: n))))
            default: break
            }
        }
        return out
    }

    private static func append(_ s: String, to out: inout [MDInline]) {
        if case .text(let old) = out.last { out[out.count - 1] = .text(old + s) } else { out.append(.text(s)) }
    }

    /// A line break in the source is a space, except between Chinese or Japanese characters.
    private static func softBreak(before next: String, in out: inout [MDInline]) {
        if case .text(let old) = out.last, let a = old.unicodeScalars.last, let b = next.unicodeScalars.first,
           isCJK(a), isCJK(b) { return }
        append(" ", to: &out)
    }

    private static func isCJK(_ s: Unicode.Scalar) -> Bool {
        (0x3000...0x30FF).contains(s.value) || (0x3400...0x9FFF).contains(s.value)
            || (0xF900...0xFAFF).contains(s.value) || (0xFF00...0xFFEF).contains(s.value)
    }

    static func plain(_ nodes: [MDInline]) -> String {
        nodes.map { node -> String in
            switch node {
            case .text(let s), .code(let s): return s
            case .lineBreak: return "\n"
            case .strong(let c), .emphasis(let c), .strike(let c), .link(_, let c): return plain(c)
            case .image(_, let alt): return alt
            }
        }.joined()
    }

    /// CommonMark leaves the stars in `**注意：**请看`: between punctuation and a letter it expects a
    /// space, which Chinese does not have. An invisible stand-in for that space goes there before
    /// parsing and is taken out of every literal again.
    private static let gap: Character = "\u{2E31}"

    private static func helpStrong(_ text: String) -> String {
        guard text.contains("**"), text.unicodeScalars.contains(where: isCJK) else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard line.contains("**") else { return String(line) }
            let c = Array(line)
            var out = "", i = 0, open = false
            func cjk(_ ch: Character?) -> Bool { ch.map { $0.isLetter && isCJK($0.unicodeScalars.first!) } ?? false }
            func mark(_ ch: Character?) -> Bool { ch.map { $0.isPunctuation || $0.isSymbol } ?? false }
            while i < c.count {
                if c[i] == "\\", i + 1 < c.count { out.append(c[i]); out.append(c[i + 1]); i += 2; continue }
                if c[i] == "`" {
                    var n = 1
                    while i + n < c.count, c[i + n] == "`" { n += 1 }
                    // Past the end of the code, if it ends on this line.
                    var k = i + n, end = i + n
                    while k < c.count {
                        var m = 0
                        while k + m < c.count, c[k + m] == "`" { m += 1 }
                        if m == n { end = k + m; break }
                        k += max(m, 1)
                    }
                    out += String(c[i..<end]); i = end; continue
                }
                var stars = 0
                while i + stars < c.count, c[i + stars] == "*" { stars += 1 }
                guard stars > 0 else { out.append(c[i]); i += 1; continue }
                let run = String(repeating: "*", count: stars)
                let before = i > 0 ? c[i - 1] : nil, after = i + stars < c.count ? c[i + stars] : nil
                if stars != 2 { out += run }
                else if !open { out += (cjk(before) && mark(after) ? String(gap) : "") + run; open = true }
                else { out += run + (mark(before) && cjk(after) ? String(gap) : ""); open = false }
                i += stars
            }
            return out
        }.joined(separator: "\n")
    }

    private static func clean(_ s: UnsafePointer<CChar>) -> String {
        let s = String(cString: s)
        return s.contains(gap) ? s.filter { $0 != gap } : s
    }
}
