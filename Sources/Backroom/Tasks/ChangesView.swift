import SwiftUI

/// What a task changed: the files on the left, one file's changes on the right. A click on a line
/// leaves a comment for the agent.
struct ChangesView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let task: WorkTask
    /// Comments went out: back to the conversation.
    let onSent: () -> Void
    @State private var picked: String?
    /// The line being commented on, and the text so far.
    @State private var commenting: Int?
    @State private var text = ""

    private var theme: AppTheme { .of(colorScheme) }
    private var comments: [LineComment] { store.taskComments[task.id] ?? [] }
    /// The pull test that belongs to the changes as they are now.
    private var pull: PullTest? { store.pullTest(task) }

    var body: some View {
        let files = store.taskChanges[task.id]?.files
        VStack(spacing: 0) {
            if let files, !files.isEmpty {
                let pull = pull
                let file = files.first { $0.path == picked } ?? files.first { (pull?.marks($0.path).count(.unnoticed) ?? 0) > 0 } ?? files[0]
                PullBar(task: task) { onSent() }
                Divider()
                HStack(spacing: 0) {
                    fileList(files, current: file.path).frame(width: 220)
                    Divider()
                    diff(file)
                }
                if !comments.isEmpty {
                    Divider()
                    commentBar
                }
            } else {
                Text(files == nil ? "Reading the changes…" : "Nothing changed yet").ui(14).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await store.loadChanges(task.id) }
        .onChange(of: picked) { commenting = nil }
    }

    // MARK: Files

    private func fileList(_ files: [TaskChanges.File], current: String) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                Text("\(files.count) file\(files.count == 1 ? "" : "s") changed").ui(11, .semibold).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.bottom, 4)
                ForEach(files) { f in
                    let folder = (f.path as NSString).deletingLastPathComponent
                    HStack(spacing: 7) {
                        Text(f.status.rawValue).ui(11, .semibold, mono: true).foregroundStyle(color(f.status)).frame(width: 12)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((f.path as NSString).lastPathComponent).ui(13).lineLimit(1).truncationMode(.middle)
                            if !folder.isEmpty {
                                Text(folder).ui(11).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }
                        }
                        Spacer(minLength: 4)
                        let n = comments.filter { $0.path == f.path }.count
                        if n > 0 { Label("\(n)", systemImage: "text.bubble").ui(11).foregroundStyle(theme.accent) }
                        if let missed = pull?.marks(f.path).count(.unnoticed), missed > 0 {
                            Circle().fill(.orange).frame(width: 7, height: 7)
                                .help("The check passes without \(missed) of these lines")
                        }
                        counts(f).ui(11)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(f.path == current ? Color.primary.opacity(0.09) : .clear))
                    .contentShape(Rectangle())
                    .onTapGesture { picked = f.path }
                    .help(f.oldPath.map { "\($0) → \(f.path)" } ?? f.path)
                }
            }
            .padding(8)
        }
    }

    private func counts(_ f: TaskChanges.File) -> some View {
        HStack(spacing: 4) {
            if f.added > 0 { Text("+\(f.added)").foregroundStyle(.green) }
            if f.deleted > 0 { Text("−\(f.deleted)").foregroundStyle(.red) }
        }
        .monospacedDigit()
        .fixedSize()
    }

    private func color(_ s: TaskChanges.File.Status) -> Color {
        switch s {
        case .added: return .green
        case .deleted: return .red
        case .renamed: return .purple
        case .modified: return .orange
        }
    }

    // MARK: One file

    private func diff(_ f: TaskChanges.File) -> some View {
        let marks = pull?.marks(f.path) ?? .init()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(f.oldPath.map { "\($0) → \(f.path)" } ?? f.path).ui(12, mono: true).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Text("Click a line to comment").ui(11).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            Divider()
            if f.lines.isEmpty {
                Text(f.binary ? "Not a text file" : f.status == .renamed ? "Only the name changed" : "No changed lines")
                    .ui(13).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(f.lines) { line in
                            DiffLineRow(line: line, mark: line.new.flatMap { line.old == nil ? marks.added[$0] : nil }
                                        ?? line.old.flatMap { line.new == nil ? marks.removed[$0] : nil }) {
                                guard line.kind != .gap else { return }
                                text = ""
                                commenting = commenting == line.id ? nil : line.id
                            }
                            ForEach(comments.filter { covers($0, f, line) }) { comment($0) }
                            if commenting == line.id { editor(f, line) }
                        }
                        if f.cut {
                            Text("Only the first \(TaskChanges.lineLimit) lines are shown.").ui(12).foregroundStyle(.secondary).padding(12)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .id(f.path)
            }
        }
    }

    private func covers(_ c: LineComment, _ f: TaskChanges.File, _ line: TaskChanges.Line) -> Bool {
        c.path == f.path && (c.removed ? line.kind == .removed && line.old == c.line : line.new == c.line)
    }

    private func comment(_ c: LineComment) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble").ui(11).foregroundStyle(theme.accent).padding(.top, 2)
            Text(c.text).ui(13).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { store.taskComments[task.id]?.removeAll { $0.id == c.id } } label: { Image(systemName: "xmark").ui(10) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this comment")
        }
        .modifier(CommentBox(theme: theme))
    }

    private func editor(_ f: TaskChanges.File, _ line: TaskChanges.Line) -> some View {
        CommentEditor(text: $text) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, let n = line.new ?? line.old {
                store.taskComments[task.id, default: []].append(
                    LineComment(path: f.path, line: n, removed: line.new == nil, code: line.text, text: t))
            }
            commenting = nil
        } onCancel: { commenting = nil }
        .modifier(CommentBox(theme: theme))
    }

    // MARK: Sending

    private var commentBar: some View {
        HStack(spacing: 10) {
            Text("\(comments.count) comment\(comments.count == 1 ? "" : "s") not sent yet").ui(13)
            Spacer()
            Button("Discard comments") { store.taskComments[task.id] = nil }.buttonStyle(.borderless)
            Button("Send to agent") { if store.sendComments(task.id) { onSent() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Send all comments as one message (⌘↩)")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}

private struct DiffLineRow: View {
    let line: TaskChanges.Line
    /// What the pull test found.
    var mark: PullTest.Verdict?
    let onTap: () -> Void
    @State private var hover = false

    private var markColor: Color { mark == .unnoticed ? .orange : mark == .held ? .green : .clear }

    var body: some View {
        if line.kind == .gap {
            Text("⋯").ui(12).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 3)
                .background(Color.primary.opacity(0.04))
        } else {
            HStack(alignment: .top, spacing: 0) {
                number(line.old)
                number(line.new)
                Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").frame(width: 16)
                Text(line.text.isEmpty ? " " : line.text).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "plus.bubble").opacity(hover ? 0.8 : 0).padding(.horizontal, 8)
            }
            .ui(12, mono: true)
            .padding(.vertical, 1)
            .background(line.kind == .added ? Color.green.opacity(0.13) : line.kind == .removed ? Color.red.opacity(0.12) : .clear)
            .overlay { if hover { Color.primary.opacity(0.05).allowsHitTesting(false) } }
            .overlay(alignment: .leading) { markColor.frame(width: 4).allowsHitTesting(false) }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: onTap)
            .help(mark == .unnoticed ? "The check passes without this line" : mark == .held ? "The check fails without this line" : "")
        }
    }

    private func number(_ n: Int?) -> some View {
        Text(n.map(String.init) ?? "").foregroundStyle(.secondary).lineLimit(1).frame(width: 40, alignment: .trailing)
    }
}

private struct CommentBox: ViewModifier {
    let theme: AppTheme
    func body(content: Content) -> some View {
        content
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(theme.cardBorder))
            .frame(maxWidth: 620)
            .padding(.leading, 90).padding(.trailing, 12).padding(.vertical, 5)
    }
}

