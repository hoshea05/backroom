import SwiftUI

/// The board's chat: talk to Triage about arranging the board. It reuses the project's Triage
/// conversation, so the board changes it hands out (`backroom-work` block → `takeBoard`) show live
/// on the kanban while the reply streams, and a question it asks is answered here.
struct BoardChatPanel: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let project: Project
    let onClose: () -> Void
    @State private var draft = ""
    @FocusState private var typing: Bool

    private var theme: AppTheme { .of(colorScheme) }
    private var hasKey: Bool { store.usableProvider() != nil }
    private var blocks: [DisplayBlock] { DisplayBlock.group(session.items) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            transcript
            if !session.pending.isEmpty {
                PendingRequest(session: session)
            }
            composer
        }
        .background(theme.inspectorBG)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Board chat").ui(13, .semibold)
            if !session.pending.isEmpty {
                Image(systemName: "exclamationmark.circle").ui(11).foregroundStyle(.orange)
                Text("Needs your answer").ui(11).foregroundStyle(theme.secondary)
            } else if session.busy {
                ProgressView().controlSize(.small)
                Text("Triage is at work").ui(11).foregroundStyle(theme.secondary)
                Button { session.interrupt() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 15)) }
                    .buttonStyle(.plain).foregroundStyle(theme.secondary)
                    .help("Stop (Esc)")
                    .accessibilityLabel("Stop Triage")
            } else if !session.loading {
                Text("Triage is ready").ui(10.5).foregroundStyle(theme.secondary)
            }
            Spacer()
            Button(action: onClose) { Image(systemName: "xmark").ui(11, .medium) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Close the board chat")
                .accessibilityLabel("Close the board chat")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if session.loading {
                    LoadingConversation()
                } else if session.items.isEmpty {
                    emptyState
                } else {
                    ForEach(blocks) { block in
                        switch block {
                        case .single(let item): ItemView(item: item).id(item.id)
                        case .tools(let id, let items):
                            ToolGroupView(items: items, live: session.busy && block.id == blocks.last?.id).id(id)
                        }
                    }
                    if session.busy, session.pending.isEmpty {
                        HStack(spacing: 8) {
                            ChatSpinner()
                            Text("Working…").ui(12).foregroundStyle(theme.secondary)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(session.items.isEmpty ? .top : .bottom)
        .id(session.loading)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Arrange the board with Triage").ui(14, .semibold)
            Text("Tell Triage what to add, move, rename or note, or which task to start next. It changes the board right away.")
                .ui(12).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 24)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !hasKey {
                Text(store.noKeyMessage).ui(12).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Arrange the board…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).ui(13).lineLimit(1...5)
                    .focused($typing)
                    .onSubmit(send)
                    .disabled(!hasKey || session.loading || !session.pending.isEmpty)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 20))
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? theme.accent : theme.secondary.opacity(0.5))
                .disabled(!canSend)
                .help("Send")
                .accessibilityLabel("Send")
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: theme.composerRadius).fill(theme.composerFill))
            .overlay(RoundedRectangle(cornerRadius: theme.composerRadius).stroke(theme.composerBorder))
        }
        .padding(12)
    }

    private var canSend: Bool {
        hasKey && !session.loading && !session.busy && session.pending.isEmpty
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        if store.sendBoardChat(draft, in: project.id) { draft = "" }
    }
}
