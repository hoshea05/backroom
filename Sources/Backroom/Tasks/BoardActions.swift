import Foundation

// MARK: - The project's board

extension AppStore {
    static let fromBoard = "Do this from the board now: "

    func board(_ id: UUID) -> Board { boards[id] ?? Board() }

    func changeBoard(_ id: UUID, _ change: (inout Board) -> Void) {
        var b = board(id)
        change(&b)
        b.assignNumbers(tasks: tasks(in: id, open: true) + tasks(in: id, open: false))
        guard b != boards[id] else { return }
        boards[id] = b
        if BoardStore.save(b, for: id) {
            // An unreadable file stays mentioned; a failed save is over once a later one works.
            if var p = boardProblems[id], p.unsaved {
                p.unsaved = false
                boardProblems[id] = p.isEmpty ? nil : p
            }
        } else {
            boardProblems[id, default: .init()].unsaved = true
        }
    }

    /// Everything on the board, grouped the way it is shown.
    func boardRows(_ id: UUID) -> [BoardRow] {
        BoardRow.rows(board(id), tasks: tasks(in: id, open: true) + tasks(in: id, open: false)) { taskStates[$0.id] ?? taskState($0) }
    }

    /// What Triage wants changed, after its new tasks exist.
    func takeBoard(_ changes: [Board.Change], in id: UUID, from s: ClaudeSession) {
        let heard = s.items.compactMap { item -> String? in 
            // The words after it are the board's, not the owner's.
            if case .user(_, let text, _, _) = item, !text.hasPrefix(Self.fromBoard) { return text }
            return nil
        }
            + s.answersGiven + s.items.flatMap(Self.answers)
        var refused: [String] = []
        changeBoard(id) { b in
            for c in changes {
                let t = [c.item, c.title].compactMap { $0 }.lazy.compactMap { self.anyTask($0, in: id) }.first
                if !b.apply(c, task: t.map { ($0.id, $0.title) }, heard: heard) { refused.append(c.title ?? c.item ?? "") }
            }
        }
        if !refused.isEmpty { boardRefused[id] = refused }
    }

    /// What the owner picked in an old conversation: Claude Code writes `"question"="answer"`.
    nonisolated private static func answers(_ item: ChatItem) -> [String] {
        guard case .tool(_, "AskUserQuestion", _, let result?, false) = item else { return [] }
        return result.components(separatedBy: "\"=\"").dropFirst().compactMap { $0.components(separatedBy: "\"").first }
    }

