import Foundation

/// What dropping a card on another column of the board does. Every card can be dragged; a drop
/// does the real thing (start, stop, merge), so the board never says something that is not so.
enum BoardMove: Equatable {
    /// A thing on the list: open again, or done.
    case later, done
    /// A thing on the list goes to Triage, who makes a task of it.
    case handOver
    /// A task: start it, let it go on, set it up again, start its next part, or say what is next.
    case start, goOn, tryAgain, nextPart, tellMore
    /// Stops the agent; what it did so far stays.
    case stop
    /// Merge it, or close it when there is nothing to merge.
    case close
    case reopen

    /// Shown in the column's header while a card is over it.
    var hint: String {
        switch self {
        case .later: return "Not done"
        case .done: return "Mark done"
        case .handOver: return "Give to Triage"
        case .start: return "Start now"
        case .goOn: return "Continue"
        case .tryAgain: return "Try again"
        case .nextPart: return "Next part"
        case .tellMore: return "Say what's next"
        case .stop: return "Stop"
        case .close: return "Finish"
        case .reopen: return "Reopen"
        }
    }

    /// nil when the column does not take the card.
    static func of(_ row: BoardRow, to column: BoardRow.Column) -> BoardMove? {
        // "Needs you" is only ever the agent's to say.
        guard row.column != column, column != .needsYou else { return nil }
        guard let task = row.task, let state = row.state else {
            // Handed to Triage already.
            guard row.item != nil, row.column != .next else { return nil }
            switch column {
            case .later: return .later
            case .done: return .done
            default: return .handOver
            }
        }
        switch (column, state) {
        case (.working, .waiting): return .start
        case (.working, .interrupted): return .goOn
        case (.working, .setupFailed): return .tryAgain
        case (.working, .ready):
            guard let plan = task.plan, plan.waitsFor != nil else { return .tellMore }
            // A part that ended early needs a look first.
            return plan.result?.stopped == nil ? .nextPart : .tellMore
        case (.next, .working): return .stop
        case (.next, .done), (.next, .discarded): return .reopen
        case (.done, .ready), (.done, .waiting), (.done, .interrupted), (.done, .setupFailed), (.done, .proHold): return .close
        default: return nil
        }
    }
}

extension AppStore {
    /// Does what a drop on `column` means. `.close` and `.tellMore` still need the owner: the board
    /// goes on with those.
    @discardableResult
    func moveOnBoard(_ row: BoardRow, to column: BoardRow.Column, in id: UUID) -> BoardMove? {
        // The card may have moved by itself while it was held.
        guard let row = boardRows(id).first(where: { $0.id == row.id }), let move = BoardMove.of(row, to: column) else { return nil }
        switch move {
        case .later: if let item = row.item { setDone(item, false, in: id) }
        case .done: if let item = row.item { setDone(item, true, in: id) }
        case .handOver: if let item = row.item { handOver(item, in: id) }
        case .start:
            guard let t = row.task else { break }
            ownerIsHere(id)
            startNow(t.id)
        case .goOn: if let t = row.task { continueTask(t.id) }
        case .tryAgain: if let t = row.task { setUpTask(t.id) }
        case .nextPart: if let t = row.task { startPart(t.id) }
        case .stop: if let t = row.task { stopTask(t.id) }
        case .reopen: if let t = row.task { Task { await reopenTask(t.id) } }
        case .close, .tellMore: break
        }
        return move
    }

    /// Gives something on the list to Triage while the owner stays on the board. The card waits in
    /// Next until Triage has answered.
    private func handOver(_ item: Board.Item, in id: UUID) {
        guard let s = session(for: chatSelection(id)) else { return }
        guard let provider = s.sendConfig?()?.provider else { notice = noKeyMessage; return }
        if item.doneAt != nil { setDone(item, false, in: id) }
        ownerIsHere(id)
        let message = Self.boardMessage(item).trimmingCharacters(in: .whitespacesAndNewlines)
        boardHanded[id, default: [:]][item.id] = message
        s.sendWhenLoaded(message, provider: provider)
        // It could not be sent.
        if !s.loading, !s.isThinking, s.queue.isEmpty { boardHanded[id]?[item.id] = nil }
    }

    /// The cards Triage was given and has read by now. One whose message still waits behind other
    /// work is not among them.
    func readCards(_ id: UUID, by s: ClaudeSession) -> [UUID] {
        (boardHanded[id] ?? [:]).filter { _, message in !s.queue.contains { $0.text == message } }.map(\.key)
    }

    func takeBack(_ cards: [UUID], in id: UUID) {
        for card in cards { boardHanded[id]?[card] = nil }
    }

    /// The owner removed a waiting message: its card goes back to Later.
    func takeBack(message: String, in id: UUID) {
        takeBack((boardHanded[id] ?? [:]).filter { $0.value == message }.map(\.key), in: id)
    }

    private func stopTask(_ id: UUID) {
        guard let t = task(id) else { return }
        if let s = liveTaskSession(t), s.isThinking {
            // Only helpers in the background are left: there is no turn to interrupt.
            if s.busy { s.interrupt() } else { s.stop() }
        }
        Task { await stopPartJob(id) }
    }

    /// A card dropped on Done: merges after a look at the message, or closes a task that changed
    /// nothing. True when closing would leave work behind, so the owner has to be asked.
    func finishFromBoard(_ id: UUID) async -> Bool {
        let fresh = await loadChanges(id)
        guard let t = task(id), t.isOpen else { return false }
        guard taskState(t) == .ready, t.plan?.waitsFor == nil, GitWorktree.isWorktree(t.worktree) else { return true }
        // An old answer could be "no files", and the task would close with its work not merged.
        guard fresh, let changes = taskChanges[id] else {
            notice = "“\(t.title)” was left as it is: git could not read its changes. Try again in a moment."
            return false
        }
        if changes.files.isEmpty { await discardTask(id, answered: true) } else { mergingTask = id }
        return false
    }

    /// What the owner wants next from a task that has ended its turn.
    func tellTask(_ id: UUID, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let s = taskSession(id) else { return }
        guard let provider = s.sendConfig?()?.provider else { notice = noKeyMessage; return }
        s.sendWhenLoaded(text, provider: provider)
    }
}
