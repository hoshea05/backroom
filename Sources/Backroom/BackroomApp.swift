import SwiftUI
import AppKit
import Combine

@main
struct BackroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = AppStore()

    @AppStorage(TextZoom.key) private var textZoom = 1.0

    var body: some Scene {
        WindowGroup("Backroom", id: "main") {
            ContentView()
                .environmentObject(store)
                .environment(\.textZoom, textZoom)
                .ui(13)   // base size; chat text and notes set their own
                .frame(minWidth: 900, minHeight: 580)
        }
        .defaultSize(width: 1440, height: 920)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { textZoom = TextZoom.bigger(textZoom) }
                    .keyboardShortcut("=", modifiers: .command)
                Button("Zoom Out") { textZoom = TextZoom.smaller(textZoom) }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Actual Size") { textZoom = 1 }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
            CommandGroup(replacing: .newItem) {
                Button("New") { store.startNew(in: store.page) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Session in General") { store.newTask(in: AppStore.general.id) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Incognito Session in General") { store.newIncognito() }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                    .disabled(store.isRemote)
            }
            CommandMenu("Project") {
                Button("Switch Project…") { store.pickingProject = true }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Divider()
                ForEach(Array(store.allProjects.prefix(9).enumerated()), id: \.element.id) { i, p in
                    Button(p.name) { store.openProject(p.id) }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
            }
            CommandGroup(replacing: .help) {
                OpenManualButton()
                OpenFAQButton()
            }
        }
        Settings {
            SettingsView()
                .environmentObject(store)
        }
        Window(Manual.windowTitle, id: "manual") {
            ManualView()
        }
        .defaultSize(width: 980, height: 720)
        Window("Backroom FAQ", id: "faq") {
            FAQView()
                .environmentObject(store)
        }
        MenuBarExtra("Backroom", systemImage: "square.stack.3d.up.fill") {
            MenuBarMenu()
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Menu bar icon (the Mac counterpart of the system tray): closing the window keeps Backroom
/// running; Show Backroom brings it back, Exit really quits.
struct MenuBarMenu: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Backroom") {
            if let win = NSApp.windows.first(where: {
                $0.styleMask.contains(.titled) && $0.canBecomeMain
                    && $0.title != "Backroom FAQ" && $0.title != Manual.windowTitle && !$0.title.contains("Settings")
            }) {
                win.makeKeyAndOrderFront(nil)
            } else {
                openWindow(id: "main")
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Exit") { NSApp.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let dir = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] {
            MainActor.assumeIsolated { SelfTest.run(dir: dir) }
            return
        }
        if let claude = MainActor.assumeIsolated({ ClaudeSession.claudePath() }) {
            DispatchQueue.global(qos: .userInitiated).async {
                ClaudeFlags.probe(claude, path: ClaudeSession.loginPath)
            }
        }
        IncognitoFiles.removeAll()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Stop Claude Code when the app quits, so nothing keeps working (or spending) unseen.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppStore.current?.stopTaskSetups()
            for s in ClaudeSession.live.allObjects { s.stop(); s.incognito?.remove() }
            IncognitoFiles.removeAll()
            AppStore.current?.shutdown()
        }
    }
    /// Closing the window keeps Backroom running in the menu bar (like the Windows tray).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// What the window shows: a fresh session, a saved Backroom conversation, a Claude Code one, a task,
/// or a project's own page.
enum Selection: Hashable {
    case newTask(project: UUID, token: UUID)
    case session(project: UUID, id: String)
    case claude(project: UUID, file: String)
    case task(project: UUID, id: UUID)
    case home(project: UUID)
    /// Always in General, and never saved.
    case incognito(token: UUID)

