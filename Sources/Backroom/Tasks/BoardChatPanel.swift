import SwiftUI

/// The board's own coordinator chat: a separate Claude session per project that arranges the board
/// and nothing else. Its `backroom-work` board changes flow through `takeBoard`, so they show live
/// on the kanban while the reply streams, and a question it asks is answered here.
struct BoardChatPanel: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let project: Project
    let onClose: () -> Void
    @State private var draft = ""
    @State private var clearing = false
    @FocusState private var typing: Bool
    @StateObject private var window = ChatWindow()
    @State private var follow = ScrollFollow()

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
        .onAppear { draft = store.boardChatDrafts[project.id] ?? "" }
        .onChange(of: draft) { _, text in store.boardChatDrafts[project.id] = text.isEmpty ? nil : text }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Board coordinator").ui(13, .semibold).lineLimit(1)
                statusLine
            }
            Spacer(minLength: 8)
            if store.boardChatEnabled(project.id) || !session.items.isEmpty {
                Button(action: clear) { Image(systemName: "arrow.counterclockwise").ui(11, .medium) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .disabled(clearing || session.busy)
                    .help("Clear and start over with a new board coordinator")
                    .accessibilityLabel("Clear board chat")
            }
            Button(action: onClose) { Image(systemName: "xmark").ui(11, .medium) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Close the board chat")
                .accessibilityLabel("Close the board chat")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// The coordinator's state on its own line under the title, so the words never truncate at
    /// the default pane width.
    @ViewBuilder private var statusLine: some View {
        if clearing {
            HStack(spacing: 4) {
                ProgressView().controlSize(.small)
                Text("Clearing").ui(11).foregroundStyle(theme.secondary)
            }
        } else if !session.pending.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.circle").ui(11).foregroundStyle(.orange)
                Text("Needs your answer").ui(11).foregroundStyle(theme.secondary)
            }
        } else if session.busy {
            HStack(spacing: 4) {
                ProgressView().controlSize(.small)
                Text("Coordinator is at work").ui(11).foregroundStyle(theme.secondary)
                Button { session.interrupt() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 15)) }
                    .buttonStyle(.plain).foregroundStyle(theme.secondary)
                    .help("Stop (Esc)")
                    .accessibilityLabel("Stop")
            }
        } else if !session.loading {
            Text("Coordinator is ready").ui(10.5).foregroundStyle(theme.secondary)
        }
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if session.loading {
                    LoadingConversation()
                } else if session.items.isEmpty {
                    emptyState
                } else {
                    // Only the newest part is laid out, as in the main chat.
                    let blocks = blocks
                    let start = window.start(blocks, following: follow.following, weight: \.weight)
                    if start > 0 { EarlierMessages { showEarlier() } }
                    ForEach(blocks[start...]) { block in
                        switch block {
                        case .single(let item): ItemView(item: item).equatable().id(item.id)
                        case .tools(let id, let items):
                            ToolGroupView(items: items, live: session.busy && block.id == blocks.last?.id).equatable().id(id)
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
            .background(ScrollWatcher(follow: follow))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .opensAtBottom()
        .id(session.loading)
        .onReceive(follow.restingNearTop) { showEarlier() }
        .onReceive(session.itemsDidChange) { _ in follow.pin() }
        .onChange(of: session.busy) { follow.pin() }
        // macOS 15 and later open a ScrollView at the top (see opensAtBottom).
        .task(id: session.loading) { if !session.loading { follow.jump() } }
    }

    private func showEarlier() {
        let blocks = blocks
        let start = window.start(blocks, following: false, weight: \.weight)
        guard start > 0 else { return }
        follow.holdPlace()
        window.showEarlier(blocks, before: start, weight: \.weight)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Arrange the board with the coordinator").ui(14, .semibold)
            Text("Tell the coordinator what to add, move, rename or note. It changes the board right away.")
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
                    .onKeyPress(.escape) {
                        guard session.busy, session.pending.isEmpty else { return .ignored }
                        session.interrupt()
                        return .handled
                    }
                    .disabled(!hasKey || session.loading || !session.pending.isEmpty || clearing)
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
        hasKey && !session.loading && !session.busy && session.pending.isEmpty && !clearing
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        if store.sendBoardChat(draft, in: project.id) { draft = ""; follow.jump() }
    }

    private func clear() {
        guard !clearing else { return }
        clearing = true
        // Let the header show "Clearing" before the panel swaps to the fresh conversation.
        DispatchQueue.main.async {
            store.clearBoardChat(project.id)
            clearing = false
        }
    }
}
