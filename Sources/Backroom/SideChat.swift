import SwiftUI

/// One question of the side chat and its answer.
struct SideQuestion: Identifiable, Equatable {
    let id = UUID().uuidString.lowercased()
    let question: String
    var answer: String?
    var error: String?
    var waiting: Bool { answer == nil && error == nil }
}

/// A second, small conversation about the first one. Claude sees everything said so far, and
/// nothing asked here goes into the main conversation.
struct SideChatView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let onClose: () -> Void
    @State private var question = ""
    @FocusState private var typing: Bool

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Side chat").ui(13, .semibold)
                Spacer()
                if session.side.contains(where: { !$0.waiting }) {
                    Button("Clear") { session.side.removeAll { !$0.waiting } }.buttonStyle(.borderless)
                }
                Button(action: onClose) { Image(systemName: "xmark").ui(11, .medium) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Close (⌘;)")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if session.side.isEmpty {
                        Text(session.sessionID == nil ? "Send a first message, then ask about it here."
                             : "Ask about this conversation. Claude answers from what it already knows, also while it works, and nothing here is added to the conversation.")
                            .ui(12).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(session.side) { exchange($0) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(session.side.isEmpty ? .top : .bottom)
            TextField("Ask on the side…", text: $question, axis: .vertical)
                .textFieldStyle(.plain).ui(13).lineLimit(1...6)
                .focused($typing)
                .onSubmit(ask)
                .disabled(session.sessionID == nil || session.loading)
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 9).fill(theme.composerFill))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(theme.composerBorder))
                .padding(12)
        }
        .frame(maxHeight: .infinity)
        .background(theme.inspectorBG)
        .onAppear { typing = true }
    }

    private func exchange(_ q: SideQuestion) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(q.question).ui(13).textSelection(.enabled)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.userBubble))
            if let answer = q.answer {
                MarkdownView(text: answer)
            } else if let error = q.error {
                Text(error).ui(12).foregroundStyle(.red).textSelection(.enabled)
            } else {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text("Thinking…").ui(12).foregroundStyle(.secondary)
                    Button("Cancel") { session.cancelSide(q.id) }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func ask() {
        let provider = store.activeProvider
        if provider.needsKey, !KeyStore.hasKey(provider.keychainService) {
            store.notice = "No API key for \(provider.name). Add it in Settings → Providers."
            return
        }
        session.askSide(question, provider: provider)
        question = ""
    }
}
