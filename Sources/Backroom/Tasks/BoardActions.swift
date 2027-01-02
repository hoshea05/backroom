import Foundation

// MARK: - The project's board

extension AppStore {
    static let fromBoard = "Do this from the board now: "
    static let fromBoardChinese = "现在做看板上的这件事："
    /// Whether a message was written by the board, in either language.
    static func isFromBoard(_ text: String) -> Bool { text.hasPrefix(fromBoard) || text.hasPrefix(fromBoardChinese) }
    static func withoutBoard(_ text: String) -> String {
        for start in [fromBoard, fromBoardChinese] where text.hasPrefix(start) { return String(text.dropFirst(start.count)) }
        return text
    }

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
        BoardRow.rows(board(id), tasks: tasks(in: id, open: true) + tasks(in: id, open: false), handed: Set((boardHanded[id] ?? [:]).keys)) {
            taskStates[$0.id] ?? taskState($0)
        }
    }

    /// What Triage wants changed, after its new tasks exist.
    func takeBoard(_ changes: [Board.Change], in id: UUID, alone: Bool = false, from s: ClaudeSession) {
        let heard = s.items.compactMap { item -> String? in 
            // The words after it are the board's, not the owner's.
            if case .user(_, let text, _, _) = item, !Self.isFromBoard(text) { return text }
            return nil
        }
            + s.answersGiven + s.items.flatMap(Self.answers)
        var refused: [String] = [], failed: [String] = [], moved: [String] = []
        let open = Set(board(id).items.filter { $0.doneAt == nil }.map(\.id))
        changeBoard(id) { b in
            for c in changes {
                let t = [c.item, c.title].compactMap { $0 }.lazy.compactMap { self.anyTask($0, in: id) }.first
                if let why = b.obstacle(c, isTask: t != nil) { failed.append(why) }
                if !b.apply(c, task: t.map { ($0.id, $0.title) }, heard: heard) { refused.append(c.title ?? c.item ?? "") }
            }
        }
        if !refused.isEmpty { boardRefused[id] = refused }
        for item in board(id).items where item.doneAt != nil && open.contains(item.id) { moved.append("“\(item.title)” → Done") }
        for c in changes {
            guard let to = c.move else { continue }
            if let why = moveCard(c, to: to, alone: alone, in: id) { failed.append(why) }
            else { moved.append("“\(cardRow(c, in: id)?.title ?? c.item ?? c.title ?? "")” → \(to.capitalized)") }
        }
        // Said by Backroom, so it is only ever what really happened.
        if !moved.isEmpty { s.items.append(.note(text: "On the board: " + moved.joined(separator: ", "))) }
        for why in failed { trouble(why, in: id, s) }
    }

    private func cardRow(_ c: Board.Change, in id: UUID) -> BoardRow? {
        let b = board(id), rows = boardRows(id)
        for name in [c.item, c.title].compactMap({ $0 }) {
            if let i = b.find(name), let row = rows.first(where: { $0.item?.id == b.items[i].id }) { return row }
            if let t = anyTask(name, in: id), let row = rows.first(where: { $0.task?.id == t.id }) { return row }
        }
        return nil
    }

    /// Moves a card for Triage. Returns why it could not, in words for the owner and Triage.
    private func moveCard(_ c: Board.Change, to: String, alone: Bool, in id: UUID) -> String? {
        guard let place = BoardRow.Place(rawValue: to.lowercased()) else { return "Not moved: there is no list “\(to)”. The lists are now, soon, later and done." }
        guard let row = cardRow(c, in: id) else { return "Not moved: there is no card “\(c.item ?? c.title ?? "")” on the board." }
        guard !alone else { return "“\(row.title)” was not moved: cards are moved only when the owner asks." }
        if row.place == place { return nil }
        if row.task == nil, place == .now { return "“\(row.title)” was not started: it needs a task with the same title." }
        if row.task != nil, place == .done { return "“\(row.title)” was not closed: it is a task, and only the owner merges or discards it." }
        return moveOnBoard(row, to: place, in: id) == nil ? "“\(row.title)” cannot be moved to \(place.label)." : nil
    }

    /// Cards the owner gave to Triage that it neither started nor changed. It may have said that it
    /// closed one: only the board counts, so the owner and Triage are both told.
    func tellUntouched(_ cards: [UUID], before: Board, in id: UUID, _ s: ClaudeSession) {
        let now = board(id)
        for card in cards {
            guard let item = now.items.first(where: { $0.id == card }), item.task == nil, item.doneAt == nil,
                  item == before.items.first(where: { $0.id == card }), now.place(card) == before.place(card) else { continue }
            let name = (now.number(item: item).map { "#\($0) " } ?? "") + "“\(item.title)”"
            trouble("\(name) is still on the board as it was: nothing was started, moved or closed.", in: id, s)
        }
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
            $0.shortID == Board.shortID(name) || $0.title.caseInsensitiveCompare(name) == .orderedSame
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
        changeBoard(t.projectID) {
            $0.places[Board.key($0.items[i].id)] = nil
            $0.items[i].task = t.id
        }
    }

    /// What Triage has to know about the board with every message.
    func boardContext(_ id: UUID, _ say: Say = .english) -> [String] {
        let day = Date().formatted(.dateTime.weekday(.wide).locale(Locale(identifier: say("en_US", "zh_CN"))))
        var out = [say("Today is \(Day.today), \(day).", "今天是 \(Day.today)，\(day)。")]
        guard let b = boards[id] else {
            return out + [say("The board is still empty. In this turn, add what this conversation and the project's own files (README, TODO, roadmap) say is still to do, if anything.",
                              "看板还是空的。这一轮里，把这段对话和项目自己的文件（README、TODO、roadmap）里写着还没做的事加上去，没有就不加。")]
        }
        func dates(_ i: Board.Item) -> String {
            guard let due = i.due else { return "" }
            if say.chinese { return "（" + (i.start.map { "\($0) 到 \(due)" } ?? "\(due) 前做完") + (i.byHand == true ? "，用户自己定的" : "") + "）" }
            return " (" + (i.start.map { "\($0) to " } ?? "due ") + due + (i.byHand == true ? ", set by the owner" : "") + ")"
        }
        func label(_ item: Board.Item) -> String {
            b.number(item: item).map { "#\($0) " } ?? ""
        }
        let waiting = b.items.filter { $0.task == nil && $0.doneAt == nil }
        let soon = waiting.filter { b.place($0.id) == .soon }, later = waiting.filter { b.place($0.id) != .soon }
        if !soon.isEmpty { out += [say("On the board for soon:", "看板上 Soon 里的：")] + soon.prefix(40).map { "- \(label($0))[\($0.shortID)] \($0.title)\(dates($0))" } }
        if !later.isEmpty { out += [say("On the board for later:", "看板上 Later 里的：")] + later.prefix(40).map { "- \(label($0))[\($0.shortID)] \($0.title)\(dates($0))" } }
        let dated = b.items.filter { i in i.due != nil && i.task.flatMap { self.task($0) }?.isOpen == true }
        if !dated.isEmpty { out += [say("Dates of open tasks:", "开着的任务的日期：")] + dated.map { "- \(label($0))\($0.title)\(dates($0))" } }
        if let refused = boardRefused.removeValue(forKey: id) {
            out.append(say("Left out last time, because \"said\" was not in the owner's words: the dates of \(refused.joined(separator: ", ")).",
                           "上次没有记下这些事的日期，因为 \"said\" 里的话用户没有说过：\(refused.joined(separator: "、"))。"))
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
        s.sendWhenLoaded(say(in: id)("""
        <backroom-board>
        The owner asks you to bring the board up to date. Compare it with this conversation, the open and closed tasks, `git log --oneline -30`
        and what the project's own files (README, TODO, roadmap) list as still to do. Add what is missing, mark as done what is done, and remove what is
        not wanted any more or listed twice. No new tasks. Then tell the owner in at most 3 lines what changed.
        </backroom-board>
        """, """
        <backroom-board>
        用户请你把看板更新到最新。对照这段对话、开着的和关掉的任务、`git log --oneline -30`，还有项目自己的文件（README、TODO、roadmap）里写着还没做的事。
        补上漏的，做完的标成做完，不再需要的和重复的删掉。不要开新任务。然后用最多 3 行告诉用户改了什么。
        </backroom-board>
        """), provider: provider)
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

    func removeFromBoard(_ item: Board.Item, in id: UUID) {
        changeBoard(id) {
            $0.items.removeAll { $0.id == item.id }
            $0.places[Board.key(item.id)] = nil
        }
    }

    static func boardMessage(_ item: Board.Item, words: String? = nil, _ say: Say = .english) -> String {
        say(fromBoard, fromBoardChinese) + item.title + ((words ?? item.note).map { "\n\($0)" } ?? "")
    }
}
