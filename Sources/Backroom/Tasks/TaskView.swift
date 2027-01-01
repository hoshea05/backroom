import SwiftUI

/// Status dot of a task: orange needs the owner (blue in light mode), the accent color is working,
/// a ring has not started. In dark mode the Ink palette colours each state.
struct TaskDot: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: TaskState

    static func color(_ state: TaskState, theme: AppTheme) -> Color {
        switch state {
        case .working, .settingUp: return theme.accent
        case .needsYou, .proHold, .interrupted, .setupFailed, .ready:
            if theme.dark { return Color(hex: 0xFF9E5E) }
            return state == .setupFailed ? .red : Color(hex: 0x2F6FD0)
        case .waiting, .discarded: return .clear
        case .merged, .done: return theme.dark ? Color(hex: 0x63C98F) : .green
        }
    }

    var body: some View {
        let theme = AppTheme.of(colorScheme)
        Circle().fill(Self.color(state, theme: theme))
            .overlay { if state == .discarded || state == .waiting { Circle().stroke(theme.secondary, lineWidth: 1.5) } }
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// A task as a thread in the panel: its conversation, or what is in the way of it.
struct TaskPane: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let task: WorkTask
    @State private var discarding: WorkTask?

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        content.modifier(DiscardTaskDialog(task: $discarding))
    }

    @ViewBuilder private var content: some View {
        if store.taskBusy.contains(task.id) {
            message(task.isOpen ? "Closing the task…" : "Reopening the task…", working: true)
        } else if task.phase == .merged {
            message("Merged into \(task.baseBranch)",
                    detail: "One commit, \((task.mergedCommit ?? "").prefix(7)): \(task.title). Nothing was pushed.") {
                Button("Back") { store.closeThread() }.buttonStyle(.borderedProminent)
                Button("Remove from list") { store.forgetTask(task.id) }
            }
        } else if task.phase == .discarded {
            message(task.answered == true ? "Done, no files changed" : "This task is closed",
                    detail: "Its work is on the branch \(task.branch). Reopen it to continue the conversation.") {
                Button("Reopen") { Task { await store.reopenTask(task.id) } }.buttonStyle(.borderedProminent)
                Button("Remove from list") { store.forgetTask(task.id) }
            }
        } else if task.proHold == true {
            let p = store.activeProvider
            let cost = p.proCostRange.map { "about \($0) the main model (\(p.mainName)) per token" } ?? "much more than the main model (\(p.mainName)) per token"
            message("Triage chose the Pro model for this task",
                    detail: "\(p.proName) costs \(cost)\(p.offPeakHalfPrice ? " (half price off-peak)" : ""). "
                        + "Start it on the main model, or allow Pro. You can change it later in this thread's … menu.") {
                Button("Start on Main") { store.answerProHold(task.id, usePro: false) }.buttonStyle(.borderedProminent)
                Button("Start on Pro") { store.answerProHold(task.id, usePro: true) }
                Button("Discard…") { discarding = task }
            }
        } else if task.queued == true {
            message("Not started yet", detail: store.blockers(task).map { "It starts after “\($0.title)” is merged." }.joined(separator: "\n")) {
                Button("Back") { store.closeThread() }.buttonStyle(.borderedProminent)
                Button("Start now") { store.startNow(task.id) }
                Button("Discard…") { discarding = task }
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
            ChatView(session: session, project: session.project, taskID: task.id, inPanel: true)
        }
    }

    private func message(_ title: String, detail: String = "", log: String? = nil, working: Bool = false,
                         @ViewBuilder buttons: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 0) {
            TaskHeader(task: task)
            Divider()
            note(title, detail: detail, log: log, working: working, buttons: buttons)
        }
        .background(ThemedBackground(theme: theme))
    }

    private func note(_ title: String, detail: String, log: String?, working: Bool,
                      @ViewBuilder buttons: () -> some View) -> some View {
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
    }
}

/// The top line of anything open in the panel: back, what it is, and the whole window.
struct PanelBar<Title: View, Actions: View, More: View>: View {
    @EnvironmentObject var store: AppStore
    @ViewBuilder let title: Title
    /// What can be done with it; they move to a line of their own when the panel is narrow.
    @ViewBuilder let actions: Actions
    @ViewBuilder let more: More

    /// Other threads that wait for the owner, so a thread is not a dead end.
    private var waiting: Int {
        let here: UUID? = if case .task(_, let id) = store.selection { id } else { nil }
        return store.taskLanes(in: store.page).needsYou.filter { $0.id != here }.count
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                back
                named
                actions
                end
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) { back; named; end }
                HStack(spacing: 10) { actions }.padding(.leading, 30)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var named: some View {
        // Its ideal width decides whether everything fits on one line, not how long the title is.
        title.frame(minWidth: 130, idealWidth: 170, maxWidth: .infinity, alignment: .leading)
    }

