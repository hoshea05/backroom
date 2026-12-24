import Foundation

extension SelfTest {
    /// Every turn is charged once: in a new conversation, after an app restart, after a settings
    /// change, and when the process before was stopped or killed during a turn.
    static func runCostTest(_ dir: String) {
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
            await wait(10) { !again.loading }
            await turn(again, Effort.allCases[0])
            check("the same conversation after an app restart", again.tokensIn, 1_000_000)
            again.stop()
            print("COST RESULT:", failed ? "FAIL" : "ok")
            exit(failed ? 1 : 0)
        }
    }
}