    var projectID: UUID {
        switch self {
        case .newTask(let p, _), .session(let p, _), .claude(let p, _), .task(let p, _), .home(let p): return p
        case .incognito: return RemoteProtocol.generalID
        }
    }
    var isTask: Bool { if case .task = self { return true }; return false }
    /// Not a conversation other machines can show.
    var localOnly: Bool {
        switch self {
        case .task, .home, .incognito: return true
        case .newTask, .session, .claude: return false
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    static weak var current: AppStore?
    /// Conversations not tied to a project. They run in the home folder and can be moved later.
    static let general = Project(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                 name: "General", path: Paths.home)

    // Local (this Mac) data. Views read the remote-aware computed properties further down.
    @Published var localProjects: [Project] = ProjectStore.load()
    @Published var localProviders: [Provider] = ProviderStore.load()
    @Published var localSessionLists: [UUID: [SessionInfo]] = [:]
    @Published var localClaudeLists: [UUID: [SessionInfo]] = [:]
    @Published var localSelection: Selection? {
        didSet {
            if let p = localSelection?.projectID {
                if !localExpanded.contains(p) { localExpanded.insert(p) }
                if lastProject != p.uuidString { lastProject = p.uuidString }
            }
            if case .task(_, let id) = localSelection { markTaskRead(id) }
        }
    }
    @Published var localExpanded: Set<UUID> = []
    /// Session ids whose title is being summarized right now.
    @Published var localTitling: Set<String> = []
    @AppStorage("effort") var effortRaw = Effort.natural.rawValue
    /// How long one part of the work may get (see WorkLimit).
    @AppStorage("partMinutes") var partMinutes = WorkLimit().minutes
    @AppStorage("partLines") var partLines = WorkLimit().lines
    /// How long Claude may go on by itself, checking itself in between, before it waits for the owner.
    @AppStorage("aloneMinutes") var aloneMinutes = 30
    @AppStorage("partAgents") var partAgents = WorkLimit().agents
    @AppStorage("permMode") var modeRaw = PermissionMode.auto.rawValue
    @AppStorage("activeProvider") var activeProviderRaw = ""
    var sessions: [Selection: ClaudeSession] = [:]
    // Tasks (see TaskActions.swift). Always this Mac's own; another terminal's are not shown.
    @Published var localTasks: [WorkTask] = TaskStore.load()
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
    /// The project picker at the top of the sidebar is open.
    @Published var pickingProject = false
    /// One message for the owner, shown as an alert.
    @Published var notice: String?
    var taskSetups: [UUID: TaskSetup] = [:]
    /// Parts Backroom is busy with itself: running the check, or git (see PlanActions.swift).
    @Published var partJobs: [UUID: TaskSetup] = [:]
    // Projects as pages (see TeamActions.swift).
    @AppStorage("lastProject") var lastProject = ""
    /// Project picked in the sidebar while another machine is shown, until something is opened there.
    @Published var remotePage: UUID?
    @Published var teams: [UUID: ProjectTeam] = [:]
    @Published var teamDrafts: [UUID: TeamDraft] = [:]
    /// Sub-agents found in the projects' own `.claude/agents`.
    @Published var ownAgents: [UUID: [TeamRole]] = [:]
    // The project's chat, which hands out work (see DispatchActions.swift).
    /// Chats without a message yet, with their project.
    var triageTokens: [UUID: UUID] = [:]
    /// When the owner last did something in a project.
    var ownerSeen: [UUID: Date] = [:]
    /// Ended tasks the chat has not been told about, and the chats that are answering such a report.
    var reports: [UUID: [TaskReport]] = [:]
    var reportTurns: Set<UUID> = []
    /// How long a task has to be at rest before it counts as ended (tests use less).
    var reportDelay = 2.0
    /// Open this task on its changes.
    var showChangesOf: UUID?
    /// Open incognito sessions, oldest first (see Incognito.swift).
    @Published var incognito: [UUID] = []
    /// Conversations used since launch; they stay out of the history.
    @Published var recentChats: Set<String> = []
    /// Bumped when a conversation starts, ends, waits, or hands over to a sub-agent.
    @Published private var activity = 0
    private var lastActivity: [ObjectIdentifier: String] = [:]
    /// Sidebar-listing watchers for freshly started sessions (keyed by session object).
    private var listingWatch: [ObjectIdentifier: Task<Void, Never>] = [:]
    var localBalances: [UUID: BalanceInfo] = [:]
    var balanceLoadingLocal = false

    // Terminal switcher (Tailscale): this Mac, or another Backroom on the tailnet.
    @Published var remoteMirror: RemoteMirror?
    @Published var terminalList: [TerminalInfo] = []
    @Published var activeTerminalID = "local"
    @Published var localHostStatus = LocalHostStatus()
    @Published var remoteConnStatus: RemoteClient.ConnStatus = .offline
    @Published var switchingTerminal = false
    @Published var remoteAlert: String?
    @Published var pendingSwitch: PendingSwitch?
    @Published var tailscaleError: String?
    /// Bumped when another machine's daily spend map changes, so the info panel redraws.
    @Published var usageRevision = 0
    private var terminalClient: RemoteClient?
    private var terminalHost: RemoteHost?
    private var proxySession: ClaudeSession?
    private var lastResyncRequest = Date.distantPast
    /// Remote user images arrive without their bytes (`?patch=1`); each is fetched once from
    /// `/image` and kept here so later session patches can put it back.
    private var remoteImageCache: [String: Data] = [:]
    private var remoteImageTasks: Set<String> = []
    private var remoteImageAttempts: [String: Int] = [:]
    private var pollTask: Task<Void, Never>?
    private var hostStateSink: AnyCancellable?
    private var hostStateWork: DispatchWorkItem?
    private var hostSessionWork: DispatchWorkItem?
    private var sessionSinks: [ObjectIdentifier: AnyCancellable] = [:]
    private var runningCounter: RunningCounter?
    private var terminalsStarted = false
    private var tailscaleSelfIP = ""
    private var tailscaleSelfName = ""
    private var lastHostSessionKey = ""
    private var hostGeneration = 0

    // MARK: Local helpers

    var localActiveProvider: Provider {
        localProviders.first { $0.id.uuidString == activeProviderRaw } ?? localProviders.first ?? .deepSeek
    }
    var localEffort: Effort { Effort(rawValue: effortRaw) ?? .natural }
    var localMode: PermissionMode { PermissionMode(rawValue: modeRaw) ?? .auto }
    var localAllProjects: [Project] { [Self.general] + localProjects }
    func localProject(_ id: UUID) -> Project? { localAllProjects.first { $0.id == id } }

    // MARK: Remote-aware view properties

    var isRemote: Bool { remoteMirror != nil }

    var projects: [Project] {
        get { remoteMirror?.projects ?? localProjects }
        set { if remoteMirror == nil { localProjects = newValue } }
    }
    var providers: [Provider] {
        get { remoteMirror?.providers ?? localProviders }
        set { if remoteMirror == nil { localProviders = newValue } }
    }
    /// General first, then the user's projects.
    var allProjects: [Project] { remoteMirror?.allProjects ?? ([Self.general] + localProjects) }
    func project(_ id: UUID) -> Project? { allProjects.first { $0.id == id } }

    var selection: Selection? {
        // Nothing selected over there must not fall back to what this Mac has open.
        get { remoteMirror.map(\.selection) ?? localSelection }
        set {
            guard let newValue else { return }
            if remoteMirror != nil {
                if newValue.localOnly { remotePage = newValue.projectID; return }
                remotePage = nil
                if remoteMirror?.selection != newValue { rpcFire("select", SelectionJSON.encode(newValue)) }
            } else {
                localSelection = newValue
            }
        }
    }
    var expanded: Set<UUID> { remoteMirror?.expanded ?? localExpanded }
    var sessionLists: [UUID: [SessionInfo]] { remoteMirror?.sessionLists ?? localSessionLists }
    var claudeLists: [UUID: [SessionInfo]] { remoteMirror?.claudeLists ?? localClaudeLists }
    var titling: Set<String> { remoteMirror?.titling ?? localTitling }

    var mode: PermissionMode {
        get { PermissionMode(rawValue: remoteMirror?.modeRaw ?? modeRaw) ?? .auto }
        set {
            if remoteMirror != nil { rpcFire("setMode", newValue.rawValue); return }
            modeRaw = newValue.rawValue; objectWillChange.send()
        }
    }
    /// What the owner can choose from; Bypass has to be allowed in Settings first.
    var permissionModes: [PermissionMode] { [.auto, .plan] + (allowBypass ? [.bypass] : []) }
    func pick(_ m: PermissionMode, for session: ClaudeSession) {
        if !isRemote { mode = m }
        session.setMode(m)
    }
    /// Default Effort for new conversations (Settings). Each conversation saves its own.
    var effort: Effort {
        get { Effort(rawValue: remoteMirror?.effortRaw ?? effortRaw) ?? .natural }
        set {
            if remoteMirror != nil { rpcSetDefaultEffort(newValue); return }
            effortRaw = newValue.rawValue; objectWillChange.send()
        }
    }

    /// Remote Settings default: new hosts take `setDefaultEffort`; older hosts only know
    /// `setEffort` (their global default), so fall back to that.
    private func rpcSetDefaultEffort(_ e: Effort) {
        guard let client = terminalClient else { return }
        Task { [weak self] in
            do {
                _ = try await client.rpc("setDefaultEffort", e.wire)
            } catch {
                do {
                    _ = try await client.rpc("setEffort", e.wire)
                } catch {
                    self?.remoteAlert = error.localizedDescription
                }
            }
        }
    }
    var activeProvider: Provider {
        get {
            if let m = remoteMirror { return m.activeProvider ?? .deepSeek }
            return localActiveProvider
        }
        set {
            if remoteMirror != nil { rpcFire("useProvider", newValue.id.uuidString); return }
            activeProviderRaw = newValue.id.uuidString; objectWillChange.send()
        }
    }
    var allowBypass: Bool {
        get { remoteMirror?.allowBypass ?? UserDefaults.standard.bool(forKey: "allowBypass") }
        set {
            if remoteMirror != nil { rpcFire("setPref", ["key": "allowBypass", "value": newValue]); return }
            UserDefaults.standard.set(newValue, forKey: "allowBypass")
            if !newValue { endBypass() }
            objectWillChange.send()
        }
    }
    /// Bypass was turned off: new conversations and every open one go back to Auto.
    private func endBypass() {
        if localMode == .bypass { modeRaw = PermissionMode.auto.rawValue }
        for s in sessions.values where s.mode == .bypass { s.setMode(.auto) }
    }
    var autoCompactSetting: String {
        get { remoteMirror?.autoCompact ?? (UserDefaults.standard.string(forKey: AutoCompact.key) ?? "auto") }
        set {
            if remoteMirror != nil { rpcFire("setPref", ["key": "autoCompact", "value": newValue]); return }
            UserDefaults.standard.set(newValue, forKey: AutoCompact.key); objectWillChange.send()
        }
    }
    var activeProviderHasKey: Bool {
        if let m = remoteMirror { return m.activeProviderHasKey }
        let p = localActiveProvider
        return !p.needsKey || KeyStore.hasKey(p.keychainService)
    }
    var configDirPath: String { remoteMirror?.configDir ?? Paths.configDir }
    var blockedFolderCount: Int { remoteMirror?.blockedCount ?? Paths.blockedRoots().count }
    var homePath: String { remoteMirror?.home ?? Paths.home }
    /// The balance ETA pace: one shared calculation over this machine's daily spend plus
    /// every known peer's. An older host without a raw usage map falls back to its `pace`.
    var pace: (perDay: Double, days: Int)? {
        if let m = remoteMirror, !m.hasUsage { return m.pace }
        return UsageLog.combinedPace()
    }
    var remoteBalanceLoading: Bool { remoteMirror?.balanceLoading ?? false }
    var localBalanceLoading: Bool { balanceLoadingLocal }
    func balanceInfo(for p: Provider) -> BalanceInfo? { remoteMirror?.balances[p.id] }

    /// Name of the terminal the window currently shows ("This Mac" style label).
    var activeTerminal: TerminalInfo? {
        terminalList.first { $0.id == activeTerminalID }
    }
    var activeTerminalName: String {
        if activeTerminalID == "local" { return (activeTerminal?.name ?? hostName()) + " (This Mac)" }
        let t = activeTerminal
        let name = t?.name ?? terminalClient?.name ?? activeTerminalID
        let os = t?.os ?? ""
        return name + (os.isEmpty ? "" : " · " + os)
    }

    init() {
        if PermissionMode(rawValue: modeRaw) == nil
            || (localMode == .bypass && !UserDefaults.standard.bool(forKey: "allowBypass")) {
            modeRaw = PermissionMode.auto.rawValue
        }
        for p in [Self.general] + localProjects {
            ClaudeImport.linkMemory(projectPath: p.path)
            localSessionLists[p.id] = SessionIndex.list(projectPath: p.path)
        }
        localExpanded.insert(Self.general.id)
        for p in localProjects { loadTeam(p.id) }
        // Start in the chat of the project used last.
        let start = localProjects.first { $0.id.uuidString == lastProject } ?? localProjects.first
        localSelection = start.map { chatSelection($0.id) } ?? .newTask(project: Self.general.id, token: UUID())
        reloadClaudeLocal()
        AppStore.current = self
        hostStateSink = objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.scheduleHostState() }
        }
        startTerminals()
    }

