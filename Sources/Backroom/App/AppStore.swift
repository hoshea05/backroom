import SwiftUI
import Combine

/// What the window shows: a fresh session, a saved Backroom conversation, a Claude Code one, a task,
/// a project's board, or its own page.
enum Selection: Hashable {
    case newTask(project: UUID, token: UUID)
    case session(project: UUID, id: String)
    case claude(project: UUID, file: String)
    case task(project: UUID, id: UUID)
    case home(project: UUID)
    case board(project: UUID)
    /// Always in General, and never saved.
    case incognito(token: UUID)

    var projectID: UUID {
        switch self {
        case .newTask(let p, _), .session(let p, _), .claude(let p, _), .task(let p, _), .home(let p), .board(let p): return p
        case .incognito: return Project.generalID
        }
    }
    var isTask: Bool { if case .task = self { return true }; return false }
    var isBoard: Bool { if case .board = self { return true }; return false }
}

/// The app's state: projects, conversations, tasks and settings. What can be done with them is in
/// extensions, by subject: SessionActions, ProjectActions, TeamActions, TaskActions, PlanActions,
/// DispatchActions and Incognito.
@MainActor
final class AppStore: ObservableObject {
    static weak var current: AppStore?
    /// Conversations not tied to a project. They run in the home folder and can be moved later.
    static let general = Project(id: Project.generalID, name: "General", path: Paths.general)

