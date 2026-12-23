import SwiftUI

/// Status dot of a task: orange needs the owner, the accent color is working, green has something new.
struct TaskDot: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: TaskState
    var unread = false

    private var color: Color {
        switch state {
        case .working, .settingUp: return .blue
        case .needsYou, .interrupted: return .orange
        case .setupFailed: return .red
        case .ready: return unread ? .green : AppTheme.of(colorScheme).secondary.opacity(0.6)
        case .discarded: return .clear
        }
    }

    var body: some View {
        Circle().fill(color)
            .overlay { if state == .discarded { Circle().stroke(.tertiary) } }
            .frame(width: 7, height: 7)
            .accessibilityLabel(state.label)
    }
}

/// The right side of the window for a task: its conversation, or what is in the way of it.
struct TaskPane: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let task: WorkTask
    @State private var discarding: WorkTask?

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        content
            .navigationTitle(store.localProject(task.projectID)?.name ?? "Task")
            .modifier(DiscardTaskDialog(task: $discarding))
    }

    @ViewBuilder private var content: some View {
        if store.taskBusy.contains(task.id) {
            message(task.isOpen ? "Closing the task…" : "Reopening the task…", working: true)
        } else if task.phase == .discarded {
            message("This task is closed",
                    detail: "Its work is on the branch \(task.branch). Reopen it to continue the conversation.") {
                Button("Reopen") { Task { await store.reopenTask(task.id) } }.buttonStyle(.borderedProminent)
                Button("Remove from list") { store.forgetTask(task.id) }
            }
        } else if task.phase == .setup {
            if let error = task.setupError {
                message("The task could not be set up", detail: error, log: store.taskSetupLog[task.id]) {
                    Button("Try again") { store.setUpTask(task.id) }.buttonStyle(.borderedProminent)
                    if GitWorktree.isWorktree(task.worktree) {
                        Button("Start without the setup command") { store.setUpTask(task.id, skipCommand: true) }
                    }
                    Button("Discard…") { discarding = task }
                }
            } else {
                message("Preparing a separate copy of the code…", detail: "\(task.branch) from \(task.baseBranch)",
                        log: store.taskSetupLog[task.id], working: true) {
                    Button("Discard…") { discarding = task }
                }
            }
        } else if !GitWorktree.isWorktree(task.worktree) {
            message("The task's folder is missing",
                    detail: "\(task.worktree) was removed outside Backroom. It can be made again from the branch \(task.branch); "
                        + "changes that were not committed are gone.") {
                Button("Make it again") { Task { await store.reopenTask(task.id) } }.buttonStyle(.borderedProminent)
                Button("Discard…") { discarding = task }
            }
        } else if let session = store.taskSession(task.id) {
            ChatView(session: session, project: session.project, taskID: task.id)
        }
    }

    private func message(_ title: String, detail: String = "", log: String? = nil, working: Bool = false,
                         @ViewBuilder buttons: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 12) {
            if working { ProgressView().controlSize(.small) }
            Text(title).ui(15, .semibold)
            if !detail.isEmpty {
                Text(detail).ui(13).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .textSelection(.enabled).frame(maxWidth: 520)
            }
            if let log, !log.isEmpty {
                // A short log gets a small box; a long one scrolls and shows its end.
                let text = Text(log.trimmingCharacters(in: .newlines)).ui(12, mono: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                ViewThatFits(in: .vertical) {
                    text
                    ScrollView { text }.defaultScrollAnchor(.bottom)
                }
                .frame(maxWidth: 620, maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
            }
            HStack(spacing: 10) { buttons() }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemedBackground(theme: theme))
    }
}

/// Title, branch and state above a task's conversation.
struct TaskHeader: View {
    @EnvironmentObject var store: AppStore
    let task: WorkTask
    @State private var discarding: WorkTask?

