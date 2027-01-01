import Foundation

// MARK: - Conversations of the board's former chat

/// Up to 0.5.3 the board had a chat of its own, apart from Triage. Its conversations are still on
/// disk; their ids are kept so they do not turn up in History.
extension AppStore {
    func isBoardChat(_ s: SessionInfo, in id: UUID) -> Bool { boardChatIDs[id]?.contains(s.id) == true }

    /// Read once, at launch and whenever the team is (re)loaded.
    func loadBoardChat(_ id: UUID) {
        let saved = BoardChatStore.load(id)
        boardChatIDs[id] = Set(saved.old + [saved.current].compactMap { $0 })
    }
}

/// Where those session ids live, beside `board.json`.
enum BoardChatStore {
    struct Saved: Codable, Equatable {
        var current: String?
        var old: [String] = []
    }

    static func file(_ project: UUID) -> String { TeamStore.folder(project) + "/board-chat.json" }

    static func load(_ project: UUID) -> Saved {
        guard let data = FileManager.default.contents(atPath: file(project)) else { return Saved() }
        return (try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()
    }
}
