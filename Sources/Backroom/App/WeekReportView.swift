import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The draft of a project's weekly report: read it, change it, copy or save it.
/// Opened with `openWindow(id: "week")`; it starts with the project the main window shows.
struct WeekReportView: View {
    static let windowTitle = "Weekly Report"

    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TextZoom.key) private var textZoom = 1.0
    @State private var projectID: UUID?
    @State private var day: Date
    @State private var text: String
    @State private var loaded: Key?
    /// The owner changed the draft; it is kept until Start Over.
    @State private var edited = false
    @State private var editing = false
    private var theme: AppTheme { .of(colorScheme) }

    private struct Key: Hashable { let project: UUID; let week: Date }

    init(day: Date = Date(), text: String = "") {
        _day = State(initialValue: day)
        _text = State(initialValue: text)
    }

    private var project: Project? { store.project(projectID ?? store.page).flatMap { $0.id == AppStore.general.id ? nil : $0 } ?? store.projects.first }
    private var key: Key? { project.map { Key(project: $0.id, week: WeekReport.week(of: day).start) } }

    var body: some View {
        VStack(spacing: 0) {
            bar.padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            if project == nil {
                ContentUnavailableView("Add a project first", systemImage: "folder", description: Text("The report is about the tasks of a project."))
            } else if editing {
                TextEditor(text: Binding { text } set: { text = $0; keep() })
                    .ui(13, mono: true).scrollContentBackground(.hidden).padding(16)
            } else {
                ScrollView {
                    MarkdownView(text: text)
                        .frame(maxWidth: 680, alignment: .leading)
                        .padding(.horizontal, 32).padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .background(theme.windowBG)
        .foregroundStyle(theme.text)
        .environment(\.textZoom, textZoom)
        .task(id: key) { await load() }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding { project?.id } set: { projectID = $0 }) {
                ForEach(store.projects) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .labelsHidden().fixedSize()
            Button { move(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous week")
            let week = WeekReport.week(of: day)
            Text(week.start.formatted(.dateTime.month().day()) + " – " + week.end.addingTimeInterval(-1).formatted(.dateTime.month().day()))
                .ui(13).monospacedDigit().lineLimit(1)
            Button { move(1) } label: { Image(systemName: "chevron.right") }.disabled(week.end > Date()).accessibilityLabel("Next week")
            Spacer(minLength: 8)
            if edited { Button("Start Over") { startOver() }.help("Drops your changes and puts the draft together again") }
            else { Button { startOver() } label: { Image(systemName: "arrow.clockwise") }.help("Put the draft together again").accessibilityLabel("Refresh") }
            Toggle("Edit", isOn: $editing).toggleStyle(.button)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            Button("Save…", action: save)
        }
        .disabled(project == nil)
    }

    private func move(_ weeks: Int) { day = Calendar.current.date(byAdding: .day, value: 7 * weeks, to: day)! }

    // MARK: The draft

    private func load() async {
        guard let key, let project, key != loaded else { return }
        if let kept = try? String(contentsOfFile: Self.file(key), encoding: .utf8) {
            text = kept; edited = true; loaded = key
            return
        }
        let report = store.weekReport(project, of: day)
        let new = await Task.detached { report.draft(git: ClaudeSession.loginPath) }.value
        guard key == self.key else { return }
        text = new; edited = false; loaded = key
    }

    private static func file(_ key: Key) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return (ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"] ?? Paths.configDir) + "/backroom-weeks/\(key.project.uuidString)-\(f.string(from: key.week)).md"
    }

    private func keep() {
        guard let loaded, loaded == key else { return }
        edited = true
        SafeFile.write(Data(text.utf8), to: Self.file(loaded))
    }

    private func startOver() {
        if let key { try? FileManager.default.removeItem(atPath: Self.file(key)) }
        loaded = nil
        Task { await load() }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(project?.name ?? "report") \(WeekReport.week(of: day).start.formatted(.iso8601.year().month().day())).md"
        if panel.runModal() == .OK, let url = panel.url {
            do { try Data(text.utf8).write(to: url) } catch { NSAlert(error: error).runModal() }
        }
    }
}
