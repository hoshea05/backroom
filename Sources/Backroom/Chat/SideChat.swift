import SwiftUI

/// One question of the side chat and its answer.
struct SideQuestion: Identifiable, Codable, Equatable {
    let id: String
    let question: String
    var answer: String?
    var error: String?
    var waiting: Bool { answer == nil && error == nil }

    init(id: String = UUID().uuidString.lowercased(), question: String, answer: String? = nil, error: String? = nil) {
        self.id = id
        self.question = question
        self.answer = answer
        self.error = error
    }
}

/// Where a side-chat thread belongs: one per conversation (by Claude Code session id) and one per task.
enum SideChatKey {
    static func conversation(_ id: String) -> String { "session:" + id }
    static func task(_ id: UUID) -> String { "task:" + id.uuidString }
}

/// The saved side-chat threads: `~/.claude-ds/backroom-side-chats.json` (self-tests use their own folder).
/// Only answered questions are kept.
enum SideChatStore {
    private static let testDir = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_DIR"]
    static var file: String { (testDir ?? Paths.configDir) + "/backroom-side-chats.json" }

    static func load() -> [String: [SideQuestion]] {
        let path = file
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: path)
        guard let data = fm.contents(atPath: path) else {
            // A file that is there but cannot be read is kept aside as well.
            if exists { keepAside(path) }
            return [:]
        }
        guard let all = try? JSONDecoder().decode([String: [SideQuestion]].self, from: data) else {
            // What cannot be read is kept aside, never overwritten: the next save writes a new file.
            keepAside(path)
            return [:]
        }
        return clean(all)
    }

    /// Moves an unreadable file beside the original path, never replacing an earlier copy.
    private static func keepAside(_ path: String) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        var aside = path + ".unreadable-\(stamp)"
        var n = 1
        while fm.fileExists(atPath: aside) {
            aside = path + ".unreadable-\(stamp)-\(n)"
            n += 1
        }
        try? fm.moveItem(atPath: path, toPath: aside)
    }

    static func save(_ threads: [String: [SideQuestion]]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(clean(threads)) { SafeFile.write(data, to: file) }
    }

    private static func clean(_ all: [String: [SideQuestion]]) -> [String: [SideQuestion]] {
        all.compactMapValues { entries in
            let done = entries.filter { $0.answer != nil }
            return done.isEmpty ? nil : done
        }
    }
}

extension AppStore {
    /// Loads the thread kept for `key` into the session and saves its answers back to it.
    func attachSide(_ s: ClaudeSession, key: String) {
        s.sideThreadKey = key
        s.side = sideChats[key] ?? []
        s.saveSide = { [weak self] entries in self?.storeSide(entries, for: key) }
    }

    /// Keeps the answered questions of one conversation or task; an empty thread is removed.
    func storeSide(_ entries: [SideQuestion], for key: String) {
        let done = entries.filter { $0.answer != nil }
        if done.isEmpty {
            guard sideChats[key] != nil else { return }
            sideChats[key] = nil
        } else {
            guard sideChats[key] != done else { return }
            sideChats[key] = done
        }
        SideChatStore.save(sideChats)
    }

    /// The conversation or task is gone: its side-chat thread goes too.
    func removeSideThread(_ key: String) {
        removeSideThreads([key])
    }

    /// Those conversations or tasks are gone: their side-chat threads go too, saved once.
    func removeSideThreads(_ keys: Set<String>) {
        for s in sessions.values where s.sideThreadKey.map(keys.contains) == true { s.side = [] }
        let before = sideChats.count
        for key in keys { sideChats[key] = nil }
        guard sideChats.count != before else { return }
        SideChatStore.save(sideChats)
    }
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
                    Button("Clear") { session.clearSide() }.buttonStyle(.borderless)
                }
                Button(action: onClose) { Image(systemName: "xmark").ui(11, .medium) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Close (⌘;)")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if session.side.isEmpty {
                        Text(session.imported ? "This Claude Code conversation is read-only. Continue it with Backroom first, then ask on the side."
                             : session.sessionID == nil ? "Send a first message, then ask about it here."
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
                .disabled(session.imported || session.sessionID == nil || session.loading)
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
        guard !session.imported else { return }
        guard let provider = store.usableProvider() else {
            store.notice = store.noKeyMessage
            return
        }
        session.askSide(question, provider: provider)
        question = ""
    }
}