    private var back: some View {
        let waiting = self.waiting
        return Button { store.closeThread() } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").ui(13, .semibold)
                if waiting > 0 { Text("\(waiting)").ui(12, .semibold).monospacedDigit() }
            }
            .foregroundStyle(.secondary)
            .frame(minWidth: 20, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help((store.threadFromBoard ? "Back to the board" : "Back to the threads")
              + (waiting > 0 ? ". \(waiting) other\(waiting == 1 ? " needs" : "s need") you." : ""))
        .accessibilityLabel(store.threadFromBoard ? "Back to the board" : "Back to the threads")
    }

    private var end: some View {
        HStack(spacing: 6) {
            Button { store.threadFull.toggle() } label: {
                Image(systemName: store.threadFull ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .ui(11, .medium).foregroundStyle(.secondary)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(store.threadFull ? "Show the chat beside it" : "Use the whole window")
            .accessibilityLabel(store.threadFull ? "Show the chat beside it" : "Use the whole window")
            more
        }
        .fixedSize()
    }
}

/// Title, state and what can be done, above a task's conversation.
struct TaskHeader: View {
    @EnvironmentObject var store: AppStore
    let task: WorkTask
    /// Only where its conversation is shown.
    var showChanges: Binding<Bool>? = nil
    @State private var discarding: WorkTask?

    var body: some View {
        let changes = store.taskChanges[task.id]
        let state = store.taskStates[task.id] ?? store.taskState(task)
        let changed = changes?.files.isEmpty == false
        PanelBar {
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).ui(14, .semibold).lineLimit(1)
                HStack(spacing: 5) {
                    TaskDot(state: state)
                    Text(state.label).ui(12).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .help("\(state.label) · \(TooltipText.short(task.title, fallback: task.title))\n\(store.activeRole(task).label), on \(task.branch) from \(task.baseBranch)")
        } actions: {
            if let showChanges {
                if store.taskOnPro(task), let ratio = store.activeProvider.proCostRange { ProCostBadge(ratio: ratio) }
                if state == .interrupted {
                    MainButton(title: "Continue") { store.continueTask(task.id) }
                        .help("Backroom or Claude Code stopped in the middle of the work")
                }
                Button { showChanges.wrappedValue.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(showChanges.wrappedValue ? "Conversation" : "Changes")
                        if let changes, changed, !showChanges.wrappedValue {
                            DiffCount(added: changes.added, removed: changes.deleted)
                        }
                    }
                    .monospacedDigit()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .fixedSize()
                .help("See what this task changed, file by file (⇧⌘D)")
                if changed, state != .working, state != .needsYou {
                    MainButton(title: "Merge") { Task { await store.mergeNow(task.id) } }
                        .fixedSize()
                        .help("Put the changes on \(task.baseBranch) as one commit")
                }
            }
        } more: {
            if task.isOpen {
                Menu {
                    if showChanges != nil, store.activeProvider.canUsePro {
                        Picker("Model", selection: Binding(get: { task.modelChoice }, set: { store.setTaskModel(task.id, to: $0) })) {
                            ForEach(ModelChoice.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .help(modelHelp(store.activeProvider))
                        Divider()
                    }
                    if showChanges != nil {
                        Button("Merge with a message…") { store.mergingTask = task.id }
                            .disabled(!changed || state == .working || state == .needsYou)
                    }
                    Button("Discard…", role: .destructive) { discarding = task }
                } label: {
                    Image(systemName: "ellipsis").ui(13, .semibold)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(.secondary)
                .frame(width: 24)
                .help("Model, merge with a message, discard")
                .accessibilityLabel("More for this thread")
            }
        }
        // While the agent works the numbers follow it.
        .task(id: state) {
            repeat {
                await store.loadChanges(task.id)
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            } while !Task.isCancelled && state == .working
        }
        .modifier(DiscardTaskDialog(task: $discarding))
    }

    private func modelHelp(_ p: Provider) -> String {
        let cost = p.proCostRange.map { "Pro costs about \($0) the main model per token; " } ?? ""
        return "Model for this task: Auto sends clearly hard (High or Max thinking) work to \(p.proName) and ordinary work to \(p.mainName). "
            + "\(cost)pick Main or Auto to stop using Pro. Main or Pro pins it; a change applies from the next turn."
    }
}

/// A small orange tag that a task uses the Pro model, with how much dearer it is.
struct ProCostBadge: View {
    let ratio: String

    var body: some View {
        Text("Pro ~\(ratio)")
            .ui(10.5, .semibold)
            .foregroundStyle(.orange)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(.orange.opacity(0.14)))
            .fixedSize()
            .help("The Pro model costs about \(ratio) the main model per token (half price off-peak). Pick Main or Auto in the thread's … menu to stop using Pro.")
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
