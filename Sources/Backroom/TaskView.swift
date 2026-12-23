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
                    RoleTag(role: store.activeRole(task))
                    Text("\(state.label) · \(task.branch) from \(task.baseBranch)")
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
