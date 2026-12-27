import Foundation

extension SelfTest {
    /// Rules that need no conversation: what counts as the owner's words, how output is cut into
    /// lines, the order of tasks, prices, paths, and files that cannot be read.
    static func runTextTest(_ dir: String) {
        let check = Checks("TEXT")

        // Whose words.
        check("HTML is the owner's", !OwnerText.isInternal("<div>why is this red?</div>") && !OwnerText.isInternal("< 5 files"))
        check("notices are not", OwnerText.isInternal("<task-notification>x") && OwnerText.isInternal(TaskReport.message([])))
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
        // Balance ETA: the faster of today's pace and the window average, else the session pace.
        let etaCases: [(String, Double, Double, Double, UsageLog.Pace?, String?, String?)] = [
            ("today", 12.5, 0.4, 180.0, UsageLog.Pace(perDay: 2.0, days: 1), "~6d 6h", "at ¥2.00/day (today's pace)"),
            ("average", 12.5, 0.4, 180.0, UsageLog.Pace(perDay: 1.5, days: 4, averagePerDay: 1.5),
             "~8d 8h", "at ¥1.50/day (4-day avg)"),
            ("burst day", 12.5, 0.4, 180.0,
             UsageLog.Pace(perDay: 4.0, days: 6, todayPerDay: 4.0, averagePerDay: 1.5, usesToday: true),
             "~3d 3h", "at ¥4.00/day (today's pace) · ¥1.50/day 6-day avg"),
            ("this session", 12.5, 0.4, 180.0, nil as UsageLog.Pace?, "~1h 33m active", "at this session's pace (¥8.00/h active)"),
            ("nothing known", 12.5, 0.0, 0.0, nil as UsageLog.Pace?, nil as String?, nil as String?),
            ("small balance", 0.3, 0.4, 180.0, UsageLog.Pace(perDay: 2.0, days: 1), "~3h 36m", "at ¥2.00/day (today's pace)"),
        ]
        for (name, balance, cost, active, pace, wantText, wantDetail) in etaCases {
            let eta = UsageLog.eta(balance: balance, sessionCost: cost, activeSeconds: active, pace: pace)
            check("the balance lasts: \(name)", eta?.text == wantText && eta?.detail == wantDetail,
                  "\(eta?.text ?? "nil") | \(eta?.detail ?? "nil")")
        }
        // Daily pace: a burst today outruns the window average; the first hour skips today's
        // rate; zero or out-of-window data gives no pace.
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let noon = df.date(from: "2026-12-18 12:00") ?? Date()
        let early = df.date(from: "2026-12-18 00:20") ?? Date()
        var burstDays: [String: Double] = ["2026-12-18": 5.0]
        for d in 12...17 { burstDays["2026-12-\(d)"] = 1.0 }
        let burst = UsageLog.pace(now: noon, window: 7, days: burstDays)
        let burstAvg = 11.0 / 6.5
        check("burst day uses today's pace", burst?.days == 7 && burst?.usesToday == true
              && abs((burst?.perDay ?? 0) - 10.0) < 1e-9
              && abs((burst?.todayPerDay ?? 0) - 10.0) < 1e-9
              && abs((burst?.averagePerDay ?? 0) - burstAvg) < 1e-9, "\(String(describing: burst))")
        let burstETA = UsageLog.eta(balance: 12.5, sessionCost: 0, activeSeconds: 0, pace: burst)
        check("burst day detail names both rates", burstETA?.text == "~1d 6h"
              && burstETA?.detail == "at ¥10.00/day (today's pace) · ¥1.69/day 7-day avg",
              "\(burstETA?.text ?? "nil") | \(burstETA?.detail ?? "nil")")
        var earlierDays = burstDays
        earlierDays.removeValue(forKey: "2026-12-18")
        let steady = UsageLog.pace(now: noon, window: 7, days: earlierDays)
        let steadyAvg = 6.0 / 6.5
        check("when today is slower the window average answers", steady?.usesToday == false
              && steady?.todayPerDay == 0 && abs((steady?.perDay ?? 0) - steadyAvg) < 1e-9,
              "\(String(describing: steady))")
        let floorPace = UsageLog.pace(now: early, window: 7, days: burstDays)
        let floorAvg = 11.0 / (6.0 + 20.0 / 1440.0)
        check("first hour skips today's rate", floorPace?.usesToday == false && floorPace?.todayPerDay == nil
              && abs((floorPace?.perDay ?? 0) - floorAvg) < 1e-9, "\(String(describing: floorPace))")
        let floorETA = UsageLog.eta(balance: 12.5, sessionCost: 0, activeSeconds: 0, pace: floorPace)
        check("first hour explains the window average", floorETA?.detail == "at ¥1.83/day (7-day avg)",
              floorETA?.detail ?? "nil")
        check("first day in the first hour falls back to the session",
              UsageLog.pace(now: early, window: 7, days: ["2026-12-18": 2.0]) == nil)
        check("zero data gives no pace", UsageLog.pace(now: noon, window: 7, days: [:]) == nil
              && UsageLog.pace(now: noon, window: 7, days: ["2026-12-18": 0]) == nil
              && UsageLog.pace(now: noon, window: 7, days: ["2026-11-01": 9]) == nil)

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
