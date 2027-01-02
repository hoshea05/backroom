import SwiftUI
import AppKit

extension SelfTest {
    /// Drags cards on the board with real mouse events. `BACKROOM_SELFTEST_OUT=<folder>` keeps pictures.
    static func runBoardDragTest(_ dir: String) {
        let check = Checks("BOARD_DRAG")
        let project = Project(name: "Shop", path: dir + "/shop")
        try? FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        // Triage gets the message and never answers, so what it was given stays in Now.
        fakeClaude(dir, "silent", "#!/bin/bash\ncat > /dev/null\n")
        let store = AppStore()
        store.projects = [project]
        store.providers = [fakeProvider]
        store.activeProvider = fakeProvider
        store.selection = .board(project: project.id)
        let id = project.id

        func task(_ title: String, _ change: (inout WorkTask) -> Void) -> WorkTask {
            var t = WorkTask(projectID: id, title: title, request: title, projectPath: project.path, repo: project.path, subdir: "",
                             baseBranch: "main", branch: "backroom/x", worktree: project.path, effort: "low")
            t.draftTitle = false
            change(&t)
            return t
        }
        store.allTasks = [
            task("Log in with a code") { $0.phase = .active; $0.wasRunning = true },
            task("Export orders as CSV") { $0.phase = .active },
            task("Faster search in the order list") { $0.queued = true },
            task("Fix the totals on the invoice") { $0.phase = .merged; $0.closedAt = Date() },
        ]
        store.addToBoard("Dark mode", in: id)
        store.addToBoard("Print view", in: id)
        store.addToBoard("Ask for a review after delivery", in: id)

        Task { @MainActor in
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            let size = CGSize(width: 1180, height: 620)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = NSHostingView(rootView: BoardView(project: project).environmentObject(store).ui(13))
            window.setContentSize(size)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(nanoseconds: 1_000_000_000)

            /// `p` counts from the top left of the window.
            @MainActor func mouse(_ type: NSEvent.EventType, _ p: CGPoint) async {
                let height = window.contentView?.bounds.height ?? size.height
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: height - p.y), modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                    NSApp.postEvent(e, atStart: false)
                }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            @MainActor func picture(_ name: String) {
                guard let out = option("OUT"), let v = window.contentView,
                      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width) * 2, pixelsHigh: Int(v.bounds.height) * 2,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
                rep.size = v.bounds.size
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + "/\(name).png"))
            }
            var width = size.width
            @MainActor func middle(_ place: BoardRow.Place) -> CGFloat {
                let column = BoardLayout.columnWidth(width), index = BoardRow.Place.lists.firstIndex(of: place) ?? 0
                return BoardLayout.sidePadding + (column + BoardLayout.gap) * CGFloat(index) + column / 2
            }
            @MainActor func place(_ title: String) -> BoardRow.Place? { store.boardRows(id).first { $0.title == title }?.place }
            @MainActor func all() -> [String] { store.boardRows(id).map { "\($0.title) \($0.place)" }.sorted() }
            @MainActor func drag(_ start: CGPoint, _ end: CGPoint, _ name: String? = nil) async {
                await mouse(.leftMouseDown, start)
                for i in 1...12 {
                    let t = CGFloat(i) / 12
                    await mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
                if let name { picture(name) }
                await mouse(.leftMouseUp, end)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            var cardY: CGFloat = 92
            /// The top card of a list, and where a card is dropped.
            @MainActor func top(_ place: BoardRow.Place) -> CGPoint { CGPoint(x: middle(place), y: cardY) }
            @MainActor func spot(_ place: BoardRow.Place) -> CGPoint {
                place == .done ? CGPoint(x: width / 2, y: size.height - 28) : CGPoint(x: middle(place), y: 340)
            }

            picture("board-light")
            // The heights above the cards depend on the fonts: look for the first card from the top.
            let first = BoardRow.inOrder(store.boardRows(id), .later).first?.title ?? ""
            while place(first) == .later, cardY < 200 {
                await drag(top(.later), spot(.done), "held-light")
                if place(first) == .later { cardY += 10 }
            }
            check("a drop on Done is done at once", place(first) == .done, "\(first) \(cardY)")
            window.appearance = NSAppearance(named: .darkAqua)
            let title = CGPoint(x: BoardLayout.sidePadding + 50, y: size.height - 28)
            await mouse(.leftMouseDown, title)
            await mouse(.leftMouseUp, title)
            try? await Task.sleep(nanoseconds: 500_000_000)
            picture("done-open-dark")
            await drag(CGPoint(x: BoardLayout.sidePadding + 90, y: size.height - 40), spot(.later))
            check("and back to Later", place(first) == .later, "\(String(describing: place(first)))")
            let before = all()
            await drag(top(.later), CGPoint(x: middle(.now), y: 14), "refused-dark")
            check("a drop beside the lists leaves it where it was", all() == before)
            let next = BoardRow.inOrder(store.boardRows(id), .later).first?.title ?? ""
            await drag(top(.later), spot(.soon))
            check("a drop on Soon only moves it", place(next) == .soon && store.boardHanded[id] == nil)
            let given = BoardRow.inOrder(store.boardRows(id), .later).first?.title ?? ""
            if let row = store.boardRows(id).first(where: { $0.title == given }) { store.setNote("With a blue logo", on: row, in: id) }
            /// Return or Esc in the popover that asks before work starts.
            @MainActor func answer(_ key: UInt16, _ characters: String) async {
                try? await Task.sleep(nanoseconds: 700_000_000)
                let asks = NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") }
                check("the board asks before work starts", asks != nil && place(given) == .later && store.boardHanded[id] == nil)
                if let asks, let out = option("OUT"), let v = asks.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + "/start-dark.png"))
                }
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let asks, let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: asks.windowNumber, context: nil, characters: characters,
                                                          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key) { NSApp.postEvent(e, atStart: false) }
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            await drag(top(.later), spot(.now), "held-dark")
            await answer(53, "\u{1B}")
            check("Cancel leaves the card where it was", place(given) == .later && store.boardHanded[id] == nil)
            await drag(top(.later), spot(.now))
            await answer(36, "\r")
            check("its note goes along", store.boardHanded[id]?.values.contains { $0.contains("With a blue logo") } == true, "\(store.boardHanded[id] ?? [:])")
            await wait(5) { store.boardRows(id).contains { $0.task == nil && $0.place == .now } }
            check("a drop on Now gives it to Triage", store.boardRows(id).contains { $0.task == nil && $0.place == .now })
            check("and stays on the board", store.selection == .board(project: id))
            picture("handed-dark")

            // In the panel beside the chat.
            width = 480
            window.setContentSize(CGSize(width: width, height: size.height))
            try? await Task.sleep(nanoseconds: 500_000_000)
            // The queued task has started by itself: the owner was here.
            let soon = BoardRow.inOrder(store.boardRows(id), .soon).first?.title ?? ""
            await drag(top(.soon), spot(.later), "held-narrow")
            check("a narrow board works the same", place(soon) == .later, "\(soon) \(all())")
            picture("narrow-dark")
            check.finish()
        }
    }
}
