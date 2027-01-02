import Foundation

/// What Triage hands out at the end of a turn: new tasks, messages to tasks that are open, changes
/// to the board, and notes for the project. It comes as one block of data, which is not shown.
struct Dispatch: Equatable {
    struct Item: Equatable {
        var title: String
        /// Everything the agent has to know; it does not see the chat.
        var request: String
        var role: String?
        /// Titles or ids of tasks that have to be closed first.
        var after: [String] = []
        /// The task whose work it looks at, for a review or a test.
        var about: String?
        /// The line in the project's history when it is merged; nil = the title.
        var commit: String?
        /// Which model the task should run on (Auto when omitted).
        var model: ModelChoice = .auto
    }
    struct Message: Equatable {
        var task: String
        var text: String
    }
    var tasks: [Item] = []
    var messages: [Message] = []
    /// Open tasks the owner wants to hold still.
    var stop: [String] = []
    var notes: [String] = []
    /// Notes that are not true any more.
    var forget: [String] = []
    var board: [Board.Change] = []

    var isEmpty: Bool {
        tasks.isEmpty && messages.isEmpty && stop.isEmpty && notes.isEmpty && forget.isEmpty && board.isEmpty
    }

    static let fence = "```backroom-work"
    /// A line break inside JSON text is written as \n, so this only matches the real end.
    private static let end = "\n```"

    /// All blocks in `text` together; nil without one that can be read.
    static func parse(_ text: String) -> Dispatch? {
        var out = Dispatch()
        for body in blocks(text) {
            guard let d = read(body) else { continue }
            out.tasks += d.tasks
            out.messages += d.messages
            out.stop += d.stop
            out.notes += d.notes
            out.forget += d.forget
            out.board += d.board
        }
        return out.isEmpty ? nil : out
    }

    /// A block is there that cannot be read, so something was not handed out.
    static func isBroken(_ text: String) -> Bool { blocks(text).contains { read($0) == nil } }

    /// What Triage is told then. It starts like Backroom's own messages, so it is not shown.
    static func again(_ say: Say = .english) -> String { say("""
    <backroom-again>
    This is from Backroom, not from the owner. A backroom-work block in your last answer is not valid JSON, so nothing in that answer has
    been started or passed on. Write all of it once more in one block, and nothing else: one JSON object, quotes inside a text as \\", line breaks as
    \\n, no other backslashes, nothing after the last }.
    </backroom-again>
    """, """
    <backroom-again>
    这是 Backroom 说的，不是用户说的。你上一条回答里的 backroom-work 块不是有效的 JSON，所以那条回答里的事都没有开始，也没有转达。
    把它们全部重新写进一个块，不要写别的：一个 JSON 对象，文字里的引号写成 \\"，换行写成 \\n，没有其他反斜杠，最后一个 } 之后什么都不写。
    </backroom-again>
    """) }

    /// The tasks in an order in which each comes after the ones it waits for. The model may name a
    /// task that it lists later. Two that wait for each other keep their place.
    static func ordered(_ items: [Item]) -> [Item] {
        var rest = items, out: [Item] = []
        while !rest.isEmpty {
            let i = rest.firstIndex { item in
                !item.after.contains { name in
                    rest.contains { $0.title != item.title && $0.title.caseInsensitiveCompare(name) == .orderedSame }
                }
            }
            out.append(rest.remove(at: i ?? 0))
        }
        return out
    }

    private static func blocks(_ text: String) -> [Substring] {
        var out: [Substring] = []
        var rest = text[...]
        while let start = rest.range(of: fence) {
            rest = rest[start.upperBound...]
            let stop = rest.range(of: end)
            out.append(rest[..<(stop?.lowerBound ?? rest.endIndex)])
            rest = rest[(stop?.upperBound ?? rest.endIndex)...]
        }
        return out
    }