    var body: some View {
        let state = store.taskStates[task.id] ?? store.taskState(task)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).ui(14, .semibold).lineLimit(1)
                HStack(spacing: 5) {
                    TaskDot(state: state, unread: task.unread)
                    Text("\(WorkTask.Role.coder.label) · \(state.label) · \(task.branch) from \(task.baseBranch)")
                        .ui(12).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            .help(task.request)
            Spacer(minLength: 8)
            if state == .interrupted {
                Button("Continue") { store.continueTask(task.id) }.buttonStyle(.borderedProminent)
                    .help("Backroom or Claude Code stopped in the middle of the work")
            }
            Button("Discard…") { discarding = task }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .modifier(DiscardTaskDialog(task: $discarding))
    }
}

/// Asks before a task is closed without merging it.
struct DiscardTaskDialog: ViewModifier {
    @EnvironmentObject var store: AppStore
    @Binding var task: WorkTask?

    func body(content: Content) -> some View {
        content.confirmationDialog("Discard “\(task?.title ?? "")”?",
                                   isPresented: Binding(get: { task != nil }, set: { if !$0 { task = nil } }),
                                   presenting: task) { t in
            Button("Discard task", role: .destructive) { Task { await store.discardTask(t.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { t in
            Text("The agent stops and the task's folder is removed. Its work is committed to the branch \(t.branch), "
                 + "so you can reopen the task later. Files that git ignores, such as build output, are deleted.")
        }
    }
}

/// What to do, from which branch, and how to prepare the new copy of the code.
struct NewTaskSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let project: Project
    @State private var request = ""
    @State private var base = ""
    @State private var setup = ""
    @State private var effort = Effort.standard
    @State private var repo: GitWorktree.Repo?
    @State private var problem: String?
    @FocusState private var typing: Bool

    private var ready: Bool {
        repo != nil && !base.isEmpty && !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New task in \(project.name)").ui(15, .semibold)
            TextEditor(text: $request)
                .ui(14)
                .focused($typing)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 120, maxHeight: 220)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .overlay(alignment: .topLeading) {
                    if request.isEmpty {
                        Text("What should be done?").ui(14).foregroundStyle(.tertiary)
                            .padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                    }
                }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Start from")
                    Picker("Start from", selection: $base) {
                        ForEach(repo?.branches ?? [], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().disabled(repo == nil).frame(maxWidth: 260, alignment: .leading)
                }
                GridRow {
                    Text("Effort")
                    Picker("Effort", selection: $effort) {
                        ForEach(Effort.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 260, alignment: .leading)
                }
                GridRow {
                    Text("Setup command")
                    TextField("Optional, e.g. npm ci", text: $setup).textFieldStyle(.roundedBorder)
                }
            }
            .ui(13)
            Text("The setup command runs in every new task of this project, because a fresh copy has no installed dependencies.")
                .ui(12).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").ui(13).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let repo, repo.changed > 0 {
                Label("\(repo.changed) uncommitted file\(repo.changed == 1 ? "" : "s") in this repository will not be in the task.",
                      systemImage: "info.circle")
                    .ui(13).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create task", action: create).buttonStyle(.borderedProminent).disabled(!ready)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Create the task (⌘↩)")
            }
        }
        .padding(20)
        .frame(width: 540)
        .task { await load() }
    }

    private func load() async {
        effort = store.localEffort
        setup = project.setupCommand ?? ""
        typing = true
        let folder = project.path
        let result = await Task.detached { Result { try GitWorktree.inspect(folder, path: ClaudeSession.loginPath) } }.value
        switch result {
        case .success(let r):
            repo = r
            let wanted = [project.baseBranch, r.current].compactMap { $0 }
            base = wanted.first { r.branches.contains($0) } ?? r.branches.first ?? ""
            if r.branches.isEmpty { problem = "This repository has no local branch to start from." }
        case .failure(let error):
            problem = error.localizedDescription
        }
    }

    private func create() {
        guard ready, let repo else { return }
        store.saveTaskSettings(project.id, base: base, setup: setup)
        if let error = store.createTask(in: project, repo: repo, request: request.trimmingCharacters(in: .whitespacesAndNewlines),
                                        base: base, effort: effort, taken: Set(repo.branches)) {
            problem = error
        } else {
            dismiss()
        }
    }
}
