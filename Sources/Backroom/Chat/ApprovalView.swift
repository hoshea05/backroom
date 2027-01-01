import UniformTypeIdentifiers
import SwiftUI

struct ApprovalView: View {
    @Environment(\.colorScheme) private var colorScheme
    let request: PermissionRequest
    @ObservedObject var session: ClaudeSession

    private var theme: AppTheme { .of(colorScheme) }
    private var lines: Int { request.detail.utf8.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: request.toolName == "ExitPlanMode" ? "list.bullet.clipboard.fill" : "hand.raised.fill")
                    .foregroundStyle(theme.accent)
                Text(request.toolName == "ExitPlanMode" ? "Approve this plan?" : "Allow \(request.toolName)?").bold()
                if session.pending.count > 1 {
                    Text("(+\(session.pending.count - 1) more)").foregroundStyle(.secondary)
                }
                if !request.reason.isEmpty {
                    Text("· " + request.reason).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ScrollView {
                if request.toolName == "ExitPlanMode" {
                    MarkdownView(text: request.detail)
                } else {
                    Text(request.detail)
                        .ui(12, mono: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: request.toolName == "ExitPlanMode" ? 360 : 180)
            if lines > 11, request.toolName != "ExitPlanMode" {
                Text("\(lines) lines. Scroll to see all of them.").ui(12).foregroundStyle(.secondary)
            }
            HStack {
                Button(request.toolName == "ExitPlanMode" ? "Keep planning" : "Deny", role: .destructive) { session.answer(request, allow: false) }
                Spacer()
                if !request.suggestions.isEmpty && ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(request.toolName) {
                    Button("Allow all edits this task") { session.answer(request, allow: true, always: true) }
                }
                Button { session.answer(request, allow: true) } label: {
                    Text(request.toolName == "ExitPlanMode" ? "Approve" : "Allow")
                        .foregroundStyle(theme.sendIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
            }
        }
        .padding(12)
        .background(theme.cardFill)
        .overlay(alignment: .top) { Rectangle().fill(theme.accent).frame(height: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(theme.cardBorder).frame(height: 1) }
    }
}

/// Claude Code's AskUserQuestion: pick answers instead of Allow / Deny (shown in every mode).
struct QuestionView: View {
    @Environment(\.colorScheme) private var colorScheme
    let request: PermissionRequest
    @ObservedObject var session: ClaudeSession
    @State private var picks: [Int: Set<String>] = [:]
    @State private var others: [Int: String] = [:]

    private var theme: AppTheme { .of(colorScheme) }
    private var questions: [AskQuestion] { AskUserQuestion.parse(request.input) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(theme.accent)
                Text("Claude has a question").bold()
                if session.pending.count > 1 {
                    Text("(+\(session.pending.count - 1) more)").foregroundStyle(.secondary)
                }
            }
            if questions.isEmpty {
                Text(request.detail).ui(12, mono: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(questions) { q in
                        VStack(alignment: .leading, spacing: 6) {
                            if !q.header.isEmpty {
                                Text(q.header.uppercased()).ui(11).foregroundStyle(.secondary)
                            }
                            Text(q.text).ui(13).bold().fixedSize(horizontal: false, vertical: true)
                            if q.multiSelect {
                                Text("Pick one or more").ui(12).foregroundStyle(.secondary)
                            }
                            ForEach(q.options) { opt in optionRow(q, opt) }
                            TextField("Other answer…", text: Binding(
                                get: { others[q.id] ?? "" },
                                set: { v in
                                    others[q.id] = v
                                    if !v.trimmingCharacters(in: .whitespaces).isEmpty { picks[q.id] = [] }
                                }))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Button("Skip") { session.skipQuestion(request) }
                Spacer()
                Button { submit() } label: {
                    Text("Send answer").foregroundStyle(answeredAll ? theme.sendIcon : theme.secondary)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .disabled(!answeredAll)
            }
        }
        .padding(12)
        .background(theme.cardFill)
        .overlay(alignment: .top) { Rectangle().fill(theme.accent).frame(height: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(theme.cardBorder).frame(height: 1) }
    }

    private func optionRow(_ q: AskQuestion, _ opt: AskQuestion.Option) -> some View {
        let chosen = picks[q.id]?.contains(opt.label) ?? false
        return Button {
            var set = picks[q.id] ?? []
            if q.multiSelect {
                if chosen { set.remove(opt.label) } else { set.insert(opt.label) }
            } else {
                set = chosen ? [] : [opt.label]
            }
            picks[q.id] = set
            if !set.isEmpty { others[q.id] = "" }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: q.multiSelect
                      ? (chosen ? "checkmark.square.fill" : "square")
                      : (chosen ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(chosen ? theme.accent : theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(opt.label)
                    if !opt.detail.isEmpty {
                        Text(opt.detail).ui(12).foregroundStyle(theme.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(chosen ? theme.optionSelBG : theme.optionBG))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(chosen ? theme.optionSelBorder : theme.optionBorder))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var answerValues: [String: String] {
        var out: [String: String] = [:]
        for q in questions {
            let other = (others[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !other.isEmpty { out[q.text] = other; continue }
            let picked = q.options.map(\.label).filter { picks[q.id]?.contains($0) == true }
            if !picked.isEmpty { out[q.text] = picked.joined(separator: ", ") }
        }
        return out
    }

    private var answeredAll: Bool {
        !questions.isEmpty && questions.allSatisfy { q in
            let other = (others[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !other.isEmpty || !(picks[q.id]?.isEmpty ?? true)
        }
    }

    private func submit() {
        session.answerQuestion(request, answers: answerValues)
    }
}