    func shutdown() {
        pollTask?.cancel()
        pollTask = nil
        terminalClient?.onState = nil
        terminalClient?.onSession = nil
        terminalClient?.onStatus = nil
        terminalClient?.stop()
        terminalClient = nil
        terminalHost?.close()
        terminalHost = nil
    }

    /// Backroom conversations plus matching Claude Code ones, newest first, no duplicates.
    func conversations(in projectID: UUID) -> [SessionInfo] {
        let own = sessionLists[projectID] ?? []
        let ownIDs = Set(own.map(\.id))
        let claude = (claudeLists[projectID] ?? []).filter { !ownIDs.contains($0.id) }
        return (own + claude).sorted { $0.date > $1.date }
    }

    func reloadClaude() {
        guard remoteMirror == nil else { return }
        reloadClaudeLocal()
    }

    func reloadClaudeLocal() {
        let list = localProjects
        Task.detached(priority: .utility) {
            let result = ClaudeImport.assign(projects: list)
            await MainActor.run { self.localClaudeLists = result }
        }
    }

    // MARK: Sessions

    func session(for sel: Selection) -> ClaudeSession? {
        if remoteMirror != nil { return remoteProxySession() }
        return localSessionFor(sel)
    }

    func localSessionFor(_ sel: Selection) -> ClaudeSession? {
        if let s = sessions[sel] { return s }
        guard let project = localProject(sel.projectID) else { return nil }
        let s: ClaudeSession
        switch sel {
        case .newTask:
            s = ClaudeSession(project: project)
        case .task(_, let id):
            return taskSession(id)
        case .incognito(let token):
            return incognitoSession(token)
        case .home:
            return nil
        case .session(_, let id):
            s = ClaudeSession(project: project, resume: localSessionLists[project.id]?.first { $0.id == id }, background: true)
        case .claude(_, let file):
            guard let info = localClaudeLists[project.id]?.first(where: { $0.file == file }) else { return nil }
            s = ClaudeSession(project: project, resume: info, background: true)   // read-only until continued
        }
        // Each conversation remembers its own Effort; a saved one wins, else the default.
        if let id = s.sessionID, let saved = SessionIndex.efforts()[id].flatMap(Effort.init(rawValue:)) {
            s.effort = saved
        } else {
            s.effort = localEffort
        }
        s.onEffortChange = { [weak self, weak s] e in
            guard let self, let s else { return }
            if let id = s.sessionID { SessionIndex.setEffort(e, for: id) }
            self.objectWillChange.send()
        }
        let triage = isTriage(sel)
        if triage {
            s.role = .triage
            // Claude Code does not make folders outside the project unasked.
            try? FileManager.default.createDirectory(atPath: TeamStore.folder(project.id), withIntermediateDirectories: true)
            // Without git there are no tasks, and the chat does the work itself.
            if GitWorktree.isRepository(project.path) { s.allowedFile = TeamStore.draftFile(project.id) }
            s.context = { [weak self] in self?.chatContext(project.id) }
        }
        s.workLimit = { [weak self] in WorkLimit(minutes: self?.partMinutes ?? 8, lines: self?.partLines ?? 150, agents: self?.partAgents ?? 1) }
        watchDepth(s)
        s.onIdle = { [weak self, weak s] in
            guard let self, let s else { return }
            self.checkpoint(s)
            if triage { self.sendReports(project.id) }
        }
        s.agentSetup = { [weak self] in self?.agentSetup(project.id, role: triage ? .triage : .coder) ?? AgentSetup() }
        s.onTurnStart = { [weak self, weak s] in
            if let id = s?.sessionID { self?.recentChats.insert(id) }
            // Reports and checkpoints go on without the owner.
            if triage, let self, !self.reportTurns.contains(project.id), s?.aloneSeconds == 0 { self.ownerIsHere(project.id) }
        }
        s.onSessionID = { [weak self, weak s] sid in
            guard let self, let s else { return }
            SessionIndex.setEffort(s.effort, for: sid)
            SessionIndex.setThinking(s.fixedThinking, for: sid)
            self.recentChats.insert(sid)
            if triage, let i = self.localProjects.firstIndex(where: { $0.id == project.id }),
               self.localProjects[i].triageSession != sid {
                self.localProjects[i].triageSession = sid
                ProjectStore.save(self.localProjects)
            }
            let key = Selection.session(project: project.id, id: sid)
            if self.sessions[key] == nil {
                self.sessions[key] = s
                self.refresh(project.id)
                self.watchListing(s, in: project)
                if let cur = self.localSelection, case .newTask = cur, self.sessions[cur] === s { self.localSelection = key }
            }
        }
        s.onTurnEnd = { [weak self, weak s] in
            guard let self else { return }
            self.refresh(project.id)
            if triage, let s {
                self.loadTeam(project.id)
                self.takeWork(project.id, from: s)
                Task { @MainActor in
                    self.checkpoint(s)
                    self.sendReports(project.id)
                }
                return
            }
            // After the session is done with the turn: a waiting message may start the next one.
            if let s { Task { @MainActor in self.checkpoint(s) } }
            // Give new conversations a short AI title after their first answer.
            if let id = s?.sessionID, SessionIndex.names()[id] == nil,
               let info = self.localSessionLists[project.id]?.first(where: { $0.id == id }) {
                self.summarizeTitleLocal(info, in: project.id)
            }
        }
        s.mode = localMode
        s.onModeChange = { [weak self] m in
            guard let self else { return }
            self.modeRaw = m.rawValue
            self.objectWillChange.send()
        }
        s.sendConfig = { [weak self, weak s] in
            guard let self else { return nil }
            let provider = self.localActiveProvider
            if provider.needsKey && !KeyStore.hasKey(provider.keychainService) { return nil }
            return (effort: s?.effort ?? self.localEffort, provider: provider)
        }
        attach(s, to: sel)
        return s
    }

