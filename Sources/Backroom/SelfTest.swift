import SwiftUI
import Foundation
import AppKit

/// Headless check of the session pipeline (used during development):
/// BACKROOM_SELFTEST_DIR=<empty dir> BACKROOM_SELFTEST_PROMPT="..." Backroom
/// Auto-allows the first permission request, denies the rest, prints items, exits.
/// Mutable boxes for the headless remote tests.
@MainActor private final class TestBox {
    var states: [[String: Any]] = []
    var sessions: [[String: Any]] = []
    var calls: [String] = []
    var host: RemoteHost?
}

@MainActor
enum SelfTest {
    static var timer: Timer?

    static func run(dir: String) {
        let env = ProcessInfo.processInfo.environment
        if env["BACKROOM_SELFTEST_PROTOCOL"] != nil {
            runProtocolTest()
            return
        }
        if env["BACKROOM_SELFTEST_STREAM"] != nil {
            runStreamTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_PLAN"] != nil {
            runPlanTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_MERGE"] != nil {
            runMergeTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_QUEUE"] != nil {
            runQueueTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_TEAM"] != nil {
            runTeamTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_DISPATCH"] != nil {
            runDispatchTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_TASKS"] != nil {
            runTasksTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_MANUAL"] != nil {
            runManualTest()
            return
        }
        if env["BACKROOM_SELFTEST_MARKDOWN"] != nil { runMarkdownTest(env["BACKROOM_SELFTEST_OUT"]) }
        if env["BACKROOM_SELFTEST_SCROLL"] != nil {
            Task { @MainActor in await runScrollTest(dir) }
            return
        }
        if env["BACKROOM_SELFTEST_SAFETY"] != nil {
            runSafetyTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_INCOGNITO"] != nil {
            runIncognitoTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_COST"] != nil {
            runCostTest(dir)
            return
        }
        if env["BACKROOM_SELFTEST_APPLY_STATE"] != nil {
            runApplyStateTest()
            return
        }
        if env["BACKROOM_SELFTEST_HOST_STORE"] != nil {
            runHostStoreTest(env)
            return
        }
        if env["BACKROOM_SELFTEST_REMOTE_HOST"] != nil {
            runRemoteHostTest(env)
            return
        }
        if env["BACKROOM_SELFTEST_REMOTE_CLIENT"] != nil {
            runRemoteClientTest(env)
            return
        }
        if let out = env["BACKROOM_SELFTEST_RENDERCHAT"], let file = env["BACKROOM_SELFTEST_FILE"] {
            let info = SessionInfo(id: "x", title: "x", date: Date(), file: file)
            let s = ClaudeSession(project: Project(name: "x", path: dir), resume: info)
            let blocks = DisplayBlock.group(s.items)
            let view = VStack(alignment: .leading, spacing: 10) {
                ForEach(blocks) { b in
                    switch b {
                    case .single(let item): ItemView(item: item)
                    case .tools(_, let items): ToolGroupView(items: items, live: false, open: env["BACKROOM_SELFTEST_OPEN"] != nil)
                    }
                }
            }.padding(16).frame(width: 640).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.textZoom, Double(env["BACKROOM_SELFTEST_ZOOM"] ?? "1") ?? 1)
            snapshot(view, out, dark: env["BACKROOM_SELFTEST_DARK"] != nil)
            exit(0)
        }
        if let out = env["BACKROOM_SELFTEST_RENDER"] {
            let store = AppStore()
            let md = env["BACKROOM_SELFTEST_MD"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? FAQView.faq(store.activeProvider); let view = MarkdownView(text: md).padding(24).frame(width: 640)
                .background(Color(nsColor: .windowBackgroundColor))
            snapshot(view, out, dark: env["BACKROOM_SELFTEST_DARK"] != nil)
            exit(0)
        }
        if let file = env["BACKROOM_SELFTEST_HANDOFF"] {
            Task {
                let t = await HandOff.make(for: file, provider: AppStore().activeProvider)
                print("HANDOFF:\n" + (t ?? "nil")); exit(0)
            }
            return
        }
        if let file = env["BACKROOM_SELFTEST_TITLE"] {
            Task {
                let t = await TitleMaker.make(for: file, provider: AppStore().activeProvider)
                print("TITLE:", t ?? "nil"); exit(0)
            }
            return
        }
        if env["BACKROOM_SELFTEST_CLAUDE"] != nil {
            let start = Date()
            let result = ClaudeImport.assign(projects: ProjectStore.load())
            for p in ProjectStore.load() {
                let list = result[p.id] ?? []
                print("PROJECT:", p.name, list.count)
                for s in list.prefix(4) { print("   ", s.title.prefix(50)) }
            }
            print(String(format: "TIME: %.1fs", Date().timeIntervalSince(start)))
            exit(0)
        }
        if env["BACKROOM_SELFTEST_LIST"] != nil {
            let list = SessionIndex.list(projectPath: dir)
            for s in list { print("SESSION:", s.id.prefix(8), s.date, s.title) }
            if let first = list.first {
                let replayed = ClaudeSession(project: Project(name: "x", path: dir), resume: first)
                print("REPLAY items:", replayed.items.count)
                for item in replayed.items.prefix(6) { print("  ", item.id.prefix(10), String(describing: item).prefix(110)) }
            }
            exit(0)
        }
        if env["BACKROOM_SELFTEST_ETA"] != nil {
            let cases: [(String, Double, Double, Double, (perDay: Double, days: Int)?)] = [
                ("today pace", 12.5, 0.4, 180, (2.0, 1)),
                ("4-day avg", 12.5, 0.4, 180, (1.5, 4)),
                ("session only", 12.5, 0.4, 180, nil),
                ("no data", 12.5, 0, 0, nil),
                ("small balance", 0.3, 0.4, 180, (2.0, 1)),
            ]
            for (name, bal, cost, active, pace) in cases {
                let r = UsageLog.eta(balance: bal, sessionCost: cost, activeSeconds: active, pace: pace)
                print("ETA \(name):", r?.text ?? "nil", "|", r?.detail ?? "")
            }
            exit(0)
        }
        if env["BACKROOM_SELFTEST_LISTCONT"] != nil {
            let samples = [
                "1. first", "  12) item", "9. last item", "- one", "* star", "  - nested",
                "- [ ] task", "- [x] done", "1. ", "- ", "hello", "1. line\n2. second",
            ]
            for s in samples {
                let sel = NSRange(location: (s as NSString).length, length: 0)
                if let c = ListContinuation.nextLine(in: s, selection: sel) {
                    print("LIST [\(s)] -> replace(\(c.replace.location),\(c.replace.length)) [\(c.insert.replacingOccurrences(of: "\n", with: "\\n"))]")
                } else {
                    print("LIST [\(s)] -> nil")
                }
            }
            let sample: [String: Any] = ["questions": [
                ["question": "Pick one?", "header": "Choice", "multiSelect": false,
                 "options": [["label": "A", "description": "first"], ["label": "B", "description": "second"]]],
                ["question": "Many?", "header": "Multi", "multiSelect": true,
                 "options": [["label": "X"], ["label": "Y"]]],
            ]]
            let qs = AskUserQuestion.parse(sample)
            print("ASK count=\(qs.count)", qs.map { "\($0.header):\($0.options.count):\($0.multiSelect)" }.joined(separator: " | "))
            print("ASK updatedInput keys:", AskUserQuestion.updatedInput(sample, answers: [qs[0].text: "A"]).keys.sorted())
            exit(0)
        }
        let prompt = env["BACKROOM_SELFTEST_PROMPT"] ?? "Create hello.txt containing hi, then run `cat hello.txt`."
        let effort = Effort(rawValue: env["BACKROOM_SELFTEST_LEVEL"] ?? "") ?? .steps
        let session = ClaudeSession(project: Project(name: "selftest", path: dir))
        var answered = 0
        var started = Date()
        var imgs: [Attachment] = []
        if let path = env["BACKROOM_SELFTEST_IMAGE"], let img = NSImage(contentsOfFile: path),
           let att = ComposerField.Coordinator.attachment(img, name: "test") { imgs.append(att) }
        if let m = env["BACKROOM_SELFTEST_MODE"], let pm = PermissionMode(rawValue: m) { session.mode = pm }
        session.onModeChange = { print("MODE CHANGED:", $0.label) }
        session.send(prompt, images: imgs, effort: effort, provider: ProviderStore.load().first ?? .deepSeek)
        started = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                if let req = session.pending.first {
                    print("PERMISSION:", req.toolName, "|", req.detail.prefix(120).replacingOccurrences(of: "\n", with: " "))
                    session.answer(req, allow: answered < (Int(env["BACKROOM_SELFTEST_ALLOW"] ?? "2") ?? 2))
                    answered += 1
                }
                let timedOut = Date().timeIntervalSince(started) > 900
                if (!session.busy && Date().timeIntervalSince(started) > 3) || timedOut {
                    for item in session.items {
                        switch item {
                        case .user(_, let t, let im, let f): print("USER:", t, im.count, f)
                        case .assistant(_, let t): print("ASSISTANT:", t.prefix(300))
                        case .tool(_, let n, let s, let r, let e):
                            print("TOOL:", n, s, "->", e ? "ERROR" : "ok", (r ?? "nil").prefix(80))
                        case .note(_, let t): print("NOTE:", t)
                        case .thinking(_, let t, let sec): print("THINKING:", Int(sec), "s", t.prefix(60))
                        }
                    }
                    print(String(format: "COST: ¥%.4f  session=%@  timedOut=%@", session.costCNY,
                                 session.sessionID ?? "nil", timedOut ? "yes" : "no"))
                    session.stop()
                    exit(0)
                }
            }
        }
    }

    // MARK: Cost check

    /// Every turn is charged once: in a new conversation, after an app restart, after a settings
    /// change, and when the process before was stopped or killed during a turn.
    private static func runCostTest(_ dir: String) {
        var failed = false
        func check(_ name: String, _ got: Double, _ want: Double) {
            let ok = abs(got - want) < 0.001
            if !ok { failed = true }
            print("COST \(name):", ok ? "ok" : "FAIL got \(got), want \(want)")
        }
        func usage(_ n: Double) -> UsageMeter.Usage {
            ["m": ["inputTokens": n, "cacheReadInputTokens": n * 10, "outputTokens": n]]
        }
        func result(_ total: Double, _ new: Double?) -> [String: Any] {
            var r: [String: Any] = ["modelUsage": usage(total)]
            if let new { r["model_usage_since_last_result"] = usage(new) }
            return r
        }
        func input(_ u: UsageMeter.Usage) -> Double { (u["m"]?["inputTokens"] as? Double) ?? 0 }

        // With and without Claude Code's own "since the last result".
        for says in [true, false] {
            let how = says ? "" : " (older Claude Code)"
            func new(_ n: Double) -> Double? { says ? n : nil }
            var m = UsageMeter()
            m.processStarted()
            check("resume after an app restart" + how, input(m.charge(result(300, new(100))) { usage(200) }), 100)
            check("next turn" + how, input(m.charge(result(350, new(50))) { usage(200) }), 50)
            m.processStarted()
            check("restart with the total kept" + how, input(m.charge(result(450, new(100))) { usage(350) }), 100)
            m.processStarted()
            check("a stopped turn is charged with the next" + how, input(m.charge(result(550, new(70))) { usage(480) }), 100)
            m.processStarted()
            check("restart with the total lost" + how, input(m.charge(result(900, new(900))) { [:] }), 900)
            check("failed without numbers" + how, input(m.charge(["modelUsage": [String: Any]()]) { [:] }), 0)
            check("after a failure" + how, input(m.charge(result(910, new(10))) { [:] }), 10)
        }

        let file = dir + "/transcript.jsonl"
        let lines = [#"{"type":"cost-state","modelUsage":{"m":{"inputTokens":1}}}"#,
                     #"{"type":"cost-state","modelUsage":{"m":{"inputTokens":7}}}"#,
                     #"{"type":"user","message":{"content":"{\"type\":\"cost-state\""}}"#]
        try? (lines.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
        check("saved total of a transcript", input(UsageMeter.savedTotal(file)), 7)
        check("no transcript", input(UsageMeter.savedTotal(nil)), 0)

        // The whole way, with a fake Claude Code that keeps its total between processes.
        let script = dir + "/fake-claude-cost.sh"
        let body = #"""
        #!/bin/sh
        [ "$1" = "--help" ] && exit 0
        n=$(cat "$0.total" 2>/dev/null || echo 0)
        echo '{"type":"system","subtype":"init","session_id":"COST-TEST","slash_commands":[]}'
        while read line; do
          n=$((n+1000000)); echo $n > "$0.total"
          echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"fake":{"inputTokens":'$n',"cacheReadInputTokens":0,"outputTokens":0}},"model_usage_since_last_result":{"fake":{"inputTokens":1000000,"cacheReadInputTokens":0,"outputTokens":0}}}'
        done
        """#
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        Task { @MainActor in
            @MainActor func turn(_ s: ClaudeSession, _ effort: Effort) async {
                s.send("hi", effort: effort, provider: provider)
                for _ in 0..<200 where s.busy { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
            let one = ClaudeSession(project: Project(name: "cost", path: dir))
            await turn(one, Effort.allCases[0])
            await turn(one, Effort.allCases[0])
            check("two turns", one.tokensIn, 2_000_000)
            await turn(one, Effort.allCases[1])
            check("after a settings change", one.tokensIn, 3_000_000)
            await one.stopAndWait()
            let info = SessionInfo(id: "COST-TEST", title: "", date: Date(), file: dir + "/none.jsonl")
            let again = ClaudeSession(project: Project(name: "cost", path: dir), resume: info)
            await turn(again, Effort.allCases[0])
            check("the same conversation after an app restart", again.tokensIn, 1_000_000)
            again.stop()
            print("COST RESULT:", failed ? "FAIL" : "ok")
            exit(failed ? 1 : 0)
        }
    }

    // MARK: Incognito

    /// An incognito session with a fake Claude Code that writes down how it was started: it must run
    /// without saving, leave nothing behind when it ends, stay on this Mac, and still be charged.
    private static func runIncognitoTest(_ dir: String) {
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        let fm = FileManager.default
        // Two turns; "wait" goes on until it is interrupted, "quit" ends the process.
        let script = dir + "/fake-claude-incognito.sh"
        let body = #"""
        #!/bin/sh
        if [ "$1" = "--help" ]; then cat "$0.help"; exit 0; fi
        echo "$CLAUDE_CODE_DISABLE_AUTO_MEMORY|$CLAUDE_CODE_TMPDIR|$*" | tr '\n' ' ' >> "$0.starts"; echo >> "$0.starts"
        [ -n "$CLAUDE_CODE_TMPDIR" ] && echo secret > "$CLAUDE_CODE_TMPDIR/output"
        n=0
        turn() {
          n=$((n+1000000))
          printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"fake":{"inputTokens":'$n',"cacheReadInputTokens":0,"outputTokens":0}},"model_usage_since_last_result":{"fake":{"inputTokens":1000000,"cacheReadInputTokens":0,"outputTokens":0}}}'
        }
        while read -r line; do
          case "$line" in
            *'"user"'*) printf '%s\n' '{"type":"system","subtype":"init","session_id":"INCOGNITO-TEST"}'
              case "$line" in *wait*) ;; *quit*) exit 0 ;; *) turn ;; esac ;;
            *'"interrupt"'*) turn ;;
          esac
        done
        """#
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        func starts() -> [String] {
            ((try? String(contentsOfFile: script + ".starts", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func help(_ text: String) {
            try? text.write(toFile: script + ".help", atomically: true, encoding: .utf8)
            ClaudeFlags.probe(script, path: ClaudeSession.loginPath)
        }
        func notes(_ s: ClaudeSession) -> String {
            s.items.compactMap { if case .note(_, let t) = $0 { return t }; return nil }.joined(separator: "\n")
        }
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        var other = provider
        other.name = "Other"

        Task { @MainActor in
            @MainActor func wait(_ done: () -> Bool) async {
                for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
            let store = AppStore()
            @MainActor func open() -> (UUID, ClaudeSession)? {
                store.newIncognito()
                guard case .incognito(let token)? = store.localSelection, let s = store.session(for: .incognito(token: token)) else { return nil }
                s.judgeDepth = nil   // it would call the provider
                return (token, s)
            }
            store.selectLocal(.newTask(project: store.localProjects.first?.id ?? AppStore.general.id, token: UUID()))
            guard let (token, s) = open(), let files = s.incognito else { print("INCOGNITO: FAIL no session"); exit(1) }
            let sel = Selection.incognito(token: token)
            check("runs in General", store.page == AppStore.general.id && s.project.path == Paths.home)
            store.newIncognito()
            check("an empty one is used again", store.incognito == [token])

            help("--effort <level>")
            check("an old Claude Code is refused", !s.send("hi", effort: s.effort, provider: provider) && starts().isEmpty)
            check("and it says why", notes(s).contains("newer Claude Code"), notes(s))
            help("--effort <level>\n--no-session-persistence\n")

            s.send("hi", effort: s.effort, provider: provider)
            await wait { !s.busy }
            let first = starts().first ?? ""
            check("starts without saving", first.contains("--no-session-persistence") && !first.contains("--resume"), first)
            check("without memory", first.hasPrefix("1|" + files.folder + "|"), first)
            check("its temporary files are in its own folder", fm.fileExists(atPath: files.folder + "/output"))

            let steps = s.effort
            s.setEffort(steps == .natural ? .steps : .natural)
            check("Stops stays as it was", s.effort == steps)
            s.send("again", effort: s.effort, provider: other)
            await wait { !s.busy }
            check("a provider change keeps the process", starts().count == 1 && notes(s).contains("stays on Fake"), notes(s))
            check("two turns are charged", s.tokensIn == 2_000_000 && s.costCNY >= 0, "\(s.tokensIn)")

            if let out = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"] {
                // Side by side: a split view does not draw its sidebar off screen.
                let window = HStack(spacing: 0) {
                    SidebarView(alert: .constant(nil), renaming: .constant(nil), renameText: .constant("")).frame(width: 260)
                    ChatView(session: s, project: AppStore.general)
                }
                .environmentObject(store).ui(13).frame(width: 1100, height: 640)
                snapshot(window, out + "/light.png", dark: false)
                snapshot(window, out + "/dark.png", dark: true)
            }
            check("nothing is remembered", SessionIndex.efforts()["INCOGNITO-TEST"] == nil && SessionIndex.names()["INCOGNITO-TEST"] == nil
                  && SessionIndex.thinking("INCOGNITO-TEST") == nil && !store.recentChats.contains("INCOGNITO-TEST"))
            check("not in the list", !store.conversations(in: AppStore.general.id).contains { $0.id == "INCOGNITO-TEST" })
            check("other machines do not see it", store.hostActiveSessionPayload()["state"] is NSNull
                  && SelectionJSON.encode(sel) is NSNull && SelectionJSON.key(sel) is NSNull)
            check("other machines cannot send to it", store.localActiveSessionForDispatch() == nil)

            s.send("quit", effort: s.effort, provider: provider)
            await wait { !s.running }
            s.send("back", effort: s.effort, provider: provider)
            await wait { !s.busy }
            check("a new process does not resume", starts().count == 2 && starts().last?.contains("--resume") == false)
            check("and that is said", notes(s).contains("does not know what was said above"), notes(s))
            check("its turn is charged", s.tokensIn == 3_000_000, "\(s.tokensIn)")

            // A long output that a killed Claude Code left, and one of a saved conversation.
            let project = Paths.configDir + "/projects/backroom-selftest-" + UUID().uuidString
            let long = project + "/" + UUID().uuidString, saved = project + "/" + UUID().uuidString
            for d in [long, saved] {
                try? fm.createDirectory(atPath: d + "/tool-results", withIntermediateDirectories: true)
                files.noteOutput("Output too large. Full output saved to: \(d)/tool-results/x.txt\n\nPreview")
            }
            fm.createFile(atPath: saved + ".jsonl", contents: Data())

            s.send("wait", effort: s.effort, provider: provider)
            await wait { s.sessionID != nil && s.busy }
            guard let (second, _) = open() else { print("INCOGNITO: FAIL no second session"); exit(1) }
            check("a second one", second != token && store.incognito.count == 2)
            store.selectLocal(sel)
            let ending = store.endIncognito(token)
            check("gone at once", store.incognito == [second] && store.sessions[sel] == nil && store.localSelection != sel
                  && store.localSelection?.projectID == AppStore.general.id)
            check("cannot be opened again", store.localSessionFor(sel) == nil)
            await ending.value
            check("the turn it was in is charged", s.tokensIn == 4_000_000, "\(s.tokensIn)")
            check("its process and messages are gone", !s.running && s.items.isEmpty)
            check("its files are gone", !fm.fileExists(atPath: files.folder) && !fm.fileExists(atPath: long))
            check("files of saved conversations stay", fm.fileExists(atPath: saved))
            try? fm.removeItem(atPath: project)
            await store.endIncognito(second).value
            check("none left", store.incognito.isEmpty)
            print("INCOGNITO:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }

    // MARK: Partial streaming check

    /// Runs a fake `claude` that speaks `--include-partial-messages`: the reply must appear in
    /// growing pieces and end with the exact final text (no duplicated blocks).
    private static func runStreamTest(_ dir: String) {
        let script = dir + "/fake-claude-stream.sh"
        let body = #"""
        #!/bin/sh
        [ "$1" = "--help" ] && exit 0
        read line
        echo '{"type":"system","subtype":"init","session_id":"11111111-2222-3333-4444-555555555555","slash_commands":[]}'
        sleep 0.1
        echo '{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_stream_1"}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Think "}}}'
        sleep 0.1
        echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hard."}}}'
        echo '{"type":"assistant","message":{"id":"msg_stream_1","content":[{"type":"thinking","thinking":"Think hard."}],"usage":{"input_tokens":100}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_stop","index":0}}'
        echo '{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hello"}}}'
        # The rest comes only once the first piece is on screen (or it never was: fail).
        n=0; while [ ! -e "$0.seen" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n+1)); done
        echo '{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":", "}}}'
        sleep 0.15
        echo '{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"world"}}}'
        echo '{"type":"assistant","message":{"id":"msg_stream_1","content":[{"type":"text","text":"Hello, world"}],"usage":{"input_tokens":100}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_stop","index":1}}'
        echo '{"type":"stream_event","event":{"type":"message_stop"}}'
        sleep 0.1
        echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"fake":{"inputTokens":10,"cacheReadInputTokens":0,"outputTokens":5,"contextWindow":1000000}}}'
        sleep 0.3
        """#
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        let session = ClaudeSession(project: Project(name: "stream", path: dir))
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        var seen: [String] = []
        let started = Date()
        session.send("hi", images: [], effort: .natural, provider: provider)
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                var assistant = ""
                var thinking = ""
                for item in session.items {
                    switch item {
                    case .assistant(_, let t): assistant = t
                    case .thinking(_, let t, _): thinking = t
                    default: break
                    }
                }
                if !assistant.isEmpty, seen.last != assistant {
                    seen.append(assistant)
                    FileManager.default.createFile(atPath: script + ".seen", contents: nil)
                }
                if (!session.busy && Date().timeIntervalSince(started) > 0.3) || Date().timeIntervalSince(started) > 8 {
                    let finalAssistant = session.items.compactMap { if case .assistant(_, let t) = $0 { return t } else { return nil } }.joined()
                    let finalThinking = session.items.compactMap { if case .thinking(_, let t, _) = $0 { return t } else { return nil } }.joined()
                    let progressive = seen.count >= 2 && seen.first != "Hello, world" && seen.last == "Hello, world"
                    let ok = progressive && finalAssistant == "Hello, world" && finalThinking == "Think hard."
                    print("STREAM seen:", seen)
                    print("STREAM final thinking:", finalThinking, "| assistant:", finalAssistant)
                    print("STREAM:", ok ? "PASS" : "FAIL")
                    session.stop()
                    exit(ok ? 0 : 1)
                }
            }
        }
    }

    // MARK: Safety checks

    /// The manual's pages all load, and no link or picture in them leads nowhere.
    private static func runManualTest() {
        guard let manual = Manual.load() else { print("FAIL the manual does not load"); exit(1) }
        var ok = manual.pages.count > 1
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: manual.folder.path)) ?? []).filter { $0.hasSuffix(".md") }
        for f in files where manual.page(f) == nil { print("FAIL not in the table of contents:", f); ok = false }
        for p in manual.pages {
            let broken = manual.brokenLinks(in: p)
            print(broken.isEmpty ? "ok  " : "FAIL", p.file, p.title, broken.joined(separator: ", "))
            if !broken.isEmpty { ok = false }
        }
        exit(ok ? 0 : 1)
    }

    /// Auto mode's project check, Bypass being turned off, the host's name check, and approval
    /// cards that go away when Claude Code withdraws them or exits.
    private static func runSafetyTest(_ dir: String) {
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "ok  " : "FAIL", name)
            if !ok { failed.append(name) }
        }
        let fm = FileManager.default
        let root = dir + "/proj"
        try? fm.createDirectory(atPath: root + "/sub", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: dir + "/outside", withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: root + "/link", withDestinationPath: dir + "/outside")
        check("file in the project", AutoJudge.insideProject(root + "/sub/a.txt", project: root))
        check("new folder in the project", AutoJudge.insideProject(root + "/new/deep/a.txt", project: root))
        check(".. inside the project", AutoJudge.insideProject(root + "/sub/../a.txt", project: root))
        check(".. out of the project", !AutoJudge.insideProject(root + "/../outside/a.txt", project: root))
        check("link out of the project", !AutoJudge.insideProject(root + "/link/a.txt", project: root))
        check("folder with the same start", !AutoJudge.insideProject(root + "-other/a.txt", project: root))
        check("home is not a project", !AutoJudge.insideProject(Paths.home + "/a.txt", project: Paths.home))

        for h in ["100.64.0.1:47810", "127.0.0.1:1", "r7", "r7.tail.ts.net:47810"] {
            check("host \(h)", RemoteHost.hostAllowed(h))
        }
        for h in ["evil.example:47810", "100.64.0.1.evil.example", "ts.net.evil.example", ""] {
            check("no host \(h)", !RemoteHost.hostAllowed(h))
        }
        check("no host header", !RemoteHost.hostAllowed(nil))

        let store = AppStore()
        let wasAllowed = store.allowBypass, wasMode = store.mode
        store.allowBypass = true
        store.mode = .bypass
        let first = store.localSelection.flatMap { store.localSessionFor($0) }
        store.newTaskLocal(in: AppStore.general.id)
        let second = store.localSelection.flatMap { store.localSessionFor($0) }
        check("both conversations bypass", first?.mode == .bypass && second?.mode == .bypass && first !== second)
        store.allowBypass = false
        check("bypass off reaches both", first?.mode == .auto && second?.mode == .auto && store.mode == .auto)
        store.allowBypass = wasAllowed
        store.mode = wasMode

        let saved = dir + "/saved/file.json"
        check("saves in one step", SafeFile.write(Data("{}".utf8), to: saved) && fm.contents(atPath: saved) == Data("{}".utf8))

        let script = dir + "/fake-claude-ask.sh"
        let ask = #"'{"type":"control_request","request_id":"ID","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[]}}}'"#
        let body = """
        #!/bin/sh
        read line
        echo \(ask.replacingOccurrences(of: "ID", with: "r1"))
        sleep 1
        echo '{"type":"control_cancel_request","request_id":"r1"}'
        sleep 1
        echo \(ask.replacingOccurrences(of: "ID", with: "r2"))
        sleep 1
        exit 3
        """
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        let session = ClaudeSession(project: Project(name: "ask", path: root))
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        check("message accepted", session.send("/compact", effort: .steps, provider: provider))
        var seen = [""]
        let started = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = session.pending.map(\.id).joined(separator: ",")
                if seen.last != now { seen.append(now) }
                guard !session.running || Date().timeIntervalSince(started) > 15 else { return }
                timer?.invalidate()
                // Leave a moment for anything that would still arrive after the exit.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    MainActor.assumeIsolated {
                        print("cards:", seen)
                        check("approval cards come and go", seen == ["", "r1", "", "r2", ""])
                        check("nothing left after the exit", session.pending.isEmpty && !session.busy && !session.compacting)
                        let notes = session.items.contains { if case .note(_, let t) = $0 { return t.contains("exit 3") }; return false }
                        check("the exit is reported", notes)
                        print("SAFETY:", failed.isEmpty ? "PASS" : "FAIL")
                        exit(failed.isEmpty ? 0 : 1)
                    }
                }
            }
        }
    }

    // MARK: Tasks

    /// Tasks end to end in throwaway repositories, with a fake `claude` that writes into the folder
    /// it was started in: two tasks change one file at the same time, one is closed with unsaved
    /// work and reopened, and the project folder must stay exactly as it was.
    private static func runTasksTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func finish() -> Never {
            print("TASKS:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj"
        @discardableResult func git(_ args: String..., at: String? = nil) -> String {
            let r = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, in: at ?? main, path: path)
            if !r.ok { print("git", args.joined(separator: " "), "->", r.message) }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "(missing)" }
        func write(_ text: String, _ p: String) { try? text.write(toFile: p, atomically: true, encoding: .utf8) }

        // Commands that reach past a task's own worktree.
        for c in ["git stash", "git stash pop", "cd x && git -C /a/b stash", "git worktree add ../x", "git config user.name x",
                  "git branch -D other", "git branch --delete other", "git -c a.b=c branch -f main HEAD", "git gc"] {
            check("asks: \(c)", GitWorktree.sharedRepoRisk(c) != nil)
        }
        for c in ["git status", "git stash list", "git worktree list", "git config --get user.name", "git branch",
                  "git branch --show-current", "git commit -am 'stash the config'", "git add -A && git diff", "npm run config"] {
            check("no question: \(c)", GitWorktree.sharedRepoRisk(c) == nil, GitWorktree.sharedRepoRisk(c) ?? "")
        }

        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        check("a plain folder is refused", (try? GitWorktree.inspect(main, path: path)) == nil)
        git("init", "-q", "-b", "trunk")
        check("a repository without commits is refused", (try? GitWorktree.inspect(main, path: path)) == nil)
        write("one\n", main + "/a.txt")
        write(".env\nbuild/\n", main + "/.gitignore")
        git("add", "-A"); git("commit", "-q", "-m", "first")
        write("KEY=1", main + "/.env")
        write("private", main + "/CLAUDE.local.md")   // not ignored: must not be copied
        write("owner's edit\n", main + "/a.txt")
        guard let repo = try? GitWorktree.inspect(main, path: path) else { check("inspect", false); finish() }
        check("repository", repo.current == "trunk" && repo.branches == ["trunk"] && repo.subdir.isEmpty && repo.changed == 2, "\(repo)")
        let before = git("status", "--porcelain") + git("rev-parse", "HEAD")

        // Answers --help, says what it was started with, writes one file and ends the turn.
        let script = root + "/fake-claude-task.sh"
        write(#"""
        #!/bin/sh
        if [ "$1" = "--help" ]; then echo "  --system-prompt-snapshot <on|off>"; exit 0; fi
        printf '%s\n' "$@" > ../args-$(basename "$PWD").txt
        echo '{"type":"system","subtype":"init","session_id":"SESSION-'$(basename "$PWD")'","slash_commands":[]}'
        while read line; do
          echo "from $(basename "$PWD")" > a.txt
          echo new > new.txt
          case "$line" in *slow*) sleep 30;; esac
          echo '{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"done"}],"usage":{"input_tokens":1}}}'
          echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
        done
        """#, script)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        ClaudeFlags.probe(script, path: path)
        check("reads the options of Claude Code", ClaudeFlags.promptSnapshot)

        let store = AppStore()
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        store.localProviders = [provider]
        var project = Project(name: "Proj ü", path: main)
        project.setupCommand = "echo ready > build.log; mkdir -p build"
        store.localProjects = [project]
        func wait(_ what: String, _ seconds: Double = 15, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < seconds { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        func create(_ request: String) -> UUID? {
            let error = store.createTask(in: project, repo: repo, request: request, base: "trunk", effort: .natural, taken: [])
            check("create \(request)", error == nil, error ?? "")
            return store.localTasks.last?.id
        }
        Task { @MainActor in
            guard let one = create("first"), let two = create("second") else { finish() }
            await wait("both tasks finish a turn") {
                [one, two].allSatisfy { store.task($0)?.conversations.count == 1 && store.task($0)?.wasRunning == false
                    && store.task($0)?.phase == .active }
            }
            guard let a = store.task(one), let b = store.task(two) else { finish() }
            let nameA = (a.worktree as NSString).lastPathComponent, nameB = (b.worktree as NSString).lastPathComponent
            check("each task has its own file", read(a.worktree + "/a.txt") == "from \(nameA)\n" && read(b.worktree + "/a.txt") == "from \(nameB)\n")
            check("project folder untouched", git("status", "--porcelain") + git("rev-parse", "HEAD") == before
                  && read(main + "/a.txt") == "owner's edit\n")
            check("ignored local file copied", read(a.worktree + "/.env") == "KEY=1")
            check("file git would commit not copied", !fm.fileExists(atPath: a.worktree + "/CLAUDE.local.md"))
            check("setup command ran", read(a.worktree + "/build.log") == "ready\n")
            let args = read((a.worktree as NSString).deletingLastPathComponent + "/args-\(nameA).txt")
            check("agent knows its worktree", args.contains("TASK WORKTREE") && args.contains(a.branch) && args.contains("THIS TASK IN PARTS"))
            check("prompt follows Effort", args.contains("--system-prompt-snapshot\noff"))
            check("unread only when not open", store.task(one)?.unread == true && store.task(two)?.unread == false)
            check("hidden from other machines", store.hostActiveSessionPayload()["key"] is NSNull
                  && store.localActiveSessionForDispatch() == nil)

            // Restart: the record is on disk and knows a turn that never ended.
            store.taskSession(one)?.send("slow", effort: .steps, provider: provider)
            await wait("working") { store.task(one).map { store.taskState($0) } == .working }
            check("saved tasks survive", TaskStore.load().count == 2)
            check("a cut-off turn is interrupted", TaskStore.load().first { $0.id == one }.map { TaskState.of($0, working: false, waiting: false) } == .interrupted)

            await store.discardTask(one)
            check("discarded", store.task(one)?.phase == .discarded && !fm.fileExists(atPath: a.worktree), store.notice ?? "")
            check("unsaved work is on the branch", git("show", a.branch + ":new.txt") == "new")
            check("ignored files are not", git("ls-tree", "--name-only", a.branch).contains(".env") == false)
            await store.reopenTask(one)
            check("reopened with its work", store.task(one)?.phase == .active && read(a.worktree + "/new.txt") == "new\n", store.notice ?? "")
            check("same conversation", store.taskSession(one)?.sessionID == "SESSION-\(nameA)")

            // The folder is deleted behind Backroom's back: nothing may run somewhere else.
            await store.taskSession(two)?.stopAndWait()
            try? fm.removeItem(atPath: b.worktree)
            check("refuses without the worktree", store.taskSession(two)?.send("x", effort: .steps, provider: provider) == false)
            await store.reopenTask(two)
            check("made again from its branch", GitWorktree.isWorktree(b.worktree), store.notice ?? "")

            // Work on a detached HEAD (a stopped rebase) must end up on a branch too.
            git("checkout", "-q", "--detach", at: b.worktree)
            write("detached", b.worktree + "/d.txt")
            await store.discardTask(two)
            check("detached work is saved", store.task(two).map { git("show", $0.branch + ":d.txt") } == "detached", store.notice ?? "")

            // A failing setup command, then on without it.
            store.localProjects[0].setupCommand = "echo broken; exit 3"
            guard let three = create("third") else { finish() }
            await wait("setup failure is reported") { store.task(three)?.setupError?.contains("exit 3") == true }
            check("setup output is shown", store.taskSetupLog[three]?.contains("broken") == true)
            store.setUpTask(three, skipCommand: true)
            await wait("starts without the command") { store.task(three)?.conversations.count == 1 && store.task(three)?.wasRunning == false }

            // Closing while the setup command still runs stops it.
            store.localProjects[0].setupCommand = "sleep 60; echo late > late.txt"
            guard let four = create("fourth"), let d = store.task(four) else { finish() }
            await wait("setup runs") { GitWorktree.isWorktree(d.worktree) }
            let start = Date()
            await store.discardTask(four)
            check("discard stops the setup", store.task(four)?.phase == .discarded && Date().timeIntervalSince(start) < 20, store.notice ?? "")

            store.removeProjectLocal(project.id)
            check("a project with open tasks stays", store.localProjects.count == 1 && store.notice != nil)
            check("project folder untouched at the end", git("status", "--porcelain") + git("rev-parse", "HEAD") == before)
            for t in store.localTasks { await store.taskSession(t.id)?.stopAndWait() }

            // A file this version cannot read is kept, not overwritten.
            write("[{\"broken\":1}]", TaskStore.file)
            check("unreadable list is set aside", TaskStore.load().isEmpty
                  && ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).contains { $0.hasPrefix("backroom-tasks.json.unreadable") })
            finish()
        }
    }

    // MARK: The chat hands out work

    /// The project's chat turns a request into tasks, hears how they ended, sends one back, and the
    /// next one starts after the merge. With BACKROOM_SELFTEST_OUT=<folder> the window is drawn.
    private static func runDispatchTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj", log = root + "/chat.log"
        @discardableResult func git(_ args: String...) -> String {
            let r = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, in: main, path: path)
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "" }
        func write(_ text: String, _ p: String) { try? text.write(toFile: p, atomically: true, encoding: .utf8) }

        let block = "好，我分成两件事，按顺序做。你不用管，做完或者要你决定时我会叫你。\n\n" + Dispatch.fence + """

        {"tasks": [{"title": "Show project setup", "request": "Show the setup.\\n```\\nkeep this\\n```", "role": "nobody"},
                   {"title": "Add project notes", "request": "Add notes below the setup.", "after": ["show project setup", "unknown"]}],
         "notes": ["Never touch main."]}
        ```
        """
        let parsed = Dispatch.parse(block)
        check("work is read", parsed?.tasks.count == 2 && parsed?.tasks.first?.request.contains("keep this") == true && parsed?.notes == ["Never touch main."],
              "\(String(describing: parsed))")
        check("and not shown", Dispatch.visible(block) == "好，我分成两件事，按顺序做。你不用管，做完或者要你决定时我会叫你。"
              && Dispatch.visible(String(block.dropLast(30))) == Dispatch.visible(block))
        check("a broken block is shown", Dispatch.visible(Dispatch.fence + "\n{oops\n```").contains("oops") && Dispatch.parse(Dispatch.fence + "\n{oops\n```") == nil)
        check("other text is left alone", Dispatch.visible("```swift\nx\n```") == "```swift\nx\n```" && Dispatch.parse("hello") == nil)

        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        check("a plain folder has no tasks", !GitWorktree.isRepository(main))
        git("init", "-q", "-b", "trunk")
        write("one\n", main + "/a.txt")
        git("add", "-A"); git("commit", "-q", "-m", "first")
        check("a repository has", GitWorktree.isRepository(main))

        func answer(_ text: String, _ name: String) {
            let o: [String: Any] = ["type": "assistant", "message": ["id": "m-" + name, "usage": ["input_tokens": 1], "content": [["type": "text", "text": text]]] as [String: Any]]
            if let d = try? JSONSerialization.data(withJSONObject: o) { write(String(decoding: d, as: UTF8.self) + "\n", root + "/" + name + ".json") }
        }
        answer(block, "hand-out")
        answer("The title is missing. I sent it back.\n\n" + Dispatch.fence + "\n{\"messages\": [{\"task\": \"Show project setup\", \"text\": \"Add a title.\"}]}\n```", "send-back")
        answer("做完了。项目页现在能看到设置，点一下就能改。你看一眼，满意就点 Merge。", "fine")
        answer("The project page shows the setup now, and it can be edited.", "work")
        let script = root + "/fake-claude-dispatch.sh"
        write(#"""
        #!/bin/sh
        here=$(basename "$PWD")
        echo '{"type":"system","subtype":"init","session_id":"S-'$here'","slash_commands":[]}'
        while read -r line; do
          if [ "$here" = proj ]; then
            printf '%s\n' "$line" >> ../chat.log
            case "$line" in
            *backroom-report*) if [ -f ../sent ]; then cat ../fine.json; else touch ../sent; cat ../send-back.json; fi;;
            *) cat ../hand-out.json;;
            esac
          else
            echo "$line" >> work.txt
            n=$((n+1)); sed "s/m-work/m-work-$n/" "$FAKE_ROOT/work.json"
          fi
          echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
        done
        """#, script)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        setenv("FAKE_ROOT", root, 1)

        let store = AppStore()
        store.localProviders = [Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                         mainModel: "fake", proModel: "", fastModel: "")]
        let project = Project(name: "Backroom", path: main)
        store.localProjects = [project]
        store.reportDelay = 0.3
        let id = project.id
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 20 { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        func named(_ title: String) -> WorkTask? { store.localTasks.first { $0.title == title } }
        func draw(_ name: String) {
            guard let out = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"] else { return }
            for dark in [true, false] {
                let window = HStack(spacing: 0) {
                    SidebarView(alert: .constant(nil), renaming: .constant(nil), renameText: .constant("")).frame(width: 250)
                    if case .home = store.localSelection {
                        ProjectPage(project: project)
                    } else if let sel = store.localSelection, let s = store.localSessionFor(sel) {
                        ChatView(session: s, project: project)
                    }
                }
                .environmentObject(store).ui(13).frame(width: 1240, height: 780)
                snapshot(window, out + "/\(name)-\(dark ? "dark" : "light").png", dark: dark)
            }
        }

        Task { @MainActor in
            store.openChat(id)
            draw("1-empty")
            store.openChat(id, message: "先把项目设置那块做好，再加上笔记，你去负责一下吧。")
            await wait("two tasks are handed out") { store.localTasks.count == 2 }
            check("the chat stays open", store.localSelection.map { store.isTriage($0) } == true)
            check("an unknown role is the coder", named("Show project setup")?.agentRole == .coder)
            check("the second one waits for the first", named("Add project notes").map { store.taskState($0) } == .waiting
                  && named("Add project notes").map { store.blockers($0).map(\.title) } == ["Show project setup"])
            check("the note is kept", store.teams[id]?.notes == "Never touch main.")
            draw("2-working")
            await wait("the chat hears of it and sends it back once") { named("Show project setup")?.sentBack == 1 }
            await wait("and hears again") { read(log).components(separatedBy: "<backroom-report>").count - 1 == 2 }
            let chat = store.localSessionFor(store.chatSelection(id))
            await wait("then it is quiet") { chat?.busy == false }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            check("one report for each end", read(log).components(separatedBy: "<backroom-report>").count - 1 == 2 && store.reports[id] == nil)
            check("a report is not a message of the owner", chat?.items.filter { if case .user = $0 { return true }; return false }.count == 1)
            check("the chat knows the open tasks", read(log).contains("Open tasks now:") && read(log).contains("Ready for you"))
            check("the owner's words arrive as they are", named("Show project setup").map { read($0.workdir + "/work.txt").contains("Add a title.") } == true)
            check("what it did is remembered", named("Show project setup")?.lastWords?.hasPrefix("The project page") == true)
            check("it still waits for the merge", named("Add project notes")?.queued == true)
            draw("3-ready")

            guard let first = named("Show project setup") else { check("first", false); exit(1) }
            do {
                let outcome = try await store.mergeTask(first.id, message: "Show project setup")
                check("merged", store.task(first.id)?.phase == .merged, "\(outcome)")
            } catch { check("merged", false, error.localizedDescription) }
            await wait("the next one starts") { named("Add project notes")?.queued == nil }
            await wait("and ends") { named("Add project notes").map { store.taskState($0) } == .ready }
            check("from what was merged", named("Add project notes").map { fm.fileExists(atPath: $0.workdir + "/work.txt") } == true)
            store.localSelection = .home(project: id)
            draw("4-project")

            // Nobody is here: nothing new starts by itself.
            store.ownerSeen[id] = Date(timeIntervalSinceNow: -100_000)
            guard let repo = try? GitWorktree.inspect(main, path: path) else { check("inspect", false); exit(1) }
            _ = store.createTask(in: project, repo: repo, request: "later", base: "trunk", effort: .natural, taken: [], fromChat: true, title: "Later")
            store.startWaiting(id)
            check("without the owner nothing starts", named("Later")?.queued == true)
            store.openChat(id)
            check("it starts when they are back", named("Later")?.queued == nil)
            await wait("its copy is made") { named("Later")?.phase == .active }

            for s in store.sessions.values { await s.stopAndWait() }
            print("DISPATCH:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }

    // MARK: Changes and merging

    /// What a task changed, and putting it on the base branch: with git's awkward file names and
    /// line endings, uncommitted work in the project folder, and a conflict the agent resolves.
    private static func runMergeTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func finish() -> Never {
            print("MERGE:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj"
        @discardableResult func git(_ args: String..., at: String? = nil) -> String {
            let r = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, in: at ?? main, path: path)
            if !r.ok { print("git", args.joined(separator: " "), "->", r.message) }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "(missing)" }
        func write(_ text: String, _ p: String) { try? text.write(toFile: p, atomically: true, encoding: .utf8) }

        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        git("init", "-q", "-b", "main")
        write((1...30).map { "line \($0)" }.joined(separator: "\n") + "\n", main + "/a.txt")
        write("x\r\n-- y\r\nz\r\n", main + "/crlf.txt")
        write((1...20).map { "same \($0)" }.joined(separator: "\n"), main + "/old name.txt")
        write("mine\n", main + "/mine.txt")
        git("add", "-A"); git("commit", "-q", "-m", "first")
        let store = AppStore()
        store.localProviders = [Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                         mainModel: "fake", proModel: "", fastModel: "")]
        let project = Project(name: "proj", path: main)
        store.localProjects = [project]
        func add(_ name: String) -> WorkTask? {
            var t = WorkTask(projectID: project.id, title: "Title " + name, request: name, projectPath: main, repo: main, subdir: "",
                             baseBranch: "main", branch: "backroom/" + name, worktree: root + "/wt/" + name, effort: "standard")
            t.phase = .active
            guard let commit = try? GitWorktree.add(t.worktree, branch: t.branch, base: "main", repo: main, path: path) else { return nil }
            t.baseCommit = commit
            store.localTasks.append(t)
            return t
        }
        func merge(_ t: WorkTask) async -> String {
            do {
                switch try await store.mergeTask(t.id, message: t.title) {
                case .merged: return "merged"
                case .nothing: return "nothing"
                case .conflicts(let f): return "conflicts " + f.joined(separator: ",")
                }
            } catch { return "error " + error.localizedDescription }
        }
        guard let a = add("a"), let b = add("b"), let c = add("c") else { check("worktrees", false); finish() }
        Task { @MainActor in
            // One commit by the agent, the rest not committed.
            write(read(a.worktree + "/a.txt").replacingOccurrences(of: "line 2\n", with: "LINE 2\n"), a.worktree + "/a.txt")
            git("commit", "-qam", "step", at: a.worktree)
            write(read(a.worktree + "/a.txt").replacingOccurrences(of: "line 29\n", with: "line 29\nline 29b\n"), a.worktree + "/a.txt")
            write("x\r\nz\r\n", a.worktree + "/crlf.txt")
            write("neu\n", a.worktree + "/ü new.txt")
            write("", a.worktree + "/empty.txt")
            try? fm.moveItem(atPath: a.worktree + "/old name.txt", toPath: a.worktree + "/renamed.txt")
            let status = git("status", "--porcelain", at: a.worktree)
            await store.loadChanges(a.id)
            let changes = store.taskChanges[a.id] ?? TaskChanges()
            func file(_ p: String) -> TaskChanges.File? { changes.files.first { $0.path == p } }
            check("all files", Set(changes.files.map(\.path)) == ["a.txt", "crlf.txt", "ü new.txt", "empty.txt", "renamed.txt"], "\(changes.files.map(\.path))")
            check("counts", changes.added == 3 && changes.deleted == 2, "+\(changes.added) -\(changes.deleted)")
            check("line numbers", file("a.txt")?.lines.first { $0.text == "line 29b" }?.new == 30
                  && file("a.txt")?.lines.first { $0.text == "line 2" }?.old == 2
                  && file("a.txt")?.lines.filter { $0.kind == .gap }.count == 1, "\(file("a.txt")?.lines ?? [])")
            check("windows line ends", file("crlf.txt")?.lines.map(\.text) == ["x", "-- y", "z"], "\(file("crlf.txt")?.lines ?? [])")
            check("kinds of change", file("renamed.txt")?.oldPath == "old name.txt" && file("renamed.txt")?.status == .renamed
                  && file("ü new.txt")?.status == .added && file("empty.txt")?.status == .added)
            check("the agent's staging area is untouched", git("status", "--porcelain", at: a.worktree) == status)

            // Uncommitted work in the project folder is never overwritten.
            write("owner\n", main + "/a.txt")
            let before = git("rev-parse", "HEAD")
            let refused = await merge(a)
            check("refuses over uncommitted work", refused.contains("Nothing was merged") && git("rev-parse", "HEAD") == before
                  && read(main + "/a.txt") == "owner\n" && store.task(a.id)?.phase == .active, refused)
            git("checkout", "-q", "--", "a.txt")
            write("still mine\n", main + "/mine.txt")
            let first = await merge(a)
            check("merges", first == "merged" && store.task(a.id)?.phase == .merged, first)
            check("as one commit", git("rev-list", "--count", "HEAD") == "2" && git("log", "-1", "--format=%s") == "Title a"
                  && store.task(a.id)?.mergedCommit == git("rev-parse", "HEAD"))
            check("the project folder has it", read(main + "/a.txt").contains("LINE 2\n") && read(main + "/ü new.txt") == "neu\n"
                  && !fm.fileExists(atPath: main + "/old name.txt"))
            check("other uncommitted work stays", read(main + "/mine.txt") == "still mine\n" && git("diff", "--name-only") == "mine.txt")
            check("folder gone, branch kept", !fm.fileExists(atPath: a.worktree) && GitWorktree.branchExists(a.branch, in: main, path: path))
            check("saved", TaskStore.load().first { $0.id == a.id }?.phase == .merged)

            // The other task changed the same line.
            write(read(b.worktree + "/a.txt").replacingOccurrences(of: "line 2\n", with: "two\n"), b.worktree + "/a.txt")
            let conflict = await merge(b)
            check("conflict is reported", conflict == "conflicts a.txt" && git("rev-list", "--count", "HEAD") == "2"
                  && store.task(b.id)?.phase == .active, conflict)
            _ = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t", "merge", "-q", "main"], in: b.worktree, path: path)
            let half = await merge(b)
            check("not in the middle of a conflict", half.contains("not resolved"), half)
            write(read(main + "/a.txt").replacingOccurrences(of: "LINE 2\n", with: "LINE two\n"), b.worktree + "/a.txt")
            git("add", "-A", at: b.worktree); git("commit", "-q", "-m", "resolved", at: b.worktree)
            await store.loadChanges(b.id)
            check("only its own changes remain", store.taskChanges[b.id]?.files.map(\.path) == ["a.txt"] && store.taskChanges[b.id]?.added == 1,
                  "\(store.taskChanges[b.id]?.files.map(\.path) ?? [])")
            // The base branch is not open anywhere.
            git("commit", "-qam", "owner's"); git("checkout", "-q", "-b", "elsewhere")
            let second = await merge(b)
            check("merges into a branch that is not open", second == "merged" && git("show", "main:a.txt").contains("LINE two")
                  && git("show", "main:mine.txt") == "still mine" && git("branch", "--show-current") == "elsewhere"
                  && git("status", "--porcelain").isEmpty, second)
            let nothing = await merge(c)
            check("nothing to merge", nothing == "nothing" && store.task(c.id)?.phase == .active, nothing)

            let text = LineComment.message([LineComment(path: "a.txt", line: 2, removed: false, code: "  LINE two", text: "why?\nsay so")])
            check("comments name file and line", text.hasSuffix("- a.txt:2 `LINE two`\n  why?\n  say so"), text)
            finish()
        }
    }

    // MARK: Work in parts

    /// A task from plan to last part: the check that fails once, a file outside the plan, undo, a
    /// part that gets too long, and hands-off. The fake `claude` answers by what it is told.
    private static func runPlanTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func finish() -> Never {
            print("PLAN:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 20 { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "(missing)" }

        // Reading a proposal.
        let text = "I would do this.\n\n```backroom-plan\n{\"parts\":[{\"title\":\"One\",\"files\":[\"src/a.txt\",\"docs/\",\"t/*.md\"],\"effort\":\"high\"},{\"title\":\" \"},{\"title\":\"Two\"}]}\n```"
        let parts = TaskPlan.parse(text) ?? []
        check("reads a plan", parts.map(\.title) == ["One", "Two"] && parts[0].effort == .high && parts[1].effort == .low, "\(parts)")
        check("a plan is not shown as data", TaskPlan.visible(text) == "I would do this." && TaskPlan.visible(String(text.dropLast(20))) == "I would do this."
              && TaskPlan.visible("```backroom-plan\n{oops\n```").contains("oops") && TaskPlan.visible("```swift\nx\n```") == "```swift\nx\n```")
        if let p = parts.first {
            check("files of a part", p.covers("/x/src/a.txt") && p.covers("docs/b/c.md") && p.covers("/x/t/n.md")
                  && !p.covers("/x/src/aa.txt") && !p.covers("lib/a.txt"))
        }
        var early = TaskPlan(parts: parts)
        check("nothing is edited before the start", early.objection(to: "/x/src/a.txt") != nil)
        early.begin(0, before: "t")
        check("only the part's files", early.objection(to: "/x/src/a.txt") == nil && early.objection(to: "/x/other") != nil)
        early.propose([.init(title: "New")])
        check("a new plan keeps what was done", early.parts.map(\.title) == ["One", "New"] && early.current == 1 && early.state == .proposed)

        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj"
        try? FileManager.default.createDirectory(atPath: main, withIntermediateDirectories: true)
        for a in [["init", "-q", "-b", "main"], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "first"]] {
            _ = GitWorktree.run(a, in: main, path: path)
        }
        let script = root + "/fake-claude-plan.sh"
        try? #"""
        #!/bin/sh
        if [ "$1" = "--help" ]; then echo "  --effort <level>  --replay-user-messages"; exit 0; fi
        log=../log-$(basename "$PWD").txt
        printf '%s ' "$@" | grep -o -- '--effort [a-z]*' >> $log
        echo "env ${CLAUDE_CODE_EFFORT_LEVEL:-none}" >> $log
        echo '{"type":"system","subtype":"init","session_id":"P-'$(basename "$PWD")'"}'
        # echo would turn \n into a line break here.
        say() { printf '%s\n' "$1"; }
        end() { echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'; }
        while read -r line; do
          case "$line" in
          *apply_flag_settings*) echo "$line" | grep -o '"effortLevel":"[a-z]*"' >> $log;;
          *'"interrupt"'*) echo interrupted >> $log; echo '{"type":"result","subtype":"error_during_execution","is_error":true,"modelUsage":{}}';;
          *backroom-hint*) echo wrap-up >> $log;;
          *"build it"*)
            say '{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"My plan.\n```backroom-plan\n{\"parts\":[{\"title\":\"First\",\"files\":[\"a.txt\"]},{\"title\":\"Second\",\"files\":[\"b.txt\"],\"effort\":\"high\"}]}\n```"}],"usage":{"input_tokens":1}}}'
            end;;
          *"Part 1 of 2"*) echo bad > a.txt; end;;
          *"The check failed"*) echo fix >> $log; echo good > a.txt; end;;
          *"Part 2 of 2"*) echo "$line" | grep -o 'undid' >> $log; echo two > b.txt; echo stray > c.txt; end;;
          *stop_task*) echo "$line" | grep -o '"task_id":"[a-z0-9]*"' >> $log;;
          *"two agents"*)
            for n in 1 2; do
              echo '{"type":"assistant","message":{"id":"g'$n'","content":[{"type":"tool_use","id":"ag'$n'","name":"Agent","input":{"description":"look","prompt":"p"}}],"usage":{"input_tokens":1}}}'
              echo '{"type":"system","subtype":"task_started","task_id":"k'$n'","tool_use_id":"ag'$n'","is_backgrounded":true}'
            done
            end;;
          *"not in the plan"*) echo outside >> $log; end;;
          *"Checkpoint from Backroom"*) echo checkpoint >> $log; end;;
          *"why"*) echo '{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"because"}],"usage":{"input_tokens":1}}}'; end;;
          *"go long"*)
            lines=$(printf 'x\\n%.0s' $(seq 1 400))
            say '{"type":"assistant","message":{"id":"m3","content":[{"type":"tool_use","id":"w1","name":"Write","input":{"file_path":"/x/b.txt","content":"'"$lines"'"}}],"usage":{"input_tokens":1}}}';;
          esac
        done
        """#.write(toFile: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        ClaudeFlags.probe(script, path: path)

        let store = AppStore()
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "", mainModel: "fake", proModel: "", fastModel: "")
        store.localProviders = [provider]
        let project = Project(name: "Parts", path: main)
        store.localProjects = [project]
        var team = ProjectTeam()
        team.check = "echo checking; grep good a.txt"
        store.teams[project.id] = team
        guard let repo = try? GitWorktree.inspect(main, path: path) else { check("inspect", false); finish() }
        func create(_ effort: Effort) -> UUID? {
            let error = store.createTask(in: project, repo: repo, request: "build it", base: "main", effort: effort, taken: [])
            check("create", error == nil, error ?? "")
            return store.localTasks.last?.id
        }
        Task { @MainActor in
            guard let id = create(.steps) else { finish() }
            @MainActor func plan() -> TaskPlan? { store.task(id)?.plan }
            @MainActor func idle() -> Bool { store.partJobs[id] == nil && store.taskSession(id)?.isThinking == false }
            await wait("the plan waits for the owner") { plan()?.state == .proposed && idle() }
            guard let t = store.task(id), let s = store.taskSession(id) else { finish() }
            let log = (t.worktree as NSString).deletingLastPathComponent + "/log-" + (t.worktree as NSString).lastPathComponent + ".txt"
            check("nothing was changed yet", read(t.worktree + "/a.txt") == "(missing)")
            check("the thinking depth is an option", read(log).hasPrefix("--effort low\nenv none"), read(log))

            store.startPart(id)
            await wait("a part ends in a review") { plan()?.state == .review && idle() }
            check("the check failed once and was repaired", read(log).contains("fix") && plan()?.result?.check?.ok == true
                  && plan()?.result?.check?.output.contains("checking") == true && plan()?.failures == 0, "\(String(describing: plan()))")
            check("the next part did not start", plan()?.current == 0 && read(t.worktree + "/b.txt") == "(missing)")
            check("each part has its own thinking depth", read(log).contains("\"effortLevel\":\"high\"\n") && s.thinking == .high, read(log))
            check("one process", read(log).components(separatedBy: "--effort").count == 2, read(log))
            let seen = plan()?.result
            s.send("why", effort: s.effort, provider: provider)
            await wait("a question goes back to the same review") { plan()?.state == .review && idle() && s.turnText.contains("because") }
            check("without a new check", plan()?.result == seen)

            store.startPart(id)
            await wait("the second part ends") { plan()?.current == 1 && plan()?.state == .review && idle() }
            check("a file outside the plan is named", plan()?.result?.outside == ["c.txt"] && plan()?.result?.files == 2, "\(String(describing: plan()?.result))")
            store.undoPart(id)
            await wait("undone") { plan()?.state == .proposed && idle() }
            check("only this part is undone", read(t.worktree + "/b.txt") == "(missing)" && read(t.worktree + "/c.txt") == "(missing)"
                  && read(t.worktree + "/a.txt") == "good\n", store.notice ?? "")
            let old = GitWorktree.run(["show", "HEAD~1:b.txt"], in: t.worktree, path: path)
            check("the undone work is in the history", old.out == "two\n", old.message)
            store.startPart(id)
            await wait("again") { plan()?.state == .review && idle() }
            check("the agent knows it was undone", read(log).contains("undid"))
            check("saved", TaskStore.load().first?.plan == plan())

            s.send("two agents", effort: s.effort, provider: provider)
            await wait("only the sub-agent over the limit is stopped") { idle() && read(log).hasSuffix("\"task_id\":\"k2\"\n") }

            s.limitTick = 0.1
            s.limitGrace = 0.5
            s.send("go long", effort: s.effort, provider: provider)
            await wait("a part that gets too long is stopped") { plan()?.state == .review && idle() && plan()?.result?.stopped?.contains("150 lines") == true }
            check("after it was asked to wrap up", read(log).hasSuffix("wrap-up\ninterrupted\n"), read(log))
            await s.stopAndWait()

            guard let free = create(.natural) else { finish() }
            @MainActor func plan2() -> TaskPlan? { store.task(free)?.plan }
            await wait("by default all parts run without a question") {
                plan2()?.current == 1 && plan2()?.state == .review && store.partJobs[free] == nil && store.taskSession(free)?.isThinking == false
            }
            check("asked once about a file outside the plan", plan2()?.explained == true && plan2()?.result?.stopped == nil)
            if let s = store.taskSession(free) {
                let log = store.task(free).map { ($0.worktree as NSString).deletingLastPathComponent + "/log-" + ($0.worktree as NSString).lastPathComponent + ".txt" } ?? ""
                check("asked about it", read(log).components(separatedBy: "outside").count == 2, read(log))
                store.updateTask(free) { $0.plan = nil }
                s.limitTick = 0.1
                s.limitGrace = 0.5
                s.fixThinking(.max)
                s.send("go long", effort: s.effort, provider: provider)
                await wait("after a long stretch it checks itself and goes on") { read(log).contains("checkpoint") && !s.isThinking }
                check("the owner's depth wins", s.thinking == .max && read(log).contains("\"effortLevel\":\"max\""), read(log))
                store.aloneMinutes = 0
                s.send("go long", effort: s.effort, provider: provider)
                await wait("but not forever") { s.items.contains { if case .note(_, let t) = $0 { return t.contains("waits for you") }; return false } }
                store.aloneMinutes = 30
            }
            await store.discardTask(free)
            check("closes", store.task(free)?.phase == .discarded, store.notice ?? "")
            finish()
        }
    }

    // MARK: The project's chat and its team

    /// The chat gets to know a project: its proposal is read, used only once accepted, and then given
    /// to the project's conversations. The fake `claude` writes the file it was told to write.
    private static func runTeamTest(_ dir: String) {
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 15 { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        let main = dir + "/proj"
        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        let script = dir + "/fake-claude-team.sh"
        let body = #"""
        #!/bin/sh
        printf '%s\n' "$@" > ../args.txt
        draft=$(grep -o '/.*draft\.json$' ../args.txt | head -1)
        echo '{"type":"system","subtype":"init","session_id":"S'$$'","slash_commands":[]}'
        while read line; do
          case "$line" in
          *"fix it"*|*"Get to know"*)
            echo '{"summary":"A game.","notes":"No network.","check":"make test","setupCommand":"make deps","baseBranch":"","roles":[{"name":"Rules Checker","description":"Checks the rules","prompt":"Read RULES.md.","tools":["Read"]},{"name":"coder","description":"x","prompt":"y"}]}' > "$draft";;
          *break*) echo '{"roles":' > "$draft";;
          *delegate*)
            echo '{"type":"assistant","message":{"id":"m2","content":[{"type":"tool_use","id":"tool1","name":"Agent","input":{"description":"check it","subagent_type":"rules-checker","prompt":"p"}}],"usage":{"input_tokens":1}}}'
            sleep 2
            echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool1","content":"fine"}]}}';;
          esac
          echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
        done
        """#
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        ClaudeFlags.probe("/bin/echo", path: "/bin:/usr/bin")
        check("no --agents for an old Claude Code", !ClaudeFlags.agents)
        let help = dir + "/help.sh"
        try? "#!/bin/sh\necho '  --agents <json>  x'\n".write(toFile: help, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: help)
        ClaudeFlags.probe(help, path: "/bin:/usr/bin")
        check("--agents is known", ClaudeFlags.agents)

        let store = AppStore()
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        store.localProviders = [provider]
        let project = Project(name: "Game", path: main)
        store.localProjects = [project]
        let id = project.id
        func args() -> String { (try? String(contentsOfFile: dir + "/args.txt", encoding: .utf8)) ?? "" }

        Task { @MainActor in
            store.loadTeam(id)
            store.openProject(id)
            let start = store.chatSelection(id)
            check("a project opens on its chat", store.localSelection == start && store.isTriage(start) && store.page == id)
            check("the chat costs nothing before the first message", store.localSessionFor(start)?.running == false)
            store.localSelection = .home(project: id)
            check("other machines see no page", store.hostActiveSessionPayload()["key"] is NSNull)
            store.startNew(in: id)
            check("new work begins in the chat", store.localSelection == start)

            store.openChat(id, message: "Get to know this project")
            await wait("the chat proposes a setup") { store.teamDrafts[id]?.team != nil }
            let draft = store.teamDrafts[id]?.team
            check("names are cleaned, own roles left out", draft?.roles.map(\.name) == ["rules-checker"], "\(String(describing: draft))")
            check("the chat has its own rules", args().contains("ROLE: COORDINATOR") && args().contains("is not a git repository") && !args().contains("HOW YOU WORK"))
            check("nothing is used before it is accepted", store.teams[id] == nil && store.localProjects[0].setupCommand == nil
                  && store.agentSetup(id, role: .coder) == AgentSetup())
            check("the conversation is kept", store.localProjects[0].triageSession != nil && store.triageSelection(id) != nil)

            let file = TeamStore.draftFile(id)
            let mine = await AutoJudge.judge(tool: "Write", input: ["file_path": file], project: main, provider: provider, allowedFile: file)
            let other = await AutoJudge.judge(tool: "Write", input: ["file_path": main + "/a"], project: main, provider: provider, allowedFile: file)
            check("the chat may write only its proposal", mine.allow && !other.allow)

            store.openChat(id, message: "break")
            await wait("an unreadable proposal is reported") { store.teamDrafts[id]?.error != nil }
            store.acceptDraft(id)
            check("and cannot be accepted", store.teams[id] == nil)
            store.openChat(id, message: "fix it")
            await wait("and can be repaired") { store.teamDrafts[id]?.team != nil }

            store.acceptDraft(id)
            check("accepted", store.teams[id]?.roles.count == 1 && store.teamDrafts[id] == nil
                  && store.localProjects[0].setupCommand == "make deps")
            let checker = WorkTask.Role(rawValue: "rules-checker")
            check("a role knows who it is", checker.label == "Rules checker"
                  && store.agentSetup(id, role: checker).prompt?.contains("You work as this project's Rules checker: Read RULES.md.") == true)

            store.newTaskLocal(in: id)
            guard let sel = store.localSelection, let s = store.localSessionFor(sel) else { check("chat", false); exit(1) }
            s.send("delegate", effort: .steps, provider: provider)
            await wait("the sub-agent shows as working") { store.workingCount(checker, in: id) == 1 }
            check("the chat has the project's team", args().contains("--agents\n") && args().contains("rules-checker") && args().contains("A game."))
            await wait("and is idle afterwards") { !s.busy && store.workingCount(checker, in: id) == 0 }

            // Old conversations are folded away; the open one and the project's chat are not among them.
            let triage = store.localProjects[0].triageSession ?? ""
            store.localSessionLists[id] = ["old", "older", triage].map { SessionInfo(id: $0, title: $0, date: Date(), file: dir + "/" + $0) }
            store.localClaudeLists[id] = []
            store.openProject(id)
            store.localSessionLists[id] = ["old", "older", triage].map { SessionInfo(id: $0, title: $0, date: Date(), file: dir + "/" + $0) }
            check("history holds old conversations", store.history(in: id).count == 2 && store.openChats(in: id).isEmpty)
            store.localSelection = .session(project: id, id: "old")
            check("an opened one leaves it", store.history(in: id).map(\.id) == ["older"] && store.openChats(in: id).map(\.id) == ["old"])

            // What the owner changes on the project's page, and what the chat was asked to remember.
            var setup = store.setup(id)
            setup.check = "make fast"
            store.saveSetup(setup, for: id)
            store.addNote("Ask Ann first.", to: id)
            store.addNote("Ask Ann first.", to: id)
            check("the setup can be edited", store.teams[id]?.check == "make fast" && store.teams[id]?.roles.count == 1
                  && store.teams[id]?.notes == "No network.\nAsk Ann first.")
            let fresh = Project(name: "New", path: dir)
            store.localProjects.append(fresh)
            store.addNote("Only a note", to: fresh.id)
            check("a note alone is not a setup", store.teams[fresh.id]?.notes == "Only a note" && store.teams[fresh.id]?.isIntroduced == false)

            // Sub-agents the repository brings along count as a team.
            try? fm.createDirectory(atPath: main + "/.claude/agents", withIntermediateDirectories: true)
            try? "---\nname: tester\ndescription: \"Runs tests\"\n---\nx".write(toFile: main + "/.claude/agents/t.md", atomically: true, encoding: .utf8)
            store.loadTeam(id)
            check("the repository's own sub-agents show", store.roles(in: id).map(\.name) == ["rules-checker", "tester"])

            for s in store.sessions.values { await s.stopAndWait() }
            print("TEAM:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }

    // MARK: Messages while working, and what runs

    /// Replays what Claude Code 2.1.357 writes when a message arrives during a turn and when
    /// sub-agents run in the background.
    /// A long conversation in a real window: what is laid out, and how long the main thread is
    /// busy per scroll step and streamed piece, with and without ChatWindow. Times are printed,
    /// not checked. BACKROOM_SELFTEST_OUT=<png> saves the window.
    private static func runScrollTest(_ dir: String) async {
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

    /// Draws a view into a PNG, native text views too (ImageRenderer leaves those out).
    private static func snapshot(_ view: some View, _ out: String, dark: Bool) {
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

    /// Checks the Markdown parser. With a folder in `out`, also draws a sample in light and dark.
    private static func runMarkdownTest(_ out: String?) -> Never {
        var failed = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }
        func parse(_ s: String) -> [MDBlock] { MarkdownParser.parse(s) }
        check("bold next to Chinese punctuation",
              parse("**注意：**请看 `a**b` 和**“重点”**内容") == [.paragraph([
                .strong([.text("注意：")]), .text("请看 "), .code("a**b"), .text(" 和"), .strong([.text("“重点”")]), .text("内容")])])
        check("lines of Chinese join without a space", parse("中文\n换行 a\nb") == [.paragraph([.text("中文换行 a b")])])
        check("a list with code and tasks", parse("1. a\n   ```sh\n   ls\n   ```\n2. - [x] b") == [.list(start: 1, tight: true, [
            MDItem(checked: nil, blocks: [.paragraph([.text("a")]), .code(language: "sh", "ls")]),
            MDItem(checked: nil, blocks: [.list(start: nil, tight: true, [MDItem(checked: true, blocks: [.paragraph([.text("b")])])])]),
        ])])
        check("a table", parse("| a | b |\n|:-:|--:|\n| 1 | 2 |") == [.table([.center, .right], [[[.text("a")], [.text("b")]], [[.text("1")], [.text("2")]]])])
        check("half a code block, as while it is written", parse("```py\nx = 1") == [.code(language: "py", "x = 1")])
        let code = "let x = \"a\" // b"
        check("code is coloured", CodeHighlighter.pieces(code, language: "swift").map { (code as NSString).substring(with: $0.range) } == ["let", "\"a\"", "// b"])
        // A reply that grows piece by piece ends up like one that is drawn at once.
        func look(_ parts: [MDPart]) -> [String] {
            parts.map { part in
                switch part.content {
                case .text(let s): return "text " + s.string
                case .table(let s, _): return "table " + s.string
                case .code(let language, let s): return "code \(language) \(part.indent) " + s.string
                case .image(let url): return "image " + url.path
                case .rule: return "rule"
                }
            }
        }
        let long = Array(repeating: markdownSample, count: 3).joined(separator: "\n\n")
        var same = true
        for end in stride(from: 1, through: long.count, by: 7) {
            let text = String(long.prefix(end))
            if look(MarkdownText.parts(text, size: 14)) != look(MarkdownText.whole(text, size: 14, base: nil).parts) {
                print("differs at", end); same = false; break
            }
        }
        check("a growing reply looks the same as a finished one", same)
        if let out {
            let view = MarkdownView(text: markdownSample).padding(24).frame(width: 768).background(Color(nsColor: .windowBackgroundColor))
            snapshot(view, out + "/light.png", dark: false)
            snapshot(view, out + "/dark.png", dark: true)
        }
        print(failed == 0 ? "MARKDOWN OK" : "MARKDOWN FAILED \(failed)")
        exit(failed == 0 ? 0 : 1)
    }

    private static let markdownSample = """
    # 标题一 Heading one
    A paragraph with **bold**, *italic*, ~~struck~~ text, `inline code` and a [link](https://example.com). It is long enough to wrap onto a second line, so that the space between the lines can be seen, and `a longer piece of inline code that may wrap` too.

    **注意：**这一段是中文，用来检查 `代码` 和标点旁边的**加粗**效果，也要足够长，才能看到换行以后的行距是否合适，读起来是不是舒服。
    ## Heading two
    - first point
    - second point with `code` that is long enough to wrap onto the next line, which has to start under the text and not under the bullet
      - nested point
        - third level
      - another one
    - last point

    ### Heading three
    1. Run the build:
       ```bash
       cd ~/project && swift build -c release # quiet
       ```
    2. Then look at the result.

       A second paragraph in the same item.
    10. Tenth

    - [x] done
    - [ ] still open

    > A quote with **bold** text that is long enough to wrap onto a second line, so that the bar at its left can be checked.
    >
    > > And a quote in it.

    ```swift
    /// Loads the rules.
    @MainActor func load(_ path: String) async throws -> [Rule] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] } // a long line that needs to scroll sideways
        return text.split(separator: "\\n").map { Rule(String($0), weight: 1.5) }
    }
    ```

    | File | 说明 | Lines |
    |:-----|:----:|------:|
    | `Rules.swift` | reads the list **once** | 120 |
    | `MarkdownText.swift` | 把 Markdown 变成文字，这一格比较长，需要换行才能放得下全部的内容 | 1,024 |

    ---

    ```
    plain text without a language, such as a prompt to copy, whose long lines wrap instead of running out of the card at the right
    ```
    ```diff
    + added
    - removed
    ```
    The end.
    """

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

    private static func runQueueTest(_ dir: String) {
        let script = dir + "/fake-claude-queue.sh"
        let body = #"""
        #!/bin/sh
        if [ "$1" = "--help" ]; then echo "  --replay-user-messages  x"; exit 0; fi
        say() { printf '%s\n' "$1"; }
        id() { printf '%s' "$1" | sed -E 's/.*"(uuid|message_uuid)":"([^"]*)".*/\2/'; }
        while read -r line; do
          case "$line" in
          *side_question*)
            r=$(printf '%s' "$line" | sed -E 's/.*"request_id":"([^"]*)".*/\1/')
            case "$line" in
            *'"response":"first answer"'*) a='second answer';;
            *) a='first answer';;
            esac
            case "$line" in
            *refuse*) say '{"type":"control_response","response":{"subtype":"error","request_id":"'"$r"'","error":"not now"}}';;
            *) say '{"type":"control_response","response":{"subtype":"success","request_id":"'"$r"'","response":{"response":"'"$a"'","synthetic":false}}}';;
            esac;;
          *background_tasks*)
            say '{"type":"system","subtype":"task_updated","task_id":"b1","patch":{"is_backgrounded":true}}'
            say '{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"build","start_time":1798028325297}]}'
            say '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"Command was manually backgrounded by user with ID: b1. Output is being written to: /tmp/b1.output. You will be notified"}]}}'
            say '{"type":"user","uuid":"'"$u"'","isReplay":true,"message":{"role":"user","content":"steer"}}'
            say '{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"steered"}],"usage":{"input_tokens":1}}}'
            say '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}';;
          *cancel_async_message*) say '{"type":"command_lifecycle","command_uuid":"'"$(id "$line")"'","state":"cancelled"}';;
          *interrupt*)
            say '{"type":"result","subtype":"error_during_execution","is_error":true,"modelUsage":{}}'
            say '{"type":"system","subtype":"init","session_id":"Q"}'
            say '{"type":"user","uuid":"'"$u"'","isReplay":true,"message":{"role":"user","content":"x"}}'
            say '{"type":"assistant","message":{"id":"m5","content":[{"type":"text","text":"redirected"}],"usage":{"input_tokens":1}}}'
            say '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}';;
          *steer*) u=$(id "$line"); say '{"type":"command_lifecycle","command_uuid":"'"$u"'","state":"queued"}';;
          *agents*)
            say '{"type":"system","subtype":"init","session_id":"Q"}'
            say '{"type":"assistant","message":{"id":"m3","content":[{"type":"tool_use","id":"t2","name":"Agent","input":{"description":"check the diff","subagent_type":"reviewer","prompt":"p"}}],"usage":{"input_tokens":1}}}'
            say '{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"a1","task_type":"local_agent","subagent_type":"reviewer","description":"check the diff","start_time":1798028325297}]}'
            say '{"type":"system","subtype":"task_started","task_id":"a1","tool_use_id":"t2","is_backgrounded":true,"prompt":"Read the diff"}'
            say '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t2","type":"tool_result","content":"Async agent launched successfully."}]}}'
            say '{"type":"system","subtype":"task_progress","task_id":"a1","tool_use_id":"t2","description":"Reading Rules.swift"}'
            say '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
            sleep 2
            say '{"type":"system","subtype":"task_notification","task_id":"a1","status":"completed"}'
            say '{"type":"system","subtype":"background_tasks_changed","tasks":[]}'
            say '{"type":"system","subtype":"init","session_id":"Q"}'
            sleep 1
            say '{"type":"assistant","message":{"id":"m4","content":[{"type":"text","text":"reviewed"}],"usage":{"input_tokens":1}}}'
            say '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}';;
          *work*)
            say '{"type":"system","subtype":"init","session_id":"Q"}'
            say '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make","description":"build"}}],"usage":{"input_tokens":1}}}'
            say '{"type":"system","subtype":"task_started","task_id":"b1","tool_use_id":"t1","is_backgrounded":false}';;
          *write*) say '{"type":"system","subtype":"init","session_id":"Q"}';;
          esac
        done
        """#
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 10 { try? await Task.sleep(nanoseconds: 30_000_000) }
            check(what, until())
        }
        ClaudeFlags.probe(script, path: "/bin:/usr/bin")
        check("messages can be sent during a turn", ClaudeFlags.replayMessages)
        let saved = dir + "/saved.jsonl"
        try? #"""
        {"type":"user","message":{"role":"user","content":"work"}}
        {"type":"attachment","attachment":{"type":"queued_command","prompt":"steer","commandMode":"prompt"}}
        {"type":"attachment","attachment":{"type":"queued_command","prompt":"<task-notification>","commandMode":"task-notification"}}
        """#.write(toFile: saved, atomically: true, encoding: .utf8)
        check("a message read during a turn is in the saved chat",
              SessionIndex.history(saved).compactMap { ($0["message"] as? [String: Any])?["content"] as? String } == ["work", "steer"])
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        let s = ClaudeSession(project: Project(name: "queue", path: dir))
        func send(_ t: String) { s.send(t, effort: .steps, provider: provider) }
        func texts() -> [String] {
            s.items.compactMap {
                if case .user(_, let t, _, _) = $0 { return "> " + t }
                if case .assistant(_, let t) = $0 { return t }
                return nil
            }
        }
        Task { @MainActor in
            send("work")
            await wait("a running command shows") { s.processes.map(\.summary) == ["build"] && s.processes.first?.request == "$ make" }
            send("steer")
            check("a message goes out during the turn", s.queue.first?.handedOver == true && texts() == ["> work"])
            send("/compact")
            check("a command waits for the turn's end", s.queue.last?.handedOver == false)
            s.removeQueued(s.queue[1].id)
            try? await Task.sleep(nanoseconds: 300_000_000)
            s.sendQueuedNow()
            await wait("sent now, the command goes on in the background") { !s.busy && s.queue.isEmpty }
            check("the chat has it where Claude read it", texts() == ["> work", "> steer", "steered"], "\(texts())")
            check("the command is still listed, once", s.processes.map(\.id) == ["bg-b1"] && s.processes[0].outputPath == "/tmp/b1.output"
                  && !s.isThinking, "\(s.processes)")

            send("agents")
            await wait("a sub-agent stays listed after its call returned") {
                !s.busy && s.processes.map(\.name) == ["Reviewer"] && s.processes[0].detail == "Reading Rules.swift"
            }
            check("and counts as work", s.isThinking && s.activeRole == "reviewer" && s.processes.first?.request == "Read the diff")
            await wait("Claude Code's own turn shows as busy") { s.busy && s.processes.isEmpty }
            await wait("and ends") { !s.busy && !s.isThinking && texts().last == "reviewed" }

            send("write")
            await wait("busy") { s.busy }
            send("steer")
            guard let id = s.queue.first?.id else { check("queued", false); exit(1) }
            s.removeQueued(id)
            await wait("a message can be taken back") { s.queue.isEmpty }
            check("and is not in the chat", texts().last == "> write")
            send("steer again")
            s.sendQueuedNow()
            await wait("a reply is cut short for a message") { !s.busy && texts().suffix(2) == ["> steer again", "redirected"] }
            check("without an error", !s.items.contains { if case .note(_, let t) = $0 { return t.hasPrefix("Error") }; return false })

            let before = texts()
            s.askSide("what is this?", provider: provider)
            await wait("a side question is answered") { s.side.first?.answer == "first answer" }
            s.askSide("and that?", provider: provider)
            await wait("a follow-up knows the first one") { s.side.last?.answer == "second answer" }
            s.askSide("refuse", provider: provider)
            await wait("a refused one says why") { s.side.last?.error == "not now" }
            check("the conversation does not change", texts() == before && !s.busy)
            s.stop()
            s.askSide("again", provider: provider)
            await wait("starts Claude Code when needed") { s.side.last?.answer == "second answer" }

            send("write")
            await wait("busy again") { s.busy }
            send("steer")
            s.stop()
            check("a message is kept when Claude Code ends", s.queue.count == 1 && s.queue[0].handedOver == false)
            print("QUEUE:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }

    // MARK: Tailscale / remote protocol checks

    /// Decode a Windows-shaped state and session into AppStore and check the remote-aware views,
    /// then switch back and check the local data is untouched.
    private static func runApplyStateTest() {
        let store = AppStore()
        let localProjects = store.localProjects.count
        let localSel = store.localSelection
        let pid = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let general = "00000000-0000-0000-0000-000000000001"
        let prov = UUID().uuidString
        let dateMs = Date().timeIntervalSince1970 * 1000
        let state: [String: Any] = [
            "home": "/Users/remote",
            "configDir": "/Users/remote/.claude-ds",
            "blockedCount": 3,
            "projects": [
                ["id": general, "name": "General", "path": "/Users/remote"],
                ["id": pid, "name": "RemoteProj", "path": "/Users/remote/Proj"],
            ],
            "providers": [[
                "id": prov, "name": "RemoteProvider", "baseURL": "https://api.deepseek.com/anthropic",
                "keychainService": "k", "mainModel": "deepseek-flash[1m]", "proModel": "p", "fastModel": "f",
                "mainPrice": ["cacheHit": 0.04, "input": 2.0, "output": 8.0],
                "proPrice": ["cacheHit": 0.3, "input": 9.0, "output": 27.0],
                "offPeakHalfPrice": true,
            ]],
            "activeProviderId": prov,
            "activeProviderHasKey": true,
            "prefs": ["effort": "quick", "permMode": "plan", "activeProvider": prov, "allowBypass": true,
                      "autoCompact": "250000", "textZoom": 1.0, "showInspector": true],
            "selection": ["kind": "newTask", "projectId": pid, "token": "11111111-2222-3333-4444-555555555555"],
            "selectionKey": "new:\(pid):11111111-2222-3333-4444-555555555555",
            "expanded": [general, pid],
            "sessionLists": [pid: [["id": "s1", "title": "Remote chat", "date": dateMs, "file": "/f/s1.jsonl", "size": 10, "fromClaude": false]]],
            "claudeLists": [:],
            "titling": ["s1"],
            "balances": [prov: ["text": "¥9.99", "cny": 9.99]],
            "balanceLoading": false,
            "pace": ["perDay": 1.5, "days": 4],
        ]
        store.applyRemoteState(state)
        let projectNames = store.allProjects.map(\.name).joined(separator: ",")
        let convs = store.project(UUID(uuidString: pid) ?? AppStore.general.id).map { store.conversations(in: $0.id).map(\.title) } ?? []
        print("APPLY remote:", store.isRemote, "projects:", projectNames, "effort:", store.effort.rawValue,
              "mode:", store.mode.rawValue, "bypass:", store.allowBypass, "provider:", store.activeProvider.name,
              "hasKey:", store.activeProviderHasKey, "expanded:", store.expanded.count, "convs:", convs,
              "titling:", store.titling.contains("s1"), "balance:", store.balanceInfo(for: store.activeProvider)?.text ?? "nil",
              "pace:", store.pace?.perDay ?? 0, "blocked:", store.blockedFolderCount, "autoCompact:", store.autoCompactSetting)
        let sel = store.selection
        if case .newTask(let p, _) = sel, p.uuidString == pid { print("APPLY selection: newTask ok") } else { print("APPLY selection: FAIL") }
        let proxy = store.session(for: sel ?? .newTask(project: AppStore.general.id, token: UUID()))
        store.applyRemoteSession([
            "key": "new:\(pid):11111111-2222-3333-4444-555555555555",
            "state": ["items": [["type": "user", "id": UUID().uuidString, "text": "hello", "images": [], "files": []],
                                ["type": "assistant", "id": "m1", "text": "hi"]],
                      "pending": [], "queue": [], "busy": true, "mode": "plan", "draft": "d"],
        ])
        print("APPLY session: proxy items:", proxy?.items.count ?? -1, "busy:", proxy?.busy ?? false, "draft:", proxy?.draft ?? "nil")
        // The host side still serializes THIS Mac's local state while a remote terminal is shown.
        let hostState = store.encodeStateForHost()
        let hostSession = store.hostActiveSessionPayload()
        let valid = JSONSerialization.isValidJSONObject(hostState) && JSONSerialization.isValidJSONObject(hostSession)
        print("APPLY host encode valid:", valid, "localProjects still:", store.localProjects.count)
        store.remoteMirror = nil
        store.objectWillChange.send()
        print("APPLY back local: isRemote:", store.isRemote, "projects:", store.localProjects.count, "selection back:", store.selection == localSel)
        let ok = valid && localProjects == store.localProjects.count && store.selection == localSel
        print("APPLY:", ok ? "PASS" : "FAIL")
        exit(ok ? 0 : 1)
    }

    /// Hosts the real AppStore over HTTP on 127.0.0.1 (read-only checks only) for a client test.
    private static func runHostStoreTest(_ env: [String: String]) {
        let store = AppStore()
        let port = Int(env["BACKROOM_SELFTEST_PORT"] ?? "0") ?? 0
        Task { @MainActor in
            let host = RemoteHost(
                bindAddress: "127.0.0.1", port: port,
                info: RemoteHost.Info(name: store.hostName(), os: "darwin", version: store.appVersion(),
                                      running: { store.localRunningCount() }, usage: { UsageLog.days() }),
                state: { [weak store] in await Task { @MainActor in store?.encodeStateForHost() ?? [:] }.value },
                session: { [weak store] in await Task { @MainActor in store?.hostActiveSessionPayload() ?? [:] }.value },
                dispatch: { [weak store] name, payload in
                    try await Task { @MainActor in try await store?.hostDispatch(name, payload) ?? NSNull() }.value
                })
            do {
                let bound = try host.start()
                store.attachHost(host)
                print("HOST_READY", bound.port)
                fflush(stdout)
                let runFor = Double(env["BACKROOM_SELFTEST_SECONDS"] ?? "30") ?? 30
                try? await Task.sleep(nanoseconds: UInt64(runFor * 1_000_000_000))
                host.close()
                exit(0)
            } catch {
                print("HOST_ERROR", error.localizedDescription)
                exit(1)
            }
        }
    }

    /// Tailscale status parsing and the session snapshot encode/decode round trip.
    private static func runProtocolTest() {
        let sample: [String: Any] = [
            "Self": ["HostName": "mac", "DNSName": "mac.tail.ts.net.", "OS": "macOS", "TailscaleIPs": ["fd7a::1", "100.105.193.107"]],
            "Peer": [
                "nodekey:a": ["HostName": "R7", "DNSName": "r7.tail.ts.net.", "OS": "windows", "TailscaleIPs": ["100.100.18.38", "fd7a::2"], "Online": true],
                "nodekey:b": ["HostName": "off", "OS": "linux", "TailscaleIPs": ["100.90.0.1"], "Online": false],
                "nodekey:c": ["HostName": "bad", "OS": "linux", "TailscaleIPs": [], "Online": true],
            ],
        ]
        if let st = Tailscale.parseStatus(sample) {
            print("TS self:", st.selfNode.name, st.selfNode.ip)
            print("TS peers:", st.peers.count, st.peers.map { "\($0.name):\($0.ip):\($0.online)" }.joined(separator: ","))
        } else {
            print("TS parse FAILED")
        }
        print("TS null:", Tailscale.parseStatus(nil) == nil ? "nil" : "unexpected")

        // Session snapshot round trip.
        let a = ClaudeSession(project: Project(name: "a", path: "/tmp"))
        let uid = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        a.items = [
            .user(id: uid, text: "hello", images: [Data([1, 2, 3])], files: ["/tmp/x.txt"]),
            .assistant(id: "m1", text: "hi there"),
            .tool(id: "tool1", name: "Bash", summary: "ls", result: "ok", isError: false),
            .thinking(id: "m1", text: "hmm", seconds: 2),
            .note(id: uid, text: "note"),
        ]
        ToolMeta.store["t-tool1"] = ToolMeta(kind: .run, label: "List files", detail: "$ ls")
        a.pending = [PermissionRequest(id: "req1", toolName: "Bash", detail: "$ ls", input: ["command": "ls"], suggestions: [["type": "addRules"]], reason: "why")]
        a.queue = [QueuedMessage(id: "q1", text: "later", attachments: [], queuedAt: Date(timeIntervalSince1970: 1_700_000_000))]
        a.busy = true
        a.sessionID = "sid-1"
        a.contextUsed = 12_345
        a.costCNY = 0.42
        a.mode = .plan
        a.effort = .natural
        a.draft = "draft text"
        let snap = a.hostSnapshot()
        let b = ClaudeSession(project: Project(name: "b", path: "/tmp"))
        b.applyRemoteSnapshot(snap)
        print("SNAP items:", b.items.count, "pending:", b.pending.count, "queue:", b.queue.count,
              "busy:", b.busy, "sid:", b.sessionID ?? "nil", "ctx:", b.contextUsed,
              "mode:", b.mode.rawValue, "draft:", b.draft)
        var ok = b.items.count == 5 && b.pending.count == 1 && b.queue.count == 1 && b.busy
            && b.sessionID == "sid-1" && b.contextUsed == 12_345 && b.mode == .plan && b.effort == .natural && b.draft == "draft text"
            && b.queue.first?.id == "q1" && b.pending.first?.id == "req1"
            && ToolMeta.store["t-tool1"]?.kind == .run && ToolMeta.store["t-tool1"]?.label == "List files"
        if case .user(let id, let text, let imgs, let files) = b.items[0] {
            ok = ok && id == uid && text == "hello" && imgs.count == 1 && imgs[0] == Data([1, 2, 3]) && files == ["/tmp/x.txt"]
        } else { ok = false }
        if case .tool(_, let name, _, let result, _) = b.items[2] { ok = ok && name == "Bash" && result == "ok" } else { ok = false }

        // Incremental session patch: keep items before `from`, replace the tail, update meta.
        var tail = Array(((snap["items"] as? [Any]) ?? []).dropFirst(2))
        if var tool = tail.first as? [String: Any] {
            tool["result"] = "ok2"
            tail[0] = tool
        }
        tail.append(["type": "assistant", "id": "m2", "text": "patched"])
        var meta = snap
        meta.removeValue(forKey: "items")
        meta["draft"] = "patched draft"
        let patched = b.applyRemotePatch(itemsFrom: 2, items: tail, meta: meta)
        var patchOK = patched && b.items.count == 6 && b.draft == "patched draft"
        if b.items.count == 6, case .tool(_, _, _, let result, _) = b.items[2] { patchOK = patchOK && result == "ok2" } else { patchOK = false }
        if b.items.count == 6, case .assistant(_, let text) = b.items[5] { patchOK = patchOK && text == "patched" } else { patchOK = false }
        if case .user(let id, let text, let imgs, _) = b.items[0] {
            patchOK = patchOK && id == uid && text == "hello" && imgs.count == 1
        } else { patchOK = false }
        patchOK = patchOK && !b.applyRemotePatch(itemsFrom: 99, items: [], meta: meta)
        print("PATCH items:", b.items.count, "draft:", b.draft, "rejected-bad-prefix:", !b.applyRemotePatch(itemsFrom: 99, items: [], meta: meta))
        ok = ok && patchOK

        // A stripped image (empty data) keeps a placeholder for lazy fetching.
        var stripped = snap
        if var its = stripped["items"] as? [[String: Any]], var imgs = its[0]["images"] as? [[String: Any]] {
            imgs[0]["data"] = ""
            its[0]["images"] = imgs
            stripped["items"] = its
        }
        let ph = ClaudeSession(project: Project(name: "ph", path: "/tmp"))
        ph.applyRemoteSnapshot(stripped)
        var phOK = false
        if case .user(_, _, let imgs, _) = ph.items.first { phOK = imgs.count == 1 && imgs[0].isEmpty }
        print("PLACEHOLDER image:", phOK)
        ok = ok && phOK

        // Shared daily usage: merge this machine's map with a peer's and compute one pace.
        let localDays = ["2026-12-17": 2.0, "2026-12-18": 1.0]
        let peerDays = UsageLog.parseDays(["2026-12-17": 1, "2026-12-18": 3.0, "bad": "x"])
        var merged = localDays
        for (day, cost) in peerDays ?? [:] { merged[day] = (merged[day] ?? 0) + cost }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let noon = fmt.date(from: "2026-12-18 12:00") ?? Date()
        let pace = UsageLog.dailyPace(now: noon, window: 7, days: merged)
        let wantPace = 7.0 / 1.5
        let paceOK = peerDays?.count == 2 && pace?.days == 2 && abs((pace?.perDay ?? 0) - wantPace) < 1e-9
        print("USAGE merged:", merged.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","),
              "pace:", pace?.perDay ?? 0, "days:", pace?.days ?? 0)
        ok = ok && paceOK
        print("PROTOCOL:", ok ? "PASS" : "FAIL")
        exit(ok ? 0 : 1)
    }

    /// Embedded host on 127.0.0.1 with a fake store; prints HOST_READY <port> and stays up.
    private static func runRemoteHostTest(_ env: [String: String]) {
        let box = TestBox()
        var state: [String: Any] = ["machine": "mac-host", "hello": 1, "projects": [], "providers": [], "prefs": [:]]
        var session: [String: Any] = [
            "key": "new:p:t",
            "state": ["items": [
                ["type": "note", "id": UUID().uuidString, "text": "mac"],
                ["type": "user", "id": "11111111-2222-3333-4444-555555555555", "text": "pic", "files": [],
                 "images": [["mediaType": "image/png", "data": Data([1, 2, 3]).base64EncodedString()]]],
            ], "busy": false, "pending": []],
        ]
        Task { @MainActor in
            let port = Int(env["BACKROOM_SELFTEST_PORT"] ?? "0") ?? 0
            let host = RemoteHost(
                bindAddress: env["BACKROOM_SELFTEST_BIND"] ?? "127.0.0.1",
                port: port,
                info: RemoteHost.Info(name: "mac-host", os: "darwin", version: "0.2.3", running: { 1 },
                                      usage: { ["2026-12-18": 1.5] }),
                state: { state },
                session: { session },
                dispatch: { name, payload in
                    try await MainActor.run {
                        box.calls.append(name)
                        switch name {
                        case "setEffort":
                            state["effort"] = payload ?? NSNull()
                            box.host?.broadcast(event: "state", json: state)
                            return "ok:\(payload ?? "")"
                        case "select":
                            session["key"] = "s:p:\(JSONHelp.dict(payload)?["id"] as? String ?? "x")"
                            box.host?.broadcast(event: "session", json: session)
                            return NSNull()
                        case "appendItem":
                            var st = JSONHelp.dict(session["state"]) ?? [:]
                            var items = (st["items"] as? [Any]) ?? []
                            items.append(["type": "assistant", "id": "m2", "text": "patched"])
                            st["items"] = items
                            session["state"] = st
                            box.host?.broadcast(event: "session", json: session)
                            return NSNull()
                        case "send":
                            return NSNull()
                        case "shareUsage":
                            let d = JSONHelp.dict(payload)
                            return ["merged": JSONHelp.str(d?["id"]) ?? "",
                                    "days": UsageLog.parseDays(d?["days"]) ?? [:]]
                        case "echo":
                            return payload
                        case "fail":
                            throw BridgeError("nope")
                        default:
                            throw BridgeError("Unknown action: \(name)")
                        }
                    }
                })
            box.host = host
            do {
                let bound = try host.start()
                print("HOST_READY", bound.port)
                fflush(stdout)
                let runFor = Double(env["BACKROOM_SELFTEST_SECONDS"] ?? "30") ?? 30
                try? await Task.sleep(nanoseconds: UInt64(runFor * 1_000_000_000))
                host.close()
                exit(0)
            } catch {
                print("HOST_ERROR", error.localizedDescription)
                exit(1)
            }
        }
    }

    /// Connects to a running host (Mac or Windows line) and prints the results of a few checks.
    private static func runRemoteClientTest(_ env: [String: String]) {
        let target = env["BACKROOM_SELFTEST_REMOTE_CLIENT"] ?? ""
        let parts = target.split(separator: ":").map(String.init)
        Task { @MainActor in
            guard parts.count == 2, let port = Int(parts[1]) else { print("BAD_TARGET"); exit(2) }
            let ip = parts[0]
            let ping = await RemoteClient.ping(ip: ip, port: port)
            print("PING:", ping?["app"] ?? "nil", "running:", ping?["running"] ?? "nil",
                  "usage:", UsageLog.parseDays(ping?["usage"]) ?? [:])
            let client = RemoteClient(id: ip, ip: ip, port: port, name: "test-host")
            let box = TestBox()
            client.onState = { s in box.states.append(s) }
            client.onSession = { s in box.sessions.append(s) }
            client.start()
            do {
                try await client.waitOnline(timeout: 6)
                print("ONLINE state_keys:", (client.lastState?.keys.sorted() ?? []).joined(separator: ","))
                print("FIRST_SESSION key:", client.lastSession?["key"] ?? "nil")
                let r = try await client.rpc("setEffort", "quick")
                print("RPC setEffort:", r ?? "nil")
                try? await Task.sleep(nanoseconds: 500_000_000)
                print("STATE effort:", client.lastState?["effort"] ?? "nil", "states:", box.states.count)
                _ = try await client.rpc("select", ["id": "two"])
                try? await Task.sleep(nanoseconds: 500_000_000)
                print("SESSION key:", client.lastSession?["key"] ?? "nil")
                if env["BACKROOM_SELFTEST_CLIENT_UPLOAD"] != nil {
                    let b64 = Data("attachment body".utf8).base64EncodedString()
                    let res = try await client.rpc("send", ["text": "hi", "attachments": [["name": "notes.txt", "isImage": false, "upload": b64]]])
                    print("RPC send:", res ?? "nil")
                }
                if env["BACKROOM_SELFTEST_CLIENT_USAGE"] != nil {
                    let res = try await client.rpc("shareUsage", ["id": "100.105.193.107", "days": ["2026-12-18": 2.0]])
                    print("RPC shareUsage:", res ?? "nil")
                }
                if env["BACKROOM_SELFTEST_CLIENT_PATCH"] != nil {
                    _ = try await client.rpc("appendItem", nil)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    let items = (client.lastSession?["items"] as? [Any])?.count ?? -1
                    print("PATCH lastSession itemsFrom:", client.lastSession?["itemsFrom"] ?? "nil", "items:", items,
                          "sessions:", box.sessions.count)
                }
                do {
                    _ = try await client.rpc("fail", nil)
                    print("RPC fail: unexpected ok")
                } catch {
                    print("RPC fail:", error.localizedDescription)
                }
            } catch {
                print("CONNECT_ERROR:", error.localizedDescription)
            }
            client.stop()
            exit(0)
        }
    }
}
