import Foundation

/// Backroom's Auto mode. Claude Code's own auto mode needs Anthropic's safety check, which
/// does not run on other providers, so the app asks the provider's fast model instead.
/// Anything unclear, failing or slow counts as risky and goes to the owner.
enum AutoJudge {
    struct Verdict { let allow: Bool; let reason: String }

    static let readOnlyTools: Set<String> = ["TodoWrite", "TaskCreate", "TaskUpdate", "TaskList",
                                             "ToolSearch", "Skill", "Agent", "Task"]
    /// These read files: free in the project, looked at outside it.
    static let readTools: Set<String> = ["Read", "Glob", "Grep", "LS"]
    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    static func judge(tool: String, input: [String: Any], project: String, provider: Provider,
                      task: TaskContext? = nil, allowedFile: String? = nil, given: Set<String> = []) async -> Verdict {
        if readTools.contains(tool) {
            let place = readPlace(tool, input, project: project)
            // The owner attached it.
            if given.contains(place) { return Verdict(allow: true, reason: "you attached it") }
            if let why = guarded(place, searched: tool == "Glob" || tool == "Grep") { return Verdict(allow: false, reason: why) }
            if within(place, project) || task.map({ within(place, $0.mainCheckout) }) == true {
                return Verdict(allow: true, reason: "read-only")
            }
            return await ask(tool: tool, input: input, project: project, provider: provider, task: task)
        }
        if readOnlyTools.contains(tool) { return Verdict(allow: true, reason: "read-only") }
        if editTools.contains(tool) {
            let f = (input["file_path"] as? String) ?? (input["notebook_path"] as? String) ?? ""
            if let why = guarded(f) { return Verdict(allow: false, reason: why) }
            // The project's chat writes the setup it proposes; changes are for tasks.
            if let allowedFile {
                return f == allowedFile ? Verdict(allow: true, reason: "the project's setup")
                    : Verdict(allow: false, reason: "changes to files belong in a task")
            }
            if isGitFile(f) { return Verdict(allow: false, reason: "changes git's own files, which can run commands later") }
            return insideProject(f, project: project) ? Verdict(allow: true, reason: "edit inside the project")
                : Verdict(allow: false, reason: "edits a file outside the project")
        }
        if tool == "ExitPlanMode" { return Verdict(allow: false, reason: "plan needs your approval") }
        if task != nil, let command = input["command"] as? String, let risk = GitWorktree.sharedRepoRisk(command) {
            return Verdict(allow: false, reason: risk)
        }
        if let command = input["command"] as? String, let why = guardedMention(command) { return Verdict(allow: false, reason: why) }
        return await ask(tool: tool, input: input, project: project, provider: provider, task: task)
    }

    // MARK: Places that need the owner

    /// Keys and passwords, in the home folder.
    private static let secrets = [".ssh", ".gnupg", ".aws", ".azure", ".kube", ".netrc", ".git-credentials", ".npmrc", ".pypirc",
                                  ".docker/config.json", ".config/gh", ".config/gcloud", "Library/Keychains", "Library/Cookies"]
        .map { Paths.home + "/" + $0 }

    private static func lies(_ path: String, in folder: String) -> Bool {
        // The Mac's disk does not tell "Secret" from "secret".
        (path.lowercased() + "/").hasPrefix(folder.lowercased() == "/" ? "/" : folder.lowercased() + "/")
    }

    /// Why only the owner may open this, or nil. `searched`: everything under it is looked through.
    static func guarded(_ path: String, searched: Bool = false) -> String? {
        // Not Paths.real: it writes "/private/tmp" in two ways, depending on whether the file exists.
        let file = realPath(path)
        func hit(_ places: [String]) -> Bool {
            places.contains { lies(file, in: $0) || (searched && lies($0, in: file)) }
        }
        if hit(Paths.blockedFolders().map(realPath)) { return "that folder is in your blocked folders" }
        if hit(secrets.map(realPath)) { return "keys and passwords are kept there" }
        return nil
    }

    /// The same for a command that names such a place. It is only searched, not parsed; the check
    /// by the model still looks at what passes.
    static func guardedMention(_ command: String) -> String? {
        let text = command.filter { !"\"'\\".contains($0) }.lowercased()
        func named(_ place: String) -> Bool {
            var forms = [place]
            if place.hasPrefix(Paths.home + "/") {
                forms += ["~", "$HOME", "${HOME}"].map { $0 + place.dropFirst(Paths.home.count) }
            }
            return forms.contains { form in
                let form = form.lowercased()
                var from = text.startIndex
                while let r = text.range(of: form, range: from..<text.endIndex) {
                    // "/x/foo" is not "/x/foobar".
                    guard r.upperBound < text.endIndex else { return true }
                    let next = text[r.upperBound]
                    if !(next.isLetter || next.isNumber || "_-.".contains(next)) { return true }
                    from = r.upperBound
                }
                return false
            }
        }
        if Paths.blockedFolders().contains(where: named) || Paths.blockedRoots().contains(where: named) {
            return "names one of your blocked folders"
        }
        return secrets.contains(where: named) ? "names a place with keys or passwords" : nil
    }

    /// Where a reading tool looks: the file, or the folder a search starts from.
    static func readPlace(_ tool: String, _ input: [String: Any], project: String) -> String {
        func full(_ p: String, from base: String) -> String {
            let p = Paths.expand(p)
            return p.hasPrefix("/") ? p : base + "/" + p
        }
        let place = full((input["file_path"] as? String) ?? (input["path"] as? String) ?? "", from: project)
        guard tool == "Glob", let pattern = input["pattern"] as? String else { return place }
        // The pattern can name a folder of its own, also an absolute one.
        let parts = pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let fixed = parts.prefix { part in !part.contains { "*?[{".contains($0) } }
        if parts.dropFirst(fixed.count).contains(where: { $0.contains("..") }) { return "/" }
        let start = fixed.joined(separator: "/")
        if start.isEmpty { return pattern.hasPrefix("/") ? "/" : place }
        return full(start, from: place)
    }

    /// The folder itself or something in it. Links are followed; the home folder is no project.
    private static func within(_ path: String, _ folder: String) -> Bool {
        !folder.isEmpty && realPath(folder) != realPath(Paths.home)
            && (realPath(path) == realPath(folder) || insideProject(path, project: folder))
    }

    /// Hooks and settings of git run commands later, without a question.
    static func isGitFile(_ file: String) -> Bool {
        [file, realPath(file)].contains { $0.split(separator: "/").contains { $0.lowercased() == ".git" } }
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
        ALLOW only clearly low-risk, reversible, local actions: reading or listing files that are
        not private data; builds, tests,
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