private struct CommentEditor: View {
    @Binding var text: String
    let onAdd: () -> Void
    let onCancel: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 7) {
            TextField("What should change here?", text: $text, axis: .vertical)
                .textFieldStyle(.plain).ui(13).lineLimit(2...8).focused($typing).onSubmit(onAdd)
            HStack {
                Button("Cancel", action: onCancel).buttonStyle(.borderless)
                Button("Add comment", action: onAdd)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { typing = true }
        .onExitCommand(perform: onCancel)
    }
}

/// Confirms a merge, and says what is in the way when git cannot do it.
struct MergeSheet: View {
    @EnvironmentObject var store: AppStore
    let task: WorkTask
    @State private var message = ""
    @State private var working = false
    @State private var conflicts: [String] = []
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(conflicts.isEmpty ? "Merge into \(task.baseBranch)" : "This task conflicts with \(task.baseBranch)").ui(16, .semibold)
            if conflicts.isEmpty {
                Text("All changes of this task become one commit on \(task.baseBranch). The task closes and its folder is removed; "
                     + "its branch stays. Nothing is pushed.")
                    .ui(13).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let pull = store.pullTest(task), pull.hasResult, let missed = pull.counts[.unnoticed] {
                    Label("The check would not miss \(missed) of the changed lines. See Changes.", systemImage: "circle.fill")
                        .ui(12).foregroundStyle(.orange)
                }
                TextField("Commit message", text: $message, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...5)
            } else {
                Text("Both changed the same lines in these files. Nothing was merged. The agent can combine both sides in the task; then merge again.")
                    .ui(13).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(conflicts.prefix(12).joined(separator: "\n") + (conflicts.count > 12 ? "\n…" : "")).ui(12, mono: true).textSelection(.enabled)
            }
            if let problem {
                Text(problem).ui(12).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { store.mergingTask = nil }.keyboardShortcut(.cancelAction)
                if conflicts.isEmpty {
                    Button("Merge", action: merge).keyboardShortcut(.defaultAction)
                        .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Let the agent resolve it") {
                        store.resolveConflicts(task.id, files: conflicts)
                        store.mergingTask = nil
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .disabled(working)
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(working)
        .onAppear { message = task.title }
    }

    private func merge() {
        working = true
        problem = nil
        Task {
            do {
                switch try await store.mergeTask(task.id, message: message.trimmingCharacters(in: .whitespacesAndNewlines)) {
                case .merged: store.mergingTask = nil
                case .nothing: problem = "\(task.baseBranch) already has everything this task changed. You can discard the task."
                case .conflicts(let files): conflicts = files
                }
            } catch { problem = error.localizedDescription }
            working = false
        }
    }
}
