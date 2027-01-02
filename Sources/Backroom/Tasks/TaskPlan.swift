import Foundation

/// A task's work in small parts. The agent proposes them, the owner starts each one (or lets
/// Backroom go on while the check passes), and Backroom looks at the result itself.
struct TaskPlan: Codable, Equatable {
    struct Part: Codable, Equatable {
        var title: String
        /// Files, folders or patterns it may change; empty = the agent did not say.
        var files: [String] = []
        /// How to tell that it is finished.
        var done = ""
        var effort = Thinking.usual
        /// What the agent said it did when the part ended. Optional so older saved plans still read.
        var summary: String? = nil

        /// "Sources/App.swift", "Tests/" and "docs/*.md" all count. `path` may be absolute.
        func covers(_ path: String) -> Bool {
            let full = "/" + path
            return files.isEmpty || files.contains { f in
                let f = f.split(separator: "/").filter { $0 != "." && $0 != "**" }.joined(separator: "/")
                return f.isEmpty || full.hasSuffix("/" + f) || full.contains("/" + f + "/") || fnmatch("*/" + f, full, 0) == 0
            }
        }
    }
    enum State: String, Codable {
        /// Waits for the owner to start the current part.
        case proposed
        case working
        /// The current part has ended and waits for the owner.
        case review
    }
    struct Check: Codable, Equatable {
        let command: String
        let ok: Bool
        /// The end of its output.
        let output: String
    }
    /// What Backroom found when a part ended.
    struct Result: Codable, Equatable {
        /// Files at that moment, as a git tree: unchanged since then = nothing to look at again.
        var tree = ""
        var files = 0
        var added = 0
        var deleted = 0
        /// Changed files that the part did not name.
        var outside: [String] = []
        var check: Check?
        /// Why it ended early; nil = the agent finished it.
        var stopped: String?
    }

    var parts: [Part]
    var current = 0
    var state = State.proposed
    /// The files before the current part, as a git tree: what Undo goes back to.
    var before: String?
    var result: Result?
    /// The check failed this often in a row.
    var failures = 0
    /// The agent was asked about files outside the plan.
    var explained = false
    /// Backroom sent the last message of this part and waits for the answer.
    var asked = false
    /// The current part was undone and starts again.
    var undone = false

    var part: Part? { parts.indices.contains(current) ? parts[current] : nil }
    var isLast: Bool { current >= parts.count - 1 }

    /// What the owner has to look at before it goes on; nil = it works, or everything is done.
    var waitsFor: String? { waiting(.english) }

    /// The same for the owner, and for Triage in their language.
    func waiting(_ say: Say) -> String? {
        let n = current + 1, all = parts.count
        switch state {
        case .working: return nil
        case .proposed:
            return current == 0 ? say("Its plan waits for you.", "它的计划在等用户看。")
                : say("Part \(n) of \(all) waits for you.", "第 \(n) 部分（共 \(all) 部分）在等用户开始。")
        case .review:
            if let why = result?.stopped { return say("Part \(n) of \(all) stopped: \(why)", "第 \(n) 部分（共 \(all) 部分）停下了：\(why)") }
            return isLast ? nil : say("Part \(n) of \(all) is finished, the next one waits for you.", "第 \(n) 部分（共 \(all) 部分）做完了，下一部分在等用户开始。")
        }
    }

    init(parts: [Part]) { self.parts = parts }

    /// A new proposal covers what is still to do; parts that were worked on stay as they are.
    mutating func propose(_ next: [Part]) {
        let kept = state == .proposed ? current : current + 1
        parts = parts.prefix(kept) + next
        current = kept
        state = .proposed
        result = nil
        before = nil
        failures = 0
        explained = false
        asked = false
        undone = false
    }

    mutating func begin(_ index: Int, before tree: String) {
        current = index
        // A part that runs again writes a new summary.
        if parts.indices.contains(index) { parts[index].summary = nil }
        before = tree
        state = .working
        result = nil
        failures = 0
        explained = false
        asked = false
        undone = false
    }

    /// Why the owner has to agree before this file is changed; nil = it belongs to the part.
    func objection(to file: String) -> String? {
        guard let part, state != .review else { return nil }
        if state == .proposed { return "this part has not been started" }
        return part.covers(file) ? nil : "not in the plan for this part"
    }

    // MARK: What the agent is told

    private static let fence = "```backroom-plan"

    /// Part of the system prompt in a task.
    static func rules(wait: Bool) -> String { """
        THIS TASK IN PARTS:
        - \(wait ? "A question, or a change of about 20 lines in one or two files: do it right away, then stop."
             : "Most work needs no plan: do it right away. Only work that is clearly larger, over about 150 lines or in several steps, gets one.")
        - \(wait ? "Anything larger" : "Larger work"): first only read. Then change nothing and end your turn with 2-6 lines about your approach and the plan:
          \(fence)
          {"parts": [{"title": "short, in the owner's language", "files": ["paths it changes or creates, tests too"],
                      "done": "how to tell it is finished", "effort": "normal"}]}
          ```
          Use 1 to 5 parts that each leave the project working, the riskiest assumption first. "effort" is "normal" for most
          work and "high" only for a part that is hard to get right.
        - \(wait ? "Backroom shows the plan. The owner starts each part, and you get it as a message."
             : "Do not ask whether the plan is fine. Backroom gives you one part after the other as a message.") Do that part only and change only its
          files. If another file has to change, say why first.
        - End each part with at most 4 lines: what you changed, what you checked, what you are not sure about. Do not start the next
          part. Backroom runs the project's check itself.
        - If the plan turns out to be wrong, stop, say why, and end your turn with a new plan block for what is still to do.
        """ }

