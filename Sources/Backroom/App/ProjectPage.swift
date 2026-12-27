import SwiftUI
import AppKit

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
                SetupSection(project: project, hasDraft: store.teamDrafts[project.id]?.team != nil)
                NotesSection(project: project)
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

/// The accepted setup: folds to a compact header while a suggested setup is on the page.
private struct SetupSection: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project
    let hasDraft: Bool

    @State private var open = true
    /// The row being edited, if any: the section does not fold until every row is back to display.
    @State private var editingField: String?
    /// Folded by the draft above, not by the owner: open again once the draft is gone.
    @State private var foldedForDraft = false

    private var theme: AppTheme { .of(colorScheme) }
    private var line: some View { Rectangle().fill(theme.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)).frame(height: 1) }

    var body: some View {
        let setup = store.setup(project.id)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Chevron(open: open).foregroundStyle(theme.secondary)
                    Text("Setup").ui(16, .semibold).foregroundStyle(theme.text)
                    if !open, !setup.summary.isEmpty {
                        Text(setup.summary).ui(12).foregroundStyle(theme.secondary)
                            .lineLimit(1).truncationMode(.tail).help(setup.summary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editingField != nil)
            .help(editingField != nil ? "Finish editing to fold the setup" : open ? "Fold the setup" : "Show the setup")
            .accessibilityLabel(open ? "Setup, collapse" : "Setup, expand")
            .accessibilityValue(setup.summary)
            .padding(.bottom, open ? 8 : 0)
            if open {
                field("About", setup.summary, \.summary, "What this project is")
                field("Check command", setup.check, \.check, "Runs after a change, e.g. swift test", mono: true)
                field("Setup command", setup.setupCommand, \.setupCommand, "Prepares a new task, e.g. npm ci", mono: true)
                field("Base branch", setup.baseBranch, \.baseBranch, "Where tasks start; the checked-out branch when empty", mono: true)
            }
        }
        .onAppear {
            if hasDraft { open = false; foldedForDraft = true }
        }
        .onChange(of: hasDraft) { _, has in
            if has {
                // Keep an edit the owner is typing in, even when a draft arrives meanwhile.
                if editingField == nil, open { fold() }
            } else if foldedForDraft {
                withAnimation(Motion.quick) { open = true; foldedForDraft = false }
            }
        }
    }

    private func toggle() {
        // Folding while a row is being edited would drop what was typed.
        guard editingField == nil else { return }
        withAnimation(Motion.quick) {
            open.toggle()
            foldedForDraft = false
        }
    }

    private func fold() {
        withAnimation(Motion.quick) { open = false; foldedForDraft = true }
    }

    private func field(_ name: String, _ value: String, _ key: WritableKeyPath<ProjectTeam, String>, _ hint: String, mono: Bool = false) -> some View {
        VStack(spacing: 0) {
            line
            EditableRow(name: name, value: value, hint: hint, mono: mono, save: { save(key, $0) }, onEditing: { now, saved in
                if now {
                    editingField = name
                } else if editingField == name {
                    editingField = nil
                }
                // A cancelled edit keeps the section open; a saved one folds again under a draft.
                if saved, editingField == nil, hasDraft, open { fold() }
            })
        }
    }

    private func save(_ key: WritableKeyPath<ProjectTeam, String>, _ value: String) {
        var setup = store.setup(project.id)
        setup[keyPath: key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        store.saveSetup(setup, for: project.id)
    }
}

/// Notes as a short bulleted list; editing opens the text editor in place.
private struct NotesSection: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project
    @State private var editing = false

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        let notes = store.setup(project.id).notes
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Every agent knows").ui(16, .semibold).foregroundStyle(theme.text)
                Spacer(minLength: 8)
                if !editing {
                    Button("Edit") { editing = true }.buttonStyle(.link).accessibilityLabel("Edit notes")
                }
            }
            Text("Every agent in this project is told this. You can also say it to Triage.").ui(12).foregroundStyle(theme.secondary)
            if editing {
                NotesEditor(text: notes, save: { save($0) }, close: { editing = false })
            } else if SetupText.rules(notes).isEmpty {
                Text("No notes yet.").ui(13).foregroundStyle(theme.secondary)
            } else {
                RuleList(notes: notes)
            }
        }
    }

    private func save(_ value: String) {
        var setup = store.setup(project.id)
        setup.notes = value.trimmingCharacters(in: .whitespacesAndNewlines)
        store.saveSetup(setup, for: project.id)
    }
}

