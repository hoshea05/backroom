import SwiftUI

/// Above Triage's input: the one task that most needs the owner now — a question, a stopped turn,
/// a failed setup, or else ready work. Working and Next tasks stay in the sidebar; the
/// conversation never stacks a card for each task.
struct TriageTaskCard: View {
    @EnvironmentObject var store: AppStore
    let projectID: UUID
    let follow: ScrollFollow
    /// The task whose question is already shown above the input, so its card is left out.
    var excluded: UUID? = nil

    var body: some View {
        if let task = store.taskNeedingOwner(in: projectID, excluding: excluded) {
            let state = store.taskStates[task.id] ?? store.taskState(task)
            let facts = facts(task)
            let card = TaskCard(store: store, task: task, state: state, facts: facts)
            card
                .id(task.id)
                // The card sits outside the transcript: when it appears, changes task or grows,
                // keep the newest message in view if the reader is at the bottom.
                .onAppear { follow.pin() }
                .onChange(of: signature(task, state: state, card: card, facts: facts)) { follow.pin() }
                .task(id: task.id) { await store.loadChanges(task.id) }
                .frame(maxWidth: ChatLayout.width)
                .padding(.horizontal, 28).padding(.top, 6)
                .frame(maxWidth: .infinity)
        }
    }

    private func facts(_ t: WorkTask) -> TaskCard.Facts {
        let changes = store.taskChanges[t.id]
        return .init(files: changes?.files.count, added: changes?.added ?? 0, deleted: changes?.deleted ?? 0,
                     blockers: store.blockers(t).map(\.title), away: store.ownerIsAway(projectID), busy: store.taskBusy.contains(t.id),
                     role: store.activeRole(t), pro: store.taskOnPro(t))
    }

    /// Changes when the card gets another height: another task, detail or button.
    private func signature(_ t: WorkTask, state: TaskState, card: TaskCard, facts: TaskCard.Facts) -> String {
        "\(t.id)|\(t.title)|\(state.label)|\(card.detail)|\(facts.files ?? -1)|\(facts.added)|\(facts.deleted)|"
            + "\(facts.busy)|\(facts.role.rawValue)|\(t.unread)|\(t.plan?.waitsFor ?? "")|\(facts.pro)"
    }
}

struct TaskCard: View, Equatable {
    struct Facts: Equatable {
        /// nil = not known yet.
        var files: Int?
        var added: Int
        var deleted: Int
        var blockers: [String]
        var away: Bool
        var busy: Bool
        var role: WorkTask.Role
        var pro: Bool
    }
    @Environment(\.colorScheme) private var colorScheme
    /// Only for what the buttons do: the card is drawn again when its values change.
    let store: AppStore
    let task: WorkTask
    let state: TaskState
    let facts: Facts

    nonisolated static func == (a: TaskCard, b: TaskCard) -> Bool {
        a.task == b.task && a.state == b.state && a.facts == b.facts
    }