    /// The message that starts a part.
    func message(for index: Int, agents: Int, undone: Bool, _ say: Say = .english) -> String {
        let p = parts[index]
        var out = [say("Part \(index + 1) of \(parts.count): \(p.title)", "第 \(index + 1) 部分，共 \(parts.count) 部分：\(p.title)")]
        if undone { out.append(say("The owner undid your last attempt at this part. The files are as they were before it.", "用户撤销了你上一次做的这一部分，文件已经回到那之前的样子。")) }
        if !p.files.isEmpty { out.append(say("Files: ", "文件：") + p.files.joined(separator: ", ")) }
        if !p.done.isEmpty { out.append(say("Finished when: ", "怎样算做完：") + p.done) }
        if agents > 0 {
            out.append(say("If this part is risky or over about 60 lines, let a reviewer sub-agent look at its diff with effort \"high\" before you end.",
                           "如果这一部分有风险，或者改动超过 60 行左右，结束之前让 reviewer 子智能体看一遍 diff，effort 用 \"high\"。"))
        }
        out.append(say("Do this part only, then stop.", "只做这一部分，做完就停。"))
        return out.joined(separator: "\n")
    }

    /// Asks the agent to look at its own work after a long stretch. `check` = what Backroom ran itself.
    static func checkpoint(_ check: Check?, _ say: Say = .english) -> String {
        if say.chinese {
            return "这是 Backroom 的检查点，不是用户说的。读一遍你的 diff，和用户要求的对一对。"
                + (check.map { "Backroom 运行了 \($0.command)：\($0.ok ? "通过" : "没有通过\n\n" + $0.output.suffix(2000) + "\n\n")。" }
                   ?? "项目有检查命令就运行它，看真实的输出。")
                + "\n- 方向对，还没做完：用一行说做到哪了，然后继续。\n- 做完了：说做完了，然后停下。\n"
                + "- 偏了，或者拿不准方向：不要再改，用 AskUserQuestion 问用户。"
        }
        return "Checkpoint from Backroom, not from the owner. Read your diff and compare it with what the owner asked for. "
            + (check.map { "Backroom ran \($0.command): \($0.ok ? "passed" : "failed\n\n" + $0.output.suffix(2000) + "\n\n")." }
               ?? "Run the project's check if there is one, and look at its real output.")
            + "\n- On track but not finished: say in one line where you are, then go on.\n- Finished: say so and stop.\n"
            + "- Off track, or not sure about the direction: change nothing more, and ask the owner with AskUserQuestion."
    }

    static func outsideMessage(_ files: [String], _ say: Say = .english) -> String {
        say("You also changed files that are not in the plan for this part: \(files.joined(separator: ", ")). If the work needed that, say why in one line. If not, put them back. Then stop.",
            "你还改了这一部分计划之外的文件：\(files.joined(separator: "、"))。如果确实需要，用一行说明原因；不需要就改回去。然后停下。")
    }

    static func fixMessage(_ check: Check, _ say: Say = .english) -> String {
        say("The check failed: \(check.command)\n\n\(check.output.suffix(3000))\n\nFind the cause and fix it within this part, then stop. If it failed before your change too, say so and change nothing.",
            "检查没有通过：\(check.command)\n\n\(check.output.suffix(3000))\n\n找出原因，在这一部分里修好，然后停下。如果在你改动之前它就通不过，就说明这一点，什么都不要改。")
    }

    // MARK: Reading a proposal

    /// The parts of the last plan in `text`; nil when there is none that can be used.
    static func parse(_ text: String) -> [Part]? {
        guard let start = text.range(of: fence, options: .backwards) else { return nil }
        let rest = text[start.upperBound...]
        let body = rest.range(of: "```").map { rest[..<$0.lowerBound] } ?? rest
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) else { return nil }
        let list = (json as? [String: Any])?["parts"] as? [[String: Any]] ?? json as? [[String: Any]] ?? []
        let parts = list.prefix(12).compactMap { p -> Part? in
            guard let title = (p["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
            return Part(title: title, files: (p["files"] as? [String] ?? []).filter { !$0.isEmpty },
                        done: p["done"] as? String ?? "",
                        effort: ["high", "max"].contains(p["effort"] as? String) ? .max : .usual)
        }
        return parts.isEmpty ? nil : parts
    }

    /// `text` without its plan blocks, also while one is still being written.
    static func visible(_ text: String) -> String {
        guard text.contains(fence) else { return text }
        var out = text
        while let start = out.range(of: fence) {
            let end = out.range(of: "```", range: start.upperBound..<out.endIndex)?.upperBound ?? out.endIndex
            // An unreadable plan stays: hiding it would leave the owner with nothing.
            if end != out.endIndex || out.hasSuffix("```"), parse(String(out[start.lowerBound..<end])) == nil { return text }
            out.removeSubrange(start.lowerBound..<end)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