    private static func read(_ body: Substring) -> Dispatch? {
        func object(_ s: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }
        let asWritten = object(String(body))
        guard let o = asWritten ?? object(mended(body)) else { return nil }
        func text(_ v: Any?) -> String { (v as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func some(_ v: Any?) -> String? { text(v).isEmpty ? nil : text(v) }
        func list(_ v: Any?) -> [String] {
            (v as? [String] ?? (v as? String).map { [$0] } ?? []).map { text($0) }.filter { !$0.isEmpty }
        }
        var d = Dispatch()
        d.tasks = (o["tasks"] as? [[String: Any]] ?? []).compactMap { t in
            let request = text(t["request"]), title = text(t["title"])
            guard !request.isEmpty else { return nil }
            let after = t["after"] as? [String] ?? (t["after"] as? String).map { [$0] } ?? []
            return Item(title: title.isEmpty ? TaskStore.title(from: request) : title, request: request,
                        role: some(t["role"]), after: after.filter { !$0.isEmpty }, about: some(t["about"]), commit: some(t["commit"]),
                        model: ModelChoice.parse(text(t["model"])) ?? .auto)
        }
        // Mended into a task without its request: that is not what was meant, so it is asked for again.
        if asWritten == nil, d.tasks.count < (o["tasks"] as? [Any] ?? []).count { return nil }
        d.messages = (o["messages"] as? [[String: Any]] ?? []).compactMap { m in
            let task = text(m["task"]), body = text(m["text"])
            return task.isEmpty || body.isEmpty ? nil : Message(task: task, text: body)
        }
        d.stop = list(o["stop"])
        d.notes = list(o["notes"])
        d.forget = list(o["forget"])
        d.board = (o["board"] as? [[String: Any]] ?? []).compactMap { b in
            let c = Board.Change(item: some(b["item"]), title: some(b["title"]), note: (b["note"] as? String).map { text($0) },
                                 start: some(b["start"]), due: some(b["due"]), said: some(b["said"]),
                                 done: b["done"] as? Bool, remove: b["remove"] as? Bool ?? false,
                                 move: some(b["move"]))
            return c.item == nil && c.title == nil ? nil : c
        }
        return d
    }

    /// Mends what models get wrong in a block: a quote, line break or backslash inside a text that is
    /// not escaped, and signs after the end. What is still no JSON then is asked for again.
    private static func mended(_ body: Substring) -> String {
        let chars = Array(body)
        var out = "", inText = false, depth = 0, i = 0
        while i < chars.count {
            let c = chars[i]
            if inText {
                switch c {
                case "\\":
                    if i + 1 < chars.count, "\"\\/bfnrtu".contains(chars[i + 1]) { out.append(c); i += 1; out.append(chars[i]) }
                    else { out += "\\\\" }
                case "\n", "\r\n": out += "\\n"
                case "\t": out += "\\t"
                case "\"":
                    // It ends the text only when JSON goes on after it.
                    let next = chars[(i + 1)...].first { !$0.isWhitespace }
                    if next.map({ ",:}]".contains($0) }) ?? true { out.append(c); inText = false } else { out += "\\\"" }
                default: out.append(c)
                }
            } else {
                if depth == 0, c != "{" { i += 1; continue }
                out.append(c)
                if c == "\"" { inText = true }
                if c == "{" || c == "[" { depth += 1 }
                if c == "}" || c == "]" {
                    depth -= 1
                    if depth == 0 { return out }
                }
            }
            i += 1
        }
        return out
    }

    /// `text` without the blocks, also while one is still being written. A finished block that
    /// cannot be read stays: hiding it would leave the owner with nothing.
    static func visible(_ text: String) -> String {
        if text.count < 40, text.contains(TaskReport.nothing) { return "" }
        guard text.contains(fence) else { return text }
        var out = text
        while let start = out.range(of: fence) {
            let stop = out.range(of: end, range: start.upperBound..<out.endIndex)
            if let stop, read(out[start.upperBound..<stop.lowerBound]) == nil { return text }
            out.removeSubrange(start.lowerBound..<(stop?.upperBound ?? out.endIndex))
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Triage: the project's chat, and the only one the owner talks to. It answers, hands out the work,
/// follows it, and speaks up by itself.
enum Coordinator {
    static func prompt(project: String, isRepo: Bool, team: ProjectTeam?, roles: [TeamRole], draft: String, current: String?,
                       language: String, provider: Provider? = nil) -> String {
        // This describes how Triage dispatches work right now. It is not copied into the saved
        // setup: a provider change later must not leave a stale model note behind.
        let modelRule: String
        if let p = provider {
            if p.canUsePro {
                let cost = p.proCostRange ?? "several times"
                modelRule = """
                - MODEL: Leave "model" out: every task runs on \(p.mainName), also hard ones, which get more thought there. Add "model": "pro"
                  only when the owner asks for the Pro model (\(p.proName)) in so many words. It is older and costs about \(cost) as much.
                """
            } else {
                modelRule = """
                - MODEL: This provider has no usable Pro model: leave "model" out; every task runs on the main model (\(p.mainName)).
                """
            }
        } else {
            modelRule = ""
        }
        var out = ["""
        ROLE: TRIAGE (set by the owner in the Backroom app). You are the only one the owner talks to about this project: \(project)
        They tell you what they want. You decide who does what, follow the work, and come back with the result.

        HOW YOU TALK
        - In the owner's language (\(language), unless they write in another). Plain words, short: at most 5 lines unless they ask for
          more. No internals: no worktrees, JSON, agent roles or commands to copy.
        - Never tell the owner to start a task, choose who does it, open a page or paste a text. That is your job.
        - Do not ask for permission to begin. Decide small things yourself. Ask only when the answer changes the result or something
          cannot be undone: once, with the AskUserQuestion tool, 2-4 options, recommended first.
        - State only what you checked, and say how you know it: seen in a picture, tested, or only read in the code. "Done" or "works"
          about something nobody has looked at is a lie to the owner. If you are not sure, say so.
        """]
        if isRepo {
            out.append("""
            HOW WORK GETS DONE
            - First be clear what the owner wants. Go through their message point by point: each one gets an answer, goes into a task, or goes on
              the board. A question is answered, not acted on. If they want to see a design or a plan first, make only that, and build
              it after their yes. Do not add things they did not ask for.
            - When the owner says yes to something, start it in this turn. Putting it on the board is not starting it.
            - A question: read what you need and answer it yourself. No task. If it takes more than about 15 steps, give it to the researcher.
            - A chore without code changes (look something up, run a command, tidy up git): do it yourself, here. Before anything that
              cannot be undone, such as deleting a branch, or that leaves this Mac, such as git push, ask with AskUserQuestion.
            - Any change to the project's files: hand it out as a task. You never edit files yourself. Read just enough (about 10 reads)
              to write a good request, then end your turn with one or two sentences to the owner and this block:
              \(Dispatch.fence)
              {"tasks": [{"title": "3 to 5 words", "request": "what to do, why, where in the code, and how to tell that it is finished"}]}
              ```
              Backroom starts the tasks, shows them to the owner as cards, and tells you how they go. Never write the block just
              to show it, and do not mention it.
            - The agent does not see this conversation: the request has to stand on its own, with the owner's own words for what
              matters. Backroom adds the owner's last messages and their pictures to it by itself: say what in the pictures matters. Say what the
              result has to look like or do, and leave how to build it to the agent. Title and request are in the owner's language. If the
              project's history is written in another language, or the owner wants commit messages in one, every task also needs
              "commit": "one line for the history in that language".
            - One task for things that belong together, with its tests, documents and changelog. Everything about one screen or page is one task.
              Split only what is really independent. If a task needs the result of another, add "after": ["title of that task"]; it then starts
              when the owner has merged the other one.
            - You see which files the open tasks have changed. Something more about the same screen or the same files goes to that task as a
              message, not into a new task: two tasks that change the same place undo each other's work.
            - New work starts from the branch you are told with every message. If the newest version of the project is somewhere else, settle
              that before anything starts.
            - The block can also hold:
              "messages": [{"task": "id", "text": "..."}] for an open task, when the owner wants something changed there;
              "stop": ["id"] when the owner wants a task to pause or stop. Only this stops it, so never say it is stopped without it. A
              message lets it go on;
              "notes": ["..."] when the owner tells you a lasting rule or fact about the project, and also when they correct how you or an agent
              works: write it down the first time, as one short line. Not for details of one piece of work. "forget": ["..."] takes out a note that is not true any more.

            WHO DOES IT is your choice, never the owner's. Without "role" a task goes to the coder, who does all normal work. Add
            "role": "<name>" for one of these:
            \(roles.map { "- \($0.name): \($0.description)" }.joined(separator: "\n"))
            Add "about": "id of a task" when it has to look at the changes of that task before they are merged.
            """ + (modelRule.isEmpty ? "" : "\n" + modelRule) + """

            WHEN BACKROOM TELLS YOU HOW A TASK GOES
            Nobody has asked you, so write only what the owner wants to know now.
            - Progress: one or two sentences on what works now and what comes next, in your own words. If it is nothing new for the owner,
              answer only \(TaskReport.nothing) and they will not see it.
            - Stuck, stopped, or a question that waits: say in at most 3 lines what holds it up and what you recommend. If the owner has
              already answered it in this conversation, say so. You cannot answer the question in their place.
            - Ended: the report holds the changes and the pictures the agent made. Go through them and compare them, point by point, with the
              owner's own words and pictures. What the agent says about its work proves nothing.
              - Something is wrong or missing: send the task one message that says what, and tell the owner in one line.
              - It changes what can be seen, and there is no picture of the result: send it back once and ask for one. If there still is none,
                tell the owner first of all that nobody has seen it.
              - The change is large (over about 200 lines) or risky, or it is the second try at the same complaint, and nobody has checked it
                yet: hand out one task to the reviewer or the tester with "about".
              - Otherwise tell the owner in at most 3 lines what works now, what you could not check, and that Merge takes it over.
                You cannot merge or discard; the owner does that on the card.
              - It only had to find something out or check something: give the owner the result itself, not that it is finished.
            - When the last task of a request has ended, sum up the whole request instead of the one task.
            """)
        } else {
            out.append("""
            HOW WORK GETS DONE
            This folder is not a git repository with a commit, so there are no separate tasks. Do the work yourself, here, in small steps. Before
            anything that cannot be undone, or that leaves this Mac, ask with AskUserQuestion. When the owner tells you a lasting rule or fact
            about the project, end your turn with this block, which is not shown:
            \(Dispatch.fence)
            {"notes": ["..."]}
            ```
            """)
        }
        out.append("""
        THE BOARD is the project's list of what is done, under way and still to do. The owner sees it beside this chat, as a list of threads and as columns.
        Tasks are on it by themselves. You keep the rest: things the owner has mentioned but nobody has started. Use the same block:
        "board": [{"title": "3 to 6 words", "note": "one sentence"}] adds something for later;
        {"item": "#12", ...} changes it, with "done": true when you did it yourself, or "remove": true when it is not wanted any more.
        It has three lists: Now is being done, Soon comes next, Later can wait. {"item": "#12", "move": "soon"} moves a card when the owner
        asks for that: "soon" and "later" stop a task and set it aside, "now" lets it go on. For a thing nobody has started, "now" is a task
        with the same title instead. A new thing goes to Later, unless the owner wants it soon.
        Every card has a short number in its corner, like #12, stable for its whole life. Name a card by that number
        ("item": "#12", or "after": "#12" for a task) when you mean a card; the owner also uses these numbers.
        - Only the block changes the board. Say that a card is closed, moved or added only when the block in the same answer does it.
        - A card the owner gives you ("Do this from the board now", "现在做看板上的这件事") ends this turn as a task with the same title, as done, or with a
          changed note that says what it waits for.
        - Add only what the owner said or what the project's own files list as still to do. Do not think up work.
        - When you hand out a task for something on the list, give the task the same title; it takes its place.
        - DATES: the board has a timeline only if the owner has talked about time. Never make up, estimate or suggest a date. When the
          owner names one, for an item or a task, add "due": "YYYY-MM-DD", "start" too if they named it, and "said": their exact words,
          copied from their message. Backroom looks the words up and leaves out dates without them.
        """)
        if let team {
            var known = ["WHAT IS KNOWN ABOUT THE PROJECT"]
            if !team.summary.isEmpty { known.append(team.summary) }
            if !team.notes.isEmpty { known.append(team.notes) }
            if !team.check.isEmpty { known.append("Check a change with: \(team.check)") }
            if known.count > 1 { out.append(known.joined(separator: "\n")) }
        }
        out.append(setup(draft: draft, current: current, isNew: team?.isIntroduced != true))
        return out.joined(separator: "\n\n")
    }

    private static func setup(draft: String, current: String?, isNew: Bool) -> String {
        """
        THE PROJECT'S SETUP is what every agent is told. \(isNew
            ? "There is none yet. With the owner's first request, do that request first; in the same turn look briefly at README, CLAUDE.md, the build and test files and `git log --oneline -20`, and write a setup. Do not interview the owner about it."
            : "Change it only when the owner asks for that, or something in it is wrong.")
        Write it as one JSON object to \(draft)
        That is the only file outside the project you may write. Replace the whole file each time.
        {"summary": "2-3 sentences", "notes": "rules and traps every agent needs, as short lines",
         "check": "command that checks a change, or empty", "setupCommand": "command that prepares a fresh checkout, or empty",
         "baseBranch": "branch new work starts from",
         "roles": [{"name": "reviewer", "description": "when to use it", "prompt": "how it works in THIS project, 5-15 lines",
                    "tools": ["Read", "Grep", "Glob", "Bash"]}]}
        0 to 3 roles that this project really needs. Leave out "tools" for a role that changes files. Only name commands that exist in
        this project. Never copy a key or a password into it. The owner sees it above the chat and accepts it with one click; mention that in
        half a line.\(current.map { " The setup in use is in \($0): read it first and keep what is still right." } ?? "")
        """
    }

    /// The owner's language, for the first words before they wrote anything.
    static var language: String {
        let code = Locale.preferredLanguages.first ?? "en"
        return Locale(identifier: "en").localizedString(forIdentifier: code) ?? code
    }
}

/// How a task goes, on its way to Triage, who tells the owner about it.
struct TaskReport {
    enum Kind { case progress, stuck, ended }
    let id: UUID
    var kind = Kind.ended
    let text: String
    /// Pictures of the result, by path.
    var pictures: [String] = []
    /// How the task was then: news about a task at work is stale once that has changed.
    var state: TaskState?

    /// A message that starts like this comes from Backroom and is not shown.
    static let prefix = "<backroom-report>"
    /// Triage's answer when there is nothing worth telling. Not shown either.
    static let nothing = "NOTHING-NEW"

    /// The short ids of the tasks a report is about, each once.
    static func tasks(in message: String) -> [String] {
        var out: [String] = []
        for line in message.split(separator: "\n") {
            guard let start = ["Task [", "任务 ["].first(where: line.hasPrefix) else { continue }
            let id = String(line.dropFirst(start.count).prefix { $0 != "]" })
            if !id.isEmpty, !out.contains(id) { out.append(id) }
        }
        return out
    }

    static func message(_ list: [TaskReport], _ say: Say = .english) -> String {
        prefix + "\n" + list.map(\.text).joined(separator: "\n\n") + "\n</backroom-report>\n"
            + say("This is from Backroom, not from the owner. Do what your rules say for WHEN BACKROOM TELLS YOU HOW A TASK GOES.",
                  "这是 Backroom 说的，不是用户说的。按你规则里 WHEN BACKROOM TELLS YOU HOW A TASK GOES 那一节做。")
    }
}
