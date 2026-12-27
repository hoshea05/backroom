import SwiftUI

/// A project's own page: how it is set up, what every agent is told, and its Progress / Notes tracker.
struct ProjectPage: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text(project.name).ui(24, .semibold).foregroundStyle(theme.text)
                if let draft = store.teamDrafts[project.id] { DraftCard(project: project, draft: draft) }
                setupSection
                notesSection
                ProgressSection(project: project)
                helpersSection
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .background(ThemedBackground(theme: theme))
        .modifier(PageToolbar(project: project))
    }

    private func title(_ text: String) -> some View { Text(text).ui(16, .semibold).foregroundStyle(theme.text) }
    private var line: some View { Rectangle().fill(theme.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)).frame(height: 1) }

    // MARK: Setup

    private var setupSection: some View {
        let setup = store.setup(project.id)
        return VStack(alignment: .leading, spacing: 0) {
            title("Setup").padding(.bottom, 8)
            field("About", setup.summary, \.summary, "What this project is")
            field("Check command", setup.check, \.check, "Runs after a change, e.g. swift test", mono: true)
            field("Setup command", setup.setupCommand, \.setupCommand, "Prepares a new task, e.g. npm ci", mono: true)
            field("Base branch", setup.baseBranch, \.baseBranch, "Where tasks start; the checked-out branch when empty", mono: true)
        }
    }

    private func field(_ name: String, _ value: String, _ key: WritableKeyPath<ProjectTeam, String>, _ hint: String, mono: Bool = false) -> some View {
        VStack(spacing: 0) {
            line
            EditableRow(name: name, value: value, hint: hint, mono: mono) { save(key, $0) }
        }
    }

    private func save(_ key: WritableKeyPath<ProjectTeam, String>, _ value: String) {
        var setup = store.setup(project.id)
        setup[keyPath: key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        store.saveSetup(setup, for: project.id)
    }

    // MARK: Notes

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            title("Notes")
            Text("Every agent in this project is told this. You can also say it to Triage.").ui(12).foregroundStyle(theme.secondary)
            NotesEditor(text: store.setup(project.id).notes) { save(\.notes, $0) }
        }
    }

    // MARK: Helpers

    @ViewBuilder private var helpersSection: some View {
        let roles = store.helpers(in: project.id)
        if !roles.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(roles) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            RoleTag(role: r.role)
                            Text(r.description).ui(12).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if store.teams[project.id]?.roles.contains(r) == true {
                                Button("Remove") { store.removeRole(r.name, in: project.id) }.buttonStyle(.link)
                            }
                        }
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("Who Triage can give work to, besides the coder (\(roles.count))").ui(13).foregroundStyle(theme.secondary)
            }
        }
    }
}

/// A value with an Edit button; the field takes its place while it is edited.
private struct EditableRow: View {
    let name: String
    let value: String
    let hint: String
    let mono: Bool
    let save: (String) -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).ui(13).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            if editing {
                TextField(hint, text: $text, axis: .vertical).textFieldStyle(.roundedBorder).ui(13, mono: mono).lineLimit(1...6)
                    .focused($typing).onSubmit(done).onExitCommand { editing = false }
                Button("Save", action: done)
            } else {
                Text(value.isEmpty ? hint : value).ui(13, mono: mono && !value.isEmpty)
                    .foregroundStyle(value.isEmpty ? .secondary : .primary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Edit") { text = value; editing = true; typing = true }.buttonStyle(.link).accessibilityLabel("Edit \(name)")
            }
        }
        .padding(.vertical, 10)
    }

    private func done() {
        save(text)
        editing = false
    }
}

private struct NotesEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    let save: (String) -> Void
    @State private var draft = ""

    var body: some View {
        let theme = AppTheme.of(colorScheme)
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft).ui(13).foregroundStyle(theme.text).scrollContentBackground(.hidden)
                .padding(8).frame(minHeight: 90, maxHeight: 260).fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 10).fill(theme.dark ? Color.white.opacity(0.045) : Color.black.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09)))
            if draft != text {
                HStack(spacing: 8) {
                    Button("Save") { save(draft) }.buttonStyle(.borderedProminent)
                    Button("Cancel") { draft = text }
                }
            }
        }
        .onAppear { draft = text }
        // The chat can add a note while the page is open; what is being typed stays.
        .onChange(of: text) { old, new in if draft == old { draft = new } }
    }
}

