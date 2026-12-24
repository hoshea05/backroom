import SwiftUI

/// Above a task's changes: starts the pull test, shows how far it is, and what it found.
struct PullBar: View {
    @EnvironmentObject var store: AppStore
    let task: WorkTask
    /// The agent was asked: back to the conversation.
    let onSent: () -> Void
    @State private var showOutput = false

    var body: some View {
        Group {
            if let now = store.pullProgress[task.id] {
                progress(now)
            } else if store.checkCommand(task.projectID).isEmpty {
                row {
                    Text("Is every changed line tested? A pull test finds out, but this project has no check command yet.")
                } buttons: {
                    Button("Add one") { store.selection = .home(project: task.projectID) }
                }
            } else if let p = store.pullTest(task) {
                found(p)
            } else {
                row {
                    Text(task.pull == nil ? "Is every changed line tested?" : "The changes are different since the last pull test.")
                } buttons: { start("Pull Test") }
            }
        }
        .ui(13)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func row(@ViewBuilder text: () -> some View, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 10) {
            // Not `fixedSize`: the window asks how high this is at no width at all, and would grow with it.
            text().lineLimit(4)
            Spacer(minLength: 8)
            buttons()
        }
    }

    private func start(_ title: String) -> some View {
        Button(title) { store.startPull(task.id) }
            .help("Takes the changes out again, piece by piece, in a copy, and runs “\(store.checkCommand(task.projectID))” each time. "
                  + "Uses this Mac, no tokens. Your files stay as they are.")
    }

    private func progress(_ p: PullTest) -> some View {
        row {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(p.stage.isEmpty ? "Starting…" : p.stage + "…").lineLimit(1).truncationMode(.middle)
                if p.tried > 0 {
                    Text("\(p.tried) tried, \(p.unnoticed.count) not missed").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
            }
        } buttons: {
            Button("Stop") { store.pullRunners[task.id]?.stop() }.help("Keeps what it has found so far")
        }
    }

    @ViewBuilder private func found(_ p: PullTest) -> some View {
        switch p.state {
        case .checkFails:
            VStack(alignment: .leading, spacing: 8) {
                row {
                    Text("The check does not pass in a copy of this task, so a pull test cannot say anything.")
                } buttons: {
                    Button(showOutput ? "Hide output" : "Show output") { showOutput.toggle() }
                    if p.protected {
                        Button("Try without protection") { store.startPull(task.id, protected: false) }
                            .help("The check may write only to its copy and to caches, which some tools do not accept. Without this, code with a part "
                                  + "missing runs with full access to your files.")
                    }
                    start("Try again")
                }
                if showOutput {
                    ScrollView {
                        Text(p.output).ui(12, mono: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.bottom).frame(maxHeight: 160)
                }
            }
        case .failed:
            row { Text("The pull test could not run: \(p.output)").textSelection(.enabled).lineLimit(4) } buttons: { start("Try again") }
        case .nothingToPull:
            row { Text("Nothing to pull out: only tests, texts or comments changed.").foregroundStyle(.secondary) } buttons: { EmptyView() }
        default:
            let c = p.counts, held = c[.held] ?? 0, missed = c[.unnoticed] ?? 0
            row {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle().fill(missed > 0 ? .orange : .green).frame(width: 7, height: 7)
                        Text(headline(held: held, missed: missed)).fontWeight(.medium)
                    }
                    let more = notes(p, c)
                    if !more.isEmpty { Text(more).ui(12).foregroundStyle(.secondary) }
                }
            } buttons: {
                if missed > 0 {
                    Button("Let the agent handle it") { if store.sendPull(task.id) { onSent() } }
                        .buttonStyle(.borderedProminent)
                        .help("For each place: add a test, remove it if nobody needs it, or say why a test cannot see it")
                }
                start("Again")
            }
        }
    }

    private func headline(held: Int, missed: Int) -> String {
        func lines(_ n: Int) -> String { "\(n) line\(n == 1 ? "" : "s")" }
        if missed == 0 { return "The check fails without any of the pieces it tried." }
        if held == 0 { return "The check does not notice this change at all." }
        return "\(lines(missed)) (orange) could be wrong and the check would still pass. It holds the other \(held) (green)."
    }

    private func notes(_ p: PullTest, _ c: [PullTest.Verdict: Int]) -> String {
        var out: [String] = []
        if p.shaky { out.append("Careful: the check also failed once with everything in place, so green may be wrong.") }
        if p.state == .stopped { out.append("Stopped early.") }
        if p.state == .outOfTime { out.append("It ran out of time, so some pieces were only tried as part of a larger one.") }
        if let n = c[.untried], n > 0 { out.append("\(n) lines were not tried.") }
        if p.together == false { out.append("Each orange piece can go on its own, but not all at once.") }
        if let n = c[.skipped], n > 0 { out.append("\(n) lines of tests, texts and comments are left out.") }
        return out.joined(separator: " ")
    }
}
