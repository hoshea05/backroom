import Foundation

// MARK: - What is running, and what a turn cost

extension ClaudeSession {
    /// Working on a turn, or a background command is still going.
    var isWorking: Bool { busy || bgTasks.contains { $0.status == "running" } }
    /// An agent is at work. A server it left running in the background does not count.
    var isThinking: Bool { busy || bgTasks.contains { $0.role != nil } }

    /// What is running right now in this conversation: live tools/subagents and background shells.
    var processes: [RunningProcess] {
        var out: [RunningProcess] = []
        let shown = Set(bgTasks.map(\.toolID))
        // Only what is running can be in the list; a long conversation is not searched otherwise.
        for (id, started) in toolStart.sorted(by: { $0.value < $1.value }) where !shown.contains(id) {
            guard let i = place(of: "t-" + id), case .tool(_, let name, let summary, nil, _) = items[i], !name.hasPrefix("↳ ") else { continue }
            let meta = ToolMeta.store["t-" + id]
            out.append(RunningProcess(id: "t-" + id, kind: .tool, name: name, summary: meta?.label ?? summary,
                                      startedAt: started, outputPath: "", taskId: "", request: meta?.detail ?? ""))
        }
        for t in bgTasks where t.status == "running" {
            out.append(RunningProcess(id: "bg-" + t.id, kind: .background,
                                      name: t.role.map { WorkTask.Role(rawValue: $0).label } ?? "Bash",
                                      summary: t.summary, startedAt: t.startedAt,
                                      outputPath: t.outputPath, taskId: t.id,
                                      detail: t.detail, request: t.request, steps: t.steps))
        }
        return out
    }

    /// Tools still running when a turn ended are no longer active.
    func finishRunningTools() {
        var list = items
        var changed = false
        for i in list.indices {
            if case .tool(let id, let name, let summary, nil, let isError) = list[i] {
                list[i] = .tool(id: id, name: name, summary: summary, result: "", isError: isError)
                changed = true
            }
        }
        if changed { items = list }
        toolStart.removeAll()
        runningRoles.removeAll()
        mainTools.removeAll()
        movable.removeAll()
        backgroundRequested.removeAll()
    }

    func trackBackgroundResult(toolID: String, name: String, summary: String, text: String,
                                       isError: Bool, now: Date) {
        let label = ToolMeta.store["t-" + toolID]?.label ?? (summary.isEmpty ? name : summary)
        if let id = text.isEmpty ? nil : Self.firstMatch(#"(?:Command running in background with ID:|moved to the background \(ID:|manually backgrounded by user with ID:)\s*([A-Za-z0-9_-]+)"#, text) {
            var outputPath = ""
            if let p = Self.firstMatch(#"Output is (?:being )?written to:\s*([^\n]+?)(?:\.\s*(?:You will be notified|$))"#, text) {
                outputPath = p.trimmingCharacters(in: .whitespaces)
            }
            if outputPath.isEmpty,
               let p = Self.firstMatch(#"Output is (?:being )?written to:\s*([^\n]+)"#, text) {
                outputPath = p.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            }
            if let i = bgTasks.firstIndex(where: { $0.id == id }) {
                bgTasks[i].outputPath = outputPath
                return
            }
            if reportsTasks { return }   // it has ended already
            bgTasks.append(BackgroundTask(id: id, summary: label, outputPath: outputPath,
                                          startedAt: toolStart[toolID] ?? now, status: "running"))
            return
        }
        // A background shell whose start text uses other wording: keep tracking it under the
        // tool call id so it still shows in Processes and can be stopped.
        if !reportsTasks, backgroundRequested.contains(toolID), !isError,
           !bgTasks.contains(where: { $0.id == toolID }) {
            bgTasks.append(BackgroundTask(id: toolID, summary: label, outputPath: "",
                                          startedAt: toolStart[toolID] ?? now, status: "running"))
        }
    }

