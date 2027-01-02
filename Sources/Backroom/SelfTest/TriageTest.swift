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
        check("a card nobody knows is said", b.obstacle(.init(item: "#99", done: true), isTask: false) != nil
              && b.obstacle(.init(item: "#99", title: "New"), isTask: false) != nil && b.obstacle(.init(title: "New"), isTask: false) == nil)
        check("a task is not closed from the board", b.obstacle(.init(item: "a1b2c3", done: true), isTask: true) != nil)
        check("a short id is known in every way a model writes it",
              ["a1b2c3", "#a1b2c3", "[a1b2c3]", "#12 [a1b2c3]", "#A1B2C3"].allSatisfy { Board.shortID($0) == "a1b2c3" }
              && b.find("#" + b.items[0].shortID) == 0)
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

        // Every state of a task has its lane, the same as the list of threads.
        let sample = WorkTask(projectID: UUID(), title: "Sample", request: "r", projectPath: dir, repo: dir, subdir: "",
                              baseBranch: "main", branch: "b", worktree: dir, effort: "low")
        func lane(_ s: TaskState) -> BoardRow.Column? { BoardRow.rows(Board(), tasks: [sample], state: { _ in s }).first?.column }
        check("the columns are the five lanes in order",
              BoardRow.Column.allCases.map(\.rawValue) == ["Needs you", "Working", "Next", "Later", "Done"])
        check("a question, trouble or finished work needs you", lane(.ready) == .needsYou && lane(.needsYou) == .needsYou && lane(.interrupted) == .needsYou && lane(.setupFailed) == .needsYou)
        check("work that runs is working", lane(.working) == .working && lane(.settingUp) == .working)
        check("queued work waits in Next", lane(.waiting) == .next)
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
                                     start: "2099-12-30", due: "2100-01-01")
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
              && plannedDetail.dates == DayText.due("2099-12-30", "2100-01-01") && !plannedDetail.late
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
        let script = root + "/fake-claude-triage.sh"
        write(#"""
        #!/bin/sh
        here=$(basename "$PWD")
        sid="S-$here"
        echo '{"type":"system","subtype":"init","session_id":"'$sid'","slash_commands":[]}'
        while read -r line; do
          if [ "$here" = proj ]; then
            printf '%s\n' "$line" >> ../chat.log
            n=$((n+1))
            f=
            case "$line" in
            *"已结束"*) f=ended;;
            *"有了进展"*) f=progress;;
            *"在等用户回答"*) f=question;;
            *"没有动静了"*) f=stuck;;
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
        func draw(_ name: String, width: CGFloat = 1440) {
            guard let out = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"] else { return }
            for dark in [true, false] {
                let window = ContentView().environmentObject(store).ui(13).frame(width: width, height: 780)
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
            check("the empty board was mentioned once", told("看板还是空的") == 1 && told("今天是 \(Day.today)") >= 1)
            let board = store.board(id)
            check("the date the owner said is on the task", named("登录页").flatMap { board.item(for: $0.id)?.due } == "2027-01-01", "\(board)")
            check("the made-up one is left out", board.items.first { $0.title == "深色模式" }.map { $0.due == nil && $0.said == nil } == true)
            check("the right one does it", named("查登录方式")?.role == researcher)

            await wait("an answer needs no click") { named("查登录方式").map { store.taskState($0) } == .done }
            check("and reaches Triage", told("Use the system sign-in") == 1)
            await wait("the next one starts") { named("导出 CSV")?.queued == nil }
            await wait("progress is told without being asked") { told("有了进展") >= 1 }
            let chat = store.session(for: store.chatSelection(id))
            await wait("in Triage's words") { chat?.items.contains { if case .assistant(_, let t) = $0 { return t.contains("接下来做出错提示") }; return false } == true }
            check("the date without words is explained once", told("上次没有记下") == 1 && store.boardRefused[id] == nil)
            await wait("a question that waits is told") { told("在等用户回答") == 1 && told("Which separator?") == 1 }
            draw("chat")
            check("what Triage says by itself names its threads",
                  chat?.about.values.contains { $0.contains(named("登录页")?.shortID ?? "-") } == true, "\(chat?.about ?? [:])")

            // The panel folds away and comes back with what it showed.
            store.togglePanel()
            check("the list folds away", !store.panelShown && store.panelFolded)
            let before = store.selection
            store.selection = .newTask(project: AppStore.general.id, token: UUID())
            store.togglePanel()
            check("the conversations of General are always there", store.panelShown && store.panelFolded)
            store.selection = before
            draw("folded")
            draw("folded-narrow", width: 900)
            if let t = named("登录页") {
                let thread = Selection.task(project: id, id: t.id)
                store.selection = thread
                check("a thread still opens", store.panelShown && store.panelFolded)
                store.togglePanel()
                check("folding it leaves the chat", !store.panelShown && store.selection == store.chatSelection(id))
                store.togglePanel()
                check("and it comes back", store.panelShown && store.selection == thread)
                store.togglePanel()
                store.selection = thread
                store.closeThread()
                check("back from a thread shows the list", store.panelShown && !store.panelFolded && store.selection == store.chatSelection(id))
            }

            // What opens under the balance.
            let now = Date()
            func spent(_ cost: Double, _ session: String?, hoursAgo: Double, kind: TurnRecord.Kind = .turn) -> TurnRecord {
                let end = now.addingTimeInterval(-hoursAgo * 3600)
                return TurnRecord(start: end.addingTimeInterval(-2400), end: end, kind: kind, project: id, session: session, provider: "DeepSeek", deepSeek: true,
                                  use: [.init(model: "deepseek-flash", miss: 40_000, hit: 900_000, out: 12_000, cost: cost)])
            }
            @MainActor func conversation(_ title: String) -> String? { named(title)?.conversations.last?.id }
            let triage = store.projects.first { $0.id == id }?.triageSession
            let records = [spent(9.4, conversation("登录页"), hoursAgo: 5), spent(4.1, conversation("登录页"), hoursAgo: 8), spent(6.2, triage, hoursAgo: 12),
                           spent(2.3, conversation("导出 CSV"), hoursAgo: 20), spent(1.1, conversation("查登录方式"), hoursAgo: 30), spent(0.4, nil, hoursAgo: 31, kind: .check)]
            let week = UsageWeek(records, store: store)
            check("the week's money by thread", week.top.map(\.title) == ["登录页", "Triage, Backroom", "导出 CSV", "查登录方式", "Backroom’s own small calls"]
                  && abs(week.total - 23.5) < 0.001 && abs((week.top.first?.cost ?? 0) - 13.5) < 0.001, "\(week.top.map { ($0.title, $0.cost) })")
            if let out = ProcessInfo.processInfo.environment["BACKROOM_SELFTEST_OUT"] {
                records.forEach(TurnLog.add)
                let real = store.providers
                store.providers[0].name = "DeepSeek"
                store.providers[0].offPeakHalfPrice = true
                Balance.sample = BalanceInfo(text: "¥90.52", cny: 90.52)
                chat?.contextUsed = 45_400
                chat?.contextWindow = 1_000_000
                chat?.tokensIn = 310_000
                chat?.tokensCached = 6_400_000
                chat?.tokensOut = 48_000
                chat?.costCNY = 6.2
                let running = chat?.bgTasks ?? []
                chat?.bgTasks.append(BackgroundTask(id: "bg", summary: "make watch", outputPath: "", startedAt: now, status: "running"))
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                let quiet = Project(name: "Quiet", path: dir)
                store.projects.append(quiet)
                store.addToBoard("换成新的图标", in: quiet.id)
                let left = OutlookModel.shared.text(balance: 90.52)
                check("the balance is told in hours", left != nil)
                for (name, place, folded) in [("usage", id, false), ("usage-folded", id, true), ("quiet", quiet.id, false), ("quiet-folded", quiet.id, true)] {
                    store.openChat(place)
                    store.panelFolded = folded
                    for dark in [true, false] {
                        let theme = AppTheme.of(dark ? .dark : .light)
                        let window = ContentView().frame(width: 1240, height: 780)
                            .overlay(alignment: .topTrailing) {
                                if name.hasPrefix("usage") {
                                    UsagePopover(balance: Balance.sample, left: left, week: week)
                                        .background(RoundedRectangle(cornerRadius: 10).fill(theme.windowBG).shadow(color: .black.opacity(0.3), radius: 12, y: 4))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.text.opacity(0.12)))
                                        .padding(.top, 38).padding(.trailing, 40)
                                }
                            }
                            .environmentObject(store).ui(13)
                        snapshot(window, out + "/\(name)-\(dark ? "dark" : "light").png", dark: dark)
                    }
                }
                store.panelFolded = false
                store.projects.removeAll { $0.id == quiet.id }
                store.openChat(id)
                chat?.bgTasks = running
                store.providers = real
                Balance.sample = nil
            }
            // The chat is on screen on every page of the project; only elsewhere is it news.
            store.newTask(in: AppStore.general.id)
            store.followPace.quiet = 3
            await wait("silence is told") { told("没有动静了") == 1 }
            await wait("the owner sees that there is something new") { store.triageUnread.contains(id) }
            store.selection = .board(project: id)
            check("its page is enough to have seen it", !store.triageUnread.contains(id))
            draw("board")
            draw("board-narrow", width: 900)
            draw("board-compact", width: 1100)
            check("the board has every task and what is for later", {
                let rows = store.boardRows(id)
                func column(_ t: String) -> BoardRow.Column? { rows.first { $0.title == t }?.column }
                return rows.count == 5 && column("登录页") == .working && column("导出 CSV") == .needsYou && column("深色模式") == .later && column("查登录方式") == .done
            }(), "\(store.boardRows(id).map { ($0.title, $0.column) })")
            for t in store.allTasks where t.phase == .active { store.follow(t) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            check("nothing is told twice", told("没有动静了") == 1 && told("在等用户回答") == 1)

            if let t = named("导出 CSV"), let s = store.liveTaskSession(t) {
                // An answer after a long wait is a fresh start, not silence.
                s.lastEvent = Date(timeIntervalSinceNow: -1000)
            }
            store.openChat(id)
            check("looking at it is enough", !store.triageUnread.contains(id))
            if let t = named("导出 CSV"), let s = store.liveTaskSession(t), let ask = s.pending.first { s.answerQuestion(ask, answers: ["Which separator?": "Comma"]); check("an answer counts as a sign of life", s.lastEvent.timeIntervalSinceNow > -5) }
            write("", root + "/go")
            await wait("both ends are told") { told("“登录页”已结束") == 1 && told("“导出 CSV”已结束") == 1 }
            check("and that it was all", told("没有别的任务在做") >= 1)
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
            check("a long note keeps its lines", BoardStore.load(id)?.items.first { $0.title == "图标" }?.note == long)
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
                  && store.boardRows(id).first { $0.title == "登录页" }?.column == .needsYou)
            @MainActor func card(_ title: String) -> BoardRow? { store.boardRows(id).first { $0.title == title } }
            check("finished work can wait in Later and is no longer asked about",
                  taskRow.flatMap { store.moveOnBoard($0, to: .later, in: id) } == .put && card("登录页")?.place == .later
                  && BoardStore.load(id)?.places.count == 1 && !store.taskLanes(in: id).needsYou.contains { $0.title == "登录页" })
            check("and comes back to Now",
                  card("登录页").flatMap { store.moveOnBoard($0, to: .now, in: id) } == .bringBack && card("登录页")?.column == .needsYou
                  && store.board(id).places.isEmpty)

            // Triage moves cards when it is told to, and nothing is said that did not happen.
            if let chat, let icon = card("图标")?.item {
                @MainActor func notes(_ words: String) -> Int {
                    chat.items.filter { if case .note(_, let t) = $0 { return t.contains(words) }; return false }.count
                }
                store.takeBoard([.init(item: "#" + icon.shortID, move: "soon")], in: id, from: chat)
                check("Triage moves a card", card("图标")?.place == .soon && notes("“图标” → Soon") == 1)
                store.takeBoard([.init(item: icon.shortID, move: "later")], in: id, alone: true, from: chat)
                check("but not by itself", card("图标")?.place == .soon && notes("only when the owner asks") == 1)
                store.takeBoard([.init(item: "#ffffff", done: true), .init(item: "登录页", move: "done"), .init(item: icon.shortID, move: "attic")], in: id, from: chat)
                check("what could not be done is said", notes("no card “#ffffff”") == 1 && notes("only the owner merges") == 1 && notes("no list “attic”") == 1
                      && card("登录页")?.column == .needsYou && store.handTrouble[id]?.count ?? 0 >= 3)
                store.takeBoard([.init(item: "#" + icon.shortID, done: true)], in: id, from: chat)
                check("Triage closes a card by its short id", card("图标")?.column == .done && notes("“图标” → Done") == 1)
                if let done = card("图标") { store.moveOnBoard(done, to: .later, in: id) }
            } else { check("a card for Triage", false) }

            // Cards given to Triage: one whose message still waits behind another turn stays in Now.
            if let chat {
                let items = store.board(id).items.filter { $0.task == nil && $0.doneAt == nil }.prefix(2)
                if items.count == 2, let first = items.first, let last = items.last {
                    let waiting = AppStore.boardMessage(last)
                    store.boardHanded[id] = [first.id: AppStore.boardMessage(first), last.id: waiting]
                    chat.queue.append(QueuedMessage(text: waiting, attachments: [], stretch: .owner, depth: nil))
                    chat.turnText = ""
                    store.takeWork(id, from: chat)
                    check("only the card Triage has read goes back", store.boardHanded[id].map { Array($0.keys) } == [last.id])
                    check("a card Triage did nothing about is said to be as it was",
                          store.handTrouble[id]?.contains { $0.contains(first.title) && $0.contains("is still on the board") } == true
                          && store.handTrouble[id]?.contains { $0.contains(last.title) && $0.contains("is still on the board") } == false)
                    chat.clearQueue()
                    check("and one whose message is removed", store.boardHanded[id]?.isEmpty == true && chat.queue.isEmpty)
                } else { check("two cards for later", false, "\(store.board(id).items)") }
            }

            // The drag path: the list under the pointer, and the lists that take a card.
            let frames: [BoardRow.Place: CGRect] = [
                .now: CGRect(x: 0, y: 0, width: 120, height: 300), .soon: CGRect(x: 126, y: 0, width: 120, height: 300),
                .later: CGRect(x: 252, y: 0, width: 120, height: 300), .done: CGRect(x: 0, y: 310, width: 372, height: 40),
            ]
            let inNow = CGPoint(x: 100, y: 30), inSoon = CGPoint(x: 130, y: 290), inLater = CGPoint(x: 300, y: 30), inDone = CGPoint(x: 300, y: 330)
            check("a drop lands on the list under the pointer",
                  BoardDrop.place(at: inNow, frames: frames) == .now && BoardDrop.place(at: inSoon, frames: frames) == .soon
                  && BoardDrop.place(at: inLater, frames: frames) == .later && BoardDrop.place(at: inDone, frames: frames) == .done
                  && BoardDrop.place(at: CGPoint(x: 900, y: 30), frames: frames) == nil)
            let dropLater = BoardRow(item: Board.Item(title: "Move me"), task: nil, state: nil, column: .later, number: 1)
            let dropDone = BoardRow(item: Board.Item(title: "Done"), task: nil, state: nil, column: .done, number: 2)
            let dropTask = BoardRow(item: Board.Item(title: "Task"), task: sample, state: .working, column: .working, number: 3)
            check("a released card goes to the list under it, if that list takes it",
                  BoardDrop.target(at: inDone, frames: frames, row: dropLater) == .done && BoardDrop.target(at: inLater, frames: frames, row: dropDone) == .later
                  && BoardDrop.target(at: inLater, frames: frames, row: dropLater) == nil && BoardDrop.target(at: inNow, frames: frames, row: dropLater) == .now
                  && BoardDrop.target(at: inSoon, frames: frames, row: dropTask) == .soon && BoardDrop.target(at: inDone, frames: frames, row: dropTask) == nil)

            // What a drop does, for every kind of card.
            func move(_ state: TaskState, _ column: BoardRow.Column, _ to: BoardRow.Place, parked: BoardRow.Place? = nil) -> BoardMove? {
                BoardMove.of(BoardRow(item: nil, task: sample, state: state, column: column, parked: parked), to: to)
            }
            let handed = BoardRow(item: dropLater.item, column: .next)
            check("a thing on the list goes to Triage when it is dragged to Now",
                  BoardMove.of(dropLater, to: .now) == .handOver && BoardMove.of(dropDone, to: .now) == .handOver
                  && handed.place == .now && BoardMove.of(handed, to: .done) == nil && BoardMove.of(handed, to: .later) == nil)
            check("and waits elsewhere without one", BoardMove.of(dropLater, to: .soon) == .put && BoardMove.of(dropDone, to: .later) == .put)
            check("a task dragged to Now starts or goes on",
                  move(.waiting, .next, .now) == .start && move(.interrupted, .later, .now, parked: .soon) == .goOn
                  && move(.setupFailed, .later, .now, parked: .later) == .tryAgain && move(.ready, .later, .now, parked: .soon) == .bringBack)
            check("a working task stops, a closed one opens again, a merged one stays",
                  move(.working, .working, .soon) == .stop && move(.needsYou, .needsYou, .later) == .stop && move(.working, .working, .done) == nil
                  && move(.discarded, .done, .soon) == .reopen && move(.merged, .done, .now) == nil)
            check("any task can wait", move(.ready, .needsYou, .later) == .put && move(.waiting, .next, .later) == .put && move(.waiting, .next, .soon) == nil)
            check("Done finishes a task, and a question has to be answered first",
                  move(.ready, .needsYou, .done) == .close && move(.waiting, .next, .done) == .close && move(.needsYou, .needsYou, .done) == nil)
            check("a thing handed to Triage waits in Now",
                  BoardRow.rows(Board(items: [dropLater.item!]), tasks: [], handed: [dropLater.id], state: { _ in .ready }).first?.place == .now)

            // Where a card stays, in which order, and for how long.
            var placed = Board(items: [dropLater.item!])
            placed.places = [Board.key(sample.id): "soon", Board.key(dropLater.id): "soon"]
            func places(_ s: TaskState) -> [BoardRow.Place] { BoardRow.rows(placed, tasks: [sample], state: { _ in s }).map(\.place) }
            check("a card stays where it was put, but work going on is in Now",
                  places(.ready) == [.soon, .soon] && places(.working) == [.now, .soon] && places(.merged) == [.done, .soon])
            check("an older board file opens without places",
                  (try? JSONDecoder().decode(Board.self, from: Data(#"{"items":[]}"#.utf8)))?.places.isEmpty == true)
            func dated(_ title: String, _ due: String?) -> BoardRow {
                var i = Board.Item(title: title)
                i.due = due
                return BoardRow(item: i, column: .later)
            }
            check("dates come first, the nearest at the top",
                  BoardRow.inOrder([dated("a", nil), dated("b", "2027-03-01"), dated("c", "2027-02-01")], .later).map(\.title) == ["c", "b", "a"])
            check("what waits for the owner is on top of Now",
                  BoardRow.inOrder([dropTask, BoardRow(task: sample, state: .ready, column: .needsYou), BoardRow(task: sample, state: .needsYou, column: .needsYou)], .now)
                      .map(\.state) == [.needsYou, .ready, .working])
            func finished(_ days: Double) -> BoardRow {
                var i = Board.Item(title: "Finished", note: "blue icon")
                i.doneAt = Date(timeIntervalSinceNow: -days * 86400)
                return BoardRow(item: i, column: .done, number: 12)
            }
            check("Done keeps a card for three days", !finished(2.9).isOld && finished(3.1).isOld
                  && BoardRow.inOrder([finished(1), finished(4)], .done).count == 1)
            check("an old one is found by its words or number",
                  ["finish", "BLUE", "#12", " "].allSatisfy { finished(9).matches($0) } && !finished(9).matches("#1") && !finished(9).matches("red"))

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
            write(#"{"current":"B1","old":[]}"#, BoardChatStore.file(broken.id))
            other.removeProject(broken.id)
            check("removing a project cleans its board chat up",
                  !fm.fileExists(atPath: BoardChatStore.file(broken.id))
                  && other.boardChatIDs[broken.id] == nil)

            store.selection = .board(project: id)
            draw("board-timeline")
            store.boardProblems[id] = .init(unreadable: .init(path: "/tmp/board.json.unreadable-1", moved: true), unsaved: true)
            draw("board-problem")
            store.boardProblems[id] = nil
            store.selection = .home(project: id)
            draw("project")

            // Conversations of the board's former chat stay out of the lists.
            let transcriptFolder = SessionIndex.folder(for: main)
            try? fm.createDirectory(atPath: transcriptFolder, withIntermediateDirectories: true)
            for name in ["OLDBOARD", "NORMAL"] {
                write("{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}\n", transcriptFolder + "/\(name).jsonl")
            }
            write(#"{"current":"OLDBOARD","old":[]}"#, BoardChatStore.file(id))
            store.loadBoardChat(id)
            store.refresh(id)
            await wait("the project's conversations are read") { store.sessionLists[id]?.contains { $0.id == "NORMAL" } == true }
            check("an old board chat stays out of History", store.history(in: id).contains { $0.id == "NORMAL" } && !store.history(in: id).contains { $0.id == "OLDBOARD" })
            for name in ["OLDBOARD", "NORMAL"] { try? fm.removeItem(atPath: transcriptFolder + "/\(name).jsonl") }

            for s in store.sessions.values { await s.stopAndWait() }
            print("TRIAGE:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }
}
