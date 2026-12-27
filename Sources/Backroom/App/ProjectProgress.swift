import Foundation

/// One agent summary for a task: the last text it wrote when a task turn ended cleanly. Replaced
/// on the task's next clean turn; never overwritten by a stopped, failed, redirected or compacting one.
struct ProgressEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    var taskID: UUID
    var title: String
    var role: String
    var what: String
    var date = Date()

    init(taskID: UUID, title: String, role: String, what: String, date: Date = Date()) {
        self.taskID = taskID
        self.title = title
        self.role = role
        self.what = what
        self.date = date
    }
}

/// A project's Progress / Notes tracker: the owner's notes and what each task did.
/// Kept in `~/.backroom/projects/<id>/progress.json`.
struct ProjectProgress: Codable, Equatable {
    var notes = ""
    var entries: [ProgressEntry] = []

    init() {}

    /// A file a model or an older version wrote: what is missing is left empty.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        entries = try c.decodeIfPresent([ProgressEntry].self, forKey: .entries) ?? []
    }
}

/// `progress.json` beside `setup.json` and `board.json`.
enum ProgressStore {
    static func file(_ project: UUID) -> String { TeamStore.folder(project) + "/progress.json" }

    static func load(_ project: UUID) -> ProjectProgress {
        SafeFile.read(ProjectProgress.self, from: file(project)) ?? ProjectProgress()
    }

    static func save(_ progress: ProjectProgress, for project: UUID) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(progress) { SafeFile.write(data, to: file(project)) }
    }
}

extension AppStore {
    /// The owner's notes in the project's Progress / Notes tracker.
    func saveProgressNotes(_ notes: String, in id: UUID) {
        guard id != Self.general.id, project(id) != nil else { return }
        var p = progress[id] ?? ProgressStore.load(id)
        guard p.notes != notes else { return }
        p.notes = notes
        progress[id] = p
        ProgressStore.save(p, for: id)
    }

    /// Adds or replaces the agent's summary for a task in the project's Progress list.
    func recordProgress(taskID: UUID, title: String, role: WorkTask.Role, what: String, in id: UUID) {
        let text = what.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, id != Self.general.id, project(id) != nil else { return }
        var p = progress[id] ?? ProgressStore.load(id)
        let short = String(text.prefix(1200))
        if let i = p.entries.firstIndex(where: { $0.taskID == taskID }) {
            p.entries[i].title = title
            p.entries[i].role = role.rawValue
            p.entries[i].what = short
            p.entries[i].date = Date()
        } else {
            p.entries.append(ProgressEntry(taskID: taskID, title: title, role: role.rawValue, what: short))
        }
        progress[id] = p
        ProgressStore.save(p, for: id)
    }

    /// Keeps a task's progress entry title in step when the task is renamed or forgotten.
    func renameProgress(taskID: UUID, title: String, in id: UUID) {
        guard id != Self.general.id, project(id) != nil else { return }
        var p = progress[id] ?? ProgressStore.load(id)
        guard let i = p.entries.firstIndex(where: { $0.taskID == taskID }),
              p.entries[i].title != title else { return }
        p.entries[i].title = title
        progress[id] = p
        ProgressStore.save(p, for: id)
    }
}