/// A value with an Edit button; the field takes its place while it is edited.
private struct EditableRow: View {
    let name: String
    let value: String
    let hint: String
    let mono: Bool
    let save: (String) -> Void
    /// Whether a row has just opened or closed, and whether it closed by saving (not cancelling).
    var onEditing: (Bool, Bool) -> Void = { _, _ in }
    @State private var editing = false
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).ui(13).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            if editing {
                TextField(hint, text: $text, axis: .vertical).textFieldStyle(.roundedBorder).ui(13, mono: mono).lineLimit(1...6)
                    .focused($typing).onSubmit(done).onExitCommand { stop(saved: false) }
                Button("Save", action: done)
            } else {
                if mono && !value.isEmpty {
                    CodeLine(text: value)
                } else {
                    Text(value.isEmpty ? hint : value).ui(13)
                        .foregroundStyle(value.isEmpty ? .secondary : .primary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                }
                Button("Edit") { text = value; editing = true; typing = true; onEditing(true, false) }
                    .buttonStyle(.link).accessibilityLabel("Edit \(name)")
            }
        }
        .padding(.vertical, 10)
    }

    private func done() {
        save(text)
        stop(saved: true)
    }

    private func stop(saved: Bool) {
        editing = false
        onEditing(false, saved)
    }
}

private struct NotesEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    let save: (String) -> Void
    let close: () -> Void
    @State private var draft = ""

    var body: some View {
        let theme = AppTheme.of(colorScheme)
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft).ui(13).foregroundStyle(theme.text).scrollContentBackground(.hidden)
                .padding(8).frame(minHeight: 90, maxHeight: 260).fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 10).fill(theme.dark ? Color.white.opacity(0.045) : Color.black.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09)))
            HStack(spacing: 8) {
                if draft != text {
                    Button("Save") { save(draft); close() }.buttonStyle(.borderedProminent)
                }
                Button("Cancel") { draft = text; close() }
            }
        }
        .onAppear { draft = text }
        // The chat can add a note while the page is open; what is being typed stays.
        .onChange(of: text) { old, new in if draft == old { draft = new } }
    }
}

/// Turns setup notes into short rules: one per line, list markers dropped.
enum SetupText {
    static func rules(_ notes: String) -> [String] {
        notes.components(separatedBy: .newlines).compactMap { line in
            let s = strip(line)
            return s.isEmpty ? nil : s
        }
    }

