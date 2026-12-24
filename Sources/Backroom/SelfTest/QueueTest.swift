import Foundation

extension SelfTest {
    static func runQueueTest(_ dir: String) {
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
}
