import SwiftUI

/// Block-level Markdown for chat replies: headings, lists, tables, code blocks, quotes, rules.
/// Inline styling (bold, code, links) uses Foundation's inline Markdown parser.
struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    enum Block {
        case heading(Int, String)
        case paragraph(String)
        case bullet([(indent: Int, marker: String, text: String)])
        case code(String)
        case quote(String)
        case table([[String]])
        case rule
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let t):
            Text(Self.inline(t))
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .padding(.top, 4)
        case .paragraph(let t):
            Text(Self.inline(t))
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let items):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(Self.inline(item.text))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.indent) * 16)
                }
            }
        case .code(let t):
            ScrollView(.horizontal) {
                Text(t)
                    .font(.system(.callout, design: .monospaced))
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
        case .quote(let t):
            HStack(spacing: 8) {
                Rectangle().fill(.secondary.opacity(0.5)).frame(width: 3)
                Text(Self.inline(t)).foregroundStyle(.secondary)
            }
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(Self.inline(cell))
                                    .fontWeight(i == 0 ? .semibold : .regular)
                                    .frame(maxWidth: 360, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if i == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        case .rule:
            Divider()
        }
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }

    // MARK: Parser

    static func parse(_ text: String) -> [Block] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [Block] = []
        var para: [String] = []
        var i = 0

        func flushPara() {
            if !para.isEmpty { blocks.append(.paragraph(para.joined(separator: "\n"))); para = [] }
        }
        func isTableRow(_ l: String) -> Bool {
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("|") && t.dropFirst().contains("|")
        }
        func cells(_ l: String) -> [String] {
            var t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") { t.removeLast() }
            return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        func listItem(_ l: String) -> (Int, String, String)? {
            let indent = l.prefix { $0 == " " }.count / 2
            let t = l.trimmingCharacters(in: .whitespaces)
            for m in ["- ", "* ", "+ "] where t.hasPrefix(m) {
                return (indent, "•", String(t.dropFirst(2)))
            }
            if let dot = t.firstIndex(of: "."), t[..<dot].allSatisfy(\.isNumber), !t[..<dot].isEmpty,
               t[t.index(after: dot)...].hasPrefix(" ") {
                return (indent, String(t[...dot]), String(t[t.index(dot, offsetBy: 2)...]))
            }
            return nil
        }

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)

            if t.hasPrefix("```") {
                flushPara()
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i]); i += 1
                }
                blocks.append(.code(code.joined(separator: "\n")))
                i += 1
                continue
            }
            if t.isEmpty { flushPara(); i += 1; continue }
            if t == "---" || t == "***" || t == "___" { flushPara(); blocks.append(.rule); i += 1; continue }
            if t.hasPrefix("#") {
                let level = t.prefix { $0 == "#" }.count
                if level <= 6, t.dropFirst(level).hasPrefix(" ") {
                    flushPara()
                    blocks.append(.heading(level, String(t.dropFirst(level + 1))))
                    i += 1
                    continue
                }
            }
            if isTableRow(t), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).allSatisfy({ "|-: ".contains($0) }),
               lines[i + 1].contains("-") {
                flushPara()
                var rows = [cells(t)]
                i += 2
                while i < lines.count, isTableRow(lines[i]) { rows.append(cells(lines[i])); i += 1 }
                blocks.append(.table(rows))
                continue
            }
            if t.hasPrefix(">") {
                flushPara()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(q.joined(separator: "\n")))
                continue
            }
            if listItem(line) != nil {
                flushPara()
                var items: [(indent: Int, marker: String, text: String)] = []
                while i < lines.count {
                    if let it = listItem(lines[i]) {
                        items.append((indent: it.0, marker: it.1, text: it.2)); i += 1
                    } else if lines[i].hasPrefix("  "), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                              !items.isEmpty {
                        // Wrapped continuation of the previous item.
                        items[items.count - 1].text += " " + lines[i].trimmingCharacters(in: .whitespaces); i += 1
                    } else { break }
                }
                blocks.append(.bullet(items))
                continue
            }
            para.append(t)
            i += 1
        }
        flushPara()
        return blocks
    }
}
