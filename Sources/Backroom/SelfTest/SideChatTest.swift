import Foundation

extension SelfTest {
    /// Side chat keeps one thread per conversation and task in backroom-side-chats.json (self-test
    /// folder here): a corrupt file is kept aside, history goes along to a new process, and the thread
    /// goes when its conversation or task is removed.
    static func runSideChatTest(_ dir: String) {
        let check = Checks("SIDE_CHAT")
        let fm = FileManager.default
        fakeClaude(dir, "side", #"""
        #!/bin/sh
        if [ "$1" = "--help" ]; then echo "  --replay-user-messages  x"; exit 0; fi
        while read -r line; do
          case "$line" in
          *side_question*)
            r=$(printf '%s' "$line" | sed -E 's/.*"request_id":"([^"]*)".*/\1/')
            n=$(printf '%s' "$line" | grep -o '"question"' | wc -l | tr -d ' ')
            printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{"response":"a-%s","synthetic":false}}}\n' "$r" "$n"
            ;;
          esac
        done
        """#)
        ClaudeFlags.probe(dir + "/fake-claude-side.sh", path: "/bin:/usr/bin")
        let path = SideChatStore.file
        check("threads are saved in this run's folder", path.hasPrefix(dir) && path.hasSuffix("/backroom-side-chats.json"), path)
        try? fm.removeItem(atPath: path)
        try? fm.createDirectory(atPath: dir + "/proj", withIntermediateDirectories: true)

        // A file that cannot be read is kept beside it, never overwritten.
        SafeFile.write(Data("{not json".utf8), to: path)
        check("a corrupt file reads as no threads", SideChatStore.load().isEmpty)
        let aside = ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
            .first { $0.hasPrefix("backroom-side-chats.json.unreadable-") }
        let asideText = aside.flatMap { fm.contents(atPath: dir + "/" + $0) }.map { String(decoding: $0, as: UTF8.self) }
        check("the corrupt file is kept aside", aside != nil && asideText == "{not json", "\(aside ?? "nil")")
        let key1 = SideChatKey.conversation("S1")
        let q = SideQuestion(id: "q1", question: "first", answer: "a-1")
        SideChatStore.save([key1: [q, SideQuestion(question: "still waiting")]])
        check("only answered questions are saved", SideChatStore.load() == [key1: [q]], "\(SideChatStore.load())")
        check("the kept-aside file is never overwritten",
              aside.map { fm.contents(atPath: dir + "/" + $0).map { String(decoding: $0, as: UTF8.self) } } == "{not json")

        try? fm.removeItem(atPath: path)
        let store = AppStore()
        let p = Project(name: "side", path: dir + "/proj")
        store.projects = [p]
        store.providers = [fakeProvider]
        store.activeProvider = fakeProvider

        Task { @MainActor in
            let s = ClaudeSession(project: p)
            s.sessionID = "S1"
            store.attachSide(s, key: key1)
            check("a new conversation starts with no thread", s.side.isEmpty && store.sideChats.isEmpty)
            s.askSide("one", provider: fakeProvider)
            await wait(10) { s.side.first?.answer == "a-1" }
            check("an answer is kept in its thread", s.side.map(\.answer) == ["a-1"], "\(s.side)")
            s.askSide("two", provider: fakeProvider)
            await wait(10) { s.side.last?.answer == "a-2" }
            check("a follow-up sends the thread's history", s.side.map(\.answer) == ["a-1", "a-2"], "\(s.side)")
            check("the thread is on disk", SideChatStore.load()[key1]?.map(\.answer) == ["a-1", "a-2"])
            check("nothing entered the main conversation", s.items.isEmpty && !s.busy)
            s.stop()

            // A new session for the same conversation gets its thread back.
            let s2 = ClaudeSession(project: p)
            s2.sessionID = "S1"
            store.attachSide(s2, key: key1)
            check("a conversation opens its own thread", s2.side.map(\.answer) == ["a-1", "a-2"])
            s2.askSide("three", provider: fakeProvider)
            await wait(10) { s2.side.last?.answer == "a-3" }
            check("the saved history goes to a new process", s2.side.last?.answer == "a-3", "\(s2.side)")
            s2.stop()

            let s3 = ClaudeSession(project: p)
            s3.sessionID = "S2"
            store.attachSide(s3, key: SideChatKey.conversation("S2"))
            check("another conversation has its own empty thread", s3.side.isEmpty)
            store.storeSide([SideQuestion(id: "x", question: "q", answer: "a")], for: SideChatKey.conversation("S2"))
            check("each conversation is saved under its own key",
                  SideChatStore.load()[SideChatKey.conversation("S2")]?.count == 1
                  && SideChatStore.load()[key1]?.count == 3)

            s2.clearSide()
            check("Clear removes the thread from the file",
                  s2.side.isEmpty && SideChatStore.load()[key1] == nil && store.sideChats[key1] == nil)

            // A conversation that is removed takes its thread with it.
            store.sessions[.session(project: p.id, id: "S2")] = s3
            store.removeSideThread(SideChatKey.conversation("S2"))
            check("removing a conversation's thread also clears the open session",
                  s3.side.isEmpty && SideChatStore.load()[SideChatKey.conversation("S2")] == nil)

            // A task has its own thread; forgetting the task removes it.
            var task = WorkTask(projectID: p.id, title: "a task", request: "do it", projectPath: p.path, repo: p.path,
                                subdir: "", baseBranch: "main", branch: "backroom/t", worktree: dir + "/wt",
                                effort: Effort.natural.rawValue)
            task.phase = .merged
            task.closedAt = Date()
            store.allTasks = [task]
            let taskKey = SideChatKey.task(task.id)
            store.storeSide([SideQuestion(id: "tq", question: "about the task", answer: "yes")], for: taskKey)
            check("a task thread is saved under the task", SideChatStore.load()[taskKey]?.count == 1)
            store.forgetTask(task.id)
            check("forgetting the task removes its thread",
                  store.task(task.id) == nil && store.sideChats[taskKey] == nil && SideChatStore.load()[taskKey] == nil)
            check.finish()
        }
    }
}
