import SwiftUI
import AppKit

extension SelfTest {
    /// The project's chat turns a request into tasks, hears how they ended, sends one back, and the
    /// next one starts after the merge. With BACKROOM_SELFTEST_OUT=<folder> the window is drawn.
    static func runDispatchTest(_ dir: String) {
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

        {"tasks": [{"title": "Show project setup", "request": "Show the setup.\\n```\\nkeep this\\n```", "role": "nobody", "model": "pro"},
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
        func fenced(_ json: String) -> String { Dispatch.fence + "\n" + json + "\n```" }
        check("usual slips in a block are mended",
              Dispatch.parse(fenced(#"{"tasks": [{"title": "Tabs", "request": "The "Later" tab\_bar: say "done", then stop."}]}]}"#))?.tasks.first?.request == nil
              && Dispatch.parse(fenced(#"{"tasks": [{"title": "Tabs", "request": "The "Later" tab\_bar."}]}]}"#))?.tasks.first?.request == #"The "Later" tab\_bar."#
              && Dispatch.parse(fenced("{\"tasks\": [{\"title\": \"Two\", \"request\": \"One\nline\"}]};"))?.tasks.first?.request == "One\nline",
              "\(String(describing: Dispatch.parse(fenced(#"{"tasks": [{"title": "Tabs", "request": "The "Later" tab\_bar."}]}]}"#))))")
        check("one that cannot be read is noticed", Dispatch.isBroken(fenced("{oops")) && !Dispatch.isBroken(fenced("{\"stop\": []}")) && !Dispatch.isBroken("hello"))
        let more = Dispatch.parse(fenced(##"{"stop": ["#3"], "forget": "Old rule.", "tasks": [{"title": "标题", "request": "x", "commit": "Fix the title"}]}"##))
        check("stop, forget and the line for the history are read", more?.stop == ["#3"] && more?.forget == ["Old rule."] && more?.tasks.first?.commit == "Fix the title")
        let changes = TaskChanges(files: [.init(path: "a.swift", added: 1, lines: [.init(id: 0, kind: .added, old: nil, new: 1, text: "let a = 1")]),
                                          .init(path: "b.swift", added: 900, lines: (0..<900).map { .init(id: $0, kind: .added, old: nil, new: $0, text: "line \($0) of a long file") }),
                                          .init(path: "c.swift", added: 1)])
        let shown = changes.excerpt(perFile: 1000, total: 900)
        check("a report holds the changes, cut where they are long", shown.contains("+ let a = 1") && shown.contains("cut here") && shown.contains("yourself: c.swift") && shown.count < 1300, shown)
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
        answer("马上。\n\n" + Dispatch.fence + "\n{\"tasks\": [{\"title\": \"Picture work\" \"request\"}]}\n```", "broken")
        answer("马上。\n\n" + Dispatch.fence + "\n{\"tasks\": [{\"title\": \"Picture work\", \"request\": \"Make it like the picture.\", \"commit\": \"Match the picture\"}]}\n```", "again")
        answer("停了。\n\n" + Dispatch.fence + "\n{\"stop\": [\"Hold me\", \"Nothing\"], \"forget\": [\"Never touch main.\"], \"notes\": [\"Newer rule.\"]}\n```", "hold")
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
            *backroom-again*) cat ../again.json;;
            *LIKE-THIS*) cat ../broken.json;;
            *HOLD-IT*) cat ../hold.json;;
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
        store.providers = [Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                         mainModel: "fake", proModel: "", fastModel: "")]
        let project = Project(name: "Backroom", path: main)
        store.projects = [project]
        store.reportDelay = 0.3
        let id = project.id
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 20 { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        func named(_ title: String) -> WorkTask? { store.allTasks.first { $0.title == title } }
        func draw(_ name: String, width: CGFloat = 1440) {
            guard let out = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"] else { return }
            for dark in [true, false] {
                let window = ContentView().environmentObject(store).ui(13).frame(width: width, height: 780)
                snapshot(window, out + "/\(name)-\(dark ? "dark" : "light").png", dark: dark)
            }
        }

        Task { @MainActor in
            // Lanes, the one card above the input and the one-line progress of a row.
            func laneTask(_ title: String, _ request: String) -> WorkTask {
                WorkTask(projectID: id, title: title, request: request, projectPath: main, repo: main, subdir: "",
                         baseBranch: "trunk", branch: "backroom/" + UUID().uuidString.prefix(6).lowercased(),
                         worktree: root + "/wt-" + UUID().uuidString, effort: Effort.natural.rawValue)
            }
            var needTask = laneTask("Fix the road", "Fix the north road")
            let readyTask = laneTask("Build the map", "Build the map"),
                workingTask = laneTask("Draft", "Draft"),
                queuedTask = laneTask("Later work", "Later work")
            var closedTask = laneTask("Merged road", "Merged road\nsecond line")
            closedTask.phase = .merged
            closedTask.lastWords = "**Done**: merged the road."
            needTask.lastWords = "**Done**: fixed the north road.\nA second line."
            store.allTasks += [needTask, readyTask, workingTask, queuedTask, closedTask]
            store.taskStates[needTask.id] = .needsYou
            store.taskStates[readyTask.id] = .ready
            store.taskStates[workingTask.id] = .working
            store.taskStates[queuedTask.id] = .waiting
            let lanes = store.taskLanes(in: id)
            check("tasks split into needs-you, working and next lanes",
                  lanes.needsYou.map(\.id) == [needTask.id, readyTask.id]
                  && lanes.working.map(\.id) == [workingTask.id]
                  && lanes.next.map(\.id) == [queuedTask.id],
                  "\(lanes.needsYou.map(\.title)) / \(lanes.working.map(\.title)) / \(lanes.next.map(\.title))")
            let groups = ThreadGroup.all(store.boardRows(id), lanes: lanes)
            check("the list shows the same groups, a question before finished work",
                  groups.map(\.name) == ["Needs you", "Working", "Next", "Done"] && groups[0].rows.map(\.title) == ["Fix the road", "Build the map"]
                  && groups.map(\.folds) == [false, false, false, true], "\(groups.map { "\($0.name): \($0.rows.map(\.title))" })")
            store.ownerSeen[id] = Date()
            check("a thread says what it waits for or does",
                  store.threadLine(queuedTask, state: .waiting).hasPrefix("Starts when") && store.threadLine(workingTask, state: .working) == "Just started."
                  && store.threadLine(closedTask, state: .merged) == "Merged into trunk",
                  "\(store.threadLine(queuedTask, state: .waiting)) / \(store.threadLine(workingTask, state: .working))")
            store.ownerSeen[id] = nil
            // A thread opens beside the chat and goes back to where it was opened.
            store.openChat(id)
            store.selection = .task(project: id, id: readyTask.id)
            check("a thread stays beside the chat", store.isThread(store.selection) && !store.threadFromBoard)
            store.threadFull = true
            store.closeThread()
            check("and closes to the list", store.selection.map { store.isTriage($0) } == true && !store.threadFull)
            store.selection = .board(project: id)
            store.selection = .task(project: id, id: readyTask.id)
            store.selection = .task(project: id, id: queuedTask.id)
            store.closeThread()
            check("one opened on the board goes back to the board", store.selection == .board(project: id))
            check("its conversations take the main place in General",
                  !store.isThread(.newTask(project: AppStore.general.id, token: UUID())) && !store.isThread(.home(project: id)))
            layoutChecks { check($0, $1, $2) }
            askChecks { check($0, $1, $2) }
            store.taskStates[needTask.id] = .needsYou
            check("a row shows one plain line of the latest progress",
                  store.taskRowLine(needTask) == "Done: fixed the north road.", store.taskRowLine(needTask))
            check("without progress the row shows no line", store.taskRowLine(workingTask).isEmpty, store.taskRowLine(workingTask))
            check("a closed task's row shows no progress line", store.taskRowLine(closedTask).isEmpty, store.taskRowLine(closedTask))
            check("the card shows what the task needs when it has no progress yet",
                  store.taskCardLine(workingTask, state: .needsYou) == "It has a question for you."
                  && store.taskCardLine(workingTask, state: .ready) == "Its work is ready for you."
                  && store.taskCardLine(workingTask, state: .interrupted) == "It was stopped in the middle of its work."
                  && store.taskCardLine(workingTask, state: .setupFailed) == "Setting it up failed.",
                  store.taskCardLine(workingTask, state: .needsYou))
            check("the task's question wins over old progress on the card",
                  store.taskCardLine(needTask, state: .needsYou) == "It has a question for you.", store.taskCardLine(needTask, state: .needsYou))
            check("a stopped turn wins over old progress on the card",
                  store.taskCardLine(needTask, state: .interrupted) == "It was stopped in the middle of its work.")
            var failedTask = workingTask
            failedTask.lastWords = "Old progress."
            failedTask.setupError = "The setup command failed (exit 1): npm ci"
            check("a failed setup shows its error before old progress",
                  store.taskCardLine(failedTask, state: .setupFailed) == "The setup command failed (exit 1): npm ci",
                  store.taskCardLine(failedTask, state: .setupFailed))
            failedTask.setupError = nil
            check("without the error the card says setup failed",
                  store.taskCardLine(failedTask, state: .setupFailed) == "Setting it up failed.")
            var planTask = laneTask("Plan road", "Plan road")
            planTask.lastWords = "Old progress."
            planTask.plan = TaskPlan(parts: [.init(title: "a"), .init(title: "b")])
            check("a waiting plan wins over old progress on the card",
                  store.taskCardLine(planTask, state: .ready) == "Its plan waits for you.",
                  store.taskCardLine(planTask, state: .ready))
            var changedTask = laneTask("Changed road", "Changed road")
            store.taskChanges[changedTask.id] = TaskChanges(files: [.init(path: "a.txt", added: 3, deleted: 1),
                                                                     .init(path: "b.txt", added: 2, deleted: 0)])
            check("a ready card shows the change summary",
                  store.taskCardLine(changedTask, state: .ready) == "2 files changed, +5 −1",
                  store.taskCardLine(changedTask, state: .ready))
            changedTask.lastWords = "Done: changed the road."
            check("a ready card shows progress and the change summary",
                  store.taskCardLine(changedTask, state: .ready) == "Done: changed the road.\n2 files changed, +5 −1",
                  store.taskCardLine(changedTask, state: .ready))
            store.taskChanges[changedTask.id] = TaskChanges()
            check("a ready card with no changed files says so",
                  store.taskCardLine(changedTask, state: .ready) == "Done: changed the road.\nNo files changed.",
                  store.taskCardLine(changedTask, state: .ready))
            let made = [needTask.id, readyTask.id, workingTask.id, queuedTask.id, closedTask.id]
            store.allTasks.removeAll { made.contains($0.id) }
            for t in made { store.taskStates[t] = nil }
            store.taskChanges[changedTask.id] = nil

            store.openChat(id)
            draw("1-empty")
            store.openChat(id, message: "先把项目设置那块做好，再加上笔记，你去负责一下吧。")
            await wait("two tasks are handed out") { store.allTasks.count == 2 }
            check("the chat stays open", store.selection.map { store.isTriage($0) } == true)
            check("an unknown role is the coder", named("Show project setup")?.agentRole == .coder)
            check("Triage can assign Pro to a complex task", named("Show project setup")?.modelChoice == .pro
                  && named("Add project notes")?.modelChoice == .auto)
            if let first = named("Show project setup") {
                store.setTaskModel(first.id, to: .main)
                check("the owner can change a task's model", named("Show project setup")?.modelChoice == .main)
                store.setTaskModel(first.id, to: .pro)
            }
            check("the second one waits for the first", named("Add project notes").map { store.taskState($0) } == .waiting
                  && named("Add project notes").map { store.blockers($0).map(\.title) } == ["Show project setup"])
            check("the note is kept", store.teams[id]?.notes == "Never touch main.")
            draw("2-working")
            await wait("the chat hears of it and sends it back once") { named("Show project setup")?.sentBack == 1 }
            await wait("and hears again") { read(log).components(separatedBy: "<backroom-report>").count - 1 == 2 }
            let chat = store.session(for: store.chatSelection(id))
            await wait("then it is quiet") { chat?.busy == false }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            check("one report for each end", read(log).components(separatedBy: "<backroom-report>").count - 1 == 2 && store.reports[id] == nil)
            check("a report is not a message of the owner", chat?.items.filter { if case .user = $0 { return true }; return false }.count == 1)
            check("the chat knows the open tasks", read(log).contains("Open tasks now:") && read(log).contains("Ready for you"))
            check("the owner's words arrive as they are", named("Show project setup").map { read($0.workdir + "/work.txt").contains("Add a title.") } == true)
            check("what it did is remembered", named("Show project setup")?.lastWords?.hasPrefix("The project page") == true)
            check("it still waits for the merge", named("Add project notes")?.queued == true)
            draw("3-ready")
            draw("3-narrow", width: 820)

            guard let first = named("Show project setup") else { check("first", false); exit(1) }
            store.selection = .task(project: id, id: first.id)
            draw("5-task")
            do {
                let outcome = try await store.mergeTask(first.id, message: "Show project setup")
                check("merged", store.task(first.id)?.phase == .merged, "\(outcome)")
            } catch { check("merged", false, error.localizedDescription) }
            await wait("the next one starts") { named("Add project notes")?.queued == nil }
            await wait("and ends") { named("Add project notes").map { store.taskState($0) } == .ready }
            check("from what was merged", named("Add project notes").map { fm.fileExists(atPath: $0.workdir + "/work.txt") } == true)
            store.selection = .home(project: id)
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

            // A block that cannot be read is asked for again, and the owner's words and picture reach the task.
            let dot = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
            if let chat, let picture = ComposerField.Coordinator.attachment(dot, name: "dot"), let provider = chat.sendConfig?()?.provider {
                await wait("the chat is free") { !chat.isThinking }
                chat.send("LIKE-THIS 照这张图改。", images: [picture], effort: .natural, provider: provider)
                await wait("a broken block is written again") { named("Picture work") != nil }
                let t = named("Picture work")
                check("the owner's words go with it", t?.request.contains("> LIKE-THIS 照这张图改。") == true, t?.request ?? "")
                check("and the picture is kept for it", t?.pictures?.count == 1 && t?.pictures?.allSatisfy { fm.fileExists(atPath: $0) } == true)
                check("and the line for the history", t?.commit == "Match the picture")
                await wait("the agent is told where the picture is") { named("Picture work").map { read($0.workdir + "/work.txt").contains("The owner's pictures from the chat") } == true }
                if let t = named("Picture work") {
                    let made = t.workdir + "/result.png"
                    try? picture.data.write(to: URL(fileURLWithPath: made))
                    check("a picture the agent names is found", TaskPictures.named(in: "看这里：`\(made)`，还有 result.png 和 /tmp/none-\(UUID()).png。", by: t) == [made],
                          "\(TaskPictures.named(in: "看这里：`\(made)`，还有 result.png。", by: t))")
                }
                _ = store.createTask(in: project, repo: repo, request: "wait", base: "trunk", effort: .natural, taken: [], fromChat: true, title: "Hold me",
                                     after: [named("Picture work")?.id].compactMap { $0 })
                check("a model on this Mac gets no picture inline, others do", !TaskPictures.seen(by: provider)
                      && TaskPictures.seen(by: Provider(name: "D", baseURL: "https://api.deepseek.com/anthropic", keychainService: "", mainModel: "m", proModel: "", fastModel: "")))
                // A report that is still on its way would take the trouble along.
                await wait("the chat is free again") {
                    !chat.isThinking && store.reports[id] == nil
                        && store.allTasks.allSatisfy { $0.phase != .active || (store.taskState($0) != .working && $0.reported == $0.turns ?? 0) }
                }
                chat.send("HOLD-IT 先停一下。", effort: .natural, provider: provider)
                await wait("the owner can have a waiting task held") { named("Hold me")?.paused == true }
                check("a wrong name is told to Triage", store.handTrouble[id]?.contains { $0.contains("Nothing") } == true)
                check("a note can be taken back", store.teams[id]?.notes == "Newer rule.", store.teams[id]?.notes ?? "")
                let context = store.chatContext(id)
                check("the notes and the trouble go with the next message", context.contains("Newer rule.") && context.contains("went wrong") && context.contains("held by the owner"), context)
                check("the trouble only once", !store.chatContext(id).contains("went wrong"))
                store.startNow(named("Hold me")!.id)
                check("and it can be started by hand", named("Hold me")?.paused == nil && named("Hold me")?.queued == nil)
                // Stopped while its copy of the code is still being made.
                store.projects[0].setupCommand = "sleep 30"
                _ = store.createTask(in: store.projects[0], repo: repo, request: "slow", base: "trunk", effort: .natural, taken: [], fromChat: true, title: "Slow start")
                if let slow = named("Slow start") {
                    store.startNow(slow.id)
                    await wait("it is being prepared") { store.taskSetups[slow.id] != nil && fm.fileExists(atPath: slow.worktree) }
                    store.hold("Slow start", in: id, from: chat)
                    await wait("the preparation ends at once") { store.taskSetups[slow.id] == nil }
                    check("and it waits for the owner", named("Slow start")?.phase == .setup && named("Slow start")?.paused == true && named("Slow start")?.queued == true)
                    store.projects[0].setupCommand = nil
                    store.startNow(slow.id)
                    await wait("then it goes on") { named("Slow start")?.phase == .active }
                }
            } else { check("a picture can be made", false) }
            git("branch", "newer")
            write("two\n", main + "/b.txt")
            git("checkout", "-q", "newer"); git("add", "-A")
            _ = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "ahead"], in: main, path: path,
                                env: ["GIT_COMMITTER_DATE": "2040-01-01T00:00:00Z"])
            git("checkout", "-q", "trunk")
            let news = GitWorktree.baseNews(main, base: nil, path: path) ?? ""
            check("a newer branch is named", news.hasPrefix("New work starts from trunk") && news.contains("newer (2040-01-01, 1 commits"), news)

            // A Pro task Triage hands out waits for the owner's OK before it starts, and its
            // answer pins Main (the cheap path) or keeps Pro.
            let deep = Provider(name: "Deep", baseURL: "https://api.deepseek.com/anthropic", keychainService: "",
                                mainModel: "main-model", proModel: "pro-model", fastModel: "fast-model",
                                mainPrice: Provider.Price(cacheHit: 0.04, input: 2, output: 8),
                                proPrice: Provider.Price(cacheHit: 0.3, input: 9, output: 27),
                                offPeakHalfPrice: true)
            let gStore = AppStore()
            gStore.providers = [deep]
            gStore.projects = [project]
            gStore.askBeforePro = true
            _ = gStore.createTask(in: project, repo: repo, request: "guard pro work", base: "trunk", effort: .natural,
                                  model: .pro, taken: [], fromChat: true, title: "Guard Pro",
                                  holdForPro: gStore.holdsForPro(.pro))
            let gp = gStore.allTasks.first { $0.title == "Guard Pro" }
            check("a Pro task Triage hands out waits for the owner's OK",
                  gp.map { $0.proHold == true && $0.queued == true } == true, "\(String(describing: gp))")
            check("it shows the Allow Pro? state", gp.map { gStore.taskState($0) == .proHold } == true)
            check("no copy of the code is made until answered",
                  gp.map { !FileManager.default.fileExists(atPath: $0.worktree) } == true)
            gStore.answerProHold(gp!.id, usePro: false)
            let gpMain = gStore.allTasks.first { $0.title == "Guard Pro" }
            check("Start on Main clears the hold and pins Main",
                  gpMain.map { $0.proHold == nil && $0.modelChoice == .main } == true, "\(String(describing: gpMain))")
            _ = gStore.createTask(in: project, repo: repo, request: "guard pro keep", base: "trunk", effort: .natural,
                                  model: .pro, taken: [], fromChat: true, title: "Guard Pro Keep",
                                  holdForPro: gStore.holdsForPro(.pro))
            let gp2 = gStore.allTasks.first { $0.title == "Guard Pro Keep" }
            gStore.answerProHold(gp2!.id, usePro: true)
            let gpPro = gStore.allTasks.first { $0.title == "Guard Pro Keep" }
            check("Start on Pro clears the hold and keeps Pro",
                  gpPro.map { $0.proHold == nil && $0.modelChoice == .pro } == true, "\(String(describing: gpPro))")

            for s in store.sessions.values { await s.stopAndWait() }
            for s in gStore.sessions.values { await s.stopAndWait() }
            print("DISPATCH:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }

    /// How the window is divided.
    private static func layoutChecks(_ check: (String, Bool, String) -> Void) {
        func sizes(_ w: CGFloat, _ c: PanelLayout.Content, wanted: CGFloat = 0, chat: CGFloat = 0, panel: CGFloat = 0, full: Bool = false) -> PanelLayout.Sizes {
            PanelLayout.sizes(width: w, content: c, wanted: wanted, chatExtra: chat, panelExtra: panel, full: full)
        }
        let all: [PanelLayout.Content] = [.list, .thread, .board, .page]
        check("both sides can be read at every width", [CGFloat(900), 1100, 1440, 2400].allSatisfy { w in
            all.allSatisfy { let s = sizes(w, $0); return s.chat >= PanelLayout.minChat && s.panel >= PanelLayout.minPanel && abs(s.chat + s.panel + PanelLayout.handle - w) < 0.5 }
        }, "\(all.map { sizes(900, $0) })")
        check("the board gets most of the window", sizes(1440, .board).panel > 950, "\(sizes(1440, .board))")
        check("a dragged width stays in its limits", sizes(1440, .list, wanted: 600).panel == 600 && sizes(1440, .list, wanted: 5000).chat == PanelLayout.minChat
              && sizes(1440, .list, wanted: 10).panel == PanelLayout.minPanel, "")
        check("the side chat widens the thread", sizes(1440, .thread, panel: 301).panel == sizes(1440, .thread).panel + 301, "\(sizes(1440, .thread, panel: 301))")
        check("without room the thread has the window", sizes(900, .thread, panel: 301) == .init(chat: 0, panel: 900)
              && sizes(1440, .thread, full: true) == .init(chat: 0, panel: 1440), "")
        check("folded, the chat has the window", PanelLayout.sizes(width: 1440, content: .list, wanted: 600, folded: true) == .init(chat: 1440, panel: 0), "")
    }

    /// Which questions are answered on the row.
    private static func askChecks(_ check: (String, Bool, String) -> Void) {
        func ask(_ questions: [[String: Any]], tool: String = "AskUserQuestion") -> PermissionRequest {
            PermissionRequest(id: "x", toolName: tool, detail: "", input: ["questions": questions], suggestions: [])
        }
        let two: [[String: Any]] = [["label": "Yes"], ["label": "No"]]
        let one: [String: Any] = ["question": "Delete it?", "options": two]
        check("a question with a few answers is answered on its row", ThreadAsk.simple(ask([one]))?.options.map(\.label) == ["Yes", "No"]
              && ThreadAsk.line(ask([one])) == "Delete it?", "")
        var many = one
        many["multiSelect"] = true
        check("anything else opens the thread", ThreadAsk.simple(ask([one, one])) == nil && ThreadAsk.simple(ask([many])) == nil
              && ThreadAsk.simple(ask([["question": "What?"]])) == nil && ThreadAsk.simple(ask([one], tool: "Bash")) == nil, "")
    }
}
