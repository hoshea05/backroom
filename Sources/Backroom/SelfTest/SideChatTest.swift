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

        // A path that exists but cannot be read at all is also kept aside, never overwritten.
        try? fm.removeItem(atPath: path)
        try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        let beforeAside = Set((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
        check("an existing unreadable file reads as no threads", SideChatStore.load().isEmpty)
        let afterAside = Set((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
        check("the unreadable file is kept aside and its path is free",
              afterAside.subtracting(beforeAside).contains { $0.hasPrefix("backroom-side-chats.json.unreadable-") }
              && !fm.fileExists(atPath: path))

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

            // Side chat is only offered where the task's conversation is on screen.
            let wt = dir + "/wt2"
            try? fm.createDirectory(atPath: wt, withIntermediateDirectories: true)
            try? "gitdir: x".write(toFile: wt + "/.git", atomically: true, encoding: .utf8)
            func makeTask(_ title: String, worktree: String, phase: WorkTask.Phase = .active) -> WorkTask {
                var t = WorkTask(projectID: p.id, title: title, request: "do it", projectPath: p.path, repo: p.path,
                                 subdir: "", baseBranch: "main", branch: "backroom/" + title, worktree: worktree,
                                 effort: Effort.natural.rawValue)
                t.phase = phase
                return t
            }
            var activeTask = makeTask("active", worktree: wt)
            activeTask.phase = .active
            var queuedTask = makeTask("queued", worktree: wt)
            queuedTask.phase = .active
            queuedTask.queued = true
            let setupTask = makeTask("setup", worktree: wt, phase: .setup)
            let closedTask = makeTask("closed", worktree: wt, phase: .merged)
            store.allTasks += [activeTask, queuedTask, setupTask, closedTask]
            let activeSel = Selection.task(project: p.id, id: activeTask.id)
            check("an active task with a worktree offers side chat", store.hasSideChat(activeSel) && store.taskShowsChat(activeTask.id))
            check("queued, setup and closed tasks offer no side chat",
                  !store.hasSideChat(.task(project: p.id, id: queuedTask.id))
                  && !store.hasSideChat(.task(project: p.id, id: setupTask.id))
                  && !store.hasSideChat(.task(project: p.id, id: closedTask.id)))

            store.selection = .session(project: p.id, id: "S9")
            store.sideChatOpen = true
            store.selection = .home(project: p.id)
            check("switching to the project page closes side chat", !store.sideChatOpen)
            store.selection = .session(project: p.id, id: "S9")
            store.sideChatOpen = true
            store.selection = .board(project: p.id)
            check("switching to the board closes side chat", !store.sideChatOpen)
            store.selection = .session(project: p.id, id: "S9")
            store.sideChatOpen = true
            store.selection = .task(project: p.id, id: closedTask.id)
            check("switching to a closed task closes side chat", !store.sideChatOpen)
            store.toggleSideChat()
            check("⌘; does nothing on a closed task", !store.sideChatOpen)
            store.openSideChat(activeSel)
            check("the active task opens its side chat", store.selection == activeSel && store.sideChatOpen)
            store.openSideChat(.task(project: p.id, id: closedTask.id))
            check("a closed task cannot open side chat", store.selection == activeSel && store.sideChatOpen)

            // A read-only Claude Code row never starts a process or becomes an editable conversation.
            let info = SessionInfo(id: "CL1", title: "from claude", date: Date(), file: dir + "/claude-CL1.jsonl")
            try? "".write(toFile: info.file, atomically: true, encoding: .utf8)
            store.claudeLists[p.id] = [info]
            let claudeSel = Selection.claude(project: p.id, file: info.file)
            check("side chat is not offered on a read-only Claude Code row", !store.hasSideChat(claudeSel))
            store.selection = claudeSel
            check("switching to a read-only Claude Code row closes side chat", !store.sideChatOpen)
            let imported = store.session(for: claudeSel)
            check("a Claude Code row is marked read-only", imported?.imported == true)
            imported?.askSide("a side question", provider: fakeProvider)
            check("asking on the side of a read-only Claude Code row starts nothing",
                  imported?.side.isEmpty == true && imported?.running == false && imported?.items.isEmpty == true)
            imported?.handle(["type": "system", "subtype": "init", "session_id": "CL1"])
            check("a Claude Code row keeps its selection and does not become a Backroom conversation",
                  store.selection == claudeSel && store.sessions[claudeSel] === imported
                  && store.sessions[.session(project: p.id, id: "CL1")] == nil)

            // Removing a project removes the side-chat threads of its tasks and conversations.
            let q = Project(name: "gone", path: dir + "/gone")
            try? fm.createDirectory(atPath: q.path, withIntermediateDirectories: true)
            store.projects.append(q)
            var goneTask = WorkTask(projectID: q.id, title: "gone task", request: "do it", projectPath: q.path, repo: q.path,
                                    subdir: "", baseBranch: "main", branch: "backroom/gone", worktree: dir + "/qwt",
                                    effort: Effort.natural.rawValue)
            goneTask.phase = .merged
            store.allTasks.append(goneTask)
            store.sessionLists[q.id] = [SessionInfo(id: "QS1", title: "a", date: Date(), file: dir + "/QS1.jsonl")]
            store.claudeLists[q.id] = [SessionInfo(id: "QC1", title: "b", date: Date(), file: dir + "/QC1.jsonl", fromClaude: true)]
            store.projects[store.projects.count - 1].triageSession = "QT1"
            let keptKey = SideChatKey.conversation("KEEP")
            let qKeys = [SideChatKey.task(goneTask.id), SideChatKey.conversation("QS1"),
                         SideChatKey.conversation("QC1"), SideChatKey.conversation("QT1")]
            for k in qKeys + [keptKey] {
                store.storeSide([SideQuestion(id: k, question: "q", answer: "a")], for: k)
            }
            store.removeProject(q.id)
            let saved = SideChatStore.load()
            check("removing a project removes its tasks' and conversations' side threads",
                  store.task(goneTask.id) == nil && store.project(q.id) == nil
                  && qKeys.allSatisfy { store.sideChats[$0] == nil && saved[$0] == nil }
                  && saved[keptKey]?.count == 1)
            check.finish()
        }
    }
}