    /// Keeps a live conversation under its row and passes its changes on.
    func attach(_ s: ClaudeSession, to sel: Selection) {
        sessions[sel] = s
        sessionSinks[ObjectIdentifier(s)] = s.objectWillChange.sink { [weak self, weak s] _ in
            guard let s else { return }
            Task { @MainActor in
                self?.scheduleHostSession(s)
                if case .task(_, let id) = sel { self?.refreshTaskState(id) }
                self?.noteActivity(s)
            }
        }
    }

    /// Conversations change many times a second; the sidebar only hears about what it shows.
    private func noteActivity(_ s: ClaudeSession) {
        let now = "\(s.pending.isEmpty)|\(s.isThinking)|\(s.activeRole ?? "")"
        if lastActivity[ObjectIdentifier(s)] != now {
            lastActivity[ObjectIdentifier(s)] = now
            activity += 1
        }
    }

    func remoteProxySession() -> ClaudeSession {
        if let p = proxySession { return p }
        let p = ClaudeSession(project: Project(name: "Remote", path: ""))
        let client = terminalClient
        let name = remoteMirror?.remoteName ?? "the other terminal"
        p.remoteBridge = RemoteSessionBridge(
            targetName: name,
            rpc: { [weak client] act, payload in
                guard let client else { throw BridgeError("Not connected to \(name)") }
                return try await client.rpc(act, payload)
            },
            onError: { [weak self] msg in self?.remoteAlert = msg })
        proxySession = p
        return p
    }

    func localActiveSessionForDispatch() -> ClaudeSession? {
        guard let sel = localSelection, !sel.localOnly else { return nil }
        return localSessionFor(sel)
    }

    func info(for sel: Selection) -> SessionInfo? {
        switch sel {
        case .session(let p, let id): return sessionLists[p]?.first { $0.id == id }
        case .claude(let p, let file): return claudeLists[p]?.first { $0.file == file }
        case .newTask, .task, .home, .incognito: return nil
        }
    }

    /// Copy a Claude Code conversation into this project and open it for continuing.
    func continueClaude(_ info: SessionInfo, in projectID: UUID) -> String? {
        if remoteMirror != nil {
            rpcFireResult("continueClaude", ["info": info.json, "projectId": projectID.uuidString], nil)
            return nil
        }
        return continueClaudeLocal(info, in: projectID)
    }

    func continueClaudeLocal(_ info: SessionInfo, in projectID: UUID) -> String? {
        guard let project = localProject(projectID) else { return nil }
        if Paths.isBlocked(project.path) { return "That folder is blocked." }
        guard ClaudeImport.copyForResume(info, into: project.path) else { return "Could not copy the conversation." }
        sessions[.claude(project: projectID, file: info.file)] = nil
        refresh(projectID)
        localSelection = .session(project: projectID, id: info.id)
        return nil
    }

    func newTask(in projectID: UUID) {
        if remoteMirror != nil { remotePage = nil; rpcFire("newTask", projectID.uuidString); return }
        newTaskLocal(in: projectID)
    }

    func newTaskLocal(in projectID: UUID) {
        localExpanded.insert(projectID)
        localSelection = .newTask(project: projectID, token: UUID())
    }

    func selectLocal(_ sel: Selection) {
        if !localExpanded.contains(sel.projectID) { localExpanded.insert(sel.projectID) }
        localSelection = sel
    }

    /// Start a fresh session in the same project with a hand-off note in the input (not sent),
    /// so a long conversation stops resending its whole history. Returns false if it failed.
    func continueFresh(from s: ClaudeSession, project: Project) async -> Bool {
        if remoteMirror != nil {
            let r = try? await rpc("continueFresh", nil)
            return (r as? Bool) ?? false
        }
        return await continueFreshLocal(from: s, project: project)
    }

    func continueFreshLocal(from s: ClaudeSession, project: Project) async -> Bool {
        guard let id = s.sessionID else { return false }
        let file = SessionIndex.folder(for: project.path) + "/" + id + ".jsonl"
        let title = SessionIndex.names()[id] ?? localSessionLists[project.id]?.first { $0.id == id }?.title ?? "the previous session"
        guard let note = await HandOff.make(for: file, provider: localActiveProvider) else { return false }
        newTaskLocal(in: project.id)
        if let sel = localSelection, let fresh = localSessionFor(sel) {
            fresh.draft = "Continuing from \u{201C}\(title)\u{201D}:\n\(note)\n\n"
        }
        return true
    }

    func refresh(_ projectID: UUID) {
        guard let p = localProject(projectID) else { return }
        localSessionLists[projectID] = SessionIndex.list(projectPath: p.path)
    }

    /// A new session's transcript is written a moment after it starts; list it in the
    /// sidebar as soon as it exists instead of waiting for the turn to end.
    private func watchListing(_ s: ClaudeSession, in project: Project) {
        let key = ObjectIdentifier(s)
        guard listingWatch[key] == nil, let id = s.sessionID else { return }
        listingWatch[key] = Task { @MainActor [weak self, weak s] in
            while !Task.isCancelled {
                guard let self, let s, s.sessionID == id, s.busy else { break }
                if (self.localSessionLists[project.id] ?? []).contains(where: { $0.id == id }) { break }
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { break }
                self.refresh(project.id)
                if (self.localSessionLists[project.id] ?? []).contains(where: { $0.id == id }) { break }
            }
            self?.listingWatch[key] = nil
        }
    }

    func rename(_ s: SessionInfo, in projectID: UUID, to title: String) {
        if remoteMirror != nil {
            rpcFire("renameSession", ["session": s.json, "projectId": projectID.uuidString, "title": title])
            return
        }
        renameLocal(s, in: projectID, to: title)
    }

    func renameLocal(_ s: SessionInfo, in projectID: UUID, to title: String) {
        SessionIndex.rename(s.id, to: title)
        refresh(projectID)
        reloadClaudeLocal()
    }

    /// Ask the provider's fast model for a short title (a few tenths of a cent) and save it.
    func summarizeTitle(_ s: SessionInfo, in projectID: UUID) {
        if remoteMirror != nil {
            rpcFire("summarizeTitle", ["session": s.json, "projectId": projectID.uuidString])
            return
        }
        summarizeTitleLocal(s, in: projectID)
    }

    func summarizeTitleLocal(_ s: SessionInfo, in projectID: UUID) {
        guard !localTitling.contains(s.id) else { return }
        localTitling.insert(s.id)
        let provider = localActiveProvider
        Task {
            let title = await TitleMaker.make(for: s.file, provider: provider)
            localTitling.remove(s.id)
            if let title { renameLocal(s, in: projectID, to: title) }
        }
    }

    /// Titles every conversation in the project that has no name of its own yet.
    func summarizeAll(in projectID: UUID) {
        if remoteMirror != nil { rpcFire("summarizeAll", projectID.uuidString); return }
        summarizeAllLocal(in: projectID)
    }

    func summarizeAllLocal(in projectID: UUID) {
        let custom = SessionIndex.names()
        for s in conversations(in: projectID) where custom[s.id] == nil { summarizeTitleLocal(s, in: projectID) }
    }

    /// Backroom conversations go to the Trash; Claude Code ones are only hidden (never deleted).
    func delete(_ s: SessionInfo, in projectID: UUID) {
        if remoteMirror != nil {
            rpcFire("deleteSession", ["session": s.json, "projectId": projectID.uuidString])
            return
        }
        deleteLocal(s, in: projectID)
    }

