import Foundation

extension SelfTest {
    /// Rules that need no conversation: what counts as the owner's words, how output is cut into
    /// lines, the order of tasks, prices, paths, and files that cannot be read.
    static func runTextTest(_ dir: String) {
        let check = Checks("TEXT")

        // Whose words.
        check("HTML is the owner's", !OwnerText.isInternal("<div>why is this red?</div>") && !OwnerText.isInternal("< 5 files"))
        check("a folder with a Chinese name is found as Claude Code names it", SessionIndex.slug("/a/小咖啡馆.b2") == "-a------b2")
        let zh = Say(chinese: true), failedCheck = TaskPlan.Check(command: "make", ok: false, output: "no")
        check("nor are they in Chinese", [TaskPlan.checkpoint(nil, zh), TaskPlan.checkpoint(failedCheck, zh), TaskPlan.outsideMessage(["a"], zh), TaskPlan.fixMessage(failedCheck, zh),
                                          TaskReport.message([], zh), Dispatch.again(zh)].allSatisfy(OwnerText.isInternal))
        check("the owner's language is seen", Say("把 MotionSection.visible 的 TestFlight 限制去掉").chinese && Say(["ok", "先看看日志", "swift build"]).chinese
              && !Say("Add a page for 北京 to the list of cities, please").chinese && !Say("ログイン画面を直して").chinese && !Say(["fix it"]).chinese)
        check("a report names its task in both languages", TaskReport.tasks(in: "Task [a1b2c3] “x” has ended\n任务 [d4e5f6] “y”已结束\n任务 [d4e5f6] again") == ["a1b2c3", "d4e5f6"])
        check("a card's message is known in both languages", AppStore.withoutBoard(AppStore.fromBoard + "x") == "x" && AppStore.withoutBoard(AppStore.fromBoardChinese + "x") == "x"
              && !AppStore.isFromBoard("现在做"))
        check("notices are not", OwnerText.isInternal("<task-notification>x") && OwnerText.isInternal(TaskReport.message([])))
        check("nor what Backroom tells an agent between two stretches",
              [TaskPlan.checkpoint(nil), TaskPlan.outsideMessage(["a"]), TaskPlan.fixMessage(TaskPlan.Check(command: "make", ok: false, output: "no"))].allSatisfy(OwnerText.isInternal)
              && !OwnerText.isInternal("The check failed: make. Why?"))
        let line = #"{"type":"user","message":{"role":"user","content":"<Button> does nothing, fix it"}}"#
        try? (line + "\n").write(toFile: dir + "/html.jsonl", atomically: true, encoding: .utf8)
        check("a title may start with a tag", SessionIndex.firstPrompt(dir + "/html.jsonl")?.hasPrefix("<Button>") == true)

        // Lines.
        var b = LineBuffer()
        check("no line yet", b.add(Data("{\"a\":".utf8)).isEmpty)
        check("lines across pieces", b.add(Data("1}\n{}\n{\"b".utf8)).map { String(decoding: $0, as: UTF8.self) } == [#"{"a":1}"#, "{}"])
        check("the rest", b.add(Data("\":2}\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == [#"{"b":2}"#])

        // Lists in the input, and questions.
        func next(_ s: String) -> String? { ListContinuation.nextLine(in: s, selection: NSRange(location: (s as NSString).length, length: 0))?.insert }
        for (text, want) in [("1. first", "\n2. "), ("  12) item", "\n  13) "), ("- one", "\n- "), ("- [x] done", "\n- [ ] "), ("- ", ""), ("hello", nil)] as [(String, String?)] {
            check("list after \(text)", next(text) == want, next(text) ?? "nil")
        }
        let qs = AskUserQuestion.parse(["questions": [["question": "Pick one?", "header": "Choice", "options": [["label": "A"], ["label": "B"]]],
                                                      ["question": "Many?", "multiSelect": true, "options": [["label": "X"]]]]])
        check("questions are read", qs.count == 2 && qs[0].options.count == 2 && !qs[0].multiSelect && qs[1].multiSelect)

        // Work from the project's chat.
        func item(_ t: String, _ after: String...) -> Dispatch.Item { .init(title: t, request: t, role: nil, after: after) }
        check("tasks come after what they wait for", Dispatch.ordered([item("Use it", "make IT"), item("Make it")]).map(\.title) == ["Make it", "Use it"])
        check("a circle does not hang", Dispatch.ordered([item("A", "B"), item("B", "A"), item("C", "C")]).count == 3)
        let team = try? JSONDecoder().decode(ProjectTeam.self, from: Data(
            #"{"summary":"s","roles":[{"name":"Reviewer","prompt":"Check the rules.\nMore","tools":"Read, Grep"},{"name":"empty"}]}"#.utf8))
        check("a role with something missing", team?.roles.count == 1 && team?.roles.first?.tools == ["Read", "Grep"]
              && team?.roles.first?.description == "Check the rules.")

        // One line of progress for a task row or card.
        let long = AppStore.oneLine(String(repeating: "x", count: 200))
        check("a long progress line is cut short", long.count == 141 && long.hasSuffix("…"), long)
        check("a fenced code block is skipped",
              AppStore.oneLine("```swift\nlet road = 1\n```\nDone: fixed the road.") == "Done: fixed the road.",
              AppStore.oneLine("```swift\nlet road = 1\n```\nDone: fixed the road."))
        check("an unclosed fence skips the rest", AppStore.oneLine("```swift\nlet road = 1").isEmpty)
        check("a quoted fence is skipped too", AppStore.oneLine("> ```\n> code\n> ```\nReal line") == "Real line")
        check("bold and italic marks are removed",
              AppStore.oneLine("__Done__ and *fixed* the road.") == "Done and fixed the road.",
              AppStore.oneLine("__Done__ and *fixed* the road."))
        check("a line that is only marks gives nothing", AppStore.oneLine("** **\nReal line") == "Real line")
        // Tooltips hold one short plain line, never a whole request.
        check("a tooltip is one plain line", TooltipText.short("# Fix **the** [login](x) bug\n\nMore text\nAgain") == "Fix the login bug")
        check("list and quote marks go too", TooltipText.short("  \n> - [x] `one` _two_ three") == "one two three")
        check("a tooltip keeps snake_case", TooltipText.short("fix my_file_name now") == "fix my_file_name now")
        let clipped = TooltipText.short(String(repeating: "word ", count: 40))
        check("tooltips are clipped", clipped.count <= TooltipText.limit && clipped.hasSuffix("…"), "\(clipped.count) \(clipped)")
        check("an empty tooltip falls back", TooltipText.short("  \n**", fallback: "Attachment") == "Attachment")
        let quote = TooltipText.quote(String(repeating: "长", count: 200)) ?? ""
        check("a board quote is clipped", quote.hasPrefix("You said: “") && quote.hasSuffix("”") && quote.count <= 102, "\(quote.count)")

        // A plan that waits is not a finished task.
        var plan = TaskPlan(parts: [.init(title: "a"), .init(title: "b")])
        check("a proposed plan waits", plan.waitsFor == "Its plan waits for you.")
        plan.begin(0, before: "")
        check("not while it works", plan.waitsFor == nil)
        plan.state = .review
        check("part 1 of 2 is not the end", plan.waitsFor?.contains("Part 1 of 2 is finished") == true)
        plan.current = 1
        check("the last one is", plan.waitsFor == nil)

        // Money.
        var p = fakeProvider
        p.mainPrice = .init(cacheHit: 1, input: 10, output: 100)
        let used = ProviderCall.usage(["input_tokens": 500_000, "cache_creation_input_tokens": 500_000, "cache_read_input_tokens": 1_000_000, "output_tokens": 100_000])
        check("helper calls have a price", abs(p.charge(["x": used], for: ChargeSource(kind: .title)) - 21) < 0.001, "\(p.charge(["x": used], for: ChargeSource(kind: .title)))")
        // How long the balance lasts: hours of work, by the spread of what they cost.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func spent(_ cost: Double, hoursAgo: Double, minutes: Double = 10, deepSeek: Bool = true) -> TurnRecord {
            let end = now.addingTimeInterval(-hoursAgo * 3600)
            return TurnRecord(start: end.addingTimeInterval(-minutes * 60), end: end, kind: .turn, provider: "x", deepSeek: deepSeek,
                              use: [.init(model: "m", out: 1, cost: cost)])
        }
        // Ten hours of work at ¥2 an hour, in pieces of 10 minutes that are 5 hours apart.
        let quiet = (1...60).map { spent(1.0 / 3, hoursAgo: Double($0) * 5) }
        let calm = Outlook(quiet, now: now)
        check("only time at work counts, however it is spread", abs((calm?.average ?? 0) - 2) < 0.001 && abs((calm?.dearest ?? 0) - 2) < 0.001
              && calm?.text(balance: 40)?.short == "≈ 20 h of work", "\(String(describing: calm))")
        let later = Outlook(quiet, now: now.addingTimeInterval(86400))
        check("a day without work changes nothing", later == calm && later != nil, "\(String(describing: later))")
        let burst = Outlook(quiet + [spent(10, hoursAgo: 0.1, minutes: 30)], now: now)
        check("a burst counts by its own speed", abs((burst?.current ?? 0) - 20) < 0.001 && burst?.text(balance: 30)?.short == "≈ 1.5 h at this speed"
              && burst?.text(balance: 30)?.low == true && burst?.text(balance: 10)?.short == "≈ 30 min at this speed", "\(String(describing: burst))")
        let rested = Outlook(quiet + [spent(10, hoursAgo: 4, minutes: 30)], now: now)
        check("and keeps it while nothing is at work", abs((rested?.current ?? 0) - 20) < 0.001, "\(String(describing: rested))")
        let busy = Outlook(quiet + [spent(11, hoursAgo: 48.5, minutes: 60)], now: now)
        check("one dear hour is the dearest, not the usual", (busy?.dearest ?? 0) > 5 && (busy?.average ?? 9) < 3.2, "\(String(describing: busy))")
        let both = Outlook((1...4).flatMap { [spent(3, hoursAgo: Double($0) * 10, minutes: 60), spent(3, hoursAgo: Double($0) * 10, minutes: 60)] }, now: now)
        check("agents at work together share the clock", abs((both?.average ?? 0) - 6) < 0.001, "\(String(describing: both))")
        var clock = WorkClock()
        func at(_ s: Double) -> Date { now.addingTimeInterval(s) }
        clock.start(at(0)); clock.ask(at(60)); clock.answer(at(4000)); clock.stop(at(4030)); clock.start(at(90_000))
        check("waiting for an answer and being stopped do not count", clock.take(goesOn: false, at(90_010)) == 100 && clock.take(goesOn: false, at(99_000)) == 0)
        let waited = TurnRecord(start: at(-7200), end: now, kind: .turn, provider: "x", deepSeek: true, use: [], worked: 90)
        check("the record says so", waited.working == 90 && spent(1, hoursAgo: 1).working == 600)
        check("other providers and single turns say nothing", Outlook([spent(5, hoursAgo: 3)], now: now) == nil
              && Outlook((1...9).map { spent(1, hoursAgo: Double($0) * 5, deepSeek: false) }, now: now) == nil
              && calm?.text(balance: 0) == nil)

        // Paths.
        let text = Data("/x/foobar /x/foo-2 /x/foo/a \"/x/foo\" 在/x/foo里".utf8)
        check("a longer name is another folder", ClaudeImport.occurrences(of: "/x/foo", in: text) == 3)
        if !FileManager.default.fileExists(atPath: Paths.blockedFile) {
            let fm = FileManager.default
            try? fm.createDirectory(atPath: dir + "/Real/sub", withIntermediateDirectories: true)
            try? fm.createSymbolicLink(atPath: dir + "/link", withDestinationPath: dir + "/Real")
            SafeFile.write(Data((dir + "/link\n").utf8), to: Paths.blockedFile)
            check("a blocked link blocks its folder", Paths.isBlocked(dir + "/Real/sub") && Paths.isBlocked(dir + "/link"))
            check("whatever the case", Paths.isBlocked(dir + "/real"))
            check("but not its neighbours", !Paths.isBlocked(dir + "/Real2") && !Paths.isBlocked(dir))
            try? fm.removeItem(atPath: Paths.blockedFile)
        }

        // A file that cannot be read is kept.
        let file = dir + "/list.json"
        SafeFile.write(Data("[{".utf8), to: file)
        check("nothing to read", SafeFile.read([Project].self, from: file) == nil)
        SafeFile.write(Data("[]".utf8), to: file)
        let kept = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).first { $0.hasPrefix("list.json.unreadable") }
        check("the old one is still there", kept.flatMap { FileManager.default.contents(atPath: dir + "/" + $0) } == Data("[{".utf8))
        check.finish()
    }

    /// The manual's pages all load, and no link or picture in them leads nowhere.
    static func runManualTest() {
        guard let manual = Manual.load() else { print("FAIL the manual does not load"); exit(1) }
        var ok = manual.pages.count > 1
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: manual.folder.path)) ?? []).filter { $0.hasSuffix(".md") }
        for f in files where manual.page(f) == nil { print("FAIL not in the table of contents:", f); ok = false }
        for p in manual.pages {
            let broken = manual.brokenLinks(in: p)
            print(broken.isEmpty ? "ok  " : "FAIL", p.file, p.title, broken.joined(separator: ", "))
            if !broken.isEmpty { ok = false }
        }
        exit(ok ? 0 : 1)
    }
}
