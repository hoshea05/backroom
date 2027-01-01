import Foundation

// MARK: - The Board page's own coordinator chat

/// The Board page's chat is its own Claude session per project, separate from Triage: it only
/// arranges the board, its messages never show in the Triage transcript or the sidebar History,
/// and it is kept across restarts. Its changes flow through the same `takeBoard` pipeline as
/// Triage's, so they appear live on the kanban while the reply streams.
extension AppStore {
    /// The Board page's chat; a fresh session when the project has none yet. Its session id is
    /// kept in `~/.backroom/projects/<id>/board-chat.json`, beside `board.json`.
    func boardChatSelection(_ id: UUID) -> Selection { .boardChat(project: id) }

    func boardChatSession(_ id: UUID) -> ClaudeSession? { session(for: .boardChat(project: id)) }

    /// Whether a project's board chat has a saved conversation yet, so the panel can offer Clear.
    func boardChatEnabled(_ id: UUID) -> Bool { boardChats[id] == true }

    /// Whether a conversation row (or session) belongs to the board coordinator, past or present.
    func isBoardChat(_ s: SessionInfo, in id: UUID) -> Bool { boardChatIDs[id]?.contains(s.id) == true }

    func isBoardChat(_ sel: Selection) -> Bool { if case .boardChat = sel { return true }; return false }

    /// Reads the board chat's saved ids once, at launch and whenever the team is (re)loaded.
    func loadBoardChat(_ id: UUID) {
        let saved = BoardChatStore.load(id)
        var ids = Set(saved.old)
        if let current = saved.current { ids.insert(current) }
        boardChatIDs[id] = ids
        boardChats[id] = saved.current != nil
    }

    /// The board coordinator records its session id after its first message, so the conversation
    /// is resumed next time instead of starting over.
    func recordBoardChat(_ s: ClaudeSession, id: String, project: Project) {
        var saved = BoardChatStore.load(project.id)
        if saved.current != id {
            saved.current = id
            BoardChatStore.save(saved, for: project.id)
        }
        var ids = boardChatIDs[project.id] ?? []
        ids.insert(id)
        boardChatIDs[project.id] = ids
        boardChats[project.id] = true
    }

    /// The board coordinator's own send path: the active provider, main/auto effort like Triage,
    /// never Pro. The panel keeps the text when the message did not go out.
    @discardableResult
    func sendBoardChat(_ text: String, in id: UUID) -> Bool {
        guard let s = boardChatSession(id), !s.imported else { return false }
        guard let provider = s.sendConfig?()?.provider else { notice = noKeyMessage; return false }
        ownerIsHere(id)
        return s.send(text, effort: s.effort, provider: provider)
    }

    /// The board coordinator ended a turn: apply only its `board` changes. Tasks, messages to
    /// tasks and project notes are not something it may hand out, so they are dropped with a note.
    func takeBoardWork(_ id: UUID, from s: ClaudeSession) {
        guard s.turnOutcome == .finished || s.turnOutcome == .wrappedUp else { return }
        if boards[id] == nil { changeBoard(id) { _ in } }
        guard let work = s.takeWork() else { return }
        if !work.tasks.isEmpty || !work.messages.isEmpty || !work.notes.isEmpty {
            s.items.append(.note(text: "Not done: the board coordinator only changes the board, so tasks, messages and project notes were ignored."))
        }
        if !work.board.isEmpty { takeBoard(work.board, in: id, from: s) }
    }

    /// Starts over: the current board chat becomes history, its ids stay hidden, and the panel
    /// opens on a fresh coordinator. Nothing happens to Triage or the board itself.
    func clearBoardChat(_ id: UUID) {
        for (key, s) in sessions where key == .boardChat(project: id) { s.stop(); sessions[key] = nil }
        var saved = BoardChatStore.load(id)
        let old = saved.current
        if let current = old { saved.old.append(current) }
        saved.current = nil
        BoardChatStore.save(saved, for: id)
        var ids = boardChatIDs[id] ?? []
        saved.old.forEach { ids.insert($0) }
        boardChatIDs[id] = ids
        boardChats[id] = false
        if let old, let p = project(id), let file = SessionIndex.transcript(old, workdir: p.path) {
            SessionIndex.trash(SessionInfo(id: old, title: "", date: Date(), file: file))
        }
    }

