import Foundation

extension SelfTest {
    /// Runs a fake `claude` that speaks `--include-partial-messages`: the reply must appear in
    /// growing pieces and end with the exact final text (no duplicated blocks).
    static func runStreamTest(_ dir: String) {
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
}
