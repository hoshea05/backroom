import AppKit

/// Colours of rendered Markdown. They follow light and dark mode by themselves.
enum MDColor {
    static let text = dynamic(0x1D1D1F, 0xE9EDF8)
    static let quiet = dynamic(0x6E6E73, 0xA3AEC9)
    static let line = dynamic(0xD8D8D4, 0xFFFFFF, darkAlpha: 0.16)
    static let code = dynamic(0x9B2C2C, 0xF5A3A3)
    static let codeFill = dynamic(0xF3F2EF, 0xFFFFFF, darkAlpha: 0.10)
    static let blockFill = dynamic(0xF8F8F6, 0xFFFFFF, darkAlpha: 0.06)
    static let link = dynamic(0x2563C9, 0x8AB4FF)
    static let tick = dynamic(0xFFFFFF, 0x111A30)

    static func of(_ kind: CodeHighlighter.Kind) -> NSColor { syntax[kind] ?? text }
    private static let syntax: [CodeHighlighter.Kind: NSColor] = [
        .keyword: dynamic(0xA626A4, 0xC792EA), .string: dynamic(0x3E8A3D, 0xA5D6A0),
        .number: dynamic(0x986801, 0xE0A871), .comment: dynamic(0x8E9096, 0x7F89A6),
        .function: dynamic(0x3069D6, 0x82AAFF), .type: dynamic(0xA86A00, 0xEBCB8B),
        .property: dynamic(0xC4453A, 0xF07F87), .added: dynamic(0x2F7D32, 0x9CD69A), .removed: dynamic(0xC0392B, 0xF28B82),
    ]

    private static func dynamic(_ light: UInt32, _ dark: UInt32, darkAlpha: CGFloat = 1) -> NSColor {
        func color(_ hex: UInt32, _ alpha: CGFloat) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        let l = color(light, 1), d = color(dark, darkAlpha)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l }
    }
}

extension NSAttributedString.Key {
    /// Inline code: gets a rounded background.
    static let mdCode = NSAttributedString.Key("backroom.code")
    /// Quoted text: x positions of the bars at its left, as [CGFloat].
    static let mdQuote = NSAttributedString.Key("backroom.quote")
    /// A list marker that is drawn, as an MDMarker number.
    static let mdMarker = NSAttributedString.Key("backroom.marker")
}

/// Markers of lists. Drawn, because the system's glyphs differ in size and height; copied as text.
enum MDMarker: Int {
    case disc, ring, square, open, done
    var text: String { ["•", "◦", "▪", "☐", "☑"][rawValue] }
}

/// The columns of a table. Their widths depend on how wide the chat is.
final class MDTable {
    let table = NSTextTable()
    var blocks: [(column: Int, block: NSTextTableBlock)] = []
    /// Width of each column's longest cell on one line.
    var natural: [CGFloat] = []
    static let padding: CGFloat = 10
    private var fitted: CGFloat = 0

    /// Columns take what their text needs; the widest ones share what is missing or left over.
    /// Returns false if nothing changed.
    func fit(_ width: CGFloat) -> Bool {
        guard width != fitted, !natural.isEmpty else { return false }
        fitted = width
        let room = max(width - CGFloat(natural.count) * 2 * Self.padding, 40)
        var widths = natural
        let sum = natural.reduce(0, +)
        if sum <= room {
            widths = natural.map { $0 + (room - sum) * $0 / max(sum, 1) }
        } else {
            var left = room, wide = Set(natural.indices)
            while let small = wide.first(where: { natural[$0] <= left / CGFloat(wide.count) }) {
                left -= natural[small]
                wide.remove(small)
            }
            for i in wide { widths[i] = left / CGFloat(wide.count) }
        }
        widths = widths.map { $0.rounded(.down) }
        if let last = widths.indices.last { widths[last] += (room - widths.reduce(0, +)).rounded(.down) }
        for (column, block) in blocks { block.setContentWidth(widths[column], type: .absoluteValueType) }
        return true
    }
}

/// A piece of a rendered message. Prose stays together, so it can be selected as one.
struct MDPart {
    enum Content {
        case text(NSAttributedString)
        case table(NSAttributedString, MDTable)
        case code(language: String, NSAttributedString)
        case image(URL)
        case rule
    }
    var content: Content
    /// Space at its left, for code inside a list.
    var indent: CGFloat = 0
}

private extension MDBlock {
    /// Is always a part of its own.
    var standsAlone: Bool {
        switch self {
        case .code, .table, .rule: return true
        default: return false
        }
    }
}

