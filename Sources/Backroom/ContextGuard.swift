import SwiftUI

/// Shown when a conversation has grown long: every step resends the whole history, so later
/// steps cost several times more. Offers Compact or a fresh session with a hand-off note.
struct ContextGuard: View {
    static let threshold = 300_000
    @EnvironmentObject var store: AppStore
    @ObservedObject var session: ClaudeSession
    let project: Project
    @State private var dismissedAt = 0
    @State private var working = false
    @State private var failed = false

    var body: some View {
        // Dismissing hides it until the conversation grows another 100k.
        if AutoCompact.setting == "off", session.contextUsed > max(Self.threshold, dismissedAt + 100_000) {
            HStack(spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Long conversation: \(session.contextUsed / 1000)k tokens resent with every step").font(.callout)
                    Text(failed ? "Could not write the hand-off note. Try again or Compact."
                                : "Compact it, or continue in a fresh session from a short hand-off note.")
                        .font(.caption).foregroundStyle(failed ? .red : .secondary)
                }
                Spacer(minLength: 8)
                Button(session.compacting ? "Compacting…" : "Compact") {
                    session.compact(effort: store.effort, provider: store.activeProvider)
                }
                .disabled(session.compacting || working)
                Button(working ? "Writing note…" : "New session") {
                    working = true; failed = false
                    Task {
                        failed = !(await store.continueFresh(from: session, project: project))
                        working = false
                    }
                }
                .disabled(session.compacting || working)
                .help("Opens a new session here with a summary in the input; you review it and press Return")
                Button { dismissedAt = session.contextUsed } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Hide for now")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.orange.opacity(0.08))
        }
    }
}

/// Shown when Backroom paused a long turn: what it did last, Continue, or type a correction.
struct CheckpointCard: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var session: ClaudeSession
    let steps: Int

    private var lastNote: String? {
        for item in session.items.reversed() {
            if case .assistant(_, let t) = item {
                return t.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).last
            }
        }
        return nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "pause.circle.fill").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text("Paused after \(steps) steps to check the direction").font(.callout).bold()
                if let lastNote, !lastNote.isEmpty {
                    Text("Last: " + lastNote).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text("Continue, or type a correction below and press Return.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Continue") {
                session.send("Continue where you left off.", effort: store.effort, provider: store.activeProvider)
            }
            .buttonStyle(.borderedProminent)
            Button("Stop") { session.checkpoint = nil }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }
}