    /// A task of the project by its card number (#12), its short id or its title, open ones first.
    private func anyTask(_ name: String, in id: UUID) -> WorkTask? {
        let name = Board.trim(name)
        let all = tasks(in: id, open: true) + tasks(in: id, open: false)
        if let n = Board.number(name), let t = all.first(where: { board(id).numbers[Board.key($0.id)] == n }) { return t }
        return all.first {
            $0.shortID == name.lowercased() || $0.title.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// Gives a freshly made task its number now, so Triage can name it in the same turn.
    func ensureTaskNumber(_ t: WorkTask, in id: UUID) {
        guard board(id).numbers[Board.key(t.id)] == nil else { return }
        changeBoard(id) { _ in }
    }

    /// A task that was on the list for later takes its place there, dates included.
    func linkBoard(_ t: WorkTask) {
        guard let i = board(t.projectID).items.firstIndex(where: {
            $0.task == nil && $0.doneAt == nil && $0.title.caseInsensitiveCompare(t.title) == .orderedSame
        }) else { return }
        changeBoard(t.projectID) { $0.items[i].task = t.id }
    }

    /// What Triage has to know about the board with every message.
    func boardContext(_ id: UUID) -> [String] {
        let day = Date().formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "en_US")))
        var out = ["Today is \(Day.today), \(day)."]
        guard let b = boards[id] else {
            return out + ["The board is still empty. In this turn, add what this conversation and the project's own files (README, TODO, roadmap) say is still to do, if anything."]
        }
        func dates(_ i: Board.Item) -> String {
            guard let due = i.due else { return "" }
            return " (" + (i.start.map { "\($0) to " } ?? "due ") + due + (i.byHand == true ? ", set by the owner" : "") + ")"
        }
        func label(_ item: Board.Item) -> String {
            item.task.flatMap { self.board(id).number(task: $0, item: item) }.map { "#\($0) " } ?? ""
        }
        let later = b.items.filter { $0.task == nil && $0.doneAt == nil }
        if !later.isEmpty { out += ["On the board for later:"] + later.prefix(40).map { "- \(label($0))[\($0.shortID)] \($0.title)\(dates($0))" } }
        let dated = b.items.filter { i in i.due != nil && i.task.flatMap { self.task($0) }?.isOpen == true }
        if !dated.isEmpty { out += ["Dates of open tasks:"] + dated.map { "- \(label($0))\($0.title)\(dates($0))" } }
        if let refused = boardRefused.removeValue(forKey: id) {
            out.append("Left out last time, because \"said\" was not in the owner's words: the dates of \(refused.joined(separator: ", ")).")
        }
        return out
    }

    // MARK: What the owner does

    /// Has Triage go through the conversation and the project once more.
    func refreshBoard(_ id: UUID) {
        guard let s = session(for: chatSelection(id)), !s.isThinking else { return }
        guard let provider = s.sendConfig?()?.provider else { notice = noKeyMessage; return }
        ownerIsHere(id)
        s.items.append(.note(text: "The board is being brought up to date."))
        s.sendWhenLoaded("""
        <backroom-board>
        The owner asks you to bring the board up to date. Compare it with this conversation, the open and closed tasks, `git log --oneline -30`
        and what the project's own files (README, TODO, roadmap) list as still to do. Add what is missing, mark as done what is done, and remove what is
        not wanted any more or listed twice. No new tasks. Then tell the owner in at most 3 lines what changed.
        </backroom-board>
        """, provider: provider)
    }

    func addToBoard(_ title: String, in id: UUID) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        changeBoard(id) { $0.items.append(.init(title: title)) }
    }

    /// Sets or, with nil, removes the dates of a row. A task's dates live in the item linked to it;
    /// an entry is only added when there are dates to keep.
    func setDates(_ row: BoardRow, start: String?, due: String?, in id: UUID) {
        changeBoard(id) { b in
            var i = b.items.firstIndex { $0.id == row.item?.id }
            if i == nil, let t = row.task { i = b.items.firstIndex { $0.task == t.id } }
            if i == nil, let t = row.task, start != nil || due != nil {
                b.items.append(.init(title: t.title, task: t.id))
                i = b.items.count - 1
            }
            if let i { b.items[i].setDates(start: start, due: due, said: nil, byHand: true) }
        }
    }

    /// Writes the owner's note on a card. A task card's note lives in the Board.Item linked to it,
    /// so it is kept with the board and the card is not shown twice; an empty note removes it and
    /// never leaves a link behind.
    func setNote(_ text: String, on row: BoardRow, in id: UUID) {
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        changeBoard(id) { b in
            var i = b.items.firstIndex { $0.id == row.item?.id }
            if i == nil, let t = row.task { i = b.items.firstIndex { $0.task == t.id } }
            if i == nil, let t = row.task, !note.isEmpty {
                b.items.append(.init(title: t.title, task: t.id))
                i = b.items.count - 1
            }
            guard let i else { return }
            b.items[i].note = note.isEmpty ? nil : note
        }
    }

    func setDone(_ item: Board.Item, _ done: Bool, in id: UUID) {
        changeBoard(id) { b in
            if let i = b.items.firstIndex(where: { $0.id == item.id }) { b.items[i].doneAt = done ? Date() : nil }
        }
    }

    /// Dragging a thing on the list between Later and Done. Tasks follow their own work.
    func moveOnBoard(_ row: BoardRow, to column: BoardRow.Column, in id: UUID) {
        guard row.task == nil, let item = row.item, row.column != column else { return }
        switch column {
        case .later: setDone(item, false, in: id)
        case .done: setDone(item, true, in: id)
        default: break
        }
    }

    func removeFromBoard(_ item: Board.Item, in id: UUID) {
        changeBoard(id) { $0.items.removeAll { $0.id == item.id } }
    }

    /// Hands something from the list to Triage, who makes a task of it.
    func startItem(_ item: Board.Item, in id: UUID) {
        openChat(id, message: Self.fromBoard + item.title + (item.note.map { "\n\($0)" } ?? ""))
    }

    /// The board's own chat: sends the owner's words to Triage without leaving the board. Its reply
    /// and the `backroom-work` board changes it hands out apply live on the kanban. Returns false
    /// when the message did not go out, so the caller keeps the text.
    @discardableResult
    func sendBoardChat(_ text: String, in id: UUID) -> Bool {
        guard let s = session(for: chatSelection(id)), !s.imported else { return false }
        guard let provider = s.sendConfig?()?.provider else { notice = noKeyMessage; return false }
        ownerIsHere(id)
        return s.send(text, effort: s.effort, provider: provider)
    }
}
