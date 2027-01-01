import SwiftUI
import AppKit

extension SelfTest {
    /// Triage gives work to the right one, speaks up by itself, and keeps the board; dates only count
    /// when the owner has said them. With BACKROOM_SELFTEST_OUT=<folder> the window is drawn.
    static func runTriageTest(_ dir: String) {
        let path = ClaudeSession.loginPath
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }

        // MARK: The board by itself

        let heard = ["登录页下周五前要做完，别的不急。", "Ship the export by March 3rd, please"]
        check("a quote of the owner counts", Board.isSaid("下周五前", in: heard) && Board.isSaid("“by March 3rd”", in: heard))
        check("a made-up one does not", !Board.isSaid("这周日前", in: heard) && !Board.isSaid(nil, in: heard) && !Board.isSaid("", in: heard))
        check("nor words that are not about time", !Board.isSaid("别的不急", in: heard) && !Board.isSaid("ship the export", in: heard))
        check("days are checked", Day.date("2026-02-30") == nil && Day.date("soon") == nil && Day.date("2026-02-28") != nil
              && Day.between("2026-12-30", "2027-01-02") == 3 && Day.adding(2, to: "2026-12-30") == "2027-01-01")
        var b = Board()
        check("a date the owner said", b.apply(.init(title: "登录页", due: "2027-01-01", said: "下周五前"), task: nil, heard: heard) && b.items.first?.due == "2027-01-01")
        check("without their words the item comes, the date does not",
              !b.apply(.init(title: "导出", start: "2027-01-03", due: "2027-01-08", said: "两周内"), task: nil, heard: heard)
              && b.items.count == 2 && b.items[1].due == nil && b.items[1].start == nil)
        _ = b.apply(.init(title: "导出", note: "CSV"), task: nil, heard: heard)
        check("the same title is the same thing", b.items.count == 2 && b.items[1].note == "CSV")
        b.items[0].setDates(start: "2027-01-02", due: "2027-01-05", said: nil, byHand: true)
        _ = b.apply(.init(item: "[\(b.items[0].shortID)]", due: "2027-01-01", said: "下周五前"), task: nil, heard: heard)
        check("the owner's own change stays", b.items[0].due == "2027-01-05" && b.items[0].start == "2027-01-02")
        _ = b.apply(.init(item: "登录页", due: "2027-03-03", said: "by March 3rd"), task: nil, heard: heard)
        check("until they say something new", b.items[0].due == "2027-03-03" && b.items[0].byHand == nil)
        b.items[0].setDates(start: "2027-04-01", due: "2027-03-03", said: nil, byHand: true)
        check("a start after the end is dropped", b.items[0].start == nil && b.items[0].due == "2027-03-03")
        _ = b.apply(.init(item: "导出", done: true), task: nil, heard: heard)
        check("done", b.items[1].doneAt != nil)
        _ = b.apply(.init(item: "导出", remove: true), task: nil, heard: heard)
        check("removed", b.items.count == 1)
        _ = b.apply(.init(item: "x1", done: true), task: nil, heard: heard)
        check("an unknown id adds nothing", b.items.count == 1)
        let fit = TimeSpan.fit.range(b.items, today: "2027-02-01")
        check("the timeline holds today and every date", fit.first < "2027-02-01" && fit.last > "2027-03-03", "\(fit)")
        check("no dates, no timeline", !Board(items: [.init(title: "x")]).hasDates && b.hasDates)
        var c = Board()
        let taskID = UUID()
        _ = c.apply(.init(item: "查登录方式", note: "等设计稿"), task: (taskID, "查登录方式"), heard: [])
        check("a note on a task makes its entry without a date",
              c.items.count == 1 && c.items[0].task == taskID && c.items[0].note == "等设计稿" && c.items[0].due == nil)

        // MARK: Card numbers
        func makeTask(_ title: String, _ created: Date) -> WorkTask {
            var t = WorkTask(projectID: UUID(), title: title, request: "r", projectPath: dir, repo: dir, subdir: "",
                             baseBranch: "main", branch: "b", worktree: dir, effort: "low")
            t.createdAt = created
            return t
        }
        check("a number is read from #N or N, and nothing else", Board.number("#3") == 3 && Board.number("12") == 12 && Board.number("x") == nil && Board.number("0") == nil)
        var nb = Board()
        let n1 = makeTask("First", Date(timeIntervalSince1970: 100))
        let n2 = makeTask("Second", Date(timeIntervalSince1970: 200))
        nb.assignNumbers(tasks: [n1, n2])
        check("tasks are numbered in creation order", nb.number(task: n1.id, item: nil) == 1 && nb.number(task: n2.id, item: nil) == 2)
        nb.items.append(.init(title: "Later one", createdAt: Date(timeIntervalSince1970: 300)))
        nb.assignNumbers(tasks: [n1, n2])
        check("a later item is numbered after the tasks", nb.number(item: nb.items[0]) == 3 && nb.nextNumber == 4)
        var old = Board()
        old.items = [.init(title: "A", createdAt: Date(timeIntervalSince1970: 100)), .init(title: "B", createdAt: Date(timeIntervalSince1970: 200))]
        old.assignNumbers(tasks: [])
        check("an old board migrates items in creation order", old.number(item: old.items[0]) == 1 && old.number(item: old.items[1]) == 2)
        var stab = Board()
        let s1 = makeTask("S1", Date(timeIntervalSince1970: 100))
        stab.assignNumbers(tasks: [s1])
        let first = stab.number(task: s1.id, item: nil)
        stab.items.append(.init(title: "extra", createdAt: Date(timeIntervalSince1970: 500)))
        stab.assignNumbers(tasks: [s1])
        check("a number is stable and never reused", stab.number(task: s1.id, item: nil) == first && stab.number(item: stab.items[0]) != first)
        var link = Board()
        let lt = makeTask("Link", Date(timeIntervalSince1970: 100))
        link.assignNumbers(tasks: [lt])
        let ln = link.number(task: lt.id, item: nil)
        link.items.append(.init(title: "Link", task: lt.id, createdAt: Date(timeIntervalSince1970: 300)))
        link.assignNumbers(tasks: [lt])
        check("a task's number survives a note made later", link.number(task: lt.id, item: link.items[0]) == ln)

