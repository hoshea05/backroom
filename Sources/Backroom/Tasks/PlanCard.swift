import SwiftUI

/// Above the input of a task: its plan, the part that runs, or what the last part did.
struct PlanCard: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let task: WorkTask
    @ObservedObject var session: ClaudeSession
    @Binding var showChanges: Bool
    @State private var showOutput = false

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        if let plan = task.plan {
            VStack(alignment: .leading, spacing: 8) { content(plan) }
                .padding(12)
                .frame(maxWidth: ChatLayout.width, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.35)))
                .padding(.horizontal, 28).padding(.top, 8)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func content(_ plan: TaskPlan) -> some View {
        let name = "Part \(plan.current + 1) of \(plan.parts.count)"
        if store.partJobs[task.id] != nil {
            line(plan.state == .working ? "\(name): looking at the result\(checkCommand.isEmpty ? "" : " and running \(checkCommand)")…" : "One moment…")
        } else if session.isThinking {
            if plan.state == .working, let part = plan.part {
                HStack(spacing: 8) {
                    line("\(name): \(part.title)")
                    Spacer(minLength: 8)
                    Text("\(Int(session.stretchSeconds / 60)) of \(store.partMinutes) min · \(session.stretchLines) of \(store.partLines) lines")
                        .ui(12).foregroundStyle(.secondary).monospacedDigit()
                        .help("Then it checks its own work")
                }
            }
        } else {
            switch plan.state {
            case .proposed: proposal(plan)
            case .review: review(plan, name)
            case .working:
                HStack {
                    Text("\(name) was interrupted.").ui(13)
                    Spacer()
                    Button("See what it did") { store.reviewPart(task.id) }
                }
            }
        }
    }

    private var checkCommand: String { store.teams[task.projectID]?.check ?? "" }

    private func line(_ text: String) -> some View {
        HStack(spacing: 8) {
            ChatSpinner()
            Text(text).ui(13).lineLimit(1).truncationMode(.tail)
        }
    }

    // MARK: Before a part

    @ViewBuilder private func proposal(_ plan: TaskPlan) -> some View {
        Text(plan.undone ? "Part \(plan.current + 1) is undone" : plan.current == 0 ? "Plan" : "New plan for the rest").ui(14, .semibold)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(plan.parts.enumerated()), id: \.offset) { i, p in row(i, p, finished: i < plan.current) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
            Button(plan.current == 0 && !plan.undone ? "Start" : "Start part \(plan.current + 1)") { store.startPart(task.id) }
                .buttonStyle(.borderedProminent)
            Text("Or write below what should be different.").ui(12).foregroundStyle(.secondary)
        }
    }

    private func row(_ i: Int, _ p: TaskPlan.Part, finished: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if finished { Image(systemName: "checkmark").font(.system(size: 11)).foregroundStyle(.green) }
            else { Text("\(i + 1)").ui(12, mono: true).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.title).ui(13).foregroundStyle(finished ? .secondary : .primary)
                if !finished, !p.files.isEmpty {
                    Text(p.files.joined(separator: ", ")).ui(12, mono: true).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail).help(p.files.joined(separator: "\n"))
                }
            }
            if !finished, p.effort != .low {
                Text("thinks more").ui(11).foregroundStyle(.secondary).help("The agent expects this part to be hard")
            }
        }
        .help(TooltipText.short(p.done, fallback: p.title))
    }

    // MARK: After a part

    @ViewBuilder private func review(_ plan: TaskPlan, _ name: String) -> some View {
        let r = plan.result
        Text(r?.stopped.map { "\(name) stopped: \($0)" } ?? "\(name) is finished").ui(14, .semibold)
        if let r {
            HStack(spacing: 6) {
                Text(r.files == 0 ? "No files changed" : "\(r.files) file\(r.files == 1 ? "" : "s") changed").ui(13)
                DiffCount(added: r.added, removed: r.deleted)
            }
            if let c = r.check {
                Button { showOutput.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: c.ok ? "checkmark.circle" : "xmark.circle").foregroundStyle(c.ok ? .green : .red)
                        Text(c.ok ? "Check passed" : plan.failures > 1 ? "Check failed \(plan.failures) times" : "Check failed").ui(13)
                        Text(c.command).ui(12, mono: true).foregroundStyle(.secondary).lineLimit(1)
                        Chevron(open: showOutput)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showOutput {
                    ScrollView {
                        Text(c.output).ui(12, mono: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.bottom)
                    .frame(maxHeight: 160)
                }
            } else if r.files > 0 {
                Text(checkCommand.isEmpty ? "Not checked: this project has no check command. Add one on the project's page." : "The check did not run.")
                    .ui(12).foregroundStyle(.secondary)
            }
            if !r.outside.isEmpty {
                Label("Not in the plan: " + r.outside.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                    .ui(12).foregroundStyle(.orange).lineLimit(2).help(r.outside.joined(separator: "\n"))
            }
        }
        HStack(spacing: 10) {
            if r?.stopped != nil {
                Button("Go on with this part") { store.resumePart(task.id) }.buttonStyle(.borderedProminent)
                if !plan.isLast { Button("Next part") { store.startPart(task.id) } }
            } else if plan.isLast {
                Button("Merge…") { store.mergingTask = task.id }.buttonStyle(.borderedProminent)
                    .disabled(store.taskChanges[task.id]?.files.isEmpty ?? true)
            } else {
                Button("Continue") { store.startPart(task.id) }.buttonStyle(.borderedProminent)
                    .help("Next: " + TooltipText.short(plan.parts[plan.current + 1].title))
            }
            if !showChanges { Button("Look at the changes") { showChanges = true } }
            if (r?.files ?? 0) > 0 {
                Button("Undo this part") { store.undoPart(task.id) }
                    .help("Puts the files back as they were before this part. The undone work stays in the task's branch.")
            }
        }
        Text(plan.isLast ? "That was the last part. You can also write below what should be different."
             : "Next: \(plan.parts[plan.current + 1].title). Or write below what should be different.")
            .ui(12).foregroundStyle(.secondary).lineLimit(2)
    }
}
