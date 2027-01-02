import Foundation

/// One piece of work in a project: a request, its own git worktree and branch, and the
/// conversations that work on it. (Named WorkTask because Swift's own `Task` is used everywhere.)
struct WorkTask: Identifiable, Codable, Equatable {
    /// Who works: the Coder, the project's chat, or one of the project's sub-agents by its name.
    struct Role: RawRepresentable, Codable, Hashable {
        let rawValue: String
        static let coder = Role(rawValue: "coder")
        static let triage = Role(rawValue: "triage")
        /// `rules-checker` → "Rules checker"
        var label: String {
            let words = rawValue.replacingOccurrences(of: "-", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }
    enum Phase: String, Codable {
        /// The worktree is being made and the setup command runs.
        case setup
        case active
        /// Closed without merging; the work stays on `branch`.
        case discarded
        /// On the base branch as `mergedCommit`.
        case merged
    }
    struct Conversation: Codable, Equatable {
        let id: String              // Claude Code session id
        var role: Role
        var startedAt: Date
    }

    var id = UUID()
    let projectID: UUID
    var title: String
    /// False once the owner or the title model has named the task.
    var draftTitle = true
    /// What the owner asked for when creating the task.
    var request: String
    /// Folder of the project when the task was made, and the repository around it.
    let projectPath: String
    let repo: String
    /// The project folder relative to the repository ("" when they are the same).
    let subdir: String
    let baseBranch: String
    var baseCommit = ""
    var branch: String
    let worktree: String
    /// Effort for the first message; afterwards each conversation remembers its own.
    let effort: String
    /// Thinking depth the owner picked for the task; nil = automatic.
    var thinking: Thinking?
    /// Model choice for the task (nil = Auto): Auto starts clearly hard work on the Pro model
    /// when the provider has one; Main and Pro pin it.
    var model: String?
    var modelChoice: ModelChoice {
        get { ModelChoice(rawValue: model ?? "") ?? .auto }
        set { model = newValue == .auto ? nil : newValue.rawValue }
    }
    /// Who the task was given to; nil = the Coder.
    var role: Role?
    var conversations: [Conversation] = []
    var phase: Phase = .setup
    /// Why setting up stopped (nil while it runs).
    var setupError: String?
    /// A turn was started and has not ended. Still set after a quit or a crash: interrupted.
    var wasRunning = false
    /// Something finished that the owner has not looked at yet.
    var unread = false
    var createdAt = Date()
    var closedAt: Date?
    var mergedCommit: String?
    /// The work in parts, once the agent has proposed it.
    var plan: TaskPlan?
    // Tasks the project's chat has handed out (see DispatchActions.swift).
    var fromChat: Bool?
    /// Not started yet. `after`: tasks that have to be closed first.
    var queued: Bool?
    var after: [UUID]?
    /// Triage chose the Pro model and it waits for the owner's OK before it starts
    /// (Settings → General: Ask before Triage starts a task on Pro). nil = not held.
    var proHold: Bool?
    /// Turns so far, and the one the chat was last told about.
    var turns: Int?
    var reported: Int?
    /// How often the chat sent the work back without the owner.
    var sentBack: Int?
    /// Closed with an answer instead of changes: nothing was thrown away.
    var answered: Bool?
    /// The last thing the agent said.
    var lastWords: String?
    /// The owner's pictures that came with the request, and the line for the history when it is merged.
    var pictures: [String]?
    var commit: String?
    /// The owner wants it to wait although it could start.
    var paused: Bool?

    /// Where the agent works.
    var workdir: String { subdir.isEmpty ? worktree : worktree + "/" + subdir }
    var isOpen: Bool { phase == .setup || phase == .active }
    var agentRole: Role { role ?? .coder }
}

/// What the list of threads and the task header show. Derived from the record and the live conversation.
enum TaskState: Equatable {
    case waiting, proHold, settingUp, setupFailed, working, needsYou, interrupted, ready, discarded, done, merged

    var label: String {
        switch self {
        case .waiting: return "Next"
        case .proHold: return "Allow Pro?"
        case .settingUp: return "Setting up"
        case .setupFailed: return "Setup failed"
        case .working: return "Working"
        case .needsYou: return "Needs you"
        case .interrupted: return "Interrupted"
        case .ready: return "Ready for you"
        case .discarded: return "Discarded"
        case .done: return "Done"
        case .merged: return "Merged"
        }
    }

