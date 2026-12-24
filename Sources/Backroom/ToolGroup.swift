import SwiftUI

/// What a tool call did, kept for the folded view (kind, short label, lines added/removed).
struct ToolMeta {
    enum Kind { case run, read, search, create, edit, web, agent, other }
    var kind: Kind
    var label: String      // command description, file name, pattern…
    var path = ""
    var added = 0
    var removed = 0
    var detail = ""

    @MainActor static var store: [String: ToolMeta] = [:]

    static func make(_ name: String, _ input: [String: Any], detail: String) -> ToolMeta {
        let file = ((input["file_path"] as? String) ?? (input["notebook_path"] as? String) ?? "")
        let short = URL(fileURLWithPath: file).lastPathComponent
        switch name {
        case "Bash":
            let cmd = (input["command"] as? String) ?? ""
            let first = cmd.components(separatedBy: .newlines).first ?? cmd
            return ToolMeta(kind: .run, label: (input["description"] as? String) ?? first, detail: "$ " + cmd)
        case "Read", "NotebookRead":
            return ToolMeta(kind: .read, label: short, path: file)
        case "Glob", "Grep", "LS":
            let p = (input["pattern"] as? String) ?? (input["path"] as? String) ?? ""
            return ToolMeta(kind: .search, label: p, detail: p)
        case "Write":
            let lines = ((input["content"] as? String) ?? "").split(separator: "\n", omittingEmptySubsequences: false).count
            return ToolMeta(kind: .create, label: short, path: file, added: lines, detail: detail)
        case "Edit", "MultiEdit", "NotebookEdit":
            var add = 0, rem = 0
            let edits = (input["edits"] as? [[String: Any]]) ?? [input]
            for e in edits {
                let d = lineDiff((e["old_string"] as? String) ?? "", (e["new_string"] as? String) ?? (e["new_source"] as? String) ?? "")
                add += d.0; rem += d.1
            }
            return ToolMeta(kind: .edit, label: short, path: file, added: add, removed: rem, detail: detail)
        case "WebFetch", "WebSearch":
            let q = (input["query"] as? String) ?? (input["url"] as? String).flatMap { URL(string: $0)?.host } ?? ""
            return ToolMeta(kind: .web, label: q, detail: detail)
        case "Task", "Agent":
            return ToolMeta(kind: .agent, label: agentLabel(input), detail: (input["prompt"] as? String) ?? "")
        default:
            return ToolMeta(kind: .other, label: name, detail: detail)
        }
    }

    /// "Reviewer: check the diff", so the chat says who did it.
    private static func agentLabel(_ input: [String: Any]) -> String {
        let what = (input["description"] as? String) ?? "Subagent"
        guard let who = input["subagent_type"] as? String, who != "general-purpose" else { return what }
        return WorkTask.Role(rawValue: who).label + ": " + what
    }

    /// Lines added and removed, ignoring the unchanged lines at both ends.
    static func lineDiff(_ old: String, _ new: String) -> (Int, Int) {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let b = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var s = 0
        while s < a.count - p, s < b.count - p, a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
        return (b.count - p - s, a.count - p - s)
    }
}

/// One line in the expanded card. Several calls of the same quiet kind share a line.
struct StepRow: Identifiable {
    let id: String
    var kind: ToolMeta.Kind?          // nil = thinking or a note
    var text: String
    var labels: [String] = []
    var added = 0, removed = 0
    var running = false, failed = false
    var seconds = 0.0
    var steps = 0                    // subagent tool uses
    var fileLines: [String] = []     // merged creates/edits: one "path +a −r" per call
    var detail = ""
}

@MainActor
enum StepBuilder {
    static func meta(_ id: String, _ name: String, _ summary: String) -> ToolMeta {
        ToolMeta.store[id] ?? ToolMeta(kind: .other, label: name.replacingOccurrences(of: "↳ ", with: ""), detail: summary)
    }

