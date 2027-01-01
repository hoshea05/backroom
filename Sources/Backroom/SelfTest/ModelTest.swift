import Foundation

extension SelfTest {
    /// Model routing: Auto sends clearly hard work to Pro, Main/Pro pin it, the agent can switch
    /// the same session to Pro for a hard step and back, and providers without Pro never change.
    static func runModelTest(_ dir: String) {
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func finish() -> Never {
            print("MODEL:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "" }

        let deep = Provider(name: "Fake DeepSeek", baseURL: "https://api.deepseek.com/anthropic", keychainService: "",
                            mainModel: "main-model", proModel: "pro-model", fastModel: "fast-model",
                            mainPrice: Provider.Price(cacheHit: 0, input: 1_000_000, output: 1_000_000),
                            proPrice: Provider.Price(cacheHit: 0, input: 2_000_000, output: 2_000_000),
                            offPeakHalfPrice: false)
        let noPro = Provider(name: "Fake DeepSeek", baseURL: "https://api.deepseek.com/anthropic", keychainService: "",
                             mainModel: "main-model", proModel: "", fastModel: "fast-model")
        var sameAsMain = noPro
        sameAsMain.proModel = "main-model[1m]"
        let other = Provider(name: "Fake Other", baseURL: "https://example.invalid/anthropic", keychainService: "",
                             mainModel: "main-model", proModel: "pro-model", fastModel: "fast-model")
        check("DeepSeek with a Pro model can use it", deep.canUsePro)
        check("no Pro model cannot", !noPro.canUsePro)
        check("Pro equal to Main cannot", !sameAsMain.canUsePro)
        check("another provider cannot", !other.canUsePro)
        check("the cost ratio is read from the prices",
              deep.proCostRange == "2×" && noPro.proCostRange == nil && other.proCostRange == nil && sameAsMain.proCostRange == nil)

        // Routing by choice.
        check("only the Pro choice uses Pro", ModelChoice.auto.tier(provider: deep) == .main
              && ModelChoice.main.tier(provider: deep) == .main && ModelChoice.pro.tier(provider: deep) == .pro)
        var fallback = true
        for choice in ModelChoice.allCases {
            for p in [noPro, other, sameAsMain] where choice.tier(provider: p) != .main { fallback = false }
        }
        check("a provider without a usable Pro model stays on main for every choice", fallback)
        check("main is the default worker",
              Effort.natural.worker(deep) == "main-model"
              && Effort.natural.worker(deep, tier: .pro) == "pro-model"
              && Effort.natural.worker(noPro, tier: .pro) == "main-model"
              && Effort.natural.worker(other, tier: .pro) == "main-model")

        // The agent's own switching rule.
        let mainText = Effort.natural.protocolText(inTask: true, limit: WorkLimit(), provider: deep, tier: .main)
        check("the rule is in the protocol and tells how to switch both ways",
              mainText.contains("MODEL SWITCHING") && mainText.contains(ModelSwitch.mark(.pro))
              && mainText.contains(ModelSwitch.mark(.main)) && mainText.contains("model: \"opus\""))
        let proText = Effort.natural.protocolText(inTask: true, limit: WorkLimit(), provider: deep, tier: .pro)
        check("the Pro protocol tells the agent how to return to main",
              proText.contains("MODEL SWITCHING") && proText.contains("You are on the Pro model (pro-model)")
              && proText.contains(ModelSwitch.mark(.main)) && proText.contains(ModelSwitch.mark(.pro))
              && proText.contains("model: \"opus\""))
        check("the switching rule names Pro's cost",
              mainText.contains("Pro costs about 2× the main model per token")
              && proText.contains("Pro costs about 2× the main model"))
        check("no rule without a Pro model or on another provider",
              !Effort.natural.protocolText(inTask: true, limit: WorkLimit(), provider: noPro).contains("MODEL SWITCHING")
              && !Effort.natural.protocolText(inTask: true, limit: WorkLimit(), provider: other).contains("MODEL SWITCHING")
              && !Effort.natural.protocolText(inTask: true, limit: WorkLimit(), provider: nil).contains(ModelSwitch.tag))
        check("marks parse",
              ModelSwitch.request(in: "Hard part.\n<backroom-model>pro</backroom-model>") == .pro
              && ModelSwitch.request(in: "Done \(ModelSwitch.mark(.main))") == .main
              && ModelSwitch.request(in: "nothing") == nil)
        check("marks are hidden",
              ModelSwitch.display("Hard part.\n<backroom-model>pro</backroom-model>") == "Hard part."
              && ModelSwitch.display("Done \(ModelSwitch.mark(.main))") == "Done"
              && ModelSwitch.display("Streaming <backroom-mo") == "Streaming"
              && ModelSwitch.display("Only <backroom-model>pro") == "Only"
              && ModelSwitch.display("a < b") == "a < b")

        // Triage dispatch guidance and task model choices.
        let triagePro = Coordinator.prompt(project: "/tmp/p", isRepo: true, team: nil, roles: [], draft: "/tmp/draft.json",
                                           current: nil, language: "en", provider: deep)
        let triageNoPro = Coordinator.prompt(project: "/tmp/p", isRepo: true, team: nil, roles: [], draft: "/tmp/draft.json",
                                             current: nil, language: "en", provider: noPro)
        let triageOther = Coordinator.prompt(project: "/tmp/p", isRepo: true, team: nil, roles: [], draft: "/tmp/draft.json",
                                             current: nil, language: "en", provider: other)
        check("Triage assigns Pro only to genuinely hard problems and names the cost",
              triagePro.contains("Leave \"model\" out") && triagePro.contains("ONLY for a genuinely hard problem")
              && triagePro.contains("\"model\": \"pro\"") && triagePro.contains("pro-model")
              && triagePro.contains("2× the main model per token"), triagePro)
        check("Triage leaves tasks on main without a usable Pro model",
              triageNoPro.contains("no usable Pro model") && triageNoPro.contains("every task runs on the main model (main-model)")
              && !triageNoPro.contains("\"model\": \"pro\""), triageNoPro)
        check("another provider gets the no-Pro Triage guidance",
              triageOther.contains("no usable Pro model") && !triageOther.contains("\"model\": \"pro\""))
        let work = Dispatch.parse(Dispatch.fence + "\n{\"tasks\": [{\"title\": \"Hard\", \"request\": \"Do it.\", \"model\": \"pro\"}, {\"title\": \"Light\", \"request\": \"Small.\"}]}\n```")
        check("dispatch reads a task's model",
              work?.tasks.first?.model == .pro && work?.tasks.last?.model == .auto, "\(String(describing: work))")

        // A task's model choice is optional on disk (old files decode as Auto) and round-trips.
        var sample = WorkTask(projectID: UUID(), title: "sample", request: "r", projectPath: "/p", repo: "/p",
                              subdir: "", baseBranch: "main", branch: "backroom/sample", worktree: "/w",
                              effort: Effort.natural.rawValue)
        check("a task without a model choice defaults to Auto", sample.model == nil && sample.modelChoice == .auto)
        sample.modelChoice = .pro
        let encoded = try? JSONEncoder().encode(sample)
        let roundTrip = encoded.flatMap { try? JSONDecoder().decode(WorkTask.self, from: $0) }
        check("a task's model choice round-trips", roundTrip?.modelChoice == .pro && roundTrip?.model == "pro")
        var oldObject = encoded.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        oldObject?.removeValue(forKey: "model")
        let oldData = oldObject.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        let oldTask = oldData.flatMap { try? JSONDecoder().decode(WorkTask.self, from: $0) }
        check("an old task file without model decodes as Auto",
              oldTask?.modelChoice == .auto && oldTask?.id == sample.id)
        sample.modelChoice = .auto
        check("choosing Auto again clears the stored model", sample.model == nil && sample.modelChoice == .auto)
        sample.modelChoice = .main
        check("Main is stored as its own choice", sample.model == "main" && sample.modelChoice == .main)

        // Cost guard: a Pro task Triage hands out waits for the owner's OK before it starts.
        let guardStore = AppStore()
        guardStore.providers = [deep]
        guardStore.askBeforePro = true
        check("a Pro task from Triage waits for the owner's OK when the guard is on",
              guardStore.holdsForPro(.pro) && !guardStore.holdsForPro(.auto) && !guardStore.holdsForPro(.main))
        guardStore.askBeforePro = false
        check("turning the guard off lets Pro start", !guardStore.holdsForPro(.pro))
        let noProGuard = AppStore()
        noProGuard.providers = [noPro]
        noProGuard.askBeforePro = true
        check("a provider without Pro never holds a task", !noProGuard.holdsForPro(.pro))
        sample.queued = true
        sample.proHold = true
        check("a held Pro task shows the Allow Pro? state",
              TaskState.of(sample, working: false, waiting: false) == .proHold)
        sample.proHold = nil
        check("clearing the hold leaves the task waiting",
              TaskState.of(sample, working: false, waiting: false) == .waiting)
        sample.queued = nil

        // Per-conversation choice is remembered.
        SessionIndex.setModelChoice(.pro, for: "MODEL-TEST-SESSION")
        check("a conversation keeps its model choice", SessionIndex.modelChoice("MODEL-TEST-SESSION") == .pro)
        SessionIndex.setModelChoice(.auto, for: "MODEL-TEST-SESSION")
        check("Auto removes the saved choice", SessionIndex.modelChoice("MODEL-TEST-SESSION") == nil)

        // Replayed history hides marks too and never switches.
        let log = dir + "/replay.jsonl"
        try? #"""
        {"type":"user","message":{"role":"user","content":"hi"}}
        {"type":"assistant","message":{"id":"a1","content":[{"type":"text","text":"Hard part.\n<backroom-model>pro</backroom-model>"}]}}
        """#.write(toFile: log, atomically: true, encoding: .utf8)

        let script = dir + "/fake-claude-model.sh"
        let source = #"""
        #!/bin/sh
        D="$BACKROOM_MODEL_TEST_DIR"
        if [ "$1" = "--help" ]; then echo "  --agents <json>  x"; exit 0; fi
        model=""; resume=""; prev=""
        for a in "$@"; do
          case "$prev" in
          --model) model="$a";;
          --resume) resume="$a";;
          esac
          prev="$a"
        done
        n=$(cat "$D/launch" 2>/dev/null || echo 0)
        n=$((n+1))
        echo "$n" > "$D/launch"
        printf '%s\n' "$@" > "$D/args-$n.txt"
        sid=${resume:-sid-model-1}
        echo '{"type":"system","subtype":"init","session_id":"'"$sid"'","slash_commands":[]}'
        while read -r line; do
          case "$line" in
          *"switched this conversation to the Pro model"*)
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-p","content":[{"type":"text","text":"Hard step finished on Pro. <backroom-model>main</backroom-model>"}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"pro-model":{"inputTokens":20,"cacheReadInputTokens":0,"outputTokens":10,"contextWindow":1000000}}}';;
          *"switched this conversation back to the main model"*)
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-b","content":[{"type":"text","text":"Back on the main model."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"main-model":{"inputTokens":12,"cacheReadInputTokens":0,"outputTokens":6,"contextWindow":1000000}}}';;
          *"complex auto"*)
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-c","content":[{"type":"text","text":"Complex work done. <backroom-model>main</backroom-model>"}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"pro-model":{"inputTokens":10,"cacheReadInputTokens":0,"outputTokens":5,"contextWindow":1000000}}}';;
          *"pinned pro"*)
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-pp","content":[{"type":"text","text":"Pinned pro done."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"pro-model":{"inputTokens":10,"cacheReadInputTokens":0,"outputTokens":5,"contextWindow":1000000}}}';;
          *"pinned main"*)
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-pm","content":[{"type":"text","text":"Pinned main done."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"main-model":{"inputTokens":10,"cacheReadInputTokens":0,"outputTokens":5,"contextWindow":1000000}}}';;
          *"start hard"*)
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-h","content":[{"type":"text","text":"Hard step needed. <backroom-model>pro</backroom-model>"}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"main-model":{"inputTokens":10,"cacheReadInputTokens":0,"outputTokens":5,"contextWindow":1000000}}}';;
          *"busy same"*)
            sleep 1
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-bs","content":[{"type":"text","text":"Busy work done."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"main-model":{"inputTokens":10,"cacheReadInputTokens":0,"outputTokens":5,"contextWindow":1000000}}}';;
          *"ordinary"*)
            echo '{"type":"assistant","message":{"id":"m-'"$n"'-o","content":[{"type":"text","text":"Ordinary work done."}],"usage":{"input_tokens":1}}}'
            echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{"main-model":{"inputTokens":10,"cacheReadInputTokens":0,"outputTokens":5,"contextWindow":1000000}}}';;
          esac
        done
        """#
        try? source.write(toFile: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)

        func launches(_ d: String) -> Int { Int(read(d + "/launch").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        func arg(_ d: String, _ n: Int, _ flag: String) -> String? {
            let lines = read(d + "/args-\(n).txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let i = lines.firstIndex(of: flag), i + 1 < lines.count else { return nil }
            return lines[i + 1]
        }
        func notes(_ s: ClaudeSession) -> [String] {
            s.items.compactMap { if case .note(_, let t) = $0 { return t } else { return nil } }
        }
        func assistant(_ s: ClaudeSession) -> String {
            s.items.compactMap { if case .assistant(_, let t) = $0 { return t } else { return nil } }.joined(separator: "\n")
        }
        func scenario(_ name: String) -> String {
            let d = dir + "/" + name
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            setenv("BACKROOM_MODEL_TEST_DIR", d, 1)
            return d
        }

        Task { @MainActor in
            let replayed = ClaudeSession(project: Project(name: "replay", path: dir),
                                         resume: SessionInfo(id: "r1", title: "r", date: Date(), file: log))
            await SelfTest.wait(10) { !replayed.loading }
            let replayedTexts = replayed.items.compactMap { item -> String? in
                if case .assistant(_, let t) = item { return t } else { return nil }
            }
            check("replayed chat hides marks", replayedTexts == ["Hard part."] && replayed.modelTier == .main, "\(replayedTexts)")

            // The info panel shows the routed model before a conversation starts.
            let preview = ClaudeSession(project: Project(name: "preview", path: dir))
            preview.fixThinking(.high)
            check("a High-thinking Auto conversation stays on main",
                  preview.shownTier(deep) == .main && preview.shownModel(deep) == "main-model", preview.shownModel(deep))
            preview.fixThinking(.low)
            check("a Low-thinking Auto conversation shows main before it starts",
                  preview.shownTier(deep) == .main && preview.shownModel(deep) == "main-model", preview.shownModel(deep))
            preview.setModelChoice(.pro, provider: deep)
            check("a Pro-pinned conversation shows Pro before it starts", preview.shownModel(deep) == "pro-model")
            check("a no-Pro provider shows main even when pinned Pro",
                  preview.shownModel(noPro) == "main-model" && preview.shownModel(other) == "main-model")

            // Auto never goes to Pro, not even when the agent asks.
            let d0 = scenario("auto-mark")
            let am = ClaudeSession(project: Project(name: "auto-mark", path: dir))
            am.send("please start hard", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d0) == 1 && !am.busy && assistant(am).contains("Hard step needed.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("Auto stays on main when the agent asks for Pro", launches(d0) == 1 && am.modelTier == .main, "\(launches(d0))")
            check("and is not told about switching", !read(d0 + "/args-1.txt").contains("MODEL SWITCHING"))
            check("work gets the usual depth", am.thinking == .high)
            await am.stopAndWait()

            // Where the owner chose Pro, the agent can go to Pro and back.
            let d1 = scenario("hard")
            let s = ClaudeSession(project: Project(name: "main", path: dir))
            s.modelChoice = .pro
            s.send("complex auto", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d1) == 2 && !s.busy && assistant(s).contains("Back on the main model.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("cost counts both models across restarts", abs(s.costCNY - 48) < 0.001, "\(s.costCNY)")
            s.send("please start hard", effort: .natural, provider: deep)
            let switched = await SelfTest.wait(20) { launches(d1) == 4 && !s.busy && s.modelTier == .main }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("a hard step switches to Pro and back", switched && launches(d1) == 4, "\(launches(d1)) \(notes(s))")
            check("each launch has its model", (1...4).map { arg(d1, $0, "--model") } == ["pro-model", "main-model", "pro-model", "main-model"])
            check("Pro launch resumes the same session", arg(d1, 1, "--resume") == nil && arg(d1, 3, "--resume") == "sid-model-1"
                  && arg(d1, 4, "--resume") == "sid-model-1" && s.sessionID == "sid-model-1")
            let shown = assistant(s)
            check("the hard step ran on Pro", shown.contains("Hard step needed.") && shown.contains("Hard step finished on Pro."), shown)
            check("marks never show in the chat", !shown.contains(ModelSwitch.tag), shown)
            let users = s.items.compactMap { if case .user(_, let t, _, _) = $0 { return t } else { return nil } }
            check("continuations are not user messages", users == ["complex auto", "please start hard"], "\(users)")
            let ns = notes(s)
            check("switches are noted", ns.contains { $0.contains("Switched to pro-model") }
                  && ns.contains { $0.contains("Back to the main model (main-model)") }, "\(ns)")
            check("the agent got the rule", read(d1 + "/args-1.txt").contains("MODEL SWITCHING")
                  && read(d1 + "/args-1.txt").contains(ModelSwitch.mark(.pro)))
            await s.stopAndWait()

            // Ordinary work never switches.
            let d2 = scenario("ordinary")
            let o = ClaudeSession(project: Project(name: "ordinary", path: dir))
            o.send("ordinary work", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d2) == 1 && !o.busy && assistant(o).contains("Ordinary work done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("ordinary task never restarts", launches(d2) == 1 && arg(d2, 1, "--model") == "main-model", "\(launches(d2))")
            check("ordinary task stays on main", o.modelTier == .main && !notes(o).contains { $0.contains("Switched") })
            await o.stopAndWait()

            // No Pro model configured: a mark is hidden and ignored.
            let d3 = scenario("nopro")
            let np = ClaudeSession(project: Project(name: "nopro", path: dir))
            np.send("start hard", effort: .natural, provider: noPro)
            await SelfTest.wait(20) { launches(d3) == 1 && !np.busy && assistant(np).contains("Hard step needed.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("no Pro configured never switches", launches(d3) == 1 && arg(d3, 1, "--model") == "main-model"
                  && np.modelTier == .main, "\(launches(d3))")
            check("mark hidden without Pro", !assistant(np).contains(ModelSwitch.tag) && !notes(np).contains { $0.contains("Switched") })
            check("no rule sent without Pro", !read(d3 + "/args-1.txt").contains("MODEL SWITCHING"))
            await np.stopAndWait()

            // Another provider: a mark is hidden and ignored too.
            let d4 = scenario("other")
            let ot = ClaudeSession(project: Project(name: "other", path: dir))
            ot.send("start hard", effort: .natural, provider: other)
            await SelfTest.wait(20) { launches(d4) == 1 && !ot.busy && assistant(ot).contains("Hard step needed.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("another provider never switches", launches(d4) == 1 && arg(d4, 1, "--model") == "main-model"
                  && ot.modelTier == .main, "\(launches(d4))")
            check("no rule sent on another provider", !read(d4 + "/args-1.txt").contains("MODEL SWITCHING"))
            await ot.stopAndWait()

            // Pro starts on Pro, and the agent's mark returns it to main.
            let d5 = scenario("complex")
            let c = ClaudeSession(project: Project(name: "complex", path: dir))
            c.fixThinking(.high)
            c.modelChoice = .pro
            c.send("complex auto", effort: .natural, provider: deep)
            await SelfTest.wait(20) {
                launches(d5) == 2 && !c.busy && assistant(c).contains("Back on the main model")
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("the Pro choice starts on the Pro model", arg(d5, 1, "--model") == "pro-model",
                  arg(d5, 1, "--model") ?? "nil")
            check("the Pro start gets the Pro protocol",
                  read(d5 + "/args-1.txt").contains("You are on the Pro model (pro-model)")
                  && read(d5 + "/args-1.txt").contains(ModelSwitch.mark(.main)))
            check("the in-task mark returns the task to main", launches(d5) == 2
                  && arg(d5, 2, "--model") == "main-model" && arg(d5, 2, "--resume") == "sid-model-1"
                  && c.modelTier == .main, "\(launches(d5))")
            check("continuation after the return is not a user message",
                  c.items.compactMap { if case .user(_, let t, _, _) = $0 { return t } else { return nil } } == ["complex auto"])
            check("a Pro task shows the live model", c.shownModel(deep) == "main-model", c.shownModel(deep))
            await c.stopAndWait()

            // An explicit Pro choice pins an ordinary task to Pro.
            let d6 = scenario("pinned-pro")
            let pp = ClaudeSession(project: Project(name: "pinned-pro", path: dir))
            pp.modelChoice = .pro
            pp.send("pinned pro", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d6) == 1 && !pp.busy && assistant(pp).contains("Pinned pro done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("Pro choice pins an ordinary task to Pro", launches(d6) == 1
                  && arg(d6, 1, "--model") == "pro-model" && pp.modelTier == .pro,
                  arg(d6, 1, "--model") ?? "nil")
            await pp.stopAndWait()

            // An explicit Main choice keeps a High-thinking task on the main model.
            let d7 = scenario("pinned-main")
            let pm = ClaudeSession(project: Project(name: "pinned-main", path: dir))
            pm.modelChoice = .main
            pm.fixThinking(.high)
            pm.send("pinned main", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d7) == 1 && !pm.busy && assistant(pm).contains("Pinned main done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("Main choice keeps a High-thinking task on main", launches(d7) == 1
                  && arg(d7, 1, "--model") == "main-model" && pm.modelTier == .main
                  && !read(d7 + "/args-1.txt").contains("You are on the Pro model"),
                  arg(d7, 1, "--model") ?? "nil")
            await pm.stopAndWait()

            // High thinking falls back to main when the provider has no usable Pro model.
            let d8 = scenario("nopro-complex")
            let nc = ClaudeSession(project: Project(name: "nopro-complex", path: dir))
            nc.fixThinking(.high)
            nc.modelChoice = .pro
            nc.send("complex auto", effort: .natural, provider: noPro)
            await SelfTest.wait(20) { launches(d8) == 1 && !nc.busy && assistant(nc).contains("Complex work done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("no Pro configured falls back to main for the Pro choice", launches(d8) == 1
                  && arg(d8, 1, "--model") == "main-model" && nc.modelTier == .main
                  && !read(d8 + "/args-1.txt").contains("You are on the Pro model"),
                  arg(d8, 1, "--model") ?? "nil")
            await nc.stopAndWait()

            let d9 = scenario("other-complex")
            let oc = ClaudeSession(project: Project(name: "other-complex", path: dir))
            oc.fixThinking(.high)
            oc.modelChoice = .pro
            oc.send("complex auto", effort: .natural, provider: other)
            await SelfTest.wait(20) { launches(d9) == 1 && !oc.busy && assistant(oc).contains("Complex work done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("another provider never starts on Pro", launches(d9) == 1
                  && arg(d9, 1, "--model") == "main-model" && oc.modelTier == .main,
                  arg(d9, 1, "--model") ?? "nil")
            await oc.stopAndWait()

            // Changing a task's model choice restarts an idle session only when the tier changes.
            let d10 = scenario("switch-choice")
            let sc = ClaudeSession(project: Project(name: "switch-choice", path: dir))
            sc.send("ordinary work", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d10) == 1 && !sc.busy && assistant(sc).contains("Ordinary work done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("ordinary Auto runs on main", arg(d10, 1, "--model") == "main-model"
                  && sc.running && sc.modelTier == .main)
            sc.setModelChoice(.main, provider: deep)
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("a choice change that keeps the tier does not restart",
                  launches(d10) == 1 && sc.running && sc.modelChoice == .main && sc.modelTier == .main)
            sc.setModelChoice(.pro, provider: deep)
            check("the choice is remembered at once", sc.modelChoice == .pro && sc.shownModel(deep) == "main-model",
                  sc.shownModel(deep))
            sc.send("ordinary work", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d10) == 2 && !sc.busy && assistant(sc).contains("Ordinary work done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("the live conversation moved to the Pro model", launches(d10) == 2
                  && arg(d10, 2, "--model") == "pro-model" && arg(d10, 2, "--resume") == "sid-model-1"
                  && sc.modelTier == .pro && sc.shownModel(deep) == "pro-model", arg(d10, 2, "--model") ?? "nil")
            await sc.stopAndWait()

            // Changing to a choice with the same tier while a turn runs does not restart it.
            let d11 = scenario("busy-choice")
            let bc = ClaudeSession(project: Project(name: "busy-choice", path: dir))
            bc.send("busy same", effort: .natural, provider: deep)
            await SelfTest.wait(20) { launches(d11) == 1 && bc.busy && bc.running }
            bc.setModelChoice(.main, provider: deep)
            check("a same-tier choice change while busy does not restart",
                  launches(d11) == 1 && bc.busy && bc.modelChoice == .main)
            await SelfTest.wait(20) { !bc.busy && assistant(bc).contains("Busy work done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("the busy turn kept its model", launches(d11) == 1 && bc.modelTier == .main)
            bc.send("ordinary work", effort: .natural, provider: deep)
            await SelfTest.wait(20) { !bc.busy && assistant(bc).contains("Ordinary work done.") }
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("no needless restart after a same-tier choice change while busy", launches(d11) == 1)
            await bc.stopAndWait()
            finish()
        }
    }
}
