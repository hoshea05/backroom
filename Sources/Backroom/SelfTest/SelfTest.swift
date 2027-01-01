import SwiftUI
import AppKit

/// Checks without a person at the window. `BACKROOM_SELFTEST_DIR=<empty folder>` turns them on,
/// `BACKROOM_SELFTEST_<NAME>=1` picks one; each prints what it found and ends with 0 or 1.
/// They use a fake Claude Code, so they need neither a key nor the network. HOME and
/// CFFIXED_USER_HOME should point to a test folder: the app keeps its lists there.
@MainActor
enum SelfTest {
    static var timer: Timer?

    private static let tests: [String: (String) -> Void] = [
        "BILL": runBillTest, "BOARD_DRAG": runBoardDragTest, "COST": runCostTest, "DISPATCH": runDispatchTest, "DRAG": runDragTest, "TRIAGE": runTriageTest, "INCOGNITO": runIncognitoTest,
        "KEYS": { _ in runKeysTest() },
        "MANUAL": { _ in runManualTest() }, "MARKDOWN": { _ in runMarkdownTest() }, "MERGE": runMergeTest, "MODEL": runModelTest,
        "PERF": runPerfTest, "PLAN": runPlanTest, "PROJECTS": runProjectsTest, "QUEUE": runQueueTest,
        "SAFETY": runSafetyTest, "SCROLL": { dir in Task { await runScrollTest(dir) } }, "SESSION": runSessionTest,
        "SIDE_CHAT": runSideChatTest,
        "STREAM": runStreamTest, "TASKS": runTasksTest, "TEAM": runTeamTest, "TEXT": runTextTest,
        "WEEK": runWeekTest,
    ]

    static func option(_ name: String) -> String? { ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_" + name] }

    static func run(dir: String) {
        // Line by line, also into a file: a test that hangs still shows how far it came.
        setvbuf(stdout, nil, _IOLBF, 0)
        if let test = tests.first(where: { option($0.key) != nil }) { test.value(dir); return }
        if let file = option("CHAT"), let out = option("OUT") {
            Task { await drawChat(file, out) }
            return
        }
        // The two helpers that ask the real provider.
        if let file = option("HANDOFF") {
            Task { print("HANDOFF:\n" + (await HandOff.make(for: file, provider: AppStore().activeProvider) ?? "nil")); exit(0) }
            return
        }
        if let file = option("TITLE") {
            Task { print("TITLE:", await TitleMaker.make(for: file, provider: AppStore().activeProvider) ?? "nil"); exit(0) }
            return
        }
        print("BACKROOM_SELFTEST_<NAME> is one of", tests.keys.sorted().joined(separator: " "))
        exit(1)
    }

    /// Counts what went wrong and ends the program with it.
    final class Checks {
        private let name: String
        private var failed: [String] = []
        init(_ name: String) { self.name = name }
        func callAsFunction(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", what, ok ? "" : detail())
            if !ok { failed.append(what) }
        }
        func finish() -> Never {
            print("\(name):", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }

    static let fakeProvider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                       mainModel: "fake", proModel: "", fastModel: "")

    /// Makes `body` (a shell script) the Claude Code of this run.
    static func fakeClaude(_ dir: String, _ name: String, _ body: String) {
        let script = dir + "/fake-claude-\(name).sh"
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
    }

    /// Lets the app work until `done`, at most `seconds`.
    @discardableResult
    static func wait(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
        return done()
    }

    // MARK: Pictures

    /// Draws a saved conversation, to compare the look of messages between versions.
    private static func drawChat(_ file: String, _ out: String) async {
        let s = ClaudeSession(project: Project(name: "x", path: NSTemporaryDirectory()),
                              resume: SessionInfo(id: "x", title: "x", date: Date(), file: file))
        await wait(20) { !s.loading }
        let view = VStack(alignment: .leading, spacing: 10) {
            ForEach(DisplayBlock.group(s.items)) { b in
                switch b {
                case .single(let item): ItemView(item: item)
                case .tools(_, let items): ToolGroupView(items: items, live: false, open: option("OPEN") != nil)
                }
            }
        }.padding(16).frame(width: 640).background(Color(nsColor: .windowBackgroundColor))
        snapshot(view, out, dark: option("DARK") != nil)
        exit(0)
    }

    /// Draws a view into a PNG, native text views too (ImageRenderer leaves those out).
    static func snapshot(_ view: some View, _ out: String, dark: Bool) {
        let content = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.orderFrontRegardless()
        for _ in 0..<5 {
            content.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return print("NOT RENDERED") }
        content.cacheDisplay(in: content.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        window.orderOut(nil)
        print("RENDERED", out, Int(content.bounds.width), "x", Int(content.bounds.height))
    }
}
