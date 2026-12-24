import Foundation

extension SelfTest {
    /// What a conversation does when Claude Code misbehaves, and what must not hold up the window.
    static func runSessionTest(_ dir: String) {
        let check = Checks("SESSION")
        // Writes down what it gets; "die" kills it in the middle of a turn, "leave" ends it well.
        fakeClaude(dir, "session", #"""
        #!/bin/sh
        [ "$1" = "--help" ] && exit 0
        echo start >> "$0.starts"
        printf '{"type":"system","subtype":"init","session_id":"SESSION-TEST","slash_commands":[]}\n'
        while read -r line; do
          printf '%.200s\n' "$line" >> "$0.in"
          case "$line" in
          *die*) printf 'Fehler: die Datei fehlt, 找不到文件' >&2; sleep 0.3; kill -9 $$;;
          *refused*) printf '{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No such model"]}\n';;
          *leave*) exit 0;;
          *hold*) ;;
          *) printf '{"type":"assistant","message":{"id":"m","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":1}}}\n{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}\n';;
          esac
        done
        """#)
        let script = dir + "/fake-claude-session.sh"
        func lines(_ file: String) -> [String] {
            ((try? String(contentsOfFile: script + file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func notes(_ s: ClaudeSession) -> String {
            s.items.compactMap { if case .note(_, let t) = $0 { return t }; return nil }.joined(separator: " | ")
        }

        // A saved conversation shows everything the owner wrote.
        let file = dir + "/saved.jsonl"
        let saved = ["<div> is not centered", "<task-notification>x</task-notification>", "<command-name>/compact</command-name>", "thanks"]
            .map { "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"\($0)\"}}" }
        try? (saved.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)

        Task { @MainActor in
            let old = ClaudeSession(project: Project(name: "s", path: dir), resume: SessionInfo(id: "saved", title: "", date: Date(), file: file))
            check("nothing is sent while it is read", old.loading && !old.send("early", effort: .natural, provider: fakeProvider))
            await wait(10) { !old.loading }
            let shown = old.items.compactMap { if case .user(_, let t, _, _) = $0 { return t }; return nil }
            check("messages that start with a tag are shown", shown == ["<div> is not centered", "thanks"], "\(shown)")

            let s = ClaudeSession(project: Project(name: "s", path: dir))
            s.sendConfig = { (effort: .natural, provider: fakeProvider) }
            s.interrupt()
            s.send("one", effort: .natural, provider: fakeProvider)
            await wait(10) { !s.busy }
            check("Stop at rest does not spoil the next turn", s.turnOutcome == .finished && !notes(s).contains("Stopped"), notes(s))

            var broken = 0
            s.onBroken = { broken += 1 }
            s.send("die", effort: .natural, provider: fakeProvider)
            await wait(10) { !s.running }
            check("a killed Claude Code is reported", notes(s).contains("stopped in the middle") && broken == 1, notes(s))
            check("its last words too", notes(s).contains("找不到文件"), notes(s))
            s.send("two", effort: .natural, provider: fakeProvider)
            await wait(10) { !s.busy }
            check("and it goes on", s.running && lines(".starts").count == 2, "\(lines(".starts").count)")

            s.send("refused", effort: .natural, provider: fakeProvider)
            await wait(10) { !s.busy }
            check("says why a turn did not start", notes(s).contains("Error: No such model") && s.turnOutcome == .failed, notes(s))

            // Messages of Backroom's own in the queue.
            s.send("hold", effort: .natural, provider: fakeProvider, stretch: .next)
            s.send("later", effort: .natural, provider: fakeProvider, stretch: .next)
            check("a waiting message knows who it is from", s.queue.first?.stretch == .next)
            s.stop()
            check("Stop ends it", !s.running && !s.busy)

            // Something big must not hold up the window while Claude Code starts.
            let big = Attachment(name: "big", data: Data(count: 6_000_000), mediaType: "image/png")
            let started = Date()
            s.queue = []
            s.send("look", images: [big], effort: .natural, provider: fakeProvider)
            let took = Date().timeIntervalSince(started)
            await wait(30) { !s.busy }
            check("a picture is sent beside the window", took < 0.5 && s.turnOutcome == .finished, "\(took) s")

            // A conversation at rest gives its memory back and goes on later.
            let store = AppStore()
            let key = Selection.session(project: AppStore.general.id, id: "SESSION-TEST")
            store.sessions[key] = s
            store.newTask(in: AppStore.general.id)
            store.stopIdle(Date().addingTimeInterval(-60))
            check("used lately: stays", s.running)
            store.stopIdle(Date().addingTimeInterval(1))
            check("at rest: stopped", !s.running && store.sessions[key] === s)
            s.send("three", effort: .natural, provider: fakeProvider)
            await wait(10) { !s.busy }
            check("and goes on", s.running && s.turnOutcome == .finished)
            s.send("hold", effort: .natural, provider: fakeProvider)
            store.stopIdle(Date().addingTimeInterval(1))
            check("at work: not stopped", s.running && s.busy && store.workingCount == 1)
            ClaudeSession.stopAll()
            check("quitting ends all", !s.running && ClaudeSession.live.allObjects.allSatisfy { !$0.running })
            check.finish()
        }
    }
}
