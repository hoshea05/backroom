import SwiftUI

/// A project's own page: what it is, who works on it, and what is going on.
struct ProjectPage: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project

    private var theme: AppTheme { .of(colorScheme) }
    private var team: ProjectTeam? { store.teams[project.id] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let draft = store.teamDrafts[project.id] {
                    DraftCard(project: project, draft: draft)
                } else if store.needsTriage(project) {
                    welcome
                }
                teamSection
                tasksSection
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .background(ThemedBackground(theme: theme))
        .modifier(PageToolbar(project: project))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(project.name).ui(24, .semibold).foregroundStyle(theme.text)
                Spacer()
                Button("Chat") { store.newTask(in: project.id) }
                    .help("A conversation in the project folder itself, without a separate copy")
                Button("New task") { store.startNew(in: project.id) }.buttonStyle(.borderedProminent)
            }
            if let team, !team.summary.isEmpty {
                Text(team.summary).ui(14).foregroundStyle(theme.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let team, !team.check.isEmpty {
                HStack(spacing: 6) {
                    Text("Check").ui(12).foregroundStyle(theme.secondary)
                    Text(team.check).ui(12, mono: true).foregroundStyle(theme.text).textSelection(.enabled)
                }
            }
        }
    }

    // MARK: Triage

    /// First visit: nobody knows this project yet.
    private var welcome: some View {
        let sel = store.triageSelection(project.id)
        let working = sel.flatMap { store.chatState($0) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RoleTag(role: .triage)
                Text(sel == nil ? "Let me get to know \(project.name)" : "Getting to know \(project.name)").ui(15, .semibold)
            }
            Text(sel == nil
                 ? "I read the project, ask you a few questions, and suggest its team: which agents it needs, what they must know, and how a new task is prepared. You decide before anything is used, and I do not change your files."
                 : working == .needsYou ? "Triage has a question for you." : working == .working ? "Triage is reading the project."
                 : "The introduction is not finished yet.")
                .ui(13).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(sel == nil ? "Start" : "Open conversation") { store.openTriage(project.id) }.buttonStyle(.borderedProminent)
                if sel == nil { Button("Not now") { store.skipTriage(project.id) } }
            }
        }
        .modifier(PageCard(theme: theme, highlighted: true))
    }

    // MARK: Team

    private var teamSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Team").ui(15, .semibold)
                Spacer()
                if store.teamDrafts[project.id] == nil, !store.needsTriage(project) {
                    Button(team == nil ? "Set up with Triage" : "Change with Triage") { store.openTriage(project.id) }
                        .buttonStyle(.link)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                card(.coder, "Does the work of a task, in its own copy of the code.")
                ForEach(store.roles(in: project.id)) { r in
                    card(r.role, r.description)
                        .contextMenu {
                            if team?.roles.contains(r) == true {
                                Button("Remove from team", role: .destructive) { store.removeRole(r.name, in: project.id) }
                            }
                        }
                }
            }
        }
    }

    private func card(_ role: WorkTask.Role, _ text: String) -> some View {
        let working = store.workingCount(role, in: project.id)
        return Button { store.startNew(in: project.id, role: role) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    RoleTag(role: role)
                    Spacer()
                    Text(working == 0 ? "Idle" : working == 1 ? "Working" : "\(working) working")
                        .ui(11).foregroundStyle(working == 0 ? theme.secondary : .blue)
                }
                Text(text).ui(12).foregroundStyle(theme.secondary).lineLimit(3)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
            }
            .modifier(PageCard(theme: theme, padding: 12))
        }
        .buttonStyle(.plain)
        .help(text + "\nClick to give it a task.")
    }

    // MARK: Tasks

    private var tasksSection: some View {
        let tasks = store.tasks(in: project.id, open: true)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Tasks").ui(15, .semibold)
            if tasks.isEmpty {
                Text("No tasks yet. Each task gets its own copy of the code, so several can run at once.")
                    .ui(13).foregroundStyle(theme.secondary)
            }
            ForEach(tasks) { t in
                let state = store.taskStates[t.id] ?? store.taskState(t)
                Button { store.selection = .task(project: project.id, id: t.id) } label: {
                    HStack(spacing: 10) {
                        TaskDot(state: state, unread: t.unread)
                        Text(t.title).ui(13).foregroundStyle(theme.text).lineLimit(1)
                        Spacer(minLength: 8)
                        RoleTag(role: store.activeRole(t))
                        Text(state.label).ui(12).foregroundStyle(theme.secondary).frame(width: 90, alignment: .trailing)
                    }
                    .modifier(PageCard(theme: theme, padding: 11))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// What Triage proposes. Nothing of it is used before the owner accepts it.
private struct DraftCard: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project
    let draft: TeamDraft

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                RoleTag(role: .triage)
                Text(draft.team == nil ? "The suggested setup cannot be read" : "Suggested setup").ui(15, .semibold)
            }
            if let team = draft.team {
                field("Project", team.summary)
                field("Every agent knows", team.notes)
                field("Check", team.check, mono: true)
                field("Setup command, run in each new task", team.setupCommand, mono: true)
                field("New tasks start from", team.baseBranch)
                ForEach(team.roles) { r in
                    DisclosureGroup {
                        Text(r.prompt).ui(12).foregroundStyle(theme.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    } label: {
                        HStack(spacing: 8) {
                            RoleTag(role: r.role)
                            Text(r.description).ui(12).foregroundStyle(theme.text).lineLimit(2)
                        }
                    }
                }
            } else {
                Text(draft.error ?? "").ui(12).foregroundStyle(theme.secondary).textSelection(.enabled).lineLimit(6)
            }
            HStack(spacing: 10) {
                if draft.team != nil {
                    Button("Use this setup") { store.acceptDraft(project.id) }.buttonStyle(.borderedProminent)
                    Button("Change it with Triage") { store.openTriage(project.id) }
                } else {
                    Button("Ask Triage to fix it") {
                        store.openTriage(project.id, message: "Backroom could not read the setup you wrote. Write the whole file again. The error: \(draft.error ?? "")")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Dismiss") { store.dropDraft(project.id) }
            }
        }
        .modifier(PageCard(theme: theme, highlighted: true))
    }

    @ViewBuilder
    private func field(_ title: String, _ text: String, mono: Bool = false) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).ui(11, .semibold).foregroundStyle(theme.secondary)
                Text(text).ui(13, mono: mono).foregroundStyle(theme.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Above Triage's conversation: who this is, and the way to its proposal.
struct TriageHeader: View {
    @EnvironmentObject var store: AppStore
    let project: Project

    var body: some View {
        HStack(spacing: 8) {
            RoleTag(role: .triage)
            Text("Getting to know \(project.name)").ui(13).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            if store.teamDrafts[project.id] != nil {
                Button("Review setup") { store.openProject(project.id) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

/// The page for new work: what to do, who does it, and how its copy of the code is made.
struct NewWorkPage: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project
    @State var role: WorkTask.Role
    @State private var request = ""
    @State private var base = ""
    @State private var setup = ""
    @State private var effort = Effort.natural
    @State private var thinking: Thinking?
    @State private var repo: GitWorktree.Repo?
    @State private var problem: String?
    @FocusState private var typing: Bool

    private var theme: AppTheme { .of(colorScheme) }
    private var text: String { request.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { repo != nil && !base.isEmpty && !text.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("What should be done in \(project.name)?").ui(20, .semibold).foregroundStyle(theme.text)
                editor
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Text("Who")
                        Picker("Who", selection: $role) {
                            Text(WorkTask.Role.coder.label).tag(WorkTask.Role.coder)
                            ForEach(store.roles(in: project.id)) { Text($0.role.label).tag($0.role) }
                        }
                        .labelsHidden().frame(maxWidth: 260, alignment: .leading)
                    }
                    GridRow {
                        Text("Effort")
                        Picker("Effort", selection: $thinking) { ThinkingChoices() }
                            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 260, alignment: .leading)
                            .help("How deep it thinks. Auto decides for each message and part.")
                    }
                    GridRow {
                        Text("Stops")
                        Picker("Stops", selection: $effort) {
                            ForEach(Effort.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 260, alignment: .leading)
                        .help(effort.help)
                    }
                    GridRow {
                        Text("Start from")
                        Picker("Start from", selection: $base) {
                            ForEach(repo?.branches ?? [], id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden().disabled(repo == nil).frame(maxWidth: 260, alignment: .leading)
                    }
                    GridRow {
                        Text("Setup command")
                        TextField("Optional, e.g. npm ci", text: $setup).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                            .help("Runs in every new task of this project, because a fresh copy has no installed dependencies")
                    }
                }
                .ui(13)
                note
                HStack(spacing: 10) {
                    Button("Start task", action: create).buttonStyle(.borderedProminent).disabled(!ready)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Start the task (⌘↩)")
                    Button("Chat instead", action: chat)
                        .help("A conversation in the project folder itself, without a separate copy")
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, 48).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .background(ThemedBackground(theme: theme))
        .modifier(PageToolbar(project: project))
        .task { await load() }
        .onChange(of: request) { store.composeDrafts[project.id] = request }
    }

    private var editor: some View {
        TextEditor(text: $request)
            .ui(14)
            .foregroundStyle(theme.composerText)
            .focused($typing)
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(minHeight: 140, maxHeight: 280)
            .background(RoundedRectangle(cornerRadius: theme.composerRadius).fill(theme.composerFill))
            .overlay(RoundedRectangle(cornerRadius: theme.composerRadius).stroke(theme.composerBorder))
            .overlay(alignment: .topLeading) {
                if request.isEmpty {
                    Text("Describe the task…").ui(14).foregroundStyle(theme.placeholder)
                        .padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder private var note: some View {
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").ui(13).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if let repo, repo.changed > 0 {
            Label("\(repo.changed) uncommitted file\(repo.changed == 1 ? "" : "s") in this repository will not be in the task.",
                  systemImage: "info.circle")
                .ui(13).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("The task works in its own copy of the code. Your project folder stays as it is.")
                .ui(12).foregroundStyle(theme.secondary)
        }
    }

    private func load() async {
        request = store.composeDrafts[project.id] ?? ""
        effort = store.localEffort
        setup = project.setupCommand ?? ""
        // The role may have been taken off the team.
        if role != .coder, !store.roles(in: project.id).contains(where: { $0.role == role }) { role = .coder }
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
        let text = text
        store.composeDrafts[project.id] = nil
        problem = store.createTask(in: project, repo: repo, request: text, base: base, effort: effort, thinking: thinking,
                                   role: role, taken: Set(repo.branches))
        if problem != nil { store.composeDrafts[project.id] = request }
    }

    private func chat() {
        let text = text
        store.composeDrafts[project.id] = nil
        store.newTask(in: project.id)
        if let sel = store.selection { store.session(for: sel)?.draft = text }
    }
}

/// A project on another machine: tasks and teams stay on their own machine, so only its
/// conversations are here.
struct RemoteProjectPage: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project

    var body: some View {
        VStack(spacing: 12) {
            Text(project.name).ui(20, .semibold)
            Text("On \(store.activeTerminalName). Pick a conversation on the left, or start one.")
                .ui(13).foregroundStyle(.secondary)
            Button("New Session") { store.newTask(in: project.id) }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemedBackground(theme: .of(colorScheme)))
        .modifier(PageToolbar(project: project))
    }
}

/// Title and the toolbar items that do not belong to one conversation.
struct PageToolbar: ViewModifier {
    @EnvironmentObject var store: AppStore
    let project: Project

    func body(content: Content) -> some View {
        content
            .navigationTitle(project.name)
            .navigationSubtitle(project.path.replacingOccurrences(of: store.homePath, with: "~"))
            .toolbar {
                ToolbarItemGroup {
                    TerminalPicker()
                    if store.activeProvider.offPeakHalfPrice { RateBadge() }
                    ManualToolbarButton()
                }
            }
    }
}

private struct PageCard: ViewModifier {
    let theme: AppTheme
    var highlighted = false
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(theme.dark ? Color.white.opacity(0.06) : Color.black.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(highlighted ? theme.accent.opacity(0.6) : theme.dark ? .white.opacity(0.08) : .black.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}