    static func of(_ t: WorkTask, working: Bool, waiting: Bool) -> TaskState {
        switch t.phase {
        case .discarded: return t.answered == true ? .done : .discarded
        case .merged: return .merged
        case .setup where t.proHold == true: return .proHold
        case .setup where t.queued == true: return .waiting
        case .setup: return t.setupError == nil ? .settingUp : .setupFailed
        case .active:
            if waiting { return .needsYou }
            if working { return .working }
            return t.wasRunning ? .interrupted : .ready
        }
    }
}

extension TaskState {
    /// How open tasks are grouped, in the list of threads, on the board and on the project's page.
    enum Lane: String, CaseIterable, Identifiable {
        case needsYou = "Needs you"
        case working = "Working"
        case next = "Next"
        var id: String { rawValue }
        var title: String { rawValue }
    }

    /// The lane an open task is listed in; nil once the task is finished. Queued tasks wait in
    /// Next; a question, trouble or finished work to merge is in Needs you.
    var lane: Lane? {
        switch self {
        case .needsYou, .proHold, .interrupted, .setupFailed, .ready: return .needsYou
        case .working, .settingUp: return .working
        case .waiting: return .next
        case .merged, .discarded, .done: return nil
        }
    }
}

enum TaskStore {
    /// Self-tests keep their tasks away from the real ones.
    private static let testDir = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"]
    static var file: String { (testDir ?? Paths.configDir) + "/backroom-tasks.json" }
    /// Outside the projects, so editors and build tools do not pick the copies up.
    static var worktreeRoot: String { (testDir ?? Paths.home + "/.backroom") + "/worktrees" }

    static func load(_ file: String = TaskStore.file) -> [WorkTask] {
        var list = SafeFile.read([WorkTask].self, from: file) ?? []
        // Setting up does not survive a restart; Retry picks it up where it stopped.
        for i in list.indices where list[i].phase == .setup && list[i].setupError == nil && list[i].queued != true {
            list[i].setupError = "Backroom was closed while the task was being set up."
        }
        return list
    }

    static func save(_ list: [WorkTask], to file: String = TaskStore.file) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(list) { SafeFile.write(data, to: file) }
    }

    /// Short name used for the branch and the folder, e.g. `1223-a7f2`.
    static func shortName(_ date: Date = Date(), taken: (String) -> Bool) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        while true {
            let name = String(format: "%02d%02d-%04x", c.month ?? 0, c.day ?? 0, Int.random(in: 0...0xFFFF))
            if !taken(name) { return name }
        }
    }

    /// Folder for a project's worktrees: readable, and different for two projects of one name.
    static func folder(for project: Project) -> String {
        let name = String(project.name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            .split(separator: "-").joined(separator: "-")
        return worktreeRoot + "/" + (name.isEmpty ? "project" : name) + "-" + project.id.uuidString.prefix(4).lowercased()
    }

    /// First line of the request, until the title model has named the task.
    static func title(from request: String) -> String {
        let line = request.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.isEmpty ? "Task" : line.count > 40 ? String(line.prefix(40)) + "…" : line
    }
}

/// What a conversation has to know when it works on a task instead of in the project folder.
struct TaskContext: Equatable {
    let worktree: String
    let branch: String
    let baseBranch: String
    /// The owner's own checkout, which the task must leave alone.
    let mainCheckout: String

    init(_ t: WorkTask) {
        worktree = t.worktree
        branch = t.branch
        baseBranch = t.baseBranch
        mainCheckout = t.repo
    }

    /// Appended to Claude Code's system prompt.
    var prompt: String {
        """
        TASK WORKTREE (set by the owner in the Backroom app):
        - You work on one task in its own git worktree: \(worktree), on branch \(branch), started from \(baseBranch).
          Other agents may be working on other tasks of this repository at the same time.
        - The owner's own checkout is \(mainCheckout). Do not change anything in it.
        - Stay on your branch. You may commit there. Do not merge into \(baseBranch), push, delete or move branches,
          or use git stash or git worktree: the repository is shared, and the owner decides when to merge.
        - Files that git ignores (dependencies, build output, local settings) may be missing here; set them up in this folder.
        - When your work changes something that can be seen, look at the result before you say it is done: run it or draw the view, save a
          picture in /tmp, open it with Read, and compare it with what was asked and with the owner's pictures. Do not take over the owner's
          screen, mouse or windows for that. Name the picture's full path in your last message. If you could not look at it, say so first.
        - When you finish the task, end your last message with a short summary of what you did; Backroom records it in the project's Progress.
        """
    }
}
