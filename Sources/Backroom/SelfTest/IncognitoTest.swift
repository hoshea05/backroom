import SwiftUI
import AppKit

extension SelfTest {
    /// An incognito session with a fake Claude Code that writes down how it was started: it must run
    /// without saving, leave nothing behind when it ends, stay on this Mac, and still be charged.
    static func runIncognitoTest(_ dir: String) {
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
                guard case .incognito(let token)? = store.selection, let s = store.session(for: .incognito(token: token)) else { return nil }
                s.judgeDepth = nil   // it would call the provider
                return (token, s)
            }
            store.newTask(in: store.projects.first?.id ?? AppStore.general.id)
            guard let (token, s) = open(), let files = s.incognito else { print("INCOGNITO: FAIL no session"); exit(1) }
            check("runs in General", store.page == AppStore.general.id && s.project.path == Paths.home)
            let sel = Selection.incognito(token: token)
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
            store.selection = sel
            let mine = files.pictureFolder().path, others = store.session(for: .incognito(token: second))?.incognito?.pictureFolder().path ?? ""
            let ending = store.endIncognito(token)
            check("gone at once", store.incognito == [second] && store.sessions[sel] == nil && store.selection != sel
                  && store.selection?.projectID == AppStore.general.id)
            check("cannot be opened again", store.session(for: sel) == nil)
            await ending.value
            check("the turn it was in is charged", s.tokensIn == 4_000_000, "\(s.tokensIn)")
            check("its process and messages are gone", !s.running && s.items.isEmpty)
            check("its files are gone", !fm.fileExists(atPath: files.folder) && !fm.fileExists(atPath: long))
            check("pictures go with their own session", !fm.fileExists(atPath: mine) && fm.fileExists(atPath: others), others)
            check("files of saved conversations stay", fm.fileExists(atPath: saved))
            try? fm.removeItem(atPath: project)
            await store.endIncognito(second).value
            check("none left", store.incognito.isEmpty)
            print("INCOGNITO:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }
}
