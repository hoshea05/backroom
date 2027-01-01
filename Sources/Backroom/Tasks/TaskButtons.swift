import SwiftUI

/// What the owner can do about a thread right now, on its row in the list. Most of the time that is
/// one click: merge, answer, go on.
struct TaskButtons: View {
    @EnvironmentObject var store: AppStore
    let task: WorkTask
    let state: TaskState

    private func open() { store.selection = .task(project: task.projectID, id: task.id) }

    /// Whether `body` shows anything for a thread in this state.
    static func any(_ state: TaskState, blocked: Bool) -> Bool {
        switch state {
        case .waiting: return !blocked
        case .proHold, .interrupted, .setupFailed, .ready: return true
        default: return false
        }
    }

    var body: some View {
        let changes = store.taskChanges[task.id]
        HStack(spacing: 8) {
            switch state {
            case .waiting:
                Button("Start now") { store.ownerIsHere(task.projectID); store.startNow(task.id) }
            case .proHold:
                main("Start on Main") { store.answerProHold(task.id, usePro: false) }
                Button("Start on Pro") { store.answerProHold(task.id, usePro: true) }
            case .interrupted:
                main("Continue") { store.continueTask(task.id) }
            case .setupFailed:
                main("Try again") { store.setUpTask(task.id) }
                Button("Look at it") { open() }
            case .ready where task.plan?.waitsFor != nil:
                main("Look at it") { open() }
            case .ready where changes?.files.isEmpty == false:
                main("Merge") { Task { await store.mergeNow(task.id) } }
                    .help("Put the changes on \(task.baseBranch) as one commit")
                Button { store.showChangesOf = task.id; open() } label: {
                    HStack(spacing: 5) {
                        Text("Changes")
                        DiffCount(added: changes?.added ?? 0, removed: changes?.deleted ?? 0)
                    }
                }
            case .ready where changes != nil:
                Button("Close") { Task { await store.discardTask(task.id, answered: true) } }
                    .help("Take it off the list. It changed no files.")
            case .ready:
                Button("Look at it") { open() }
            default:
                EmptyView()
            }
        }
        .controlSize(.small)
        .disabled(store.taskBusy.contains(task.id))
    }

    private func main(_ title: String, action: @escaping () -> Void) -> some View {
        MainButton(title: title, action: action)
    }
}

/// The text of a filled button, readable on the accent colour. In a window that is not active the
/// system takes that colour away, and the text follows.
struct FilledLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var active
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        let theme = AppTheme.of(colorScheme)
        Text(title).foregroundStyle(active == .inactive ? theme.text : theme.sendIcon)
    }
}

/// The filled button of a row.
struct MainButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { FilledLabel(title) }
            .buttonStyle(.borderedProminent)
    }
}

/// A thread's question on its row. One with a few answers is answered right there; anything else, and
/// every permission, opens the thread, where all of it can be read first.
struct ThreadAsk: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let open: () -> Void

    /// The one question that buttons can answer.
    static func simple(_ request: PermissionRequest) -> AskQuestion? {
        guard request.toolName == "AskUserQuestion" else { return nil }
        let all = AskUserQuestion.parse(request.input)
        guard all.count == 1, let q = all.first, !q.multiSelect, (1...4).contains(q.options.count) else { return nil }
        return q
    }

    static func line(_ request: PermissionRequest) -> String {
        if request.toolName == "ExitPlanMode" { return "It has a plan for you to approve." }
        guard request.toolName == "AskUserQuestion" else { return "It asks to use \(request.toolName)." }
        return AskUserQuestion.parse(request.input).first?.text ?? "It has a question for you."
    }

    var body: some View {
        if let request = session.pending.first {
            VStack(alignment: .leading, spacing: 7) {
                Text(Self.line(request)).ui(12.5).foregroundStyle(AppTheme.of(colorScheme).text).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let q = Self.simple(request) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { answers(q, request) }
                        VStack(alignment: .leading, spacing: 6) { answers(q, request) }
                    }
                } else {
                    MainButton(title: "Look at it", action: open)
                }
            }
            .controlSize(.small)
            .id(request.id)
        }
    }

    @ViewBuilder private func answers(_ q: AskQuestion, _ request: PermissionRequest) -> some View {
        ForEach(q.options) { option in
            Group {
                if option.id == q.options.first?.id {
                    MainButton(title: option.label) { session.answerQuestion(request, answers: [q.text: option.label]) }
                } else {
                    Button(option.label) { session.answerQuestion(request, answers: [q.text: option.label]) }
                }
            }
            .lineLimit(1)
            .help(option.detail)
        }
    }
}

/// The question or approval a conversation waits for.
struct PendingRequest: View {
    @ObservedObject var session: ClaudeSession

    var body: some View {
        if let req = session.pending.first {
            Group {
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
