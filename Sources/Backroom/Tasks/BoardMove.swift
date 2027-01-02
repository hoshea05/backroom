import Foundation

/// What dropping a card on a list does. The one table for dragging, the menu and Triage: a card never
/// shows a place that is not true.
enum BoardMove: Equatable {
    /// It only waits somewhere else.
    case put
    /// Stops the agent; what it did so far stays.
    case stop
    /// A thing on the list is done.
    case done
    /// A thing on the list goes to Triage, who makes a task of it.
    case handOver
    /// A task: start it, let it go on, set it up again, or only show it in Now again.
    case start, goOn, tryAgain, bringBack
    /// Merge it, or close it when there is nothing to merge.
    case close
    case reopen

    /// Shown in the list's header while a card is over it.
    var hint: String {
        switch self {
        case .put: return "Move here"
        case .stop: return "Stop"
        case .done: return "Mark done"
        case .handOver: return "Give to Triage"
        case .start: return "Start now"
        case .goOn: return "Continue"
        case .tryAgain: return "Try again"
        case .bringBack: return "Back to Now"
        case .close: return "Finish"
        case .reopen: return "Reopen"
        }
    }

    /// An agent or Triage begins with it: the board asks first, and the owner can add something.
    var starts: Bool { [.handOver, .start, .goOn, .tryAgain].contains(self) }

    /// nil when the list does not take the card.
    static func of(_ row: BoardRow, to place: BoardRow.Place) -> BoardMove? {
        guard row.place != place else { return nil }
        guard row.task != nil, let state = row.state else {
            // Handed to Triage already.
            guard row.item != nil, row.column != .next else { return nil }
            switch place {
            case .now: return .handOver
            case .soon, .later: return .put
            case .done: return .done
            }
        }
        switch (place, state) {
        // Merged work is in the project; there is nothing to go back to.
        case (_, .merged), (_, .done): return nil
        case (_, .discarded): return .reopen
        // A running task is stopped first, and a question answered.
        case (.done, .working), (.done, .settingUp), (.done, .needsYou): return nil
        case (.done, _): return .close
        case (.now, .waiting): return .start
        case (.now, .interrupted): return .goOn
        case (.now, .setupFailed): return .tryAgain
        case (.now, _): return .bringBack
        case (_, .working), (_, .settingUp), (_, .needsYou): return .stop
        default: return .put
        }
    }
}

extension AppStore {
    /// Does what a drop on `place` means. `.close` still needs the owner: the board goes on with that.
    /// `words` go along with a move that starts work; for a thing on the list they stand in for its note.
    @discardableResult
    func moveOnBoard(_ row: BoardRow, to place: BoardRow.Place, in id: UUID, words: String? = nil) -> BoardMove? {
        // The card may have moved by itself while it was held.
        guard let row = boardRows(id).first(where: { $0.id == row.id }), let move = BoardMove.of(row, to: place) else { return nil }
        switch move {
        case .put, .stop:
            if let t = row.task { pauseTask(t) } else if let item = row.item { setDone(item, false, in: id) }
            // Later is where a thing on the list is anyway.
            setPlace(row.id, row.task == nil && place == .later ? nil : place, in: id)
        case .done: if let item = row.item { setDone(item, true, in: id) }
        // It keeps its place: that is where it goes back to when Triage makes no task of it.
        case .handOver: if let item = row.item { handOver(item, words: words, in: id) }
        case .start, .goOn, .tryAgain, .bringBack:
            guard let t = row.task else { break }
            setPlace(t.id, nil, in: id)
            let more = (words ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // It has not begun: what was added belongs to what it is asked.
            if t.phase == .setup, !more.isEmpty { updateTask(t.id) { $0.request += "\n\n" + Say(more)("Added later: ", "后来补充：") + more } }
            ownerIsHere(id)
            switch move {
            case .start: startNow(t.id)
            case .goOn: continueTask(t.id, words: more)
            case .tryAgain: setUpTask(t.id)
            default: break
            }
        case .reopen:
            guard let t = row.task else { break }
            setPlace(t.id, place == .now ? nil : place, in: id)
            Task { await reopenTask(t.id) }
        case .close: break
        }
        return move
    }

    func setPlace(_ card: UUID, _ place: BoardRow.Place?, in id: UUID) {
        changeBoard(id) { $0.places[Board.key(card)] = place?.rawValue }
    }

    /// Stops a task at work, and keeps one that waits from starting by itself. False when it rests already.
    @discardableResult
    func pauseTask(_ t: WorkTask) -> Bool {
        if t.queued == true { updateTask(t.id) { $0.paused = true } }
        else if let setup = taskSetups[t.id] {
            // Its copy of the code is still being made: that ends, and is made again when it may go on.
            setup.stop()
            updateTask(t.id) { $0.queued = true; $0.paused = true }
        }
        else if taskState(t) == .working || taskState(t) == .needsYou { stopTask(t.id) }
        else { return false }
        return true
    }

    /// Gives something on the list to Triage while the owner stays on the board. The card waits in
    /// Now until Triage has answered.
    private func handOver(_ item: Board.Item, words: String?, in id: UUID) {
        guard let s = session(for: chatSelection(id)) else { return }
        guard let provider = s.sendConfig?()?.provider else { notice = noKeyMessage; return }
        if item.doneAt != nil { setDone(item, false, in: id) }
        ownerIsHere(id)
        let message = Self.boardMessage(item, words: words, say(in: id)).trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// The owner removed a waiting message: its card goes back.
    func takeBack(message: String, in id: UUID) {
        takeBack((boardHanded[id] ?? [:]).filter { $0.value == message }.map(\.key), in: id)
    }

    func stopTask(_ id: UUID) {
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
}
