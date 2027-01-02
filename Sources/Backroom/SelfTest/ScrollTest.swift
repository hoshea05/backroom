import SwiftUI
import AppKit

extension SelfTest {
    /// A long conversation in a real window: what is laid out, and how long the main thread is
    /// busy per scroll step and streamed piece, with and without ChatWindow. Times are printed,
    /// not checked. BACKROOM_SELFTEST_OUT=<png> saves the window.
    static func runScrollTest(_ dir: String) async {
        var failed = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }

        // Which rows are shown.
        let page = ChatWindow.page, fit = page / ChatWindow.weight("x")
        var rows = (0..<fit * 5).map { ChatItem.assistant(id: "\($0)", text: "x") }
        let w = ChatWindow()
        func start(_ following: Bool) -> Int { w.start(rows, following: following, weight: \.weight) }
        check("opens on the newest page", start(true) == fit * 4)
        w.showEarlier(rows, before: fit * 4, weight: \.weight)
        check("one page earlier", start(false) == fit * 3)
        rows += (0..<fit).map { .assistant(id: "n\($0)", text: "x") }
        check("stays put while reading above", start(false) == fit * 3)
        check("drops old rows at the bottom", start(true) == fit * 5)
        rows.append(.assistant(id: "long", text: String(repeating: "x", count: page * 2000)))
        check("a very long message is shown", start(true) == rows.count - 1)
        rows = [.assistant(id: "a", text: "x")]
        check("a short conversation is shown in full", start(true) == 0)

