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
        let autoCompactOff = (store.isRemote ? store.autoCompactSetting : AutoCompact.setting) == "off"
        if autoCompactOff, session.contextUsed > max(Self.threshold, dismissedAt + 100_000) {
            HStack(spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Long conversation: \(session.contextUsed / 1000)k tokens resent with every step").ui(13)
                    Text(session.task != nil || session.incognito != nil ? "Compact it to make the next steps cheaper." : failed ? "Could not write the hand-off note. Try again or Compact."
                                : "Compact it, or continue in a fresh session from a short hand-off note.")
                        .ui(12).foregroundStyle(failed ? .red : .secondary)
                }
                Spacer(minLength: 8)
                Button(session.compacting ? "Compacting…" : "Compact") {
                    session.compact(effort: session.effort, provider: store.activeProvider)
                }
                .disabled(session.compacting || working)
                // A fresh session would leave the task's worktree; incognito has no transcript to sum up.
                if session.task == nil, session.incognito == nil {
                    Button(working ? "Writing note…" : "New session") {
                        working = true; failed = false
                        Task {
                            failed = !(await store.continueFresh(from: session, project: project))
                            working = false
                        }
                    }
                    .disabled(session.compacting || working)
                    .help("Opens a new session here with a summary in the input; you review it and press Return")
                }
                Button { dismissedAt = session.contextUsed } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Hide for now")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.orange.opacity(0.08))
        }
    }
}
