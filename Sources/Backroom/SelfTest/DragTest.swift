import SwiftUI
import AppKit

extension SelfTest {
    /// Drags project tabs in the whole window with real mouse events, and looks at the layout while
    /// one is held. `BACKROOM_SELFTEST_OUT=<folder>` keeps pictures.
    static func runDragTest(_ dir: String) {
        let check = Checks("DRAG")
        let list = ["Alpha", "Bravo", "Gamma"].map { name -> Project in
            try? FileManager.default.createDirectory(atPath: dir + "/" + name, withIntermediateDirectories: true)
            return Project(name: name, path: dir + "/" + name)
        }
        let store = AppStore()
        store.projects = list
        store.providers = [fakeProvider]
        store.activeProvider = fakeProvider
        store.selection = .home(project: list[0].id)

        Task { @MainActor in
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            let size = CGSize(width: 1400, height: 800)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            @MainActor func show(_ view: some View) async {
                window.contentView = NSHostingView(rootView: view.environmentObject(store).ui(13))
                window.setContentSize(size)
                window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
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
            @MainActor func drag(_ from: CGPoint, _ to: CGPoint, held: @MainActor () async -> Void = {}) async {
                await mouse(.leftMouseDown, from)
                for i in 1...20 {
                    let t = CGFloat(i) / 20
                    await mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
                await held()
                await mouse(.leftMouseUp, to)
            }
            @MainActor func picture(_ name: String) {
                guard let out = option("OUT"), let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + "/\(name).png"))
            }
            /// How far below the top of the window the page under the tabs starts.
            @MainActor func pageTop() -> CGFloat {
                // The first tall scroll view: the chat's, or the list beside it.
                @MainActor func split(_ v: NSView) -> NSView? {
                    if v is NSScrollView, v.bounds.width > 300, v.bounds.height > 200 { return v }
                    for sub in v.subviews { if let found = split(sub) { return found } }
                    return nil
                }
                guard let root = window.contentView, let s = split(root) else { return -1 }
                let f = s.convert(s.bounds, to: nil)
                return root.bounds.height - f.maxY
            }
            @MainActor func order() -> String { store.projects.map { String($0.name.prefix(1)) }.joined() }

            // A tab. The first project's tab is right of General's.
            await show(ContentView())
            let tabs = TitleBarStyle.height + 18
            let before = pageTop()
            picture("tabs-before")
            var held: CGFloat = 0
            await drag(CGPoint(x: 175, y: tabs), CGPoint(x: 460, y: tabs + 8)) { held = pageTop(); picture("tabs-held") }
            await wait(3) { order() == "BGA" }
            check("a tab is dragged to the end", order() == "BGA", order())
            check("the tab bar keeps its height while a tab is held", before > 50 && before < 100 && abs(held - before) < 1, "\(before) → \(held)")
            try? await Task.sleep(nanoseconds: 400_000_000)
            check("and after it", abs(pageTop() - before) < 1, "\(before) → \(pageTop())")
            await drag(CGPoint(x: 175, y: tabs), CGPoint(x: 460, y: tabs))
            await wait(3) { order() == "GAB" }
            check("and the next one too", order() == "GAB", order())
            await mouse(.leftMouseDown, CGPoint(x: 175, y: tabs))
            await mouse(.leftMouseUp, CGPoint(x: 175, y: tabs))
            await wait(3) { store.page == list[2].id }
            check("a click still opens the project", store.page == list[2].id)
            check.finish()
        }
    }
}