    static func rows(_ items: [ChatItem]) -> [StepRow] {
        var rows: [StepRow] = []
        // Between tool calls the reasoning is noise in the card; the headline already says it.
        let hasTools = items.contains { if case .tool = $0 { return true }; return false }
        for item in items {
            switch item {
            case .thinking where hasTools: continue
            case .thinking(let id, let text, let secs):
                if let i = rows.indices.last, rows[i].kind == nil, rows[i].seconds >= 0, !rows[i].failed, rows[i].text.hasPrefix("Thought") {
                    rows[i].seconds += secs
                    rows[i].detail += "\n\n" + text
                    rows[i].text = thought(rows[i].seconds)
                } else {
                    rows.append(StepRow(id: "k-" + id, kind: nil, text: thought(secs), seconds: secs, detail: text))
                }
            case .note(let id, let text):
                if text.hasPrefix("Denied:") {
                    rows.append(StepRow(id: id.uuidString, kind: nil, text: text, failed: true, seconds: -1))
                }
            case .tool(let id, let name, let summary, let result, let isError):
                let m = meta("t-" + id, name, summary)
                // A subagent's own steps count toward its line instead of getting their own.
                if name.hasPrefix("↳ "), let i = rows.lastIndex(where: { $0.kind == .agent }) {
                    rows[i].steps += 1
                    if result == nil { rows[i].running = true }
                    continue
                }
                let out = result.map { "\n\n" + $0 } ?? ""
                // Runs of reads, searches, new files or edits share one line.
                if let i = rows.indices.last, let k = rows[i].kind, k == m.kind, [.read, .search, .create, .edit].contains(k) {
                    let label = k == .read ? m.path : m.label
                    if !rows[i].labels.contains(label) { rows[i].labels.append(label) }
                    rows[i].running = rows[i].running || result == nil
                    rows[i].failed = rows[i].failed || isError
                    rows[i].added += m.added
                    rows[i].removed += m.removed
                    rows[i].text = quietText(k, rows[i].labels)
                    if k == .create || k == .edit {
                        rows[i].fileLines.append(changeLine(m))
                        rows[i].detail = rows[i].fileLines.joined(separator: "\n")
                    } else {
                        rows[i].detail = rows[i].labels.joined(separator: "\n")
                    }
                    continue
                }
                var r = StepRow(id: "t-" + id, kind: m.kind, text: "", labels: [m.kind == .read ? m.path : m.label],
                                added: m.added, removed: m.removed, running: result == nil, failed: isError)
                switch m.kind {
                case .run: r.text = m.label; r.detail = m.detail + out
                case .read, .search: r.text = quietText(m.kind, r.labels); r.detail = r.labels.joined(separator: "\n") + (m.kind == .search ? out : "")
                case .create, .edit:
                    r.text = quietText(m.kind, r.labels)
                    r.fileLines = [changeLine(m)]
                    r.detail = m.detail
                case .web: r.text = "Searched the web: " + m.label; r.detail = m.detail + out
                case .agent: r.text = "Agent: " + m.label; r.detail = m.detail + out
                case .other: r.text = m.label + (summary.isEmpty ? "" : "  " + summary); r.detail = summary + out
                }
                rows.append(r)
            default: break
            }
        }
        return rows
    }

    static func thought(_ s: Double) -> String { s >= 1 ? "Thought for \(Int(s.rounded()))s" : "Thought" }

    static func changeLine(_ m: ToolMeta) -> String {
        var s = m.path.replacingOccurrences(of: Paths.home, with: "~")
        if m.added > 0 { s += "  +\(m.added)" }
        if m.removed > 0 { s += "  −\(m.removed)" }
        return s
    }

    static func quietText(_ k: ToolMeta.Kind, _ labels: [String]) -> String {
        if k == .create { return labels.count == 1 ? "Created " + labels[0] : "Created \(labels.count) files" }
        if k == .edit { return labels.count == 1 ? "Edited " + labels[0] : "Edited \(labels.count) files" }
        if k == .read {
            return labels.count == 1 ? "Read " + URL(fileURLWithPath: labels[0]).lastPathComponent : "Read \(labels.count) files"
        }
        return labels.count == 1 ? "Searched " + labels[0] : "Searched \(labels.count) patterns"
    }