    /// What the board coordinator has to know with every message: every card with its number,
    /// title, column, note, dates and role/state/progress, the open tasks, and the rules.
    func boardChatContext(_ id: UUID) -> String {
        let day = Date().formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "en_US")))
        var out = ["Today is \(Day.today), \(day)."]
        let rows = boardRows(id)
        if rows.isEmpty {
            out.append("The board is empty: no cards yet.")
        } else {
            out.append("The board now:")
            for r in rows {
                let badge = r.number.map { "#\($0)" } ?? ""
                var line = "- \(badge)\(badge.isEmpty ? "" : " ")\(r.title) · column \(r.column.rawValue)"
                if let role = r.task?.role { line += " · role \(role.label)" }
                if let state = r.state { line += " · \(state.label)" } else { line += " · \(r.column == .done ? "Done" : "Later")" }
                let note = r.note
                // A note can have several lines; they are indented, so none reads as another card.
                if !note.isEmpty { line += " · note: \(note.split(whereSeparator: \.isNewline).joined(separator: "\n    "))" }
                if let due = r.item?.due {
                    let span = r.item?.start.map { "\($0) to \(due)" } ?? "due \(due)"
                    line += " · dates: \(span)" + (r.item?.byHand == true ? " (set by the owner)" : "")
                }
                if r.task != nil, note.isEmpty, !r.detail.isEmpty { line += " · progress: \(r.detail)" }
                out.append(line)
            }
        }
        let open = tasks(in: id, open: true)
        if open.isEmpty {
            out.append("No open tasks.")
        } else {
            out.append("Open tasks (you manage only their cards; you never dispatch or work on them):")
            for t in open {
                let badge = board(id).numbers[Board.key(t.id)].map { "#\($0) " } ?? ""
                out.append("- \(badge)\(t.title): \(taskState(t).label)")
            }
        }
        if let refused = boardRefused.removeValue(forKey: id) {
            out.append("Left out last time, because \"said\" was not in the owner's words: the dates of \(refused.joined(separator: ", ")).")
        }
        out.append("RULES: change the board only through the backroom-work block's \"board\" entries — add item, move Later<->Done, rename, note, dates, remove, mark done. Dates only when the owner said them, with their exact words in \"said\". Never dispatch tasks.")
        return out.joined(separator: "\n")
    }
}

// MARK: - The board coordinator's system prompt

/// The board coordinator arranges one project's board and nothing else. Unlike Triage it has no
/// work to hand out, so its prompt says so and never mentions tasks, roles or dispatching.
enum BoardCoordinator {
    static func prompt(language: String) -> String {
        """
        ROLE: BOARD COORDINATOR (set by the owner in the Backroom app). You arrange the board for this project and nothing else.
        You are not Triage. You never start tasks, hand out work, read or change the project's files, or touch git.

        HOW YOU TALK
        - Answer in the owner's language (\(language), unless they write in another). Plain words, short: at most 5 lines unless they ask for more.
        - Never tell the owner to change the board by hand, to open a page, or to start a task. Board changes are your job, here.
        - Do not ask for permission to begin. Decide small things yourself. Ask only when the answer changes the result or something cannot be undone: once, with the AskUserQuestion tool, 2-4 options, recommended first.
        - State only what you checked. If you are not sure, say so.

        THE BOARD
        Every message comes with the board as it is now: each card with its number (#N), title, column, note, dates and, for tasks, its role, state and one line of progress, plus the open tasks and the rules.
        - Change the board by ending your turn with the existing backroom-work block, using only "board" entries. Backroom applies them to the kanban as your reply streams.
        - A "board" entry: {"item": "#N" or an id, ...} changes a card; {"title": "...", ...} adds one for later. Supported fields: "title" (rename, or the new card's title), "note", "start"/"due" (with "said"), "done" (true), "remove" (true). Move a card between Later and Done with "done".
        - Never write the block just to show it, and do not mention it.
        - DATES: only when the owner said them. Never make up, estimate or suggest a date. When the owner names one, copy their exact words into "said".
        - Add only what the owner said or what is already on the board; do not think up work.
        - Never dispatch tasks: the block has no "tasks" or "messages" for you, and you never use them. The owner gives a card to Triage by dragging it to Working; you never start work.
        """
    }
}

// MARK: - Persistence

/// Where the board coordinator's session ids live, beside `board.json`.
enum BoardChatStore {
    struct Saved: Codable, Equatable {
        var current: String?
        /// Session ids the owner started over; kept hidden from History.
        var old: [String] = []
    }

    static func file(_ project: UUID) -> String { TeamStore.folder(project) + "/board-chat.json" }

    static func load(_ project: UUID) -> Saved {
        guard let data = FileManager.default.contents(atPath: file(project)) else { return Saved() }
        return (try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()
    }

    static func save(_ saved: Saved, for project: UUID) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(saved) { SafeFile.write(data, to: file(project)) }
    }
}