    func deleteLocal(_ s: SessionInfo, in projectID: UUID) {
        if s.fromClaude {
            ClaudeImport.setOverride(file: s.file, project: nil)
            if localSelection == .claude(project: projectID, file: s.file) { newTaskLocal(in: projectID) }
            reloadClaudeLocal()
            return
        }
        let key = Selection.session(project: projectID, id: s.id)
        sessions[key]?.stop()
        sessions[key] = nil
        SessionIndex.trash(s)
        if localSelection == key { newTaskLocal(in: projectID) }
        refresh(projectID)
    }

    /// Move a conversation to another project (General included).
    func move(_ s: SessionInfo, from: UUID, to: UUID) -> String? {
        if remoteMirror != nil {
            rpcFireResult("moveSession", ["session": s.json, "from": from.uuidString, "to": to.uuidString], nil)
            return nil
        }
        return moveLocal(s, from: from, to: to)
    }

    func moveLocal(_ s: SessionInfo, from: UUID, to: UUID) -> String? {
        guard from != to, let dest = localProject(to) else { return nil }
        if Paths.isBlocked(dest.path) { return "That folder is blocked." }
        if s.fromClaude {
            ClaudeImport.setOverride(file: s.file, project: to)
            reloadClaudeLocal()
            localExpanded.insert(to)
            localSelection = .claude(project: to, file: s.file)
            return nil
        }
        let key = Selection.session(project: from, id: s.id)
        sessions[key]?.stop()
        sessions[key] = nil
        let dir = SessionIndex.folder(for: dest.path)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        do {
            try FileManager.default.moveItem(atPath: s.file, toPath: dir + "/" + s.id + ".jsonl")
        } catch {
            return "Could not move: \(error.localizedDescription)"
        }
        ClaudeImport.linkMemory(projectPath: dest.path)
        refresh(from)
        refresh(to)
        localExpanded.insert(to)
        localSelection = .session(project: to, id: s.id)
        return nil
    }

    /// Expand or fold a project row in the sidebar.
    func toggleProject(_ id: UUID) {
        if remoteMirror != nil { rpcFire("toggleProject", id.uuidString); return }
        toggleProjectLocal(id)
    }

    func toggleProjectLocal(_ id: UUID) {
        if localExpanded.contains(id) {
            localExpanded.remove(id)
        } else {
            refresh(id)
            localExpanded.insert(id)
        }
    }

    // MARK: Drag and drop

    static func dragID(project: UUID) -> String { "project:" + project.uuidString }
    static func dragID(session s: SessionInfo, in project: UUID) -> String {
        "session:" + project.uuidString + "|" + (s.fromClaude ? "c|" + s.file : "b|" + s.id)
    }

    /// Finder-like drop onto a project row: a project is placed before it, a conversation moves into it.
    func drop(_ items: [String], onto target: UUID) -> Bool {
        if remoteMirror != nil {
            rpcFire("drop", ["items": items, "targetId": target.uuidString])
            return true
        }
        return dropLocal(items, onto: target)
    }

    func dropLocal(_ items: [String], onto target: UUID) -> Bool {
        guard let item = items.first else { return false }
        if item.hasPrefix("project:"), let id = UUID(uuidString: String(item.dropFirst(8))) {
            guard id != target, let from = localProjects.firstIndex(where: { $0.id == id }) else { return false }
            let p = localProjects.remove(at: from)
            let to = localProjects.firstIndex(where: { $0.id == target }) ?? 0   // General → top
            localProjects.insert(p, at: target == Self.general.id ? 0 : to)
            ProjectStore.save(localProjects)
            return true
        }
        if item.hasPrefix("session:") {
            let parts = item.dropFirst(8).split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count == 3, let from = UUID(uuidString: parts[0]) else { return false }
            let s = parts[1] == "c"
                ? localClaudeLists[from]?.first { $0.file == parts[2] }
                : localSessionLists[from]?.first { $0.id == parts[2] }
            guard let s else { return false }
            return moveLocal(s, from: from, to: target) == nil
        }
        return false
    }

    // MARK: Projects