        // Every state of a task has its lane, the same as the sidebar.
        let sample = WorkTask(projectID: UUID(), title: "Sample", request: "r", projectPath: dir, repo: dir, subdir: "",
                              baseBranch: "main", branch: "b", worktree: dir, effort: "low")
        func lane(_ s: TaskState) -> BoardRow.Column? { BoardRow.rows(Board(), tasks: [sample], state: { _ in s }).first?.column }
        check("the columns are the five lanes in order",
              BoardRow.Column.allCases.map(\.rawValue) == ["Needs you", "Working", "Next", "Later", "Done"])
        check("a question or trouble needs you", lane(.needsYou) == .needsYou && lane(.interrupted) == .needsYou && lane(.setupFailed) == .needsYou)
        check("work that runs is working", lane(.working) == .working && lane(.settingUp) == .working)
        check("ready and queued wait in Next", lane(.ready) == .next && lane(.waiting) == .next)
        check("closed work is done", lane(.merged) == .done && lane(.discarded) == .done && lane(.done) == .done)
        check("what is for later and what was done",
              BoardRow.rows(Board(items: [.init(title: "One")]), tasks: [], state: { _ in .ready }).first?.column == .later
              && BoardRow.rows(Board(items: [.init(title: "Two", doneAt: Date())]), tasks: [], state: { _ in .ready }).first?.column == .done)

        // Card details: every card opens one detail popover on the board instead of navigating;
        // the task page is a button inside it.
        var planned = sample
        planned.title = "Login page"
        planned.request = "Build the login page"
        planned.role = .coder
        planned.plan = TaskPlan(parts: [.init(title: "Read"), .init(title: "Form"), .init(title: "Errors")])
        planned.plan?.current = 1
        let plannedItem = Board.Item(title: "Login page", note: "等设计稿", task: planned.id,
                                     start: "2026-12-30", due: "2027-01-01")
        let plannedRow = BoardRow(item: plannedItem, task: planned, state: .working, column: .working, number: 4)
        let laterRow = BoardRow(item: .init(title: "Later one", due: "2027-02-03"), task: nil, state: nil, column: .later, number: 5)
        let doneRow = BoardRow(item: .init(title: "Done one", doneAt: Date()), task: nil, state: nil, column: .done, number: 6)
        let doneTask = BoardRow(item: nil, task: sample, state: .done, column: .done, number: 7)
        check("task and list cards both route to the detail popover, never straight to the task page",
              BoardCardRoute.primary(for: plannedRow) == .detail
              && BoardCardRoute.primary(for: doneTask) == .detail
              && BoardCardRoute.primary(for: laterRow) == .detail
              && BoardCardRoute.primary(for: doneRow) == .detail)

        let plannedDetail = BoardCardDetail(plannedRow)
        check("a task card's details show title, badge, role, state, dates, progress, part and summary",
              plannedDetail.isTask && plannedDetail.title == "Login page" && plannedDetail.badge == "#4"
              && plannedDetail.role == .coder && plannedDetail.state == .working && !plannedDetail.done
              && plannedDetail.dates == DayText.due("2026-12-30", "2027-01-01") && !plannedDetail.late
              && plannedDetail.progress == "Part 2 of 3: Form" && plannedDetail.part == "Part 2 of 3"
              && plannedDetail.partNumber == 2 && plannedDetail.partCount == 3
              && plannedDetail.summary == "Build the login page" && plannedDetail.note == "等设计稿"
              && plannedDetail.canSetDates && plannedDetail.actions == [.openTask],
              "\(String(describing: plannedDetail))")

        let questionRow = BoardRow(item: nil, task: sample, state: .needsYou, column: .needsYou, number: 8)
        let questionDetail = BoardCardDetail(questionRow)
        check("a task without a multi-part plan has no part indicator, and its question and summary show",
              questionDetail.progress == "It has a question for you." && questionDetail.part == nil
              && questionDetail.summary == "r" && questionDetail.dates == nil
              && questionDetail.canSetDates && questionDetail.actions == [.openTask],
              "\(String(describing: questionDetail))")

        let doneDetail = BoardCardDetail(doneTask)
        check("a done task card still opens its details and offers the task page, without setting dates",
              doneDetail.state == .done && !doneDetail.canSetDates && doneDetail.actions == [.openTask])

        let laterDetail = BoardCardDetail(laterRow)
        check("a Later card's details show its dates and offer move to Done, set dates and remove",
              !laterDetail.isTask && laterDetail.badge == "#5" && laterDetail.state == nil && !laterDetail.done
              && laterDetail.role == nil && laterDetail.progress == nil && laterDetail.part == nil
              && laterDetail.dates == DayText.due(nil, "2027-02-03") && laterDetail.canSetDates
              && laterDetail.actions == [.moveToDone, .remove], "\(String(describing: laterDetail))")