    /// "Created and edited code-review.md, ran a command"
    static func headline(_ items: [ChatItem]) -> String {
        var created: [String] = [], edited: [String] = [], read = 0, searched = 0, ran = 0, web = 0, agents = 0, other = 0
        var thinking = 0.0
        for item in items {
            switch item {
            case .thinking(_, _, let s): thinking += s
            case .tool(let id, let name, let summary, _, _):
                if name.hasPrefix("↳ ") { continue }
                let m = meta("t-" + id, name, summary)
                switch m.kind {
                case .create: if !created.contains(m.label) { created.append(m.label) }
                case .edit: if !edited.contains(m.label) { edited.append(m.label) }
                case .read: read += 1
                case .search: searched += 1
                case .run: ran += 1
                case .web: web += 1
                case .agent: agents += 1
                case .other: other += 1
                }
            default: break
            }
        }
        func files(_ f: [String]) -> String { f.count == 1 ? f[0] : "\(f.count) files" }
        var parts: [String] = []
        if !created.isEmpty, created == edited { parts.append("created and edited " + files(created)) }
        else {
            if !created.isEmpty { parts.append("created " + files(created)) }
            if !edited.isEmpty { parts.append("edited " + files(edited)) }
        }
        if read > 0 { parts.append(read == 1 ? "read a file" : "read \(read) files") }
        if searched > 0 { parts.append(searched == 1 ? "searched the code" : "searched \(searched) times") }
        if ran > 0 { parts.append(ran == 1 ? "ran a command" : "ran \(ran) commands") }
        if web > 0 { parts.append(web == 1 ? "searched the web" : "searched the web \(web) times") }
        if agents > 0 { parts.append(agents == 1 ? "ran an agent" : "ran \(agents) agents") }
        if other > 0 { parts.append(other == 1 ? "used a tool" : "used \(other) tools") }
        if parts.isEmpty { return thought(thinking) }
        let s = parts.joined(separator: ", ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// What is happening right now, e.g. "Writing code-review.md".
    static func liveLine(_ items: [ChatItem]) -> String? {
        for item in items.reversed() {
            if case .tool(let id, let name, let summary, let result, _) = item, result == nil, !name.hasPrefix("↳ ") {
                let m = meta("t-" + id, name, summary)
                switch m.kind {
                case .run: return m.label
                case .read: return "Reading " + m.label
                case .search: return "Searching " + m.label
                case .create: return "Writing " + m.label
                case .edit: return "Editing " + m.label
                case .web: return "Searching the web"
                case .agent: return "Agent: " + m.label
                case .other: return m.label
                }
            }
        }
        if case .thinking = items.last { return "Thinking…" }
        return nil
    }
}

/// Consecutive steps fold into one line like Claude's; expanding shows a compact card with
/// one line per step, and each line opens to its command, output or edit.
struct ToolGroupView: View, Equatable {
    let items: [ChatItem]
    let live: Bool
    nonisolated static func == (a: ToolGroupView, b: ToolGroupView) -> Bool { a.live == b.live && a.items == b.items }
    @State private var open: Bool

    init(items: [ChatItem], live: Bool, open: Bool = false) {
        self.items = items
        self.live = live
        _open = State(initialValue: open)
    }

    var body: some View {
        let rows = StepBuilder.rows(items)
        let added = rows.reduce(0) { $0 + $1.added }, removed = rows.reduce(0) { $0 + $1.removed }
        let failed = rows.contains { $0.failed }
        let current = live ? StepBuilder.liveLine(items) : nil
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.quick) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    // Unfolded, the running step has the spinner.
                    if current != nil, !(open && rows.contains { $0.running }) { ChatSpinner() }
                    Text(current ?? StepBuilder.headline(items)).lineLimit(1).truncationMode(.tail)
                    DiffCount(added: added, removed: removed)
                    if failed { Image(systemName: "exclamationmark.circle").foregroundStyle(.red) }
                    Chevron(open: open)
                }
                .ui(13)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open && !rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { Divider() }
                        StepRowView(row: r)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.15)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }
        }
    }
}

struct DiffCount: View {
    let added: Int, removed: Int
    var body: some View {
        HStack(spacing: 4) {
            if added > 0 { Text("+\(added)").foregroundStyle(.green) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(.red) }
        }
        .ui(13, mono: true)
    }
}

struct StepRowView: View {
    let row: StepRow
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { if !row.detail.isEmpty { withAnimation(Motion.quick) { open.toggle() } } } label: {
                HStack(spacing: 8) {
                    if row.running { ChatSpinner() }
                    Text(row.text).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(row.failed ? Color.red : Color.secondary)
                    if row.steps > 0 {
                        Text("· \(row.steps) step\(row.steps == 1 ? "" : "s")").foregroundStyle(.tertiary)
                    }
                    DiffCount(added: row.added, removed: row.removed)
                    if !row.detail.isEmpty {
                        Chevron(open: open).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .ui(13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ScrollView {
                    Text(row.detail.trimmingCharacters(in: .whitespacesAndNewlines))
                        .ui(row.kind == nil ? 13 : 12, mono: row.kind != nil)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                }
                .frame(maxHeight: 260)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.35)))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }
}