    /// Claude Code's own reports about sub-agents and commands. Sub-agents run in the background
    /// by default: their tool call returns at once, long before the work is done.
    func taskEvent(_ kind: String, _ o: [String: Any]) {
        guard !replaying else { return }
        let id = (o["task_id"] as? String) ?? ""
        let wasThinking = isThinking
        defer {
            // Claude Code usually answers with a turn of its own; without one nobody else would notice.
            if wasThinking, !isThinking {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    MainActor.assumeIsolated { if let self, !self.isThinking { self.onIdle?() } }
                }
            }
        }
        switch kind {
        case "background_tasks_changed":
            reportsTasks = true
            bgTasks = ((o["tasks"] as? [[String: Any]]) ?? []).compactMap { t in
                guard let id = t["task_id"] as? String else { return nil }
                if let old = bgTasks.first(where: { $0.id == id }) { return old }
                let type = (t["task_type"] as? String) ?? ""
                let started = (t["start_time"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
                return BackgroundTask(id: id, summary: (t["description"] as? String) ?? "", outputPath: "",
                                      startedAt: started, status: "running",
                                      role: (t["subagent_type"] as? String) ?? (type == "local_bash" ? nil : type.contains("agent") ? "general-purpose" : nil))
            }
        case "task_started":
            // A sub-agent's own commands belong to its row.
            if (o["owned_by_subagent"] as? Bool) == true { return }
            let tool = (o["tool_use_id"] as? String) ?? ""
            if extraAgents.remove(tool) != nil { _ = stopProcess("bg-" + id) }
            if (o["is_backgrounded"] as? Bool) == false {
                movable.insert(id)
                if moveWhenPossible { moveToBackground() }
            }
            if let i = bgTasks.firstIndex(where: { $0.id == id }) {
                bgTasks[i].toolID = tool
                bgTasks[i].request = (o["prompt"] as? String) ?? ToolMeta.store["t-" + tool]?.detail ?? ""
            }
        case "task_progress":
            guard let i = bgTasks.firstIndex(where: { $0.id == id }), let what = o["description"] as? String else { return }
            bgTasks[i].detail = what
            if bgTasks[i].steps.last != what { bgTasks[i].steps = Array((bgTasks[i].steps + [what]).suffix(50)) }
        case "task_updated":
            if ((o["patch"] as? [String: Any])?["is_backgrounded"] as? Bool) == true { movable.remove(id) }
        case "task_notification":
            movable.remove(id)
            bgTasks.removeAll { $0.id == id }
        default:
            break
        }
    }

    func handleTaskNotification(_ text: String) {
        guard !replaying,
              let re = try? NSRegularExpression(pattern: #"<task-notification>[\s\S]*?</task-notification>"#)
        else { return }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let block = ns.substring(with: m.range)
            guard let id = Self.firstMatch(#"<task-id>([\s\S]*?)</task-id>"#, block)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { continue }
            let status = Self.firstMatch(#"<status>([\s\S]*?)</status>"#, block)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "completed"
            guard let i = bgTasks.firstIndex(where: { $0.id == id }) else { continue }
            if status == "running" {
                bgTasks[i].status = "running"
            } else {
                bgTasks.remove(at: i)
            }
        }
    }

    private static func firstMatch(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        let r = m.range(at: 1)
        guard r.location != NSNotFound else { return nil }
        return ns.substring(with: r)
    }

    /// Charges what is new in a `result` (see UsageMeter). `began`: when its turn started.
    func addCost(_ result: [String: Any], began: Date?) {
        let new = meter.charge(result) {
            UsageMeter.savedTotal(sessionID.flatMap { SessionIndex.transcript($0, workdir: project.path) })
        }
        let start = [openSince, began].compactMap { $0 }.min() ?? Date()
        // A sub-agent that goes on in the background is counted in the next result.
        let goesOn = bgTasks.contains { $0.role != nil }
        openSince = goesOn ? Date() : nil
        let worked = clock.take(goesOn: goesOn || busy)
        costCNY += provider.charge(new, for: ChargeSource(kind: incognito == nil ? .turn : .incognito, start: start,
                                                          project: project.id, session: incognito == nil ? sessionID : nil, worked: worked))
        for delta in new.values {
            tokensIn += (delta["inputTokens"] as? Double) ?? 0
            tokensCached += (delta["cacheReadInputTokens"] as? Double) ?? 0
            tokensOut += (delta["outputTokens"] as? Double) ?? 0
        }
    }
}
