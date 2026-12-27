import Foundation

extension SelfTest {
    /// The chat gets to know a project: its proposal is read, used only once accepted, and then given
    /// to the project's conversations. The fake `claude` writes the file it was told to write.
    static func runTeamTest(_ dir: String) {
        let fm = FileManager.default
        var failed: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "ok  " : "FAIL", name, ok ? "" : detail())
            if !ok { failed.append(name) }
        }
        func wait(_ what: String, _ until: () -> Bool) async {
            let start = Date()
            while !until(), Date().timeIntervalSince(start) < 15 { try? await Task.sleep(nanoseconds: 50_000_000) }
            check(what, until())
        }
        let main = dir + "/proj"
        try? fm.createDirectory(atPath: main, withIntermediateDirectories: true)
        let script = dir + "/fake-claude-team.sh"
        let body = #"""
        #!/bin/sh
        printf '%s\n' "$@" > ../args.txt
        draft=$(grep -o '/.*draft\.json$' ../args.txt | head -1)
        echo '{"type":"system","subtype":"init","session_id":"S'$$'","slash_commands":[]}'
        while read line; do
          case "$line" in
          *"fix it"*|*"Get to know"*)
            echo '{"summary":"A game.","notes":"No network.","check":"make test","setupCommand":"make deps","baseBranch":"","roles":[{"name":"Rules Checker","description":"Checks the rules","prompt":"Read RULES.md.","tools":["Read"]},{"name":"coder","description":"x","prompt":"y"}]}' > "$draft";;
          *break*) echo '{"roles":' > "$draft";;
          *delegate*)
            echo '{"type":"assistant","message":{"id":"m2","content":[{"type":"tool_use","id":"tool1","name":"Agent","input":{"description":"check it","subagent_type":"rules-checker","prompt":"p"}}],"usage":{"input_tokens":1}}}'
            sleep 2
            echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool1","content":"fine"}]}}';;
          esac
          echo '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}'
        done
        """#
        try? body.write(toFile: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        setenv("BACKROOM_CLAUDE_PATH", script, 1)
        ClaudeFlags.probe("/bin/echo", path: "/bin:/usr/bin")
        check("no --agents for an old Claude Code", !ClaudeFlags.agents)
        let help = dir + "/help.sh"
        try? "#!/bin/sh\necho '  --agents <json>  x'\n".write(toFile: help, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: help)
        ClaudeFlags.probe(help, path: "/bin:/usr/bin")
        check("--agents is known", ClaudeFlags.agents)

        let store = AppStore()
        let provider = Provider(name: "Fake", baseURL: "http://127.0.0.1:1", keychainService: "",
                                mainModel: "fake", proModel: "", fastModel: "")
        store.providers = [provider]
        let project = Project(name: "Game", path: main)
        store.projects = [project]
        let id = project.id
        func args() -> String { (try? String(contentsOfFile: dir + "/args.txt", encoding: .utf8)) ?? "" }

        Task { @MainActor in
            store.loadTeam(id)
            store.openProject(id)
            let start = store.chatSelection(id)
            check("a project opens on its chat", store.selection == start && store.isTriage(start) && store.page == id)
            check("the chat costs nothing before the first message", store.session(for: start)?.running == false)
            store.selection = .home(project: id)
            store.startNew(in: id)
            check("new work begins in the chat", store.selection == start)

            store.openChat(id, message: "Get to know this project")
            await wait("the chat proposes a setup") { store.teamDrafts[id]?.team != nil }
            let draft = store.teamDrafts[id]?.team
            check("names are cleaned, own roles left out", draft?.roles.map(\.name) == ["rules-checker"], "\(String(describing: draft))")
            check("the chat has its own rules", args().contains("ROLE: TRIAGE") && args().contains("is not a git repository") && !args().contains("HOW YOU WORK"))
            check("nothing is used before it is accepted", store.teams[id] == nil && store.projects[0].setupCommand == nil
                  && store.agentSetup(id, role: .coder) == AgentSetup())
            check("the conversation is kept", store.projects[0].triageSession != nil && store.triageSelection(id) != nil)

            let file = TeamStore.draftFile(id)
            let mine = await AutoJudge.judge(tool: "Write", input: ["file_path": file], project: main, provider: provider, allowedFile: file)
            let other = await AutoJudge.judge(tool: "Write", input: ["file_path": main + "/a"], project: main, provider: provider, allowedFile: file)
            check("the chat may write only its proposal", mine.allow && !other.allow)

            store.openChat(id, message: "break")
            await wait("an unreadable proposal is reported") { store.teamDrafts[id]?.error != nil }
            store.acceptDraft(id)
            check("and cannot be accepted", store.teams[id] == nil)
            store.openChat(id, message: "fix it")
            await wait("and can be repaired") { store.teamDrafts[id]?.team != nil }

            store.projects[0].baseBranch = "old"
            store.acceptDraft(id)
            check("accepted", store.teams[id]?.roles.count == 1 && store.teamDrafts[id] == nil
                  && store.projects[0].setupCommand == "make deps")
            check("a draft without a base branch clears the old one", store.projects[0].baseBranch == nil
                  && store.setup(id).baseBranch == "", "\(String(describing: store.projects[0].baseBranch))")
            let checker = WorkTask.Role(rawValue: "rules-checker")
            check("a role knows who it is", checker.label == "Rules checker"
                  && store.agentSetup(id, role: checker).prompt?.contains("You work as this project's Rules checker: Read RULES.md.") == true)

            store.newTask(in: id)
            guard let sel = store.selection, let s = store.session(for: sel) else { check("chat", false); exit(1) }
            s.send("delegate", effort: .steps, provider: provider)
            await wait("the sub-agent shows as working") { s.activeRole == checker.rawValue }
            check("the chat has the project's team", args().contains("--agents\n") && args().contains("rules-checker") && args().contains("A game."))
            await wait("and is idle afterwards") { !s.busy && s.activeRole == nil }

            // Old conversations are folded away; the open one and the project's chat are not among them.
            let triage = store.projects[0].triageSession ?? ""
            store.sessionLists[id] = ["old", "older", triage].map { SessionInfo(id: $0, title: $0, date: Date(), file: dir + "/" + $0) }
            store.claudeLists[id] = []
            store.openProject(id)
            store.sessionLists[id] = ["old", "older", triage].map { SessionInfo(id: $0, title: $0, date: Date(), file: dir + "/" + $0) }
            check("history holds old conversations", store.history(in: id).count == 2 && store.openChats(in: id).isEmpty)
            store.selection = .session(project: id, id: "old")
            check("an opened one leaves it", store.history(in: id).map(\.id) == ["older"] && store.openChats(in: id).map(\.id) == ["old"])

            // What the owner changes on the project's page, and what the chat was asked to remember.
            var setup = store.setup(id)
            setup.check = "make fast"
            store.saveSetup(setup, for: id)
            store.addNote("Ask Ann first.", to: id)
            store.addNote("Ask Ann first.", to: id)
            check("the setup can be edited", store.teams[id]?.check == "make fast" && store.teams[id]?.roles.count == 1
                  && store.teams[id]?.notes == "No network.\nAsk Ann first.")
            setup.notes = "Keep me."
            setup.baseBranch = "dev"
            store.saveSetup(setup, for: id)
            check("the owner can set notes and a base branch", store.setup(id).notes == "Keep me."
                  && store.setup(id).baseBranch == "dev" && store.projects[0].baseBranch == "dev")
            setup.baseBranch = ""
            store.saveSetup(setup, for: id)
            check("clearing the base branch resets it to the repository's branch", store.setup(id).baseBranch == ""
                  && store.teams[id]?.baseBranch == "" && store.projects[0].baseBranch == nil,
                  "\(String(describing: store.projects[0].baseBranch))")
            setup.notes = ""
            store.saveSetup(setup, for: id)
            check("the owner's notes can be cleared", store.setup(id).notes == "" && store.teams[id]?.notes == "")
            store.saveProgressNotes("Check the north road next.", in: id)
            check("progress notes are saved in the project's own folder",
                  store.progress[id]?.notes == "Check the north road next." && ProgressStore.load(id).notes == "Check the north road next."
                  && ProgressStore.file(id) == dir + "/projects/" + id.uuidString.lowercased() + "/progress.json")
            store.saveProgressNotes("", in: id)
            check("and cleared", store.progress[id]?.notes == "" && ProgressStore.load(id).notes.isEmpty)
            let fresh = Project(name: "New", path: dir)
            store.projects.append(fresh)
            store.addNote("Only a note", to: fresh.id)
            check("a note alone is not a setup", store.teams[fresh.id]?.notes == "Only a note" && store.teams[fresh.id]?.isIntroduced == false)

            // Notes are shown one rule per line; list markers are dropped.
            let parsed = SetupText.rules("- No network.\n\n  * Ask Ann first.  \n1. Run tests\n2) Commit\n• Check the log\n· Final rule\n-without space")
            check("notes split into one rule per line", parsed == ["No network.", "Ask Ann first.", "Run tests", "Commit", "Check the log", "Final rule", "-without space"], "\(parsed)")
            check("blank notes have no rules", SetupText.rules("  \n\n ").isEmpty)

            // A proposed setup shows only what differs from the accepted one.
            var accepted = ProjectTeam()
            accepted.summary = "A game."
            accepted.notes = "No network.\nAsk Ann first."
            accepted.check = "make test"
            accepted.setupCommand = "make deps"
            accepted.roles = [TeamRole(name: "reviewer", description: "Reviews", prompt: "Look.")]
            var proposed = accepted
            proposed.check = "make fast"
            proposed.notes = "No network.\nAsk Ann first.\nRun lint.\n"
            proposed.roles = [TeamRole(name: "reviewer", description: "Reviews well", prompt: "Look."), TeamRole(name: "tester", description: "Tests", prompt: "Test.")]
            let diff = SetupDiff(accepted: accepted, proposed: proposed)
            check("changed fields are listed", diff.changes.map(\.title) == ["Check command"] && diff.changes.first?.old == "make test" && diff.changes.first?.new == "make fast")
            check("notes show additions", diff.notesAdded == ["Run lint."] && diff.notesRemoved.isEmpty)
            check("roles show additions and changes", diff.rolesAdded.map(\.name) == ["tester"] && diff.rolesChanged.map(\.new.name) == ["reviewer"] && diff.rolesRemoved.isEmpty)
            check("the rest is unchanged", diff.unchanged.map(\.title) == ["About", "Setup command", "Every agent knows"] && diff.rolesUnchanged.isEmpty && diff.unchangedCount == 3 && !diff.isEmpty)
            check("an identical proposal has no changes", SetupDiff(accepted: accepted, proposed: accepted).isEmpty)
            var trimmed = accepted
            trimmed.notes = "Ask Ann first."
            trimmed.roles = []
            let removed = SetupDiff(accepted: accepted, proposed: trimmed)
            check("removed notes and roles show", removed.notesRemoved == ["No network."] && removed.rolesRemoved.map(\.name) == ["reviewer"] && removed.notesAdded.isEmpty)
            var repeated = accepted
            repeated.notes = "No network.\nNo network."
            let extra = SetupDiff(accepted: accepted, proposed: repeated)
            check("a repeated rule counts once more", extra.notesAdded == ["No network."] && extra.notesRemoved == ["Ask Ann first."] && extra.rolesUnchanged.map(\.name) == ["reviewer"] && extra.unchangedCount == 5)

            // Sub-agents the repository brings along count as a team.
            try? fm.createDirectory(atPath: main + "/.claude/agents", withIntermediateDirectories: true)
            try? "---\nname: tester\ndescription: \"Runs tests\"\n---\nx".write(toFile: main + "/.claude/agents/t.md", atomically: true, encoding: .utf8)
            store.loadTeam(id)
            check("the repository's own sub-agents show", store.roles(in: id).map(\.name) == ["rules-checker", "tester"])

            for s in store.sessions.values { await s.stopAndWait() }
            print("TEAM:", failed.isEmpty ? "PASS" : "FAIL " + failed.joined(separator: "; "))
            exit(failed.isEmpty ? 0 : 1)
        }
    }
}