/// Turns Markdown into attributed text and code blocks.
struct MarkdownText {
    private final class Box { let parts: [MDPart]; init(_ p: [MDPart]) { parts = p } }
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 300
        c.totalCostLimit = 2_000_000   // characters: a reply that grows adds one entry per step
        return c
    }()

    static func parts(_ text: String, size: CGFloat, base: URL? = nil) -> [MDPart] {
        let key = "\(size)|\(base?.path ?? "")|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.parts }
        let parts = grown(text, size: size, base: base) ?? whole(text, size: size, base: base).parts
        cache.setObject(Box(parts), forKey: key, cost: key.length)
        return parts
    }

    /// Everything at once, without what is remembered from before.
    static func whole(_ text: String, size: CGFloat, base: URL?) -> (parts: [MDPart], done: (line: Int, parts: Int)?) {
        var m = MarkdownText(size: size, base: base)
        let blocks = MarkdownParser.topLevel(text)
        var done: (line: Int, parts: Int)?
        for (i, block) in blocks.enumerated() {
            if m.run.length > 6000 { m.flush() }
            // Between two parts, and the block after it is complete too: this cannot change any more.
            if i > 0, i < blocks.count - 1, m.run.length == 0 || block.block.standsAlone { m.flush(); done = (block.line, m.parts.count) }
            m.add([block.block], Place())
        }
        m.flush()
        return (m.parts, done)
    }

    // MARK: Replies that grow

    /// The finished beginning of a reply that is being written. Only the rest is parsed again, and
    /// the views of the beginning see the same objects, so they have nothing to do.
    private struct Beginning { var size: CGFloat, base: URL?, text: [UInt8], parts: [MDPart] }
    private static var beginnings: [Beginning] = []
    private static let lock = NSLock()

    private static func grown(_ text: String, size: CGFloat, base: URL?) -> [MDPart]? {
        // A link target further down can change what is above it.
        guard text.utf8.count > 1000, !text.contains("]: "), !text.utf8.contains(0x0D) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let bytes = Array(text.utf8)
        let i = beginnings.lastIndex { $0.size == size && $0.base == base && bytes.starts(with: $0.text) }
        var known = i.map { beginnings.remove(at: $0) } ?? Beginning(size: size, base: base, text: [], parts: [])
        let rest = bytes[known.text.count...]
        let new = whole(String(decoding: rest, as: UTF8.self), size: size, base: base)
        let all = known.parts + new.parts
        if let done = new.done {
            var line = 0, end = rest.startIndex
            while end < rest.endIndex, line < done.line { if rest[end] == 0x0A { line += 1 }; end += 1 }
            known.text = Array(bytes[..<end])
            known.parts += new.parts.prefix(done.parts)
        }
        if !known.text.isEmpty {
            beginnings.append(known)
            if beginnings.count > 6 { beginnings.removeFirst() }
        }
        return all
    }

    /// Where a block is: its indent and the quotes around it.
    private struct Place {
        var indent: CGFloat = 0
        var bars: [CGFloat] = []
        var depth = 0
        /// List marker for the next paragraph, and where its text starts.
        var marker: String?
        var drawn: MDMarker?
        var spacing: CGFloat = 10
    }

    private let size: CGFloat
    private let base: URL?
    private var parts: [MDPart] = []
    private var run = NSMutableAttributedString()

    private init(size: CGFloat, base: URL?) { self.size = size; self.base = base }

    private var lineHeight: CGFloat { (size * 1.6).rounded() }

    // MARK: Blocks

    private mutating func add(_ blocks: [MDBlock], _ place: Place) {
        var place = place
        for block in blocks {
            switch block {
            case .paragraph(let content):
                if let picture = picture(content), place.marker == nil {
                    flush()
                    parts.append(MDPart(content: .image(picture), indent: place.indent))
                } else {
                    paragraph(content, place)
                }
            case .heading(let level, let content):
                paragraph(content, place, heading: level)
            case .code(let language, let code):
                if place.marker != nil { paragraph([], place) }
                flush()
                parts.append(MDPart(content: .code(language: CodeHighlighter.name(language), Self.code(code, language, size)),
                                    indent: place.indent))
            case .quote(let inner):
                var p = place
                p.bars.append(place.indent)
                p.indent += 16
                add(inner, p)
            case .rule:
                flush()
                parts.append(MDPart(content: .rule, indent: place.indent))
            case .list(let start, let tight, let items):
                list(start, tight, items, place)
            case .table(let aligns, let rows):
                flush()
                table(aligns, rows, place)
            }
            place.marker = nil
        }
    }

    private mutating func list(_ start: Int?, _ tight: Bool, _ items: [MDItem], _ place: Place) {
        // A list that opens a list item: the outer marker keeps a line of its own.
        if place.marker != nil { paragraph([], place) }
        let last = (start ?? 0) + items.count - 1
        let width = start == nil ? size * 1.5 : max(size * 1.7, CGFloat(String(last).count) * size * 0.62 + size * 0.95)
        for (i, item) in items.enumerated() {
            var p = place
            p.indent += width
            p.depth += 1
            p.spacing = tight ? 4 : 8
            if let checked = item.checked { p.drawn = checked ? .done : .open }
            else { p.drawn = start == nil ? MDMarker(rawValue: min(place.depth, 2)) : nil }
            p.marker = p.drawn?.text ?? "\((start ?? 1) + i)."
            p.marker! += "\t"
            // Where the marker goes is the indent of the list itself.
            markerIndent = place.indent
            if item.blocks.isEmpty { paragraph([], p) } else { add(item.blocks, p) }
        }
        endSpacing(place.depth == 0 ? 10 : place.spacing)
    }

    private var markerIndent: CGFloat = 0

    private mutating func paragraph(_ content: [MDInline], _ place: Place, heading: Int? = nil) {
        // Very long text is cut into a few views, so none of them is taller than a layer can be.
        if run.length > 6000 { flush() }
        let style = NSMutableParagraphStyle()
        var font = NSFont.systemFont(ofSize: size)
        var height = lineHeight
        style.paragraphSpacing = place.spacing
        if let heading {
            let scale: CGFloat = [1.55, 1.3, 1.13, 1, 1, 1][min(max(heading, 1), 6) - 1]
            font = .systemFont(ofSize: (size * scale).rounded(), weight: heading <= 2 ? .bold : .semibold)
            height = (size * scale * 1.4).rounded()
            style.paragraphSpacing = 6
            if run.length > 0 { style.paragraphSpacingBefore = heading <= 2 ? 12 : 8 }
        }
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.headIndent = place.indent
        style.firstLineHeadIndent = place.indent
        var look = Look(font: font, color: place.bars.isEmpty ? MDColor.text : MDColor.quiet)
        let line = NSMutableAttributedString()
        if let marker = place.marker {
            style.firstLineHeadIndent = markerIndent
            style.tabStops = [NSTextTab(textAlignment: .left, location: place.indent)]
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: look.color]
            if let drawn = place.drawn {
                a[.foregroundColor] = NSColor.clear
                a[.mdMarker] = drawn.rawValue
            }
            line.append(NSAttributedString(string: marker, attributes: a))
        }
        if !place.bars.isEmpty { look.extra[.mdQuote] = place.bars }
        append(content, look, to: line)
        close(line, style, place)
    }

    private mutating func close(_ line: NSMutableAttributedString, _ style: NSParagraphStyle, _ place: Place) {
        if run.length > 0 {
            // The line end belongs to the paragraph before it.
            run.append(NSAttributedString(string: "\n", attributes: run.attributes(at: run.length - 1, effectiveRange: nil)
                .filter { $0.key != .mdCode && $0.key != .link && $0.key != .mdMarker }))
        }
        if line.length == 0 { line.append(NSAttributedString(string: "\u{200B}", attributes: [.font: NSFont.systemFont(ofSize: size)])) }
        let all = NSRange(location: 0, length: line.length)
        line.addAttribute(.paragraphStyle, value: style, range: all)
        if !place.bars.isEmpty { line.addAttribute(.mdQuote, value: place.bars, range: all) }
        run.append(line)
    }

    /// Space after what was added last.
    private mutating func endSpacing(_ space: CGFloat) {
        guard run.length > 0 else { return }
        let range = (run.string as NSString).paragraphRange(for: NSRange(location: run.length - 1, length: 1))
        guard let old = run.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
              old.textBlocks.isEmpty, let style = old.mutableCopy() as? NSMutableParagraphStyle else { return }
        style.paragraphSpacing = space
        run.addAttribute(.paragraphStyle, value: style, range: range)
    }

    private mutating func flush() {
        guard run.length > 0 else { return }
        endSpacing(0)
        parts.append(MDPart(content: .text(run)))
        run = NSMutableAttributedString()
    }

    private mutating func table(_ aligns: [MDAlign], _ rows: [[[MDInline]]], _ place: Place) {
        let info = MDTable()
        let table = info.table
        table.numberOfColumns = max(aligns.count, 1)
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.collapsesBorders = true
        info.natural = Array(repeating: 24, count: table.numberOfColumns)
        let out = NSMutableAttributedString()
        for (r, row) in rows.enumerated() {
            for c in 0..<table.numberOfColumns {
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                for (edge, space) in [(NSRectEdge.minX, MDTable.padding), (.maxX, MDTable.padding), (.minY, 5), (.maxY, 8)] {
                    block.setWidth(space, type: .absoluteValueType, for: .padding, edge: edge)
                }
                block.setWidth(r < rows.count - 1 ? 1 : 0, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(MDColor.line)
                block.verticalAlignment = .topAlignment
                info.blocks.append((c, block))
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.minimumLineHeight = (size * 1.45).rounded()
                style.maximumLineHeight = style.minimumLineHeight
                if c < aligns.count { style.alignment = aligns[c] == .center ? .center : aligns[c] == .right ? .right : .left }
                let cell = NSMutableAttributedString()
                let font = NSFont.systemFont(ofSize: size * 0.95, weight: r == 0 ? .semibold : .regular)
                append(c < row.count ? row[c] : [], Look(font: font, color: MDColor.text), to: cell)
                info.natural[c] = max(info.natural[c], ceil(cell.size().width) + 2)
                cell.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                out.append(cell)
            }
        }
        parts.append(MDPart(content: .table(out, info), indent: place.indent))
    }

    // MARK: Inlines

    private struct Look {
        var font: NSFont
        var color: NSColor
        var extra: [NSAttributedString.Key: Any] = [:]
        var attributes: [NSAttributedString.Key: Any] {
            extra.merging([.font: font, .foregroundColor: color]) { a, _ in a }
        }
    }

    private func append(_ nodes: [MDInline], _ look: Look, to out: NSMutableAttributedString) {
        for node in nodes {
            switch node {
            case .text(let s): out.append(NSAttributedString(string: s, attributes: look.attributes))
            case .lineBreak: out.append(NSAttributedString(string: "\u{2028}", attributes: look.attributes))
            case .code(let s):
                var a = look.attributes
                let bold = NSFontManager.shared.traits(of: look.font).contains(.boldFontMask)
                a[.font] = NSFont.monospacedSystemFont(ofSize: look.font.pointSize * 0.88, weight: bold ? .semibold : .regular)
                a[.mdCode] = true
                if a[.link] == nil { a[.foregroundColor] = MDColor.code }
                // Thin spaces leave room for the background.
                out.append(NSAttributedString(string: "\u{2009}", attributes: look.attributes))
                out.append(NSAttributedString(string: s, attributes: a))
                out.append(NSAttributedString(string: "\u{2009}", attributes: look.attributes))
            case .strong(let inner):
                var l = look
                l.font = NSFont.systemFont(ofSize: look.font.pointSize, weight: .semibold)
                append(inner, l, to: out)
            case .emphasis(let inner):
                var l = look
                l.font = NSFontManager.shared.convert(look.font, toHaveTrait: .italicFontMask)
                append(inner, l, to: out)
            case .strike(let inner):
                var l = look
                l.extra[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                append(inner, l, to: out)
            case .link(let target, let inner):
                var l = look
                if let url = url(target) { l.extra[.link] = url; l.color = MDColor.link }
                append(inner, l, to: out)
            case .image(let target, let alt):
                // Never fetched from the web.
                let name = alt.isEmpty ? (URL(string: target)?.lastPathComponent ?? "image") : alt
                var l = look
                l.color = MDColor.quiet
                out.append(NSAttributedString(string: "🖼 " + name, attributes: l.attributes))
            }
        }
    }

    private func url(_ target: String) -> URL? { URL(string: target, relativeTo: base)?.absoluteURL }

    /// A paragraph that is only a local picture.
    private func picture(_ content: [MDInline]) -> URL? {
        guard content.count == 1, case .image(let target, _) = content[0], let url = url(target), url.isFileURL else { return nil }
        return url
    }

    // MARK: Code

    static func code(_ code: String, _ language: String, _ size: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = (size * 1.4).rounded()
        style.maximumLineHeight = style.minimumLineHeight
        style.tabStops = []
        let font = NSFont.monospacedSystemFont(ofSize: size * 0.9, weight: .regular)
        style.defaultTabInterval = font.maximumAdvancement.width * 4
        let out = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: MDColor.text, .paragraphStyle: style])
        for p in CodeHighlighter.pieces(code, language: language) where NSMaxRange(p.range) <= out.length {
            out.addAttribute(.foregroundColor, value: MDColor.of(p.kind), range: p.range)
        }
        return out
    }
}
