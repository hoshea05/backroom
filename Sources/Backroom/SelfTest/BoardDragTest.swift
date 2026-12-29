import SwiftUI
import AppKit

extension SelfTest {
    /// Drags cards on the board with real mouse events. `BACKROOM_SELFTEST_OUT=<folder>` keeps pictures.
    static func runBoardDragTest(_ dir: String) {
        let check = Checks("BOARD_DRAG")
        let project = Project(name: "Shop", path: dir + "/shop")
        try? FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        // Triage gets the message and never answers, so what it was given stays in Next.
        fakeClaude(dir, "silent", "#!/bin/bash\ncat > /dev/null\n")
        UserDefaults.standard.register(defaults: ["boardChatOpen": false])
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
            let columnWidth = BoardLayout.metrics(width: size.width, zoom: 1).columnWidth
            @MainActor func middle(_ column: BoardRow.Column) -> CGFloat {
                let index = BoardRow.Column.allCases.firstIndex(of: column) ?? 0
                return BoardLayout.sidePadding + (columnWidth + BoardLayout.gap) * CGFloat(index) + columnWidth / 2
            }
            @MainActor func column(_ title: String) -> BoardRow.Column? { store.boardRows(id).first { $0.title == title }?.column }
            var cardY: CGFloat = 130
            /// Drags the top card of a column.
            @MainActor func drag(_ from: BoardRow.Column, _ to: BoardRow.Column, _ name: String? = nil) async {
                let start = CGPoint(x: middle(from), y: cardY), end = CGPoint(x: middle(to), y: 340)
                await mouse(.leftMouseDown, start)
                for i in 1...12 {
                    let t = CGFloat(i) / 12
                    await mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
                if let name { picture(name) }
                await mouse(.leftMouseUp, end)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }

            picture("board-light")
            // The heights above the cards depend on the fonts: look for the first card from the top.
            let first = store.boardRows(id).first { $0.column == .later }?.title ?? ""
            while column(first) == .later, cardY < 230 {
                await drag(.later, .done, "held-light")
                if column(first) == .later { cardY += 14 }
            }
            check("a drop on Done is done at once", column(first) == .done, "\(first) \(cardY)")
            window.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(nanoseconds: 300_000_000)
            picture("board-dark")
            await drag(.done, .later)
            check("and back to Later", column(first) == .later, "\(String(describing: column(first)))")
            let before = store.boardRows(id).map { "\($0.title) \($0.column)" }.sorted()
            await drag(.later, .needsYou, "refused-dark")
            await drag(.next, .later)
            check("a list that does not take the card leaves it where it was",
                  store.boardRows(id).map { "\($0.title) \($0.column)" }.sorted() == before)
            await drag(.later, .working, "held-dark")
            await wait(5) { store.boardRows(id).contains { $0.task == nil && $0.column == .next } }
            check("a drop on Working gives it to Triage", store.boardRows(id).contains { $0.task == nil && $0.column == .next })
            check("and stays on the board", store.selection == .board(project: id))
            picture("handed-dark")
            check.finish()
        }
    }
}
