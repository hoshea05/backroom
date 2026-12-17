import Foundation

/// Backroom's Auto mode. Claude Code's own auto mode needs Anthropic's safety check, which
/// does not run on other providers, so the app asks the provider's fast model instead.
/// Anything unclear, failing or slow counts as risky and goes to the owner.
enum AutoJudge {
    struct Verdict { let allow: Bool; let reason: String }

    static let readOnlyTools: Set<String> = ["Read", "Glob", "Grep", "LS", "TodoWrite", "TaskCreate",
                                             "TaskUpdate", "TaskList", "ToolSearch", "Skill", "Agent", "Task"]
    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    static func judge(tool: String, input: [String: Any], project: String, provider: Provider) async -> Verdict {
        if readOnlyTools.contains(tool) { return Verdict(allow: true, reason: "read-only") }
        if editTools.contains(tool) {
            let f = (input["file_path"] as? String) ?? (input["notebook_path"] as? String) ?? ""
            let inside = f.hasPrefix(project + "/") && project != Paths.home
            return inside ? Verdict(allow: true, reason: "edit inside the project")
                          : Verdict(allow: false, reason: "edits a file outside the project")
        }
        if tool == "ExitPlanMode" { return Verdict(allow: false, reason: "plan needs your approval") }
        return await ask(tool: tool, input: input, project: project, provider: provider)
    }

    private static func ask(tool: String, input: [String: Any], project: String, provider: Provider) async -> Verdict {
        let fail = Verdict(allow: false, reason: "safety check unavailable")
        guard let url = URL(string: provider.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/messages")
        else { return fail }
        let key = provider.needsKey ? (KeyStore.read(provider.keychainService) ?? "") : "local"
        let action = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let system = """
        You are a strict safety gate for a coding agent on the owner's Mac. Project folder: \(project)
        ALLOW only clearly low-risk, reversible, local actions: reading or listing files; builds, tests,
        linters and formatters; git status/diff/log/add/commit/branch/checkout/stash; running the project's
        own local scripts that do not upload; creating or editing files inside the project folder.
        ASK for anything else, including: git push or any remote change; network uploads or sending data out
        (curl/wget POST, scp, rsync to remote); deleting or moving files outside the project or recursively
        with wildcards; sudo; installing global packages; touching keychains, ~/.ssh, credentials, tokens or
        .env files; App Store / TestFlight / release scripts; changing system settings; killing processes
        that are not the agent's own; anything you are unsure about.
        Reply with JSON only: {"decision":"allow"|"ask","reason":"<max 12 words>"}
        """
        let body: [String: Any] = [
            "model": provider.fastModel.isEmpty ? provider.mainModel : provider.fastModel,
            "max_tokens": 120,
            "thinking": ["type": "disabled"],
            "system": system,
            "messages": [["role": "user", "content": "Tool: \(tool)\nInput: \(action)"]],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = o["content"] as? [[String: Any]] else { return fail }
        let text = content.compactMap { $0["text"] as? String }.joined()
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let j = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any],
              let decision = j["decision"] as? String else { return fail }
        let reason = (j["reason"] as? String) ?? ""
        return Verdict(allow: decision == "allow", reason: reason)
    }
}