        let doneItemDetail = BoardCardDetail(doneRow)
        check("a Done card's details offer move to Later and remove, with no dates button",
              doneItemDetail.done && !doneItemDetail.canSetDates
              && doneItemDetail.actions == [.moveToLater, .remove], "\(String(describing: doneItemDetail))")

        let said = "好。\n\n" + Dispatch.fence + """

        {"tasks": [{"title": "Check it", "request": "Look.", "role": "reviewer", "about": "abc123"}],
         "board": [{"title": "Later", "note": "One day."}, {"item": "x1", "done": true}, {"note": "nothing"}]}
        ```
        """
        let read = Dispatch.parse(said)
        check("board and review are read", read?.tasks.first?.about == "abc123" && read?.board.count == 2 && read?.board.last?.done == true, "\(String(describing: read))")
        check("nothing new is not shown", Dispatch.visible(TaskReport.nothing).isEmpty && Dispatch.visible(TaskReport.nothing + ".").isEmpty
              && !Dispatch.visible("There is nothing new here.").isEmpty)

        // MARK: Triage at work

        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        let main = root + "/proj", log = root + "/chat.log"
        func git(_ args: String...) { _ = GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, in: main, path: path) }
        func file(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "" }
        func write(_ text: String, _ p: String) { try? text.write(toFile: p, atomically: true, encoding: .utf8) }
        func answer(_ text: String, _ name: String) {
            let o: [String: Any] = ["type": "assistant", "message": ["id": "m-" + name, "usage": ["input_tokens": 1], "content": [["type": "text", "text": text]]] as [String: Any]]
            if let d = try? JSONSerialization.data(withJSONObject: o) { write(String(decoding: d, as: UTF8.self) + "\n", root + "/" + name + ".json") }
        }
        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        git("init", "-q", "-b", "trunk")
        write("one\n", main + "/a.txt")
        git("add", "-A"); git("commit", "-q", "-m", "first")
        answer("分成三件事，我来安排。做完或者要你决定时我会说。\n\n" + Dispatch.fence + """

        {"tasks": [{"title": "登录页", "request": "SLOW build the login page"},
                   {"title": "查登录方式", "request": "LOOKUP which sign-in", "role": "researcher"},
                   {"title": "导出 CSV", "request": "ASK build the export"}],
         "board": [{"title": "登录页", "due": "2027-01-01", "said": "下周五前"},
                   {"title": "深色模式", "note": "以后再做。", "due": "2027-02-01", "said": "二月一号前"},
                   {"title": "帮助页", "note": "写给新用户看。"}]}
        ```
        """, "hand-out")
        answer("登录页的表单已经能用，接下来做出错提示。", "progress")
        answer("登录页那边十分钟没有动静了，可能卡在编译上。建议先等等，不行我让它重来。", "stuck")
        answer("导出那件事在等你选分隔符，建议用逗号。", "question")
        answer("都做完了，满意就点 Merge。", "ended")
        answer("The form works.", "one")
        answer("The form works. Now the messages.", "two")
        answer("Use the system sign-in, see a.txt:1.", "found")
        answer("好的，已照办。\n\n" + Dispatch.fence + """

        {"board": [{"item": "#4", "note": "协调员记下"}, {"title": "协调员加的", "note": "新加的事"}],
         "tasks": [{"title": "不该开始", "request": "NEVER start this"}],
         "messages": [{"task": "登录页", "text": "NEVER pass this"}],
         "notes": ["NEVER add this note"]}
        ```
        """, "board")
        let script = root + "/fake-claude-triage.sh"
        write(#"""
        #!/bin/sh
        here=$(basename "$PWD")
        case "$*" in
          *"BOARD COORDINATOR"*) sid="S-$here-board-$$";;
          *) sid="S-$here";;
        esac
        echo '{"type":"system","subtype":"init","session_id":"'$sid'","slash_commands":[]}'
        while read -r line; do
          if [ "$here" = proj ]; then
            printf '%s\n' "$line" >> ../chat.log
            n=$((n+1))
            f=
            case "$line" in
            *BOARDASK*)
              printf '%s\n' '{"type":"control_request","request_id":"QB1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Keep #4?","header":"Board","options":[{"label":"Keep","description":"x"},{"label":"Remove","description":"y"}]}]}}}'
              read -r reply
              printf '%s\n' "$reply" > ../board-ask-reply.txt;;
            *BOARDCHAT*) f=board;;
            *"has ended"*) f=ended;;
            *"made progress"*) f=progress;;
            *"waits for an answer"*) f=question;;
            *"no sign of life"*) f=stuck;;
            *) f=hand-out;;
            esac
            [ -n "$f" ] && sed "s/m-$f/m-$f-$n/" ../$f.json
          else
            case "$line" in
            *SLOW*) cat "$FAKE_ROOT/one.json"; sleep 1.2; cat "$FAKE_ROOT/two.json"; while [ ! -f "$FAKE_ROOT/go" ]; do sleep 0.1; done; echo x > login.txt;;
            *LOOKUP*) cat "$FAKE_ROOT/found.json";;
            *ASK*) echo '{"type":"control_request","request_id":"Q1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which separator?","header":"CSV","options":[{"label":"Comma","description":"Most programs"},{"label":"Tab"}]}]}}}'
                   read -r reply; echo "$reply" > export.txt;;
            esac
          fi
          echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
        done
        """#, script)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        setenv("FAKE_ROOT", root, 1)

        let store = AppStore()
        store.providers = [Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "", mainModel: "fake", proModel: "", fastModel: "")]
        let project = Project(name: "Backroom", path: main)
        store.projects = [project]
        store.reportDelay = 0.3
        // The loop of the app is too slow for a test; this one has its own.
        store.followPace = FollowPace(tick: 1000, progress: 0.8, part: 0.5, question: 0.5, quiet: 1000)
        let id = project.id
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 20 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                for t in store.allTasks where t.phase == .active { store.follow(t) }
            }
            check(what, until(), file(log).suffix(1500).description)
        }
        func named(_ title: String) -> WorkTask? { store.allTasks.first { $0.title == title } }
        func told(_ words: String) -> Int { file(log).components(separatedBy: words).count - 1 }
        func draw(_ name: String, width: CGFloat = 1240) {
            guard let out = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"] else { return }
            for dark in [true, false] {
                let window = HStack(spacing: 0) {
                    SidebarView(alert: .constant(nil), renaming: .constant(nil), renameText: .constant("")).frame(width: 250)
                    if case .board = store.selection {
                        BoardView(project: project)
                    } else if case .home = store.selection {
                        ProjectPage(project: project)
                    } else if let sel = store.selection, let s = store.session(for: sel) {
                        ChatView(session: s, project: project)
                    }
                }
                .environmentObject(store).ui(13).frame(width: width, height: 780)
                snapshot(window, out + "/\(name)-\(dark ? "dark" : "light").png", dark: dark)
            }
        }

        Task { @MainActor in
            check("everyone can get work without a setup", store.helpers(in: id).map(\.name) == ["researcher", "reviewer", "tester"])
            let researcher = WorkTask.Role(rawValue: "researcher")
            check("and knows what to do", store.agentSetup(id, role: researcher).prompt?.contains("change no files") == true
                  && store.agentSetup(id, role: .coder) == AgentSetup())
            check("Triage knows them", store.agentSetup(id, role: .triage).prompt?.contains("- reviewer: ") == true)
            store.selection = .board(project: id)
            draw("board-empty")

            store.openChat(id, message: "做登录页，下周五前要做完。先查一下用哪种登录方式，再加个 CSV 导出。深色模式以后再说。")
            await wait("three tasks") { store.allTasks.count == 3 }
            await wait("the board is kept") { store.board(id).items.count == 3 }
            check("the empty board was mentioned once", told("The board is still empty") == 1 && told("Today is \(Day.today)") >= 1)
            let board = store.board(id)
            check("the date the owner said is on the task", named("登录页").flatMap { board.item(for: $0.id)?.due } == "2027-01-01", "\(board)")
            check("the made-up one is left out", board.items.first { $0.title == "深色模式" }.map { $0.due == nil && $0.said == nil } == true)
            check("the right one does it", named("查登录方式")?.role == researcher)

            await wait("an answer needs no click") { named("查登录方式").map { store.taskState($0) } == .done }
            check("and reaches Triage", told("Use the system sign-in") == 1)
            await wait("the next one starts") { named("导出 CSV")?.queued == nil }
            await wait("progress is told without being asked") { told("made progress") >= 1 }
            let chat = store.session(for: store.chatSelection(id))
            await wait("in Triage's words") { chat?.items.contains { if case .assistant(_, let t) = $0 { return t.contains("接下来做出错提示") }; return false } == true }
            check("the date without words is explained once", told("Left out last time") == 1 && store.boardRefused[id] == nil)
            await wait("a question that waits is told") { told("waits for an answer") == 1 && told("Which separator?") == 1 }
            draw("chat")
            store.selection = .board(project: id)
            store.followPace.quiet = 3   // only now: told while Triage is on screen, it would not be news
            await wait("silence is told") { told("no sign of life") == 1 }
            await wait("the owner sees that there is something new") { store.triageUnread.contains(id) }
            draw("board")
            draw("board-narrow", width: 820)
            draw("board-compact", width: 1100)
            check("the board has every task and what is for later", {
                let rows = store.boardRows(id)
                func column(_ t: String) -> BoardRow.Column? { rows.first { $0.title == t }?.column }
                return rows.count == 5 && column("登录页") == .working && column("导出 CSV") == .needsYou && column("深色模式") == .later && column("查登录方式") == .done
            }(), "\(store.boardRows(id).map { ($0.title, $0.column) })")
            for t in store.allTasks where t.phase == .active { store.follow(t) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            check("nothing is told twice", told("no sign of life") == 1 && told("waits for an answer") == 1)

            if let t = named("导出 CSV"), let s = store.liveTaskSession(t) {
                // An answer after a long wait is a fresh start, not silence.
                s.lastEvent = Date(timeIntervalSinceNow: -1000)
            }
            store.openChat(id)
            check("looking at it is enough", !store.triageUnread.contains(id))
            if let t = named("导出 CSV"), let s = store.liveTaskSession(t), let ask = s.pending.first { s.answerQuestion(ask, answers: ["Which separator?": "Comma"]); check("an answer counts as a sign of life", s.lastEvent.timeIntervalSinceNow > -5) }
            write("", root + "/go")
            await wait("both ends are told") { told("“登录页” has ended") == 1 && told("“导出 CSV” has ended") == 1 }
            check("and that it was all", told("No other task is at work") >= 1)
            await wait("then it is quiet") { chat?.busy == false && store.reports[id] == nil }

            // By itself it starts only a few.
            store.startedAlone[id] = AppStore.maxAlone
            store.reportTurns.insert(id)
            chat?.turnText = said
            if let chat { store.takeWork(id, from: chat) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            check("without the owner it does not go on for ever", store.allTasks.count == 3)

            // The owner's own changes.
            let row = store.boardRows(id).first { $0.title == "帮助页" }
            if let row { store.setDates(row, start: nil, due: "2027-01-20", in: id) }
            store.addToBoard("  图标 ", in: id)
            let saved = BoardStore.load(id)
            check("the owner can set dates and add things", saved?.items.first { $0.title == "帮助页" }?.byHand == true && saved?.items.contains { $0.title == "图标" } == true)
            let datedRows = store.boardRows(id).filter { $0.item?.due != nil }
            let fitSpan = TimeSpan.fit.range(datedRows.compactMap(\.item))
            check("the timeline lists task dates and list dates together",
                  datedRows.contains { $0.title == "登录页" && $0.item?.due == "2027-01-01" }
                  && datedRows.contains { $0.title == "帮助页" && $0.item?.due == "2027-01-20" }
                  && fitSpan.first < "2027-01-01" && fitSpan.last > "2027-01-20",
                  "\(datedRows.map { ($0.title, $0.item?.due) })")
            check("every card has its number for the badge", store.boardRows(id).allSatisfy { $0.number != nil })

            // Owner notes: a Later item writes straight to its item, a task card to the item linked to it.
            if let icon = store.boardRows(id).first(where: { $0.title == "图标" }) { store.setNote("  换成新的图标  ", on: icon, in: id) }
            if let lookup = store.boardRows(id).first(where: { $0.title == "查登录方式" }) { store.setNote("等设计稿", on: lookup, in: id) }
            let noted = BoardStore.load(id)
            check("a note on a Later item is saved and trimmed",
                  store.boardRows(id).first { $0.title == "图标" }?.note == "换成新的图标"
                  && noted?.items.first { $0.title == "图标" }?.note == "换成新的图标")
            let lookupTask = named("查登录方式")
            check("a note on a task card lives in its linked item, without a second card",
                  lookupTask.flatMap { noted?.item(for: $0.id) }?.note == "等设计稿"
                  && store.board(id).items.filter { $0.task == lookupTask?.id }.count == 1
                  && store.boardRows(id).filter { $0.title == "查登录方式" }.count == 1)
            let long = (1...40).map { "- 第 \($0) 行，写得长一点" }.joined(separator: "\n")
            if let icon = store.boardRows(id).first(where: { $0.title == "图标" }) { store.setNote(long + "\n", on: icon, in: id) }
            let context = store.boardChatContext(id)
            check("a long note keeps its lines, and the coordinator does not take them for cards",
                  BoardStore.load(id)?.items.first { $0.title == "图标" }?.note == long
                  && context.contains("note: - 第 1 行，写得长一点\n    - 第 2 行") && !context.contains("\n- 第"))
            if let icon = store.boardRows(id).first(where: { $0.title == "图标" }) { store.setNote("", on: icon, in: id) }
            check("an empty note is removed",
                  store.boardRows(id).first { $0.title == "图标" }?.note == ""
                  && BoardStore.load(id)?.items.first { $0.title == "图标" }?.note == nil)

            // Dragging between Later and Done.
            if let later = store.boardRows(id).first(where: { $0.title == "深色模式" }) { store.moveOnBoard(later, to: .done, in: id) }
            check("a thing dragged to Done is done and kept",
                  store.boardRows(id).first { $0.title == "深色模式" }?.column == .done
                  && BoardStore.load(id)?.items.first { $0.title == "深色模式" }?.doneAt != nil)
            if let done = store.boardRows(id).first(where: { $0.title == "深色模式" }) { store.moveOnBoard(done, to: .later, in: id) }
            check("and dragged back to Later it is not done",
                  store.boardRows(id).first { $0.title == "深色模式" }?.column == .later
                  && BoardStore.load(id)?.items.first { $0.title == "深色模式" }?.doneAt == nil)
            let taskRow = store.boardRows(id).first { $0.title == "登录页" }
            check("a finished task dropped on Done stays until the owner has merged or closed it",
                  taskRow.flatMap { store.moveOnBoard($0, to: .done, in: id) } == .close
                  && store.boardRows(id).first { $0.title == "登录页" }?.column == .next)
            check("a card is not moved where it does not belong",
                  taskRow.flatMap { store.moveOnBoard($0, to: .later, in: id) } == nil
                  && taskRow.flatMap { store.moveOnBoard($0, to: .needsYou, in: id) } == nil)

            // Cards given to Triage: one whose message still waits behind another turn stays in Next.
            if let chat {
                let items = store.board(id).items.filter { $0.task == nil && $0.doneAt == nil }.prefix(2)
                if items.count == 2, let first = items.first, let last = items.last {
                    let waiting = AppStore.boardMessage(last)
                    store.boardHanded[id] = [first.id: AppStore.boardMessage(first), last.id: waiting]
                    chat.queue.append(QueuedMessage(text: waiting, attachments: [], stretch: .owner, depth: nil))
                    chat.turnText = ""
                    store.takeWork(id, from: chat)
                    check("only the card Triage has read goes back", store.boardHanded[id].map { Array($0.keys) } == [last.id])
                    chat.clearQueue()
                    check("and one whose message is removed", store.boardHanded[id]?.isEmpty == true && chat.queue.isEmpty)
                } else { check("two cards for later", false, "\(store.board(id).items)") }
            }

            // The drag path: the column under the pointer, the columns that take a card, and edge autoscroll.
            let frames: [BoardRow.Column: CGRect] = [
                .needsYou: CGRect(x: 0, y: 0, width: 120, height: 300),
                .working: CGRect(x: 126, y: 0, width: 120, height: 300),
                .next: CGRect(x: 252, y: 0, width: 120, height: 300),
                .later: CGRect(x: 378, y: 0, width: 120, height: 300),
                .done: CGRect(x: 504, y: 0, width: 120, height: 300),
            ]
            let screen = CGRect(x: 0, y: 0, width: 640, height: 300)
            check("a column scrolled out of view, under the chat, takes nothing",
                  BoardDrop.column(at: CGPoint(x: 560, y: 30), frames: frames, visible: CGRect(x: 0, y: 0, width: 500, height: 300)) == nil
                  && BoardDrop.column(at: CGPoint(x: 560, y: 30), frames: frames, visible: screen) == .done)
            check("a drop lands on the column under the pointer",
                  BoardDrop.column(at: CGPoint(x: 450, y: 30), frames: frames, visible: screen) == .later
                  && BoardDrop.column(at: CGPoint(x: 560, y: 290), frames: frames, visible: screen) == .done
                  && BoardDrop.column(at: CGPoint(x: 100, y: 30), frames: frames, visible: screen) == .needsYou)
            let dropLater = BoardRow(item: Board.Item(title: "Move me"), task: nil, state: nil, column: .later, number: 1)
            let dropDone = BoardRow(item: Board.Item(title: "Done"), task: nil, state: nil, column: .done, number: 2)
            let dropTask = BoardRow(item: Board.Item(title: "Task"), task: sample, state: .working, column: .working, number: 3)
            check("a released card goes to the column under it, if that column takes it",
                  BoardDrop.target(at: CGPoint(x: 560, y: 30), frames: frames, visible: screen, row: dropLater) == .done
                  && BoardDrop.target(at: CGPoint(x: 450, y: 30), frames: frames, visible: screen, row: dropDone) == .later
                  && BoardDrop.target(at: CGPoint(x: 450, y: 30), frames: frames, visible: screen, row: dropLater) == nil
                  && BoardDrop.target(at: CGPoint(x: 100, y: 30), frames: frames, visible: screen, row: dropLater) == nil
                  && BoardDrop.target(at: CGPoint(x: 300, y: 30), frames: frames, visible: screen, row: dropTask) == .next
                  && BoardDrop.target(at: CGPoint(x: 900, y: 30), frames: frames, visible: screen, row: dropLater) == nil)
            check("the sides scroll the board",
                  BoardDrop.edge(x: 20, width: 600) == -1 && BoardDrop.edge(x: 580, width: 600) == 1
                  && BoardDrop.edge(x: 300, width: 600) == 0 && BoardDrop.edge(x: 10, width: 60) == 0)

            // What a drop does, for every kind of card.
            func move(_ state: TaskState, _ column: BoardRow.Column, _ to: BoardRow.Column, plan: TaskPlan? = nil) -> BoardMove? {
                var t = sample
                t.plan = plan
                return BoardMove.of(BoardRow(item: nil, task: t, state: state, column: column), to: to)
            }
            check("a thing on the list goes to Triage when it is dragged to work",
                  BoardMove.of(dropLater, to: .working) == .handOver && BoardMove.of(dropDone, to: .next) == .handOver
                  && BoardMove.of(BoardRow(item: dropLater.item, column: .next), to: .done) == nil)
            check("a task dragged to Working starts or goes on",
                  move(.waiting, .next, .working) == .start && move(.interrupted, .needsYou, .working) == .goOn
                  && move(.setupFailed, .needsYou, .working) == .tryAgain && move(.ready, .next, .working) == .tellMore
                  && move(.ready, .next, .working, plan: TaskPlan(parts: [.init(title: "One")])) == .nextPart)
            check("a working task stops, a closed one opens again, a merged one stays",
                  move(.working, .working, .next) == .stop && move(.working, .working, .done) == nil
                  && move(.discarded, .done, .next) == .reopen && move(.merged, .done, .next) == nil)
            check("Done finishes a task, and a question has to be answered first",
                  move(.ready, .next, .done) == .close && move(.waiting, .next, .done) == .close
                  && move(.needsYou, .needsYou, .done) == nil && move(.needsYou, .needsYou, .working) == nil)
            check("a thing handed to Triage waits in Next",
                  BoardRow.rows(Board(items: [dropLater.item!]), tasks: [], handed: [dropLater.id], state: { _ in .ready }).first?.column == .next)

            // Column width policy: five readable columns when there is room, sideways scroll with a
            // sane minimum when the viewport (after the chat pane) is narrow.
            let wide = BoardLayout.metrics(width: 1200, zoom: 1)
            let narrow = BoardLayout.metrics(width: 600, zoom: 1)
            check("five columns fit a wide board without scrolling, and scroll with a sane minimum when narrow",
                  !wide.scrolling && wide.columnWidth >= BoardLayout.minColumn && wide.columnWidth > narrow.columnWidth
                  && narrow.scrolling && narrow.columnWidth == BoardLayout.minColumn)
            let zoomed = BoardLayout.metrics(width: 1200, zoom: 1.5)
            check("text zoom widens the minimum before the board scrolls",
                  zoomed.columnWidth == BoardLayout.minColumn * 1.5)

            // The chat pane keeps between its minimum and half the window, and drag resizes it.
            check("the board chat clamps to a resizable range",
                  BoardChatPane.clamp(240, available: 1400) == BoardChatPane.minWidth
                  && BoardChatPane.clamp(900, available: 1200) == 600
                  && BoardChatPane.resized(from: 320, dx: 80, available: 1400) == 400
                  && BoardChatPane.resized(from: 320, dx: -200, available: 1400) == BoardChatPane.minWidth)

            // A board file that cannot be read or saved is reported, and the unreadable one kept aside.
            let other = AppStore()
            let broken = Project(name: "Broken board", path: dir)
            other.projects = [broken]
            try? fm.createDirectory(atPath: TeamStore.folder(broken.id), withIntermediateDirectories: true)
            write("{not json", BoardStore.file(broken.id))
            other.loadTeam(broken.id)
            let aside = other.boardProblems[broken.id]?.unreadable
            check("an unreadable board file is kept aside and reported",
                  aside?.moved == true && aside.map { fm.fileExists(atPath: $0.path) } == true
                  && !fm.fileExists(atPath: BoardStore.file(broken.id)) && other.board(broken.id).items.isEmpty,
                  "\(String(describing: other.boardProblems[broken.id]))")
            try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: TeamStore.folder(broken.id))
            other.addToBoard("Not saved", in: broken.id)
            check("a change that cannot be saved is reported beside the unreadable file",
                  other.boardProblems[broken.id]?.unsaved == true && other.boardProblems[broken.id]?.unreadable != nil)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: TeamStore.folder(broken.id))
            other.addToBoard("Saved", in: broken.id)
            check("a later save that works clears the failed save, not the unreadable file",
                  other.boardProblems[broken.id]?.unsaved == false && other.boardProblems[broken.id]?.unreadable != nil
                  && BoardStore.load(broken.id)?.items.map(\.title) == ["Not saved", "Saved"],
                  "\(String(describing: other.boardProblems[broken.id]))")
            BoardChatStore.save(.init(current: "B1"), for: broken.id)
            check("a project keeps its board chat file beside the board", fm.fileExists(atPath: BoardChatStore.file(broken.id)))
            other.removeProject(broken.id)
            check("removing a project cleans its board chat up",
                  !fm.fileExists(atPath: BoardChatStore.file(broken.id))
                  && other.boardChatIDs[broken.id] == nil && other.boardChats[broken.id] == nil)

            store.selection = .board(project: id)
            draw("board-timeline")
            store.boardProblems[id] = .init(unreadable: .init(path: "/tmp/board.json.unreadable-1", moved: true), unsaved: true)
            draw("board-problem")
            store.boardProblems[id] = nil
            store.selection = .home(project: id)
            draw("project")

            // The board coordinator: its own session, prompt and context, changes only the board.
            let triageSel = store.chatSelection(id)
            let boardPrompt = store.agentSetup(id, role: .board)
            check("the board coordinator has its own rules, not Triage's",
                  boardPrompt.prompt?.contains("ROLE: BOARD COORDINATOR") == true
                  && boardPrompt.prompt?.contains("backroom-work") == true
                  && boardPrompt.prompt?.contains("Never dispatch tasks") == true
                  && boardPrompt.prompt?.contains("only when the owner said them") == true
                  && boardPrompt.prompt?.contains("ROLE: TRIAGE") == false
                  && boardPrompt.agents == nil, boardPrompt.prompt ?? "nil")
            let ctx = store.boardChatContext(id)
            let cardRows = store.boardRows(id)
            check("the board coordinator sees every card with its #N, column, note, dates and tasks",
                  !cardRows.isEmpty && cardRows.allSatisfy { r in
                      let badge = r.badge.isEmpty ? "" : r.badge + " "
                      return ctx.contains("- \(badge)\(r.title) · column \(r.column.rawValue)")
                  }
                  && ctx.contains("note: 以后再做。") && ctx.contains("dates: due 2027-01-20 (set by the owner)")
                  && ctx.contains("Open tasks") && ctx.contains("RULES:") && ctx.contains("Never dispatch tasks"), ctx)

            store.selection = .board(project: id)
            let boardChatSel = store.boardChatSelection(id)
            let boardSession = store.session(for: boardChatSel)
            check("the board chat has its own session, not Triage's",
                  boardSession != nil && boardSession !== chat && !store.isTriage(boardChatSel)
                  && store.chatSelection(id) == triageSel && store.isTriage(triageSel)
                  && store.isBoardChat(boardChatSel))
            check("it stays on the main model at low effort",
                  boardSession?.role == .board && boardSession?.modelChoice == .auto
                  && boardSession?.fixedThinking == Thinking.low
                  && boardSession?.routedTier(fakeProvider) == .main)

            let beforeChatItems = chat?.items.count ?? -1
            let beforeTasks = store.allTasks.count
            let sent = store.sendBoardChat("BOARDCHAT 把 #4 加个备注，再加一件事", in: id)
            check("the board coordinator takes a message", sent)
            await wait("its board changes show on the kanban") {
                store.boardRows(id).first { $0.title == "深色模式" }?.note == "协调员记下"
                    && store.boardRows(id).contains { $0.title == "协调员加的" }
            }
            await wait("the coordinator's turn ends") { boardSession?.busy == false }
            check("only its board entries were used",
                  store.boardRows(id).first { $0.title == "深色模式" }?.note == "协调员记下"
                  && store.boardRows(id).contains { $0.title == "协调员加的" }
                  && store.allTasks.count == beforeTasks
                  && !store.setup(id).notes.contains("NEVER add this note"))
            check("tasks, messages and notes it hands out are dropped",
                  boardSession?.items.contains { item in
                      if case .note(_, let t) = item { return t.contains("only changes the board") }
                      return false
                  } == true)
            check("the board context goes along with every message",
                  told("The board now:") == 1 && told("RULES:") >= 1 && told("BOARDCHAT") == 1)
            check("the board chat does not touch Triage or the selection",
                  store.selection == .board(project: id)
                  && store.chatSelection(id) == triageSel
                  && chat?.items.count == beforeChatItems
                  && chat?.pending.isEmpty == true
                  && boardSession?.items.contains { item in
                      if case .assistant(_, let t) = item { return t.contains("好的，已照办") }
                      return false
                  } == true
                  && chat?.items.contains { item in
                      if case .assistant(_, let t) = item { return t.contains("好的，已照办") }
                      return false
                  } == false)
            check("Triage's conversation stays out of the board chat",
                  boardSession?.items.contains { item in
                      if case .user(_, let t, _, _) = item { return t.contains("做登录页") }
                      return false
                  } == false)

            // A question it asks stays in the board chat.
            check("the board coordinator can ask a question", store.sendBoardChat("BOARDASK 确认一下 #4", in: id))
            await wait("its question stays in the board chat") { boardSession?.pending.count == 1 }
            check("and not in Triage", boardSession?.pending.count == 1 && chat?.pending.isEmpty == true)
            if let req = boardSession?.pending.first {
                boardSession?.answerQuestion(req, answers: ["Keep #4?": "Keep"])
            }
            await wait("an answer in the board panel ends the question") {
                boardSession?.pending.isEmpty == true && boardSession?.busy == false
                    && fm.fileExists(atPath: root + "/board-ask-reply.txt")
            }
            check("the answer reaches the board coordinator",
                  fm.fileExists(atPath: root + "/board-ask-reply.txt") && chat?.pending.isEmpty == true)

            // Its transcript is kept out of the sidebar lists; a restart resumes it.
            let boardSid = boardSession?.sessionID ?? ""
            let transcriptFolder = SessionIndex.folder(for: main)
            try? fm.createDirectory(atPath: transcriptFolder, withIntermediateDirectories: true)
            write("{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"hello board\"}}\n"
                  + "{\"type\":\"assistant\",\"message\":{\"id\":\"mb\",\"content\":[{\"type\":\"text\",\"text\":\"好的，已照办\"}]}}\n",
                  transcriptFolder + "/\(boardSid).jsonl")
            write("{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"a normal chat\"}}\n", transcriptFolder + "/NORMAL.jsonl")
            store.refresh(id)
            await wait("the project's conversations are read") { store.sessionLists[id]?.contains { $0.id == "NORMAL" } == true }
            check("the board chat's session is kept per project",
                  !boardSid.isEmpty && boardSid != "S-proj" && BoardChatStore.load(id).current == boardSid
                  && store.boardChatEnabled(id) && store.boardChatIDs[id]?.contains(boardSid) == true)
            check("the board conversation stays out of the sidebar lists",
                  SessionIndex.list(projectPath: main).contains { $0.id == boardSid }
                  && !store.history(in: id).contains { $0.id == boardSid }
                  && !store.openChats(in: id).contains { $0.id == boardSid }
                  && store.history(in: id).contains { $0.id == "NORMAL" },
                  "\(boardSid) \(store.sessionLists[id]?.map(\.id) ?? [])")
            let restarted = AppStore()
            restarted.projects = [store.projects[0]]
            let resumedSel = restarted.boardChatSelection(id)
            if let resumed = restarted.session(for: resumedSel) {
                await wait("a restarted board chat reads its conversation") { !resumed.loading }
                check("the board chat is resumed across restarts",
                      resumed !== boardSession && resumed.sessionID == boardSid
                      && resumed.role == .board && !restarted.isTriage(resumedSel)
                      && resumed.items.contains { item in
                          if case .user(_, let t, _, _) = item { return t == "hello board" }
                          return false
                      }
                      && resumed.items.contains { item in
                          if case .assistant(_, let t) = item { return t.contains("好的，已照办") }
                          return false
                      }, "\(resumed.sessionID ?? "nil")")
            } else {
                check("the board chat is resumed across restarts", false)
            }

            // Clear starts over: the old session leaves and a fresh coordinator takes over.
            store.clearBoardChat(id)
            check("Clear starts the board chat over",
                  BoardChatStore.load(id).current == nil && BoardChatStore.load(id).old.contains(boardSid)
                  && store.boardChatEnabled(id) == false && store.boardChatIDs[id]?.contains(boardSid) == true
                  && boardSession?.running == false
                  && !fm.fileExists(atPath: transcriptFolder + "/\(boardSid).jsonl"),
                  "\(BoardChatStore.load(id))")
            let fresh = store.session(for: store.boardChatSelection(id))
            check("a fresh coordinator takes over, Triage untouched",
                  fresh != nil && fresh !== boardSession && fresh?.sessionID == nil && fresh?.items.isEmpty == true
                  && store.chatSelection(id) == triageSel && store.selection == .board(project: id)
                  && !store.history(in: id).contains { $0.id == boardSid })
            try? fm.removeItem(atPath: transcriptFolder + "/NORMAL.jsonl")

            for s in store.sessions.values { await s.stopAndWait() }
            print("TRIAGE:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }
}