    private var theme: AppTheme { .of(colorScheme) }
    private var changed: Bool { (facts.files ?? 0) > 0 }
    private var atWork: Bool { state == .working || state == .settingUp }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TaskDot(state: state, unread: task.unread)
                Text(task.title).ui(14, .semibold).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 8)
                RoleTag(role: facts.role)
                if facts.pro, let ratio = store.activeProvider.proCostRange { ProCostBadge(ratio: ratio) }
                Text(facts.busy ? "One moment…" : state.label).ui(12)
                    .foregroundStyle(state == .waiting ? theme.secondary : atWork ? theme.accent : TaskDot.color(state, theme: theme))
                    .fixedSize()
            }
            if !detail.isEmpty {
                Text(detail).ui(13).foregroundStyle(theme.secondary).lineSpacing(3).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if hasButtons { HStack(spacing: 8) { buttons }.disabled(facts.busy).padding(.top, 4) }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(RoundedRectangle(cornerRadius: 12).fill(theme.dark ? Color.white.opacity(0.045) : Color.black.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09)))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { open() }
        .help("Click to see its work")
    }

    var detail: String {
        switch state {
        case .waiting:
            if !facts.blockers.isEmpty { return "Starts after " + facts.blockers.map { "\u{201C}\($0)\u{201D}" }.joined(separator: " and ") + " is merged." }
            return facts.away ? "Waits for you: nobody was here for a while." : "Starts when another task has ended."
        case .settingUp: return "Preparing its own copy of the code."
        case .working:
            var out = facts.role == task.agentRole ? "" : "\(facts.role.label) is looking at it. "
            if let plan = task.plan, plan.parts.count > 1, let part = plan.part { out += "Part \(plan.current + 1) of \(plan.parts.count): \(part.title)" }
            return out
        default: return store.taskCardLine(task, state: state)
        }
    }

    private var hasButtons: Bool {
        switch state {
        case .waiting: return facts.blockers.isEmpty
        case .proHold: return true
        case .ready, .interrupted, .setupFailed: return true
        case .working: return task.modelChoice == .pro
        default: return false
        }
    }

    @ViewBuilder private var buttons: some View {
        switch state {
        case .waiting:
            Button("Start now") { store.ownerIsHere(task.projectID); store.startNow(task.id) }
        case .proHold:
            Button("Start on Main") { store.answerProHold(task.id, usePro: false) }.buttonStyle(.borderedProminent)
            Button("Start on Pro") { store.answerProHold(task.id, usePro: true) }
        case .working:
            Button("Switch to Auto") { store.setTaskModel(task.id, to: .auto) }
                .help("Stop using the Pro model from the next turn on")
        case .interrupted:
            Button("Continue") { store.continueTask(task.id) }.buttonStyle(.borderedProminent)
        case .setupFailed:
            Button("Try again") { store.setUpTask(task.id) }.buttonStyle(.borderedProminent)
            Button("Look at it") { open() }
        case .ready where task.plan?.waitsFor != nil:
            Button("Look at it") { open() }.buttonStyle(.borderedProminent)
        case .ready where changed:
            Button("Merge") { store.mergingTask = task.id }.buttonStyle(.borderedProminent)
                .help("Put the changes on \(task.baseBranch) as one commit")
            Button("See changes") { store.showChangesOf = task.id; open() }
        case .ready where facts.files != nil:
            Button("Close") { Task { await store.discardTask(task.id, answered: true) } }
                .help("Take it off the list. It changed no files.")
        default:
            Button("Look at it") { open() }
        }
    }

    private func open() { store.selection = .task(project: task.projectID, id: task.id) }
}

/// Above the input of the project's chat: what one of its tasks wants to know.
struct TaskQuestions: View {
    @EnvironmentObject var store: AppStore
    let projectID: UUID

    var body: some View {
        if let t = store.taskWithQuestion(in: projectID), let session = store.liveTaskSession(t) {
            PendingRequest(session: session, title: t.title).id(t.id)
        }
    }
}

/// The question or approval a conversation waits for. `title`: the task that asks, when it is not the
/// conversation shown.
struct PendingRequest: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    var title: String?

    var body: some View {
        if let req = session.pending.first {
            VStack(alignment: .leading, spacing: 0) {
                if let title {
                    Text(title).ui(12, .semibold).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.of(colorScheme).cardFill)
                }
                if req.toolName == "AskUserQuestion" {
                    QuestionView(request: req, session: session)
                } else {
                    ApprovalView(request: req, session: session)
                }
            }
            .modifier(FadeIn())
            .id(req.id)
        }
    }
}

/// Above the project's chat while a proposed setup waits for the owner.
struct SetupBar: View {
    @EnvironmentObject var store: AppStore
    let project: Project

    var body: some View {
        if let draft = store.teamDrafts[project.id] {
            HStack(spacing: 10) {
                Text(draft.team == nil ? "The suggested project setup cannot be read." : "I wrote down what I learned about \(project.name).")
                    .ui(13).lineLimit(1)
                Spacer(minLength: 8)
                Button("Look at it") { store.selection = .home(project: project.id) }
                if draft.team != nil {
                    Button("Use it") { store.acceptDraft(project.id) }.buttonStyle(.borderedProminent)
                        .help("Every agent in this project is told this from now on")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
        }
    }
}