        var items: [ChatItem] = []
        let reply = """
        ## What changed
        The parser now keeps **every** line and `Rules.swift` reads the list once, so opening is faster.

        - first point with some `code` in it
        - second point, a little longer than the first one so that it wraps in a narrow window

        ```swift
        func load(_ path: String) -> [Rule] {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
            return text.split(separator: "\\n").map { Rule(String($0)) }
        }
        ```

        这一段是中文，用来测试长对话里的换行和排版，内容本身没有意义。
        """
        for i in 0..<200 {
            items.append(.user(text: "Question \(i): please look at the parser again"))
            for t in 0..<3 {
                items.append(.tool(id: "\(i)-\(t)", name: "Bash", summary: "swift build", result: "ok", isError: false))
            }
            items.append(.assistant(id: "\(i)", text: reply))
        }
        let after = await scrollRun("newest page", items, dir, out: ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"]) {
            check($0, $1)
        }
        ChatWindow.page = 1_000_000
        let before = await scrollRun("everything", items, dir, out: nil)
        ChatWindow.page = page
        check("the chat fills the window", after > 700)
        check("only a part is laid out", after < before / 3)
        print(failed == 0 ? "SCROLL OK" : "SCROLL FAILED \(failed)")
        exit(failed == 0 ? 0 : 1)
    }

    /// Prints the timings and returns the height of what was laid out.
    private static func scrollRun(_ name: String, _ items: [ChatItem], _ dir: String, out: String?,
                                  check: ((String, Bool) -> Void)? = nil) async -> CGFloat {
        func ms(_ work: () -> Void) -> Double {
            let t = CACurrentMediaTime()
            work()
            return (CACurrentMediaTime() - t) * 1000
        }
        func line(_ what: String, _ times: [Double]) {
            guard !times.isEmpty else { return }
            let sorted = times.sorted()
            print(String(format: "TIME %@ | %@: median %.1f ms, 95%% %.1f ms, worst %.1f ms (%d)", name, what,
                         sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted.last ?? 0, sorted.count))
        }
        let project = Project(name: "x", path: dir)
        let session = ClaudeSession(project: project)
        session.items = items
        let follow = ScrollFollow()
        let view = ChatTranscript(session: session, project: project, providerName: "Test", follow: follow)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func update() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.main.run(mode: .default, before: Date())
        }
        line("open", [ms {
            window.contentView = NSHostingView(rootView: view)
            window.orderFrontRegardless()
            update()
        }])
        try? await Task.sleep(nanoseconds: 500_000_000)
        update()

        func scrollView(in v: NSView?) -> NSScrollView? {
            guard let v else { return nil }
            if let s = v as? NSScrollView { return s }
            for sub in v.subviews { if let s = scrollView(in: sub) { return s } }
            return nil
        }
        guard let scroll = scrollView(in: window.contentView), let doc = scroll.documentView else {
            print("no scroll view")
            return 0
        }
        let height = doc.frame.height
        print("SIZE \(name): \(Int(height)) pt")
        if let out, let content = window.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }

        var steps: [Double] = [], clicks: [Double] = [], pieces: [Double] = []
        let clip = scroll.contentView
        let up: CGFloat = doc.isFlipped ? -40 : 40
        var end = CACurrentMediaTime() + 12
        // Up for a while, then down again, within what is laid out.
        let count = Int(ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_STEPS"] ?? "") ?? 60
        for i in 0..<count where CACurrentMediaTime() < end {
            let up = (i / 30) % 2 == 0 ? up : -up
            steps.append(ms {
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + up))
                scroll.reflectScrolledClipView(clip)
                update()
            })
            clicks.append(ms { _ = window.contentView?.hitTest(NSPoint(x: 450, y: 350)) })
            await Task.yield()
        }
        line("scroll step", steps)
        line("find what is under the pointer", clicks)
        end = CACurrentMediaTime() + 8
        // A reply that grows, as it does while Claude writes.
        let written = Array(repeating: "Some **bold** words, `code` and more text to fill the lines of a reply.\n\n- a point\n\n```swift\nlet x = 1 // one\n```\n\n", count: 12).joined()
        for i in 0..<100 where CACurrentMediaTime() < end {
            pieces.append(ms {
                session.items[session.items.count - 1] = .assistant(id: "199", text: String(written.prefix((i + 1) * 15)))
                update()
            })
            await Task.yield()
        }
        line("streamed piece", pieces)
        // How a longer page and a longer reply count.
        if ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_STEPS"] != nil, out != nil {
            for size in [5_000, 20_000, 60_000] {
                let long = String(String(repeating: written, count: 80).prefix(size))
                var times: [Double] = []
                for i in 0...20 {
                    times.append(ms {
                        session.items[session.items.count - 1] = .assistant(id: "199", text: long + String(written.prefix(i * 15)))
                        update()
                    })
                    await Task.yield()
                }
                line("first piece at \(size) characters", [times.removeFirst()])
                line("streamed piece at \(size) characters", times)
            }
        }
        // Resting near the top adds earlier messages without moving what is on screen.
        if let check {
            func write(_ from: Int) async {
                for i in from..<from + 10 {
                    session.items[session.items.count - 1] = .assistant(id: "199", text: String(written.prefix(i * 40)))
                    update()
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
            }
            await write(10)
            check("follows a reply while it is written", follow.distanceFromBottom < 1)
            // Even a small move up ends it, also right after a piece came in.
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + up / 2))
            let stay = clip.bounds.minY
            follow.pin()
            await write(20)
            check("stays where the reader scrolled up to", doc.isFlipped ? abs(clip.bounds.minY - stay) < 1 : follow.distanceFromBottom > 25)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: doc.isFlipped ? doc.frame.maxY - clip.bounds.height : doc.frame.minY))
            await write(30)
            check("follows again at the bottom", follow.distanceFromBottom < 1)
            // The panel beside it takes more room or less, and the text breaks its lines anew.
            for width in [560.0, 900, 480, 700, 900] {
                window.setContentSize(NSSize(width: width, height: 700))
                for _ in 0..<6 { update(); try? await Task.sleep(nanoseconds: 30_000_000) }
                check("stays at the end when it is \(Int(width)) wide", follow.following && follow.distanceFromBottom < 1)
            }
            // The same before the first word, while Claude thinks.
            session.items += [.user(text: "One more question"), .thinking(id: "t", text: "", seconds: 0)]
            session.busy = true
            update()
            check("one spinner while it thinks", DisplayBlock.group(session.items).last?.showsProgress == true)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + up / 40))
            let spot = clip.bounds.minY
            for i in 0..<10 {
                session.items[session.items.count - 1] = .thinking(id: "t", text: String(repeating: "hm ", count: i * 20), seconds: 0)
                update()
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            check("can scroll up while it thinks", !follow.following && (!doc.isFlipped || abs(clip.bounds.minY - spot) < 1))
            session.busy = false
            session.items.removeLast(2)
            follow.jump()
            try? await Task.sleep(nanoseconds: 400_000_000)
            update()
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: doc.isFlipped ? 60 : doc.frame.height - clip.bounds.height - 60))
            scroll.reflectScrolledClipView(clip)
            update()
            let place = follow.distanceFromBottom, was = doc.frame.height
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            update()
            print("EARLIER \(Int(was)) -> \(Int(doc.frame.height)) pt, place \(Int(place)) -> \(Int(follow.distanceFromBottom))")
            check("adds earlier messages in place", doc.frame.height > was + 500 && abs(follow.distanceFromBottom - place) < 2)
        }
        window.orderOut(nil)
        window.contentView = nil
        return height
    }
}