    private static func strip(_ line: String) -> String {
        let s = line.trimmingCharacters(in: .whitespaces)
        if let first = s.first, ["-", "*", "•", "·"].contains(first), s.dropFirst().first?.isWhitespace == true {
            return String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        let digits = s.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let rest = s.dropFirst(digits.count)
            if rest.first == "." || rest.first == ")" {
                let after = rest.dropFirst()
                if let mark = after.first, mark.isWhitespace {
                    return String(after).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return s
    }
}

/// Notes as a short bulleted list: the first rules, and the rest on demand.
private struct RuleList: View {
    @Environment(\.colorScheme) private var colorScheme
    let notes: String
    var limit = 3
    @State private var showAll = false

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        let all = SetupText.rules(notes)
        let shown = showAll ? all : Array(all.prefix(limit))
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, rule in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").ui(13).foregroundStyle(theme.secondary)
                        .frame(width: 8, alignment: .center)
                    Text(rule).ui(13).foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if all.count > limit {
                Button { withAnimation(Motion.quick) { showAll.toggle() } } label: {
                    HStack(spacing: 3) {
                        Chevron(open: showAll, size: 8).foregroundStyle(theme.secondary)
                        Text(showAll ? "Show fewer" : "Show all (\(all.count))")
                    }
                    .ui(12).foregroundStyle(theme.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 14)
                .help(showAll ? "Show the first \(limit) rules" : "Show all \(all.count) rules")
            }
        }
    }
}

/// A command on one line with a copy button; a click shows the whole text.
private struct CodeLine: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    @State private var expanded = false
    @State private var copied = false
    @State private var copyCount = 0

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Button { withAnimation(Motion.quick) { expanded.toggle() } } label: {
                Text(text).ui(12, mono: true).foregroundStyle(theme.text)
                    .lineLimit(expanded ? nil : 1).truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: expanded)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Fold the command" : "Click to show the whole command")
            .accessibilityLabel(expanded ? "Fold the command" : "Show the whole command")
            .accessibilityValue(text)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                copyCount += 1
                let mine = copyCount
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if copyCount == mine { copied = false }
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").ui(10)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(copied ? Color.green : theme.secondary)
            .help(copied ? "Copied" : "Copy")
            .accessibilityLabel(copied ? "Copied" : "Copy command")
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(theme.dark ? Color.white.opacity(0.05) : Color.black.opacity(0.04)))
    }
}

/// What a proposed setup changes against the accepted one.
struct SetupDiff {
    struct Change: Identifiable {
        enum Kind { case text, code }
        let kind: Kind
        let title: String
        let old: String
        let new: String
        var id: String { title }
    }

    struct Unchanged: Identifiable {
        enum Kind { case text, code, notes }
        let kind: Kind
        let title: String
        let text: String
        var id: String { title }
    }

    struct ChangedRole: Identifiable {
        let old: TeamRole
        let new: TeamRole
        var id: String { new.name }
    }

    var changes: [Change] = []
    var unchanged: [Unchanged] = []
    var notesAdded: [String] = []
    var notesRemoved: [String] = []
    var rolesAdded: [TeamRole] = []
    var rolesChanged: [ChangedRole] = []
    var rolesRemoved: [TeamRole] = []
    var rolesUnchanged: [TeamRole] = []

    var isEmpty: Bool {
        changes.isEmpty && notesAdded.isEmpty && notesRemoved.isEmpty
            && rolesAdded.isEmpty && rolesChanged.isEmpty && rolesRemoved.isEmpty
    }
    var unchangedCount: Int { unchanged.count + rolesUnchanged.count }

    init(accepted: ProjectTeam, proposed: ProjectTeam) {
        func field(_ title: String, _ old: String, _ new: String, kind: Change.Kind = .text) {
            let a = old.trimmingCharacters(in: .whitespacesAndNewlines)
            let b = new.trimmingCharacters(in: .whitespacesAndNewlines)
            if a == b {
                if !a.isEmpty {
                    unchanged.append(Unchanged(kind: kind == .code ? .code : .text, title: title, text: a))
                }
            } else {
                changes.append(Change(kind: kind, title: title, old: a, new: b))
            }
        }
        field("About", accepted.summary, proposed.summary)
        field("Check command", accepted.check, proposed.check, kind: .code)
        field("Setup command", accepted.setupCommand, proposed.setupCommand, kind: .code)
        field("Base branch", accepted.baseBranch, proposed.baseBranch, kind: .code)

        // Count each rule, so a repeated rule counts as an addition or a removal.
        let oldRules = SetupText.rules(accepted.notes)
        let newRules = SetupText.rules(proposed.notes)
        var oldLeft: [String: Int] = [:]
        for r in oldRules { oldLeft[r, default: 0] += 1 }
        var kept: [String] = []
        for r in newRules {
            if let n = oldLeft[r], n > 0 {
                oldLeft[r] = n - 1
                kept.append(r)
            } else {
                notesAdded.append(r)
            }
        }
        var newLeft: [String: Int] = [:]
        for r in newRules { newLeft[r, default: 0] += 1 }
        for r in oldRules {
            if let n = newLeft[r], n > 0 { newLeft[r] = n - 1 } else { notesRemoved.append(r) }
        }
        if !kept.isEmpty {
            unchanged.append(Unchanged(kind: .notes, title: "Every agent knows", text: kept.joined(separator: "\n")))
        }

        let oldRoles = Dictionary(accepted.roles.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
        let newNames = Set(proposed.roles.map(\.name))
        for r in proposed.roles {
            if let o = oldRoles[r.name] {
                if o == r { rolesUnchanged.append(r) } else { rolesChanged.append(ChangedRole(old: o, new: r)) }
            } else {
                rolesAdded.append(r)
            }
        }
        rolesRemoved = accepted.roles.filter { !newNames.contains($0.name) }
    }
}

/// The project's Progress / Notes tracker: the owner's notes, and what each task did.
private struct ProgressSection: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let project: Project

