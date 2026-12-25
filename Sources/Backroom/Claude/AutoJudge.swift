import Foundation

/// Backroom's Auto mode. Claude Code's own auto mode needs Anthropic's safety check, which
/// does not run on other providers, so the app asks the provider's fast model instead.
/// Anything unclear, failing or slow counts as risky and goes to the owner.
enum AutoJudge {
    struct Verdict { let allow: Bool; let reason: String }

    static let readOnlyTools: Set<String> = ["Read", "Glob", "Grep", "LS", "TodoWrite", "TaskCreate",
                                             "TaskUpdate", "TaskList", "ToolSearch", "Skill", "Agent", "Task"]
    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    static func judge(tool: String, input: [String: Any], project: String, provider: Provider,
                      task: TaskContext? = nil, allowedFile: String? = nil) async -> Verdict {
        if readOnlyTools.contains(tool) { return Verdict(allow: true, reason: "read-only") }
        if editTools.contains(tool) {
            let f = (input["file_path"] as? String) ?? (input["notebook_path"] as? String) ?? ""
            // The project's chat writes the setup it proposes; changes are for tasks.
            if let allowedFile {
                return f == allowedFile ? Verdict(allow: true, reason: "the project's setup")
                    : Verdict(allow: false, reason: "changes to files belong in a task")
            }
            return insideProject(f, project: project) ? Verdict(allow: true, reason: "edit inside the project")
                : Verdict(allow: false, reason: "edits a file outside the project")
        }
        if tool == "ExitPlanMode" { return Verdict(allow: false, reason: "plan needs your approval") }
        if task != nil, let command = input["command"] as? String, let risk = GitWorktree.sharedRepoRisk(command) {
            return Verdict(allow: false, reason: risk)
        }
        return await ask(tool: tool, input: input, project: project, provider: provider, task: task)
    }

    /// True when the file really is under the project: ".." and links are followed first, so a
    /// path that only starts with the project folder does not count. The home folder is no project.
    static func insideProject(_ file: String, project: String) -> Bool {
        guard file.hasPrefix("/"), !project.isEmpty else { return false }
        let root = realPath(project)
        return root != realPath(Paths.home) && realPath(file).hasPrefix(root + "/")
    }

    /// The path with "..", "." and links resolved; parts that do not exist yet are kept.
    private static func realPath(_ path: String) -> String {
        var parts: [String] = []
        for c in path.split(separator: "/") where c != "." {
            if c == ".." { _ = parts.popLast() } else { parts.append(String(c)) }
        }
        var missing: [String] = []
        while true {
            if let real = realpath("/" + parts.joined(separator: "/"), nil) {
                defer { free(real) }
                let base = String(cString: real)
                return missing.isEmpty ? base : (base == "/" ? "" : base) + "/" + missing.reversed().joined(separator: "/")
            }
            guard let last = parts.popLast() else { return path }
            missing.append(last)
        }
    }

    private static func ask(tool: String, input: [String: Any], project: String, provider: Provider,
                            task: TaskContext?) async -> Verdict {
        let fail = Verdict(allow: false, reason: "safety check unavailable")
        let action = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        // A task's agent works beside the owner's checkout and other tasks, in one repository.
        let taskRule = task.map {
            """

            The project folder is a git worktree for one task, on branch \($0.branch). Also ASK for any command that
            writes to, deletes in, or runs git changes in the owner's checkout \($0.mainCheckout), or that switches to,
            changes or merges into another branch. Reading there is allowed.
            """
        } ?? ""
        let system = """
        You are a strict safety gate for a coding agent on the owner's Mac. Project folder: \(project)
        ALLOW only clearly low-risk, reversible, local actions: reading or listing files; builds, tests,
        linters and formatters; git status/diff/log/add/commit/branch/checkout/stash; running the project's
        own local scripts that do not upload; creating or editing files inside the project folder.
        ASK for anything else, including: git push or any remote change; network uploads or sending data out
        (curl/wget POST, scp, rsync to remote); deleting or moving files outside the project or recursively
        with wildcards; sudo; installing global packages; touching keychains, ~/.ssh, credentials, tokens or
        .env files; App Store / TestFlight / release scripts; changing system settings; killing processes
        that are not the agent's own; anything you are unsure about.\(taskRule)
        Reply with JSON only: {"decision":"allow"|"ask","reason":"<max 12 words>"}
        """
        guard let text = await ProviderCall.complete(provider, for: .check, system: system, user: "Tool: \(tool)\nInput: \(action)")
        else { return fail }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let j = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any],
              let decision = j["decision"] as? String else { return fail }
        let reason = (j["reason"] as? String) ?? ""
        return Verdict(allow: decision == "allow", reason: reason)
    }
}