    @discardableResult
    func addProject() -> String? {
        if let m = remoteMirror {
            let machine = m.remoteName.isEmpty ? "the other terminal" : m.remoteName
            let isMac = (activeTerminal?.os ?? "").lowercased().contains("mac") || (activeTerminal?.os ?? "").lowercased().contains("darwin")
            let alert = NSAlert()
            alert.messageText = "Add Project on \(machine)"
            alert.informativeText = "Folder path on \(machine)"
            alert.addButton(withTitle: "Add")
            alert.addButton(withTitle: "Cancel")
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
            field.placeholderString = isMac ? "/Users/you/Projects/app" : "C:\\Users\\you\\Projects\\app"
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            let path = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty { rpcFireResult("addProjectPath", ["path": path], nil) }
            return nil
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add Project"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let error = addProjectPathLocal(url.path)
        // Turn to it, also when it was in the list already.
        let path = url.standardizedFileURL.path
        if error == nil, let p = localProjects.first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == path }) {
            openProject(p.id)
        }
        return error
    }

    func addProjectPathLocal(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Enter a folder path." }
        let dirPath = (trimmed as NSString).expandingTildeInPath
        if Paths.isBlocked(dirPath) { return "That folder is blocked (see blocked-paths.txt)." }
        if dirPath == Paths.home { return "The home folder is already General." }
        let std = URL(fileURLWithPath: dirPath).standardizedFileURL.path
        if localProjects.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == std }) { return nil }
        let p = Project(name: URL(fileURLWithPath: std).lastPathComponent, path: std)
        localProjects.append(p)
        ProjectStore.save(localProjects)
        ClaudeImport.linkMemory(projectPath: p.path)
        localSessionLists[p.id] = SessionIndex.list(projectPath: p.path)
        loadTeam(p.id)
        openChat(p.id)
        reloadClaudeLocal()
        return nil
    }

    func renameProject(_ id: UUID, to name: String) {
        if remoteMirror != nil {
            rpcFire("renameProject", ["id": id.uuidString, "name": name])
            return
        }
        renameProjectLocal(id, to: name)
    }

    func renameProjectLocal(_ id: UUID, to name: String) {
        guard let i = localProjects.firstIndex(where: { $0.id == id }),
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        localProjects[i].name = name
        ProjectStore.save(localProjects)
    }

    /// Removes from the list only; the folder and its transcripts stay on disk.
    func removeProject(_ id: UUID) {
        if remoteMirror != nil { rpcFire("removeProject", id.uuidString); return }
        removeProjectLocal(id)
    }

    func removeProjectLocal(_ id: UUID) {
        // Its worktrees would stay behind with no way to reach them from the app.
        let open = localTasks.filter { $0.projectID == id && $0.isOpen }.count
        if open > 0 {
            notice = "This project has \(open) open task\(open == 1 ? "" : "s"). Discard \(open == 1 ? "it" : "them") first."
            return
        }
        localTasks.removeAll { $0.projectID == id }
        TaskStore.save(localTasks)
        for (key, s) in sessions where key.projectID == id { s.stop(); sessions[key] = nil }
        localProjects.removeAll { $0.id == id }
        localSessionLists[id] = nil
        ProjectStore.save(localProjects)
        if localSelection?.projectID == id { newTaskLocal(in: Self.general.id) }
        reloadClaudeLocal()
    }

    // MARK: Providers

    func saveProviders() {
        guard remoteMirror == nil else { return }   // remote edits go through saveProvider RPCs
        saveProvidersLocal()
    }

    func saveProvidersLocal() { ProviderStore.save(localProviders) }

    func setProvider(_ updated: Provider) {
        if remoteMirror != nil {
            if var m = remoteMirror, let i = m.providers.firstIndex(where: { $0.id == updated.id }) {
                m.providers[i] = updated
                remoteMirror = m
            }
            rpcFire("saveProvider", updated.json)
            return
        }
        if let i = localProviders.firstIndex(where: { $0.id == updated.id }) {
            localProviders[i] = updated
            ProviderStore.save(localProviders)
            objectWillChange.send()
        }
    }

    func addProvider(_ kind: String) async -> UUID? {
        if remoteMirror != nil {
            let res = try? await rpc("addProvider", kind)
            return (res as? String).flatMap(UUID.init(uuidString:))
        }
        return addProviderLocal(kind)
    }

    func addProviderLocal(_ kind: String) -> UUID {
        var p: Provider
        switch kind {
        case "deepseek": p = .deepSeek
        case "ollama": p = .ollama
        default: p = .custom()
        }
        p.id = UUID()
        localProviders.append(p)
        saveProvidersLocal()
        return p.id
    }

    func removeProvider(_ id: UUID) async -> Bool {
        if remoteMirror != nil {
            let res = try? await rpc("removeProvider", id.uuidString)
            return (res as? Bool) ?? false
        }
        return removeProviderLocal(id)
    }

    func removeProviderLocal(_ id: UUID) -> Bool {
        guard localProviders.count > 1 else { return false }
        localProviders.removeAll { $0.id == id }
        if !localProviders.contains(where: { $0.id.uuidString == activeProviderRaw }) {
            activeProviderRaw = localProviders.first?.id.uuidString ?? ""
        }
        saveProvidersLocal()
        return true
    }

    func providerHasKey(_ provider: Provider) async -> Bool {
        if remoteMirror != nil {
            let res = try? await rpc("hasKey", provider.id.uuidString)
            return (res as? Bool) ?? false
        }
        return !provider.needsKey || KeyStore.hasKey(provider.keychainService)
    }

    func saveKey(_ provider: Provider, _ key: String) async -> String {
        if remoteMirror != nil {
            do {
                let res = try await rpc("saveKey", ["providerId": provider.id.uuidString, "key": key])
                let d = JSONHelp.dict(res)
                if JSONHelp.bool(d?["ok"]) {
                    let length = JSONHelp.int(d?["length"]) ?? key.count
                    if provider.id == activeProvider.id, var m = remoteMirror {
                        m.activeProviderHasKey = true
                        remoteMirror = m
                    }
                    return "Saved (\(length) characters)"
                }
                return "Could not save the key"
            } catch {
                return error.localizedDescription
            }
        }
        return KeyStore.save(key, service: provider.keychainService)
            ? "Saved (\(key.count) characters)" : "Could not save the key"
    }

    // MARK: Opening things (local, or on the remote terminal)

    func openPath(_ path: String) {
        if remoteMirror != nil { rpcFire("openPath", path); return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func showInFolder(_ path: String) {
        if remoteMirror != nil { rpcFire("showInFolder", path); return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openConfigFolder() {
        if remoteMirror != nil { rpcFire("openConfigFolder", nil); return }
        NSWorkspace.shared.open(URL(fileURLWithPath: Paths.configDir))
    }

    func editBlocked() {
        if remoteMirror != nil { rpcFire("editBlocked", nil); return }
        editBlockedLocal()
    }

    func editBlockedLocal() {
        if !FileManager.default.fileExists(atPath: Paths.blockedFile) {
            FileManager.default.createFile(atPath: Paths.blockedFile,
                                           contents: Data("# One folder per line. Backroom never runs inside these.\n".utf8))
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: Paths.blockedFile))
    }

    func importClaudeConfig() async -> [String] {
        if remoteMirror != nil {
            let res = try? await rpc("importClaudeConfig", nil)
            return (res as? [Any])?.compactMap { $0 as? String } ?? []
        }
        return ClaudeImport.importConfig()
    }

    func refreshBalance() {
        guard remoteMirror != nil, let client = terminalClient else { return }
        Task { [weak self] in
            do { _ = try await client.rpc("refreshBalance", nil) }
            catch { self?.remoteAlert = error.localizedDescription }
        }
    }

    /// Apply a state snapshot pushed by the remote host.
    func applyRemoteState(_ json: [String: Any]) {
        let name = terminalClient?.name ?? ""
        guard let mirror = RemoteProtocol.decodeState(json, remoteName: name, status: remoteConnStatus) else { return }
        // The host's raw daily spend joins the shared pace (keyed by its terminal id).
        if let days = UsageLog.parseDays(json["usage"]), let id = terminalClient?.id,
           UsageLog.mergePeer(id, days: days) {
            usageRevision += 1
        }
        let prevKey = remoteMirror?.selectionKey
        remoteMirror = mirror
        // A different conversation: drop the shared proxy's draft until its own snapshot lands.
        if prevKey != mirror.selectionKey, let proxy = proxySession {
            proxy.draft = ""
            proxy.draftAttachments = []
        }
    }

    private func requestRemoteResync() {
        guard let client = terminalClient else { return }
        guard Date().timeIntervalSince(lastResyncRequest) > 1 else { return }
        lastResyncRequest = Date()
        Task { _ = try? await client.rpc("resyncSession", nil) }
    }

    /// Keep an unsent draft on the remote terminal (it lives with that conversation's session).
    func saveDraft(_ text: String, key: String?) {
        guard let key else { return }
        rpcFire("setDraft", ["key": key, "text": text])
    }

    /// Apply a session snapshot pushed by the remote host (only for the shown selection).
    /// Full snapshots carry `state.items`; incremental ones carry `itemsFrom` + `items` and
    /// reuse the items before `itemsFrom` already shown.
    func applyRemoteSession(_ json: [String: Any]) {
        guard let key = json["key"] as? String else { return }
        guard let state = json["state"] as? [String: Any] else { return }
        let proxy = remoteProxySession()
        if let from = JSONHelp.int(json["itemsFrom"]), let tail = json["items"] as? [Any] {
            // A patch is relative to the full snapshot for this key; if the proxy does not
            // hold that base (key changed, prefix mismatch), resync.
            guard proxy.remoteProxyKey == key, proxy.applyRemotePatch(itemsFrom: from, items: tail, meta: state) else {
                requestRemoteResync()
                return
            }
        } else {
            if proxy.remoteProxyKey != key {
                remoteImageCache.removeAll()
                remoteImageAttempts.removeAll()
            }
            proxy.applyRemoteSnapshot(state)
            proxy.remoteProxyKey = key
        }
        // Older hosts have no per-session Effort in the snapshot; use their state's effort.
        if state["effort"] == nil, let raw = remoteMirror?.effortRaw, let e = Effort(rawValue: raw) {
            proxy.effort = e
        }
        loadRemoteImages(proxy, key: key)
    }

    /// Fill in user-image bytes stripped from incremental snapshots; each image is fetched
    /// from `/image` once and patched into the proxy's matching user item.
    private func loadRemoteImages(_ proxy: ClaudeSession, key: String) {
        guard let client = terminalClient else { return }
        var pending: [(id: UUID, index: Int, tag: String)] = []
        for item in proxy.items {
            guard case .user(let id, _, let images, _) = item else { continue }
            for (i, data) in images.enumerated() where data.isEmpty {
                pending.append((id, i, "\(key)#\(id.uuidString)#\(i)"))
            }
        }
        guard !pending.isEmpty else { return }
        // Put cached images back immediately (a patch may have re-sent their placeholder).
        for entry in pending {
            if let cached = remoteImageCache[entry.tag] {
                replaceRemoteImage(proxy, id: entry.id, index: entry.index, data: cached)
            }
        }
        for entry in pending where remoteImageCache[entry.tag] == nil {
            if remoteImageTasks.contains(entry.tag) { continue }
            remoteImageTasks.insert(entry.tag)
            let itemID = entry.id
            let index = entry.index
            let tag = entry.tag
            Task { @MainActor [weak self, weak proxy, weak client] in
                let data = await client?.fetchImage(key: key, itemID: itemID.uuidString, index: index)
                guard let self else { return }
                self.remoteImageTasks.remove(tag)
                guard let client, self.terminalClient === client, let proxy, proxy.remoteProxyKey == key else { return }
                if let data {
                    self.remoteImageCache[tag] = data
                    self.replaceRemoteImage(proxy, id: itemID, index: index, data: data)
                    return
                }
                // Transient failure: retry a few times while this conversation is still shown.
                let attempts = self.remoteImageAttempts[tag, default: 0]
                guard attempts < 3 else { return }
                self.remoteImageAttempts[tag] = attempts + 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard self.terminalClient === client, proxy.remoteProxyKey == key else { return }
                self.loadRemoteImages(proxy, key: key)
            }
        }
    }

    private func replaceRemoteImage(_ proxy: ClaudeSession, id: UUID, index: Int, data: Data) {
        guard let pos = proxy.items.firstIndex(where: { $0.id == id.uuidString }),
              case .user(let uid, let text, var images, let files) = proxy.items[pos],
              index >= 0, index < images.count else { return }
        images[index] = data
        proxy.items[pos] = .user(id: uid, text: text, images: images, files: files)
    }

    // MARK: Terminal management

    func startTerminals() {
        guard !terminalsStarted else { return }
        terminalsStarted = true
        let local = TerminalInfo(id: "local", name: hostName(), os: "macOS", ip: "", isSelf: true, online: true, available: true, running: 0)
        if terminalList.isEmpty { terminalList = [local] }
        if UserDefaults.standard.bool(forKey: "allowRemote") {
            localHostStatus.enabled = true
            Task { await startHost() }
        }
        Task { await refreshTerminalList() }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled { break }
                await self?.refreshTerminalList()
                await self?.resumeHost()
                self?.pushUsageToRemote()
            }
        }
    }

    /// Remote access is on but not listening yet, e.g. Tailscale connected after Backroom started.
    private func resumeHost() async {
        guard localHostStatus.enabled, !localHostStatus.running, !tailscaleSelfIP.isEmpty else { return }
        await startHost()
    }

    /// While controlling another terminal, send this Mac's raw daily spend to its host so
    /// both machines' pace/ETA include both machines even when this Mac's host is off.
    func pushUsageToRemote() {
        guard let client = terminalClient, activeTerminalID != "local", !tailscaleSelfIP.isEmpty else { return }
        let payload: [String: Any] = ["id": tailscaleSelfIP, "days": UsageLog.days()]
        Task { [weak client] in
            guard let client else { return }
            _ = try? await client.rpc("shareUsage", payload)
        }
    }

    func refreshTerminalList() async {
        let res = await Tailscale.runStatus()
        if tailscaleError != res.error { tailscaleError = res.error }
        let ip = res.selfNode?.ip ?? ""
        tailscaleSelfIP = ip
        if let name = res.selfNode?.name, !name.isEmpty { tailscaleSelfName = name }
        let selfName = tailscaleSelfName.isEmpty ? hostName() : tailscaleSelfName
        let peers = res.peers.filter { $0.online && !$0.ip.isEmpty && $0.ip != ip }
        let port = Tailscale.defaultPort
        typealias Probe = (info: TerminalInfo, usage: [String: Double]?)
        let probed: [Probe] = await withTaskGroup(of: Probe.self, returning: [Probe].self) { group in
            for peer in peers {
                group.addTask {
                    let ping = await RemoteClient.ping(ip: peer.ip, port: port)
                    let info = TerminalInfo(id: peer.ip, name: peer.name.isEmpty ? peer.ip : peer.name, os: peer.os,
                                            ip: peer.ip, isSelf: false, online: true, available: ping != nil,
                                            running: JSONHelp.int(ping?["running"]) ?? 0)
                    return (info, UsageLog.parseDays(ping?["usage"]))
                }
            }
            var out: [Probe] = []
            for await p in group { out.append(p) }
            return out
        }
        // Peers' raw daily spend joins the shared pace; last seen map is kept when a peer is off.
        var usageChanged = false
        for p in probed {
            if let usage = p.usage, UsageLog.mergePeer(p.info.id, days: usage) { usageChanged = true }
        }
        if usageChanged { usageRevision += 1 }
        var list: [TerminalInfo] = [
            TerminalInfo(id: "local", name: selfName, os: "macOS", ip: ip, isSelf: true, online: true,
                         available: true, running: localRunningCount()),
        ]
        list += probed.map(\.info).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        // A selected peer that goes offline disappears from the polled list; keep an entry so the
        // selector still shows the real terminal and "This Mac" can be picked again.
        if activeTerminalID != "local" && !list.contains(where: { $0.id == activeTerminalID }) {
            list.append(TerminalInfo(id: activeTerminalID, name: terminalClient?.name ?? activeTerminalID, os: "",
                                     ip: activeTerminalID, isSelf: false, online: false, available: false, running: 0))
        }
        // Assigning redraws the window, so only when something changed (this runs every 15 s).
        if terminalList != list { terminalList = list }
    }

    /// Conversations at work. A new one is listed under two keys, so count each object once.
    func localRunningCount() -> Int {
        Set(sessions.values.filter(\.isWorking).map(ObjectIdentifier.init)).count
    }

    /// Toolbar selector action: refresh the list, then switch (asking first if a local task runs).
    func requestSwitchTerminal(_ id: String) async {
        await switchTerminal(id: id, force: false)
    }

    func switchTerminal(id: String, force: Bool) async {
        if id == activeTerminalID { return }
        guard !switchingTerminal else { return }
        switchingTerminal = true
        defer { switchingTerminal = false }
        await refreshTerminalList()
        guard let target = terminalList.first(where: { $0.id == id }) else {
            remoteAlert = "That machine is not on Tailscale now"
            return
        }
        if target.isSelf {
            let prev = terminalClient
            prev?.onState = nil
            prev?.onSession = nil
            prev?.onStatus = nil
            prev?.stop()
            terminalClient = nil
            proxySession = nil
            remoteImageCache.removeAll()
            remoteImageAttempts.removeAll()
            remoteConnStatus = .offline
            activeTerminalID = "local"
            remoteMirror = nil
            objectWillChange.send()
            return
        }
        if activeTerminalID == "local" && !force {
            let running = localRunningCount()
            if running > 0 {
                pendingSwitch = PendingSwitch(id: target.id, name: target.name, running: running)
                return
            }
        }
        guard target.available else {
            remoteAlert = "\(target.name): open Backroom there and turn on Settings → Remote access (Tailscale)"
            return
        }
        let client = RemoteClient(id: target.id, ip: target.ip, port: Tailscale.defaultPort, name: target.name)
        client.onState = { [weak self, weak client] state in
            guard let self, let c = client, self.terminalClient === c else { return }
            self.applyRemoteState(state)
        }
        client.onSession = { [weak self, weak client] json in
            guard let self, let c = client, self.terminalClient === c else { return }
            self.applyRemoteSession(json)
        }
        client.onStatus = { [weak self, weak client] st, _ in
            guard let self, let c = client, self.terminalClient === c else { return }
            self.remoteConnStatus = st
            if var m = self.remoteMirror {
                m.remoteStatus = st
                self.remoteMirror = m
            }
        }
        client.startCapturingSession()
        client.start()
        do {
            try await client.waitOnline(timeout: 6)
        } catch {
            client.stop()
            remoteAlert = "Could not connect to \(target.name)"
            return
        }
        let prev = terminalClient
        prev?.onState = nil
        prev?.onSession = nil
        prev?.onStatus = nil
        prev?.stop()
        // The proxy session's bridge points at the previous client; a fresh one is made lazily.
        proxySession = nil
        remoteImageCache.removeAll()
        remoteImageAttempts.removeAll()
        terminalClient = client
        activeTerminalID = client.id
        remoteConnStatus = client.status
        if let st = client.lastState { applyRemoteState(st) }
        for se in client.takeSessionReplay() {
            if let expected = remoteMirror?.selectionKey, let k = se["key"] as? String, k != expected { continue }
            applyRemoteSession(se)
        }
        pushUsageToRemote()
    }

    func confirmPendingSwitch() {
        guard let p = pendingSwitch else { return }
        pendingSwitch = nil
        Task { await switchTerminal(id: p.id, force: true) }
    }

    /// Settings → Remote access: always belongs to this Mac, even while another terminal is shown.
    func setLocalHost(_ enabled: Bool) async {
        UserDefaults.standard.set(enabled, forKey: "allowRemote")
        hostGeneration += 1
        localHostStatus.enabled = enabled
        if enabled {
            await startHost()
        } else {
            stopHost()
        }
    }

    func startHost() async {
        guard UserDefaults.standard.bool(forKey: "allowRemote") else {
            localHostStatus = LocalHostStatus(enabled: false)
            return
        }
        if let h = terminalHost, h.isRunning { return }
        hostGeneration += 1
        let generation = hostGeneration
        var status = LocalHostStatus()
        status.enabled = true
        do {
            let st = await Tailscale.runStatus()
            guard generation == hostGeneration, UserDefaults.standard.bool(forKey: "allowRemote") else { return }
            guard let ip = st.selfNode?.ip, !ip.isEmpty else {
                status.running = false
                status.error = st.error ?? "Tailscale is not connected"
                if localHostStatus != status { localHostStatus = status }
                return
            }
            let counter = RunningCounter()
            counter.set(localRunningCount())
            runningCounter = counter
            let host = RemoteHost(
                bindAddress: ip,
                port: Tailscale.defaultPort,
                info: RemoteHost.Info(name: hostName(), os: "darwin", version: appVersion(), running: { counter.get() },
                                      usage: { UsageLog.days() }),
                state: { [weak self] in
                    await Task { @MainActor in self?.encodeStateForHost() ?? [:] }.value
                },
                session: { [weak self] in
                    await Task { @MainActor in self?.hostActiveSessionPayload() ?? ["key": NSNull(), "state": NSNull()] }.value
                },
                dispatch: { [weak self] name, payload in
                    try await Task { @MainActor in
                        guard let self else { return NSNull() as Any }
                        return try await self.hostDispatch(name, payload) ?? NSNull()
                    }.value
                },
                image: { [weak self] key, itemID, index in
                    await Task { @MainActor in self?.hostImageData(key: key, itemID: itemID, index: index) }.value
                })
            let bound = try host.start()
            guard generation == hostGeneration, UserDefaults.standard.bool(forKey: "allowRemote") else {
                host.close()
                return
            }
            terminalHost = host
            lastHostSessionKey = ""
            status.running = true
            status.address = bound.address
            status.port = bound.port
        } catch {
            status.running = false
            status.error = error.localizedDescription
        }
        guard generation == hostGeneration else { return }
        if localHostStatus != status { localHostStatus = status }
        if status.running { scheduleHostState() }
    }

    /// Raw user-image bytes for the host's `GET /image` endpoint (no base64 round trip).
    func hostImageData(key: String, itemID: String, index: Int) -> (Data, String)? {
        guard let sel = localSelection, let curKey = SelectionJSON.key(sel) as? String, curKey == key,
              let s = localSessionFor(sel) else { return nil }
        let want = RemoteHost.canonicalIDForImage(itemID)
        for item in s.items {
            if case .user(let id, _, let images, _) = item,
               RemoteHost.canonicalIDForImage(id.uuidString) == want,
               index >= 0, index < images.count {
                let data = images[index]
                return data.isEmpty ? nil : (data, "image/png")
            }
        }
        return nil
    }

    /// Host RPC `resyncSession`: forget client patch baselines and push a full snapshot.
    func resyncHostSession() {
        guard let host = terminalHost, host.isRunning else { return }
        host.resetPatchBaselines()
        host.broadcast(event: "session", json: hostActiveSessionPayload(inlineImages: host.needsInlineImages))
    }

    /// Used by the headless self-test to host a real AppStore without Tailscale.
    func attachHost(_ host: RemoteHost) {
        terminalHost = host
        lastHostSessionKey = ""
    }

    func stopHost() {
        hostGeneration += 1
        terminalHost?.close()
        terminalHost = nil
        localHostStatus = LocalHostStatus(enabled: false)
    }

    var localHostStatusText: String {
        let lh = localHostStatus
        if !lh.enabled { return "Off. This Mac can still control other machines." }
        if lh.running { return "Listening on \(lh.address):\(lh.port) (Tailscale only)." }
        return "Not listening: \(lh.error.isEmpty ? "Tailscale is not connected" : lh.error)."
    }

    func scheduleHostState() {
        guard let host = terminalHost, host.isRunning else { return }
        runningCounter?.set(localRunningCount())
        guard host.hasClients else { return }
        // A plain throttle (not a debounce): while updates keep arriving faster than the
        // window, a pending item still fires on time with the latest state instead of being
        // cancelled and rescheduled forever.
        guard hostStateWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hostStateWork = nil
            guard let host = self.terminalHost, host.isRunning else { return }
            host.broadcast(event: "state", json: self.encodeStateForHost())
            // A new selection gets its session snapshot right away (like the Windows host).
            let key = SelectionJSON.key(self.localSelection) as? String ?? ""
            if key != self.lastHostSessionKey {
                self.lastHostSessionKey = key
                host.broadcast(event: "session", json: self.hostActiveSessionPayload(inlineImages: host.needsInlineImages))
            }
        }
        hostStateWork = work
        // Same cadence as the Windows host: at most ~16 pushes/s while a reply streams.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    func scheduleHostSession(_ s: ClaudeSession) {
        guard let host = terminalHost, host.isRunning else { return }
        runningCounter?.set(localRunningCount())
        guard host.hasClients else { return }
        guard let sel = localSelection, !sel.localOnly, sessions[sel] === s else { return }
        guard hostSessionWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hostSessionWork = nil
            guard let host = self.terminalHost, host.isRunning else { return }
            // The selection may have moved on while this item waited; never push a snapshot
            // for a different conversation than the state event announced.
            guard self.localSelection == sel else { return }
            host.broadcast(event: "session", json: self.hostActiveSessionPayload(inlineImages: host.needsInlineImages))
        }
        hostSessionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    func rpcFire(_ name: String, _ payload: Any? = nil) {
        rpcFireResult(name, payload, nil)
    }

    /// Fire an RPC whose host handler may return an error message string (or null on success).
    func rpcFireResult(_ name: String, _ payload: Any?, _ onResult: ((Any?) -> Void)?) {
        guard let client = terminalClient else { return }
        Task { [weak self] in
            do {
                let res = try await client.rpc(name, payload)
                if let msg = res as? String, !msg.isEmpty { self?.remoteAlert = msg }
                onResult?(res)
            } catch {
                self?.remoteAlert = error.localizedDescription
            }
        }
    }

    func rpc(_ name: String, _ payload: Any? = nil) async throws -> Any? {
        guard let client = terminalClient else { throw BridgeError("Not connected to another terminal") }
        return try await client.rpc(name, payload)
    }
}

struct OpenFAQButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Backroom FAQ") { openWindow(id: "faq") }
    }
}