    @Published var projects: [Project] = ProjectStore.load()
    @Published var providers: [Provider] = ProviderStore.load()
    @Published var selection: Selection? {
        didSet {
            if let p = selection?.projectID, lastProject != p.uuidString { lastProject = p.uuidString }
            if case .task(_, let id) = selection { markTaskRead(id) }
            if let s = selection.flatMap({ sessions[$0] }) {
                s.lastUsed = Date()
            }
            // The project's chat stays on screen beside its pages and threads.
            if let p = selection?.projectID, triageUnread.contains(p) { triageUnread.remove(p) }
            // No side-chat column on a page or on a selection that does not show a conversation.
            if sideChatOpen, !hasSideChat(selection) { sideChatOpen = false }
            // A thread closes to where it was opened; a fresh one starts beside the chat.
            if oldValue != selection {
                if !isThread(selection) { threadFromBoard = false; threadFull = false }
                else if !isThread(oldValue) { threadFromBoard = oldValue?.isBoard == true }
            }
            // Remember where the owner was in General, so its tab opens there again.
            if let sel = selection, sel.projectID == Self.general.id {
                lastGeneralSelection = sel
                let saved = Self.generalSelectionString(sel) ?? ""
                // Self-tests make up conversations; the owner's saved place stays as it is.
                if ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] == nil, saved != lastGeneralSaved {
                    lastGeneralSaved = saved
                }
            }
        }
    }
    /// The last selection in General: where its tab returns when the owner has been in a project.
    var lastGeneralSelection: Selection?
    /// The thread on screen was opened from the board and goes back there.
    private(set) var threadFromBoard = false
    /// The thread on screen has the whole window, without the project's chat beside it.
    @Published var threadFull = false {
        didSet { if !threadFull, triageUnread.contains(page) { triageUnread.remove(page) } }
    }
    /// The list of threads is folded away. What the owner opens by itself, a thread or the board, still shows.
    @Published var panelFolded = UserDefaults.standard.bool(forKey: "panelFolded") {
        didSet { if ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] == nil { UserDefaults.standard.set(panelFolded, forKey: "panelFolded") } }
    }
    /// What the panel showed when it was folded, to come back to.
    private var panelBehind: Selection?
    /// Groups of the list that are open: things for later, finished work and old conversations start folded.
    @Published var unfolded: Set<String> = []
    /// One message for the owner, shown as an alert.
    @Published var notice: String?

    // Conversations (see SessionActions.swift).
    /// Backroom's own, newest first; no entry = not read yet.
    @Published var sessionLists: [UUID: [SessionInfo]] = [:]
    /// Those of Claude Code that belong to a project.
    @Published var claudeLists: [UUID: [SessionInfo]] = [:]
    /// Session ids whose title is being summarized right now.
    @Published var titling: Set<String> = []
    /// Conversations used since launch; they stay out of the history.
    @Published var recentChats: Set<String> = []
    var sessions: [Selection: ClaudeSession] = [:]
    /// Lists being read; true = read once more afterwards, something changed meanwhile.
    var listing: [UUID: Bool] = [:]
    var claudeScan: Bool?
    /// Bumped when a conversation starts, ends, waits, or hands over to a sub-agent.
    @Published var activity = 0
    /// Open incognito sessions, oldest first (see Incognito.swift).
    @Published var incognito: [UUID] = []
    /// Side-chat threads of conversations and tasks, by key (see SideChatKey), saved in
    /// ~/.claude-ds/backroom-side-chats.json.
    @Published var sideChats: [String: [SideQuestion]] = SideChatStore.load()
    /// The side-chat column is open for the conversation on screen.
    @Published var sideChatOpen = false

    // Tasks (see TaskActions.swift).
    @Published var allTasks: [WorkTask] = TaskStore.load()
    @Published var taskStates: [UUID: TaskState] = [:]
    /// Latest output of a running or failed setup command.
    @Published var taskSetupLog: [UUID: String] = [:]
    /// Tasks being closed or reopened right now.
    @Published var taskBusy: Set<UUID> = []
    /// What each open task changed so far.
    @Published var taskChanges: [UUID: TaskChanges] = [:]
    /// Remarks on a task's changes that were not sent yet.
    @Published var taskComments: [UUID: [LineComment]] = [:]
    /// The task whose merge is being confirmed.
    @Published var mergingTask: UUID?
    var taskSetups: [UUID: TaskSetup] = [:]
    /// Parts Backroom is busy with itself: running the check, or git (see PlanActions.swift).
    @Published var partJobs: [UUID: TaskSetup] = [:]
    /// Open this task on its changes.
    var showChangesOf: UUID?

    // Projects as pages (see TeamActions.swift).
    /// The quick-switch list (⇧⌘P) is open as a sheet.
    @Published var pickingProject = false
    @Published var teams: [UUID: ProjectTeam] = [:]
    @Published var teamDrafts: [UUID: TeamDraft] = [:]
    /// Each project's Progress / Notes tracker, read when its setup is loaded (see ProjectProgress.swift).
    @Published var progress: [UUID: ProjectProgress] = [:]
    /// Sub-agents found in the projects' own `.claude/agents`.
    @Published var ownAgents: [UUID: [TeamRole]] = [:]

    // The project's chat, which hands out work (see DispatchActions.swift).
    /// Chats without a message yet, with their project.
    var triageTokens: [UUID: UUID] = [:]
    /// When the owner last did something in a project.
    var ownerSeen: [UUID: Date] = [:]
    /// What Triage has not been told yet about tasks, and the projects where it is answering that.
    var reports: [UUID: [TaskReport]] = [:]
    var reportTurns: Set<UUID> = []
    /// What could not be handed out, for Triage's next message, and how often it was asked to write a block again.
    var handTrouble: [UUID: [String]] = [:]
    var askedAgain: [UUID: Int] = [:]
    /// Where new work starts, and newer branches beside it.
    var baseNews: [UUID: String] = [:]
    /// How long a task has to be at rest before it counts as ended (tests use less).
    var reportDelay = 2.0
    /// Projects where Triage said something by itself that the owner has not seen.
    @Published var triageUnread: Set<UUID> = []
    /// Tasks Triage has started without the owner since they last wrote.
    var startedAlone: [UUID: Int] = [:]
    /// What Triage last told about each task at work (see FollowUp.swift).
    var followed: [UUID: Followed] = [:]
    var followPace = FollowPace()

    // The boards, read when first needed (see BoardActions.swift).
    @Published var boards: [UUID: Board] = [:]
    /// Things on the list that were dragged to work and wait for Triage's answer.
    /// The message of each is kept, to tell whether Triage has read it.
    @Published var boardHanded: [UUID: [UUID: String]] = [:]
    /// A board file that could not be read or a change that could not be saved, shown on the board.
    @Published var boardProblems: [UUID: BoardStore.Problem] = [:]
    /// Dates Triage gave without the owner's words, until it has been told.
    var boardRefused: [UUID: [String]] = [:]
    /// Conversations of the board's former chat per project, kept out of History (see BoardChat.swift).
    var boardChatIDs: [UUID: Set<String>] = [:]

    // Settings.
    @AppStorage("effort") private var effortRaw = Effort.natural.rawValue
    /// How long one part of the work may get (see WorkLimit).
    @AppStorage("partMinutes") var partMinutes = WorkLimit().minutes
    @AppStorage("partLines") var partLines = WorkLimit().lines
    @AppStorage("partAgents") var partAgents = WorkLimit().agents
    /// How long Claude may go on by itself, checking itself in between, before it waits for the owner.
    @AppStorage("aloneMinutes") var aloneMinutes = 30
    /// Triage's Pro tasks wait for the owner's OK before they start (Settings → General).
    @AppStorage("askBeforePro") var askBeforePro = true
    @AppStorage("permMode") private var modeRaw = PermissionMode.auto.rawValue
    @AppStorage("activeProvider") private var activeProviderRaw = ""
    @AppStorage("lastProject") var lastProject = ""
    @AppStorage("lastGeneralSelection") private var lastGeneralSaved = ""

    init() {
        if PermissionMode(rawValue: modeRaw) == nil || (mode == .bypass && !allowBypass) { mode = .auto }
        for p in projects { loadTeam(p.id) }
        // Start where the owner was: General's last conversation, or the chat of the project used last.
        var start = projects.first { $0.id.uuidString == lastProject } ?? projects.first
        if lastProject == Self.general.id.uuidString, ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] == nil,
           let saved = Self.generalSelection(fromString: lastGeneralSaved), isGeneralSelection(saved) {
            selection = saved
            lastGeneralSelection = saved
            start = nil
        } else {
            selection = start.map { chatSelection($0.id) } ?? .newTask(project: Self.general.id, token: UUID())
        }
        AppStore.current = self
        // The window does not wait for the lists. What it shows first is read first.
        let folders = allProjects.map(\.path)
        Task.detached(priority: .userInitiated) { for f in folders { ClaudeImport.linkMemory(projectPath: f) } }
        for p in ([start].compactMap { $0 } + allProjects.filter { $0.id != start?.id }) { refresh(p.id) }
        reloadClaude()
        watchIdle()
        watchTasks()
        // What was cut off when Backroom was last closed.
        if let start { Task { @MainActor [weak self] in self?.ownerIsHere(start.id); self?.catchUp(start.id) } }
    }

    // MARK: Looking things up

    /// General first, then the owner's projects.
    var allProjects: [Project] { [Self.general] + projects }
    func project(_ id: UUID) -> Project? { id == Self.general.id ? Self.general : projects.first { $0.id == id } }

    /// A General conversation as saved for the next launch; nil for a fresh or incognito one and
    /// for anything outside General.
    static func generalSelectionString(_ sel: Selection) -> String? {
        switch sel {
        case .session(let p, let id) where p == Self.general.id: return "session|" + id
        case .claude(let p, let file) where p == Self.general.id: return "claude|" + file
        default: return nil
        }
    }

    /// The reverse of `generalSelectionString`.
    static func generalSelection(fromString string: String) -> Selection? {
        let parts = string.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        switch parts[0] {
        case "session": return .session(project: Self.general.id, id: parts[1])
        case "claude": return .claude(project: Self.general.id, file: parts[1])
        default: return nil
        }
    }

    // MARK: Side chat

    /// Whether a selection is a conversation whose ChatView is on screen (not a read-only Claude
    /// Code row, a project page, a board, or a task without its conversation).
    func hasSideChat(_ sel: Selection?) -> Bool {
        switch sel {
        case .session, .newTask, .incognito: return true
        case .claude: return false
        case .task(_, let id): return taskShowsChat(id)
        default: return false
        }
    }

    /// Whether the task pane shows the task's conversation, the same branches TaskPane takes.
    func taskShowsChat(_ id: UUID) -> Bool {
        guard let t = task(id), t.isOpen, !taskBusy.contains(id),
              t.queued != true, t.phase == .active, GitWorktree.isWorktree(t.worktree) else { return false }
        return true
    }

    /// ⌘;: opens or closes the side chat of the current conversation.
    func toggleSideChat() {
        guard hasSideChat(selection) else { return }
        sideChatOpen.toggle()
    }

    /// Turns to that conversation and opens its side chat, or closes it if it is open.
    func openSideChat(_ sel: Selection) {
        guard hasSideChat(sel) else { return }
        if selection == sel && sideChatOpen {
            sideChatOpen = false
        } else {
            selection = sel
            sideChatOpen = true
        }
    }

    // MARK: Threads

    /// Whether a selection is shown beside the project's chat: a task or a separate conversation.
    /// General has no chat of its own, so its conversations take the main place.
    func isThread(_ sel: Selection?) -> Bool {
        guard let sel, sel.projectID != Self.general.id else { return false }
        switch sel {
        case .task: return true
        case .session, .claude, .newTask: return !isTriage(sel)
        case .home, .board, .incognito: return false
        }
    }

    /// The conversation the selection stands for; the side chat belongs to it.
    var shownSession: ClaudeSession? { selection.flatMap { sessions[$0] } }

    /// From a thread back to the list or the board it was opened from.
    func closeThread() {
        guard let sel = selection else { return }
        if threadFromBoard { selection = .board(project: sel.projectID) } else { showThreads(sel.projectID) }
    }

    /// The list of threads beside the chat, also when it was folded.
    func showThreads(_ id: UUID) {
        panelFolded = false
        openChat(id)
    }

    /// The panel shows something other than the list: that was asked for, so folding does not hide it.
    private var panelHasPage: Bool {
        switch selection {
        case .board, .home: return true
        default: return isThread(selection)
        }
    }
    /// General has only its list of conversations there, so it is always open.
    var panelShown: Bool { page == Self.general.id || !panelFolded || panelHasPage }

    /// Folds the panel away, or brings it back with what it showed.
    func togglePanel() {
        guard page != Self.general.id else { return }
        if panelShown {
            panelBehind = panelHasPage ? selection : nil
            panelFolded = true
            if panelHasPage { openChat(page) }
        } else {
            panelFolded = false
            if let behind = panelBehind, behind.projectID == page { selection = behind }
            panelBehind = nil
        }
    }

    /// The conversation whose numbers are shown: the one in front, or the project's chat beside a page.
    var usageSession: ClaudeSession? {
        shownSession ?? (page == Self.general.id ? nil : sessions[chatSelection(page)])
    }

    /// Conversations and tasks in which an agent is at work.
    var workingCount: Int {
        Set(sessions.values.filter(\.isThinking).map(ObjectIdentifier.init)).count + taskSetups.count
    }

    // MARK: Settings

    /// Default for new conversations; each one remembers its own.
    var effort: Effort {
        get { Effort(rawValue: effortRaw) ?? .natural }
        set { effortRaw = newValue.rawValue; objectWillChange.send() }
    }

    var mode: PermissionMode {
        get { PermissionMode(rawValue: modeRaw) ?? .auto }
        set { modeRaw = newValue.rawValue; objectWillChange.send() }
    }
    /// What the owner can choose from; Bypass has to be allowed in Settings first.
    var permissionModes: [PermissionMode] { [.auto, .plan] + (allowBypass ? [.bypass] : []) }

    func pick(_ m: PermissionMode, for session: ClaudeSession) {
        mode = m
        session.setMode(m)
    }

    var allowBypass: Bool {
        get { UserDefaults.standard.bool(forKey: "allowBypass") }
        set {
            UserDefaults.standard.set(newValue, forKey: "allowBypass")
            if !newValue {
                // New conversations and every open one go back to Auto.
                if mode == .bypass { mode = .auto }
                for s in sessions.values where s.mode == .bypass { s.setMode(.auto) }
            }
            objectWillChange.send()
        }
    }

    var autoCompactSetting: String {
        get { AutoCompact.setting }
        set { UserDefaults.standard.set(newValue, forKey: AutoCompact.key); objectWillChange.send() }
    }

    // MARK: Providers

    var activeProvider: Provider {
        get { providers.first { $0.id.uuidString == activeProviderRaw } ?? providers.first ?? .deepSeek }
        set { activeProviderRaw = newValue.id.uuidString; objectWillChange.send() }
    }

    /// Whether a task Triage handed out with `model` has to wait for the owner's OK before it
    /// starts: only when Triage chose Pro, the provider can use Pro, and the guard is on.
    func holdsForPro(_ model: ModelChoice) -> Bool {
        model == .pro && askBeforePro && activeProvider.canUsePro
    }

    /// Whether the task is on the Pro model now or is pinned to it (for the cost cue).
    func taskOnPro(_ t: WorkTask) -> Bool {
        let p = activeProvider
        guard p.canUsePro else { return false }
        if t.modelChoice == .pro { return true }
        return liveTaskSession(t)?.shownTier(p) == .pro
    }

    /// The active provider, or nil when its key is missing.
    func usableProvider() -> Provider? {
        let p = activeProvider
        return hasKey(p) ? p : nil
    }

    var noKeyMessage: String { "No API key for \(activeProvider.name). Add it in Settings → Providers." }

    func hasKey(_ p: Provider) -> Bool { !p.needsKey || KeyStore.hasKey(p.keychainService) }

    func setProvider(_ p: Provider) {
        guard let i = providers.firstIndex(where: { $0.id == p.id }), providers[i] != p else { return }
        providers[i] = p
        ProviderStore.save(providers)
    }

    /// Adds a copy of a preset and returns its id.
    func addProvider(_ preset: Provider) -> UUID {
        var p = preset
        p.id = UUID()
        providers.append(p)
        ProviderStore.save(providers)
        return p.id
    }

    func removeProvider(_ id: UUID) {
        guard providers.count > 1 else { return }
        providers.removeAll { $0.id == id }
        ProviderStore.save(providers)
    }
}
