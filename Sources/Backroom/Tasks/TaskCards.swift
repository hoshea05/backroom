import SwiftUI

/// Under the project's chat: every open task, how far it is, and what the owner can do with it.
struct TaskCards: View {
    @EnvironmentObject var store: AppStore
    let projectID: UUID
    let follow: ScrollFollow

    var body: some View {
        // In the order they were handed out, like the chat itself.
        let tasks = Array(store.tasks(in: projectID, open: true).reversed())
        let cards = tasks.map { TaskCard(store: store, task: $0, state: store.taskStates[$0.id] ?? store.taskState($0), facts: facts($0)) }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(cards, id: \.task.id) { $0.equatable() }
        }
        // Follows a card that appears or grows, as long as the reader is at the bottom.
        .onChange(of: cards.map(\.height)) { follow.pin() }
        .task(id: tasks.map(\.id)) { for t in tasks { await store.loadChanges(t.id) } }
    }

    private func facts(_ t: WorkTask) -> TaskCard.Facts {
        let changes = store.taskChanges[t.id]
        return .init(files: changes?.files.count, added: changes?.added ?? 0, deleted: changes?.deleted ?? 0,
                     blockers: store.blockers(t).map(\.title), away: store.ownerIsAway(projectID), busy: store.taskBusy.contains(t.id),
                     role: store.activeRole(t))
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

    /// Changes when the card gets another height.
    var height: String { "\(task.id)\(state)\(facts.files ?? 0 > 0)\(task.lastWords?.count ?? 0)\(task.plan?.waitsFor ?? "")" }

    private var theme: AppTheme { .of(colorScheme) }
    private var changed: Bool { (facts.files ?? 0) > 0 }
    private var atWork: Bool { state == .working || state == .settingUp }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TaskDot(state: state, unread: true)
                Text(task.title).ui(14, .semibold).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 8)
                Text(facts.busy ? "One moment…" : state.label).ui(12)
                    .foregroundStyle(state == .waiting ? theme.secondary : atWork ? theme.accent : TaskDot.color(state, theme: theme))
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

    private var detail: String {
        switch state {
        case .waiting:
            if !facts.blockers.isEmpty { return "Starts after " + facts.blockers.map { "\u{201C}\($0)\u{201D}" }.joined(separator: " and ") + " is merged." }
            return facts.away ? "Waits for you: nobody was here for a while." : "Starts when another task has ended."
        case .settingUp: return "Preparing its own copy of the code."
        case .working:
            var out = facts.role == task.agentRole ? "" : "\(facts.role.label) is looking at it. "
            if let plan = task.plan, plan.parts.count > 1, let part = plan.part { out += "Part \(plan.current + 1) of \(plan.parts.count): \(part.title)" }
            return out.isEmpty ? words : out
        case .needsYou: return "It has a question, see below."
        case .interrupted: return "It was stopped in the middle of its work."
        case .setupFailed: return task.setupError ?? ""
        case .ready where task.plan?.waitsFor != nil: return task.plan?.waitsFor ?? ""
        case .ready:
            let n = facts.files ?? 0
            let lines = [facts.added > 0 ? "+\(facts.added)" : "", facts.deleted > 0 ? "−\(facts.deleted)" : ""].filter { !$0.isEmpty }.joined(separator: " ")
            let files = n == 0 ? "No files changed." : "\(n) file\(n == 1 ? "" : "s") changed" + (lines.isEmpty ? "" : ", " + lines)
            return (words.isEmpty ? "" : words + "\n") + files
        case .discarded, .merged: return ""
        }
    }

    /// What was asked, until the agent has said something itself; one paragraph at most.
    private var words: String {
        let text = task.lastWords ?? task.request
        let line = text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return String(line.filter { !"*`#".contains($0) }.trimmingCharacters(in: .whitespaces).prefix(200))
    }

    private var hasButtons: Bool {
        switch state {
        case .waiting: return facts.blockers.isEmpty
        case .ready, .interrupted, .setupFailed: return true
        default: return false
        }
    }

    @ViewBuilder private var buttons: some View {
        switch state {
        case .waiting:
            Button("Start now") { store.ownerIsHere(task.projectID); store.startNow(task.id) }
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
            Button("Close") { Task { await store.discardTask(task.id) } }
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
        if let t = store.tasks(in: projectID, open: true).last(where: { store.liveTaskSession($0)?.pending.isEmpty == false }),
           let session = store.liveTaskSession(t) {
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