/// The project's Progress / Notes tracker: the owner's notes, and what each task did.
private struct ProgressSection: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project

    @State private var notes = ""
    @State private var loaded = false

    private var theme: AppTheme { .of(colorScheme) }
    private var progress: ProjectProgress { store.progress[project.id] ?? ProjectProgress() }

    var body: some View {
        let lanes = store.taskLanes(in: project.id)
        let finished = store.tasks(in: project.id, open: false)
        let entries = Dictionary(progress.entries.map { ($0.taskID, $0) }, uniquingKeysWith: { _, b in b })
        let known = Set((lanes.all + finished).map(\.id))
        let earlier = progress.entries.filter { !known.contains($0.taskID) }.sorted { $0.date > $1.date }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Progress").ui(16, .semibold).foregroundStyle(theme.text)
            VStack(alignment: .leading, spacing: 6) {
                Text("Notes").ui(11, .semibold).foregroundStyle(theme.secondary)
                TextField("What you are working on, what is next…", text: $notes, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(3...10).ui(13)
                    .onChange(of: notes) { _, new in
                        if loaded, new != progress.notes { store.saveProgressNotes(new, in: project.id) }
                    }
            }
            .modifier(PageCard(theme: theme))
            if lanes.isEmpty && finished.isEmpty && earlier.isEmpty {
                Text("Open and finished tasks and what each did show up here.")
                    .ui(13).foregroundStyle(theme.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(TaskState.Lane.allCases) { lane in
                        let list = lanes[lane]
                        if !list.isEmpty {
                            laneHeading(lane.title, list.count)
                            ForEach(list) { t in taskRow(t, entry: entries[t.id]) }
                        }
                    }
                    if !finished.isEmpty || !earlier.isEmpty {
                        laneHeading("Finished", finished.count + earlier.count)
                        ForEach(finished) { t in taskRow(t, entry: entries[t.id]) }
                        ForEach(earlier) { e in entryRow(e) }
                    }
                }
                .modifier(PageCard(theme: theme))
            }
        }
        .task(id: project.id) {
            notes = progress.notes
            loaded = true
        }
    }

    private func laneHeading(_ text: String, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(text).ui(11, .semibold).foregroundStyle(theme.secondary)
            Text("\(count)").ui(11).foregroundStyle(theme.secondary)
        }
    }

    private func taskRow(_ t: WorkTask, entry: ProgressEntry?) -> some View {
        let state = store.taskStates[t.id] ?? store.taskState(t)
        let what = entry?.what ?? (t.isOpen ? "" : t.request)
        return Button { store.selection = .task(project: project.id, id: t.id) } label: {
            rowBody(title: t.title, role: store.activeRole(t), dot: state, unread: t.unread,
                    label: state.label, what: what)
        }
        .buttonStyle(.plain)
        .help("\(state.label)\n\(t.request)")
    }

    private func entryRow(_ e: ProgressEntry) -> some View {
        rowBody(title: e.title.isEmpty ? "Task" : e.title,
                role: WorkTask.Role(rawValue: e.role.isEmpty ? WorkTask.Role.coder.rawValue : e.role),
                dot: nil, unread: false, label: "Finished", what: e.what)
    }

    private func rowBody(title: String, role: WorkTask.Role, dot: TaskState?, unread: Bool,
                         label: String, what: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let dot { TaskDot(state: dot, unread: unread) }
                Text(title).ui(13).foregroundStyle(theme.text).lineLimit(1)
                RoleTag(role: role)
                Spacer(minLength: 8)
                Text(label).ui(11).foregroundStyle(theme.secondary)
            }
            if !what.isEmpty {
                Text(what).ui(12).foregroundStyle(theme.secondary).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// What the project's chat proposes. Nothing of it is used before the owner accepts it.
private struct DraftCard: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project
    let draft: TeamDraft

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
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
                    Button("Change it with Triage") { store.openChat(project.id) }
                } else {
                    Button("Have it written again") {
                        store.openChat(project.id, message: "Backroom could not read the setup you wrote. Write the whole file again. The error: \(draft.error ?? "")")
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

/// Title and the toolbar items that do not belong to one conversation.
struct PageToolbar: ViewModifier {
    @EnvironmentObject var store: AppStore
    let project: Project

    func body(content: Content) -> some View {
        content
            .navigationTitle(project.name)
            .navigationSubtitle(project.path.replacingOccurrences(of: Paths.home, with: "~"))
            .toolbar {
                ToolbarItem {
                    Menu { CommonMenu() } label: { Label("More", systemImage: "ellipsis") }.menuIndicator(.hidden)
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