    @State private var notes = ""
    /// The project whose notes are in `notes`; nil until the first load.
    @State private var loadedID: UUID?
    /// Writes typed notes after a short pause instead of on every keystroke.
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var typingNotes: Bool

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
                    .focused($typingNotes)
                    .onChange(of: notes) { _, new in
                        guard loadedID == project.id, new != progress.notes else { return }
                        scheduleNotesSave(new)
                    }
                    .onChange(of: typingNotes) { _, typing in
                        if !typing { saveNotesNow() }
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
            // A project change keeps what was typed for the project shown before.
            if let old = loadedID, old != project.id { flushNotes(notes, for: old) }
            saveTask?.cancel()
            saveTask = nil
            notes = progress.notes
            loadedID = project.id
        }
        .onDisappear {
            if let id = loadedID {
                saveTask?.cancel()
                saveTask = nil
                flushNotes(notes, for: id)
            }
        }
    }

    /// Writes the typed notes after a short pause; every keystroke only resets the pause.
    private func scheduleNotesSave(_ text: String) {
        saveTask?.cancel()
        let id = project.id
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            flushNotes(text, for: id)
        }
    }

    /// Leaving the field (or the page) writes at once.
    private func saveNotesNow() {
        saveTask?.cancel()
        saveTask = nil
        guard loadedID == project.id else { return }
        flushNotes(notes, for: project.id)
    }

    private func flushNotes(_ text: String, for id: UUID) {
        let saved = store.progress[id]?.notes ?? ProgressStore.load(id).notes
        if text != saved { store.saveProgressNotes(text, in: id) }
    }

    private func laneHeading(_ text: String, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(text).ui(11, .semibold).foregroundStyle(theme.secondary)
            Text("\(count)").ui(11).foregroundStyle(theme.secondary)
        }
    }

    private func taskRow(_ t: WorkTask, entry: ProgressEntry?) -> some View {
        let state = store.taskStates[t.id] ?? store.taskState(t)
        let what = entry?.what ?? ""
        return Button { store.selection = .task(project: project.id, id: t.id) } label: {
            rowBody(title: t.title, role: store.activeRole(t), dot: state, unread: t.unread,
                    label: state.label, what: what)
        }
        .buttonStyle(.plain)
        .help("\(state.label) · \(TooltipText.short(t.title, fallback: t.title))")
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
    @State private var showUnchanged = false

    private var theme: AppTheme { .of(colorScheme) }
    /// The setup in use, or nil when the owner has none yet: then the whole proposal is shown.
    private var inUse: ProjectTeam? {
        let team = store.setup(project.id)
        let blank = team.summary.isEmpty && team.notes.isEmpty && team.check.isEmpty
            && team.setupCommand.isEmpty && team.baseBranch.isEmpty && team.roles.isEmpty
        return blank ? nil : team
    }
    private var diff: SetupDiff? {
        guard let proposed = draft.team, let inUse else { return nil }
        return SetupDiff(accepted: inUse, proposed: proposed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(draft.team == nil ? "The suggested setup cannot be read" : "Suggested setup").ui(15, .semibold)
            }
            if let team = draft.team {
                if let diff {
                    Text(diff.isEmpty ? "No changes from the setup in use." : "Only what differs from the setup in use.")
                        .ui(12).foregroundStyle(theme.secondary)
                    diffView(diff)
                } else {
                    allFields(team)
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

    /// The whole proposal: there is no accepted setup yet.
    @ViewBuilder
    private func allFields(_ team: ProjectTeam) -> some View {
        field("About", team.summary)
        notesField("Every agent knows", team.notes)
        codeField("Check command", team.check)
        codeField("Setup command", team.setupCommand)
        field("Base branch", team.baseBranch)
        ForEach(team.roles) { r in
            DisclosureGroup {
                Text(r.prompt).ui(12).foregroundStyle(theme.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            } label: {
                HStack(spacing: 8) {
                    RoleTag(role: r.role)
                    Text(r.description).ui(12).foregroundStyle(theme.text).lineLimit(2).help(r.description)
                }
            }
        }
    }

    // MARK: Only the differences

    @ViewBuilder
    private func diffView(_ d: SetupDiff) -> some View {
        ForEach(d.changes) { changeView($0) }
        if !d.notesAdded.isEmpty || !d.notesRemoved.isEmpty { notesDiff(d) }
        ForEach(d.rolesAdded) { roleRow($0, tag: "New") }
        ForEach(d.rolesChanged) { changedRoleRow($0) }
        if !d.rolesRemoved.isEmpty { removedRoles(d.rolesRemoved) }
        if d.unchangedCount > 0 { unchangedGroup(d) }
    }

    private func badge(_ text: String) -> some View {
        Text(text).ui(10, .semibold).foregroundStyle(theme.accent)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(theme.accent.opacity(0.15)))
    }

    private struct DiffBox: ViewModifier {
        let theme: AppTheme
        func body(content: Content) -> some View {
            content
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(theme.accent.opacity(0.09)))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(theme.accent.opacity(0.25)))
        }
    }

    @ViewBuilder
    private func changeView(_ c: SetupDiff.Change) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(c.title).ui(11, .semibold).foregroundStyle(theme.secondary)
                badge("Changed")
            }
            if c.kind == .code {
                if c.new.isEmpty {
                    Text("Not set").ui(13).foregroundStyle(theme.secondary.opacity(0.7))
                } else {
                    CodeLine(text: c.new)
                }
            } else {
                valueText(c.new, empty: "Not set")
            }
            if !c.old.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("was").ui(11).foregroundStyle(theme.secondary)
                    Text(c.old).ui(11, mono: c.kind == .code).foregroundStyle(theme.secondary)
                        .lineLimit(2).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled).help(c.old)
                }
            }
        }
        .modifier(DiffBox(theme: theme))
    }

    @ViewBuilder
    private func notesDiff(_ d: SetupDiff) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Every agent knows").ui(11, .semibold).foregroundStyle(theme.secondary)
                badge("Changed")
            }
            ForEach(Array(d.notesAdded.enumerated()), id: \.offset) { _, rule in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("+").ui(12, .semibold, mono: true).foregroundStyle(.green)
                    Text(rule).ui(13).foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.green.opacity(0.10)))
            }
            ForEach(Array(d.notesRemoved.enumerated()), id: \.offset) { _, rule in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("−").ui(12, .semibold, mono: true).foregroundStyle(.red)
                    Text(rule).ui(13).foregroundStyle(theme.secondary)
                        .strikethrough(true, color: theme.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.red.opacity(0.08)))
            }
        }
        .modifier(DiffBox(theme: theme))
    }

    private func roleRow(_ r: TeamRole, tag: String) -> some View {
        DisclosureGroup {
            Text(r.prompt).ui(12).foregroundStyle(theme.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        } label: {
            HStack(spacing: 8) {
                RoleTag(role: r.role)
                roleSummary(r, old: nil)
                Spacer(minLength: 4)
                badge(tag)
            }
        }
        .modifier(DiffBox(theme: theme))
    }

    /// A changed role: show what the owner would get and, folded inside, what it was.
    private func changedRoleRow(_ c: SetupDiff.ChangedRole) -> some View {
        let r = c.new, old = c.old
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(r.prompt).ui(12).foregroundStyle(theme.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if old.prompt != r.prompt {
                    Text("Prompt before").ui(11, .semibold).foregroundStyle(theme.secondary)
                    Text(old.prompt).ui(12).foregroundStyle(theme.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 8) {
                RoleTag(role: r.role)
                roleSummary(r, old: old)
                Spacer(minLength: 4)
                badge("Changed")
            }
        }
        .modifier(DiffBox(theme: theme))
    }

    @ViewBuilder
    private func roleSummary(_ r: TeamRole, old: TeamRole?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(r.description).ui(12).foregroundStyle(theme.text).lineLimit(2).help(r.description)
            if let tools = r.tools, !tools.isEmpty {
                Text("Tools: " + tools.joined(separator: ", ")).ui(11).foregroundStyle(theme.secondary).lineLimit(1)
                    .help("Tools: " + tools.joined(separator: ", "))
            }
            if let old, old.tools != r.tools {
                let was = (old.tools ?? []).isEmpty ? "all" : (old.tools ?? []).joined(separator: ", ")
                Text("Tools before: \(was)").ui(11).foregroundStyle(theme.secondary).lineLimit(1)
                    .help("Tools before: \(was)")
            }
            if let old, old.description != r.description {
                Text("Was: \(old.description)").ui(11).foregroundStyle(theme.secondary).lineLimit(2)
                    .help(old.description)
            }
        }
    }

    private func removedRoles(_ roles: [TeamRole]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Roles removed").ui(11, .semibold).foregroundStyle(theme.secondary)
                badge("Changed")
            }
            ForEach(roles) { r in
                HStack(spacing: 6) {
                    Text("−").ui(12, .semibold, mono: true).foregroundStyle(.red)
                    RoleTag(role: r.role)
                    Text(r.description).ui(12).foregroundStyle(theme.secondary).lineLimit(1).help(r.description)
                }
            }
        }
        .modifier(DiffBox(theme: theme))
    }

    private func unchangedGroup(_ d: SetupDiff) -> some View {
        DisclosureGroup(isExpanded: $showUnchanged) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(d.unchanged) { item in
                    unchangedField(item)
                }
                ForEach(d.rolesUnchanged) { r in
                    DisclosureGroup {
                        Text(r.prompt).ui(12).foregroundStyle(theme.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    } label: {
                        HStack(spacing: 8) {
                            RoleTag(role: r.role)
                            Text(r.description).ui(12).foregroundStyle(theme.text).lineLimit(2).help(r.description)
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 4) {
                Text("Unchanged").ui(12, .semibold).foregroundStyle(theme.secondary)
                Text("(\(d.unchangedCount))").ui(12).foregroundStyle(theme.secondary)
            }
        }
        .tint(theme.secondary)
    }

    @ViewBuilder
    private func unchangedField(_ item: SetupDiff.Unchanged) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title).ui(11, .semibold).foregroundStyle(theme.secondary)
            switch item.kind {
            case .code:
                CodeLine(text: item.text)
            case .notes:
                RuleList(notes: item.text)
            case .text:
                Text(item.text).ui(13).foregroundStyle(theme.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func valueText(_ text: String, empty: String) -> some View {
        if text.isEmpty {
            Text(empty).ui(13).foregroundStyle(theme.secondary.opacity(0.7))
        } else {
            Text(text).ui(13).foregroundStyle(theme.text).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func field(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).ui(11, .semibold).foregroundStyle(theme.secondary)
                valueText(text, empty: "Not set")
            }
        }
    }

    @ViewBuilder
    private func notesField(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).ui(11, .semibold).foregroundStyle(theme.secondary)
                RuleList(notes: text)
            }
        }
    }

    @ViewBuilder
    private func codeField(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).ui(11, .semibold).foregroundStyle(theme.secondary)
                CodeLine(text: text)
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
