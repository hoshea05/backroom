import Foundation

// MARK: - What Claude Code says

extension ClaudeSession {
    func handle(_ o: [String: Any]) {
        defer { lastEvent = Date() }
        if o["type"] as? String == "stream_event" {
            handleStreamEvent(o)
            return
        }
        // Flush queued streamed text before a real event (not for the system events the CLI
        // interleaves between deltas, which would defeat the ~25 fps coalescing).
        let eventType = o["type"] as? String
        if eventType == "assistant" || eventType == "user" || eventType == "result" {
            flushStreamItems()
        }
        switch eventType {
        case "control_response":
            guard let r = o["response"] as? [String: Any], let id = r["request_id"] as? String else { return }
            answerSide(id, (r["response"] as? [String: Any])?["response"] as? String, error: r["error"] as? String)
        case "command_lifecycle":
            guard let id = o["command_uuid"] as? String else { return }
            if o["state"] as? String == "cancelled" { unqueue { $0.id == id } }
        case "system":
            noticed(o)
        case "assistant":
            said(o)
        case "user":
            heard(o)
        case "control_cancel_request":
            // Claude Code withdrew a request (e.g. the turn was stopped): nothing to answer.
            guard let rid = o["request_id"] as? String else { return }
            judging.remove(rid)
            if pending.contains(where: { $0.id == rid }) { pending.removeAll { $0.id == rid } }
        case "control_request":
            asked(o)
        case "result":
            turnEnded(o)
        default:
            break
        }
    }

    /// A session begins, its history was compacted, or something runs in the background.
    private func noticed(_ o: [String: Any]) {
        // A turn Claude Code starts itself: a message it still had, or background work that ended.
        // Only a handed-over message is the owner's; otherwise it is a background turn.
        if o["subtype"] as? String == "init", !busy, !replaying {
            beginTurn(selfStarted: !queue.contains(where: \.handedOver))
        }
        if let sub = o["subtype"] as? String { taskEvent(sub, o) }
        if o["subtype"] as? String == "init", let sid = o["session_id"] as? String {
            sessionID = sid
            onSessionID?(sid)
            if let cmds = o["slash_commands"] as? [String], !cmds.isEmpty, cmds != SlashCommands.known { SlashCommands.known = cmds }
        }
        if o["subtype"] as? String == "compact_boundary", let m = o["compact_metadata"] as? [String: Any] {
            let pre = (m["pre_tokens"] as? Int) ?? 0, post = (m["post_tokens"] as? Int) ?? 0
            contextUsed = post
            postCompact = post
            compacting = false
            items.append(.note(text: "Compacted: \(pre.formatted()) → \(post.formatted()) tokens"))
        }
    }

    /// Text, thinking and tool calls of the model.
    private func said(_ o: [String: Any]) {
        guard let msg = o["message"] as? [String: Any],
              let content = msg["content"] as? [[String: Any]] else { return }
        let mid = (msg["id"] as? String) ?? UUID().uuidString
        // Subagent (reviewer) output: hide its prose, keep its tool rows marked with ↳.
        let isSub = o["parent_tool_use_id"] is String
        if !isSub { _ = stepIDs.insert(mid) }
        if !isSub, !replaying {
            var entry = messageRequests[mid] ?? (tier: nil, tool: false)
            if content.contains(where: { $0["type"] as? String == "tool_use" }) { entry.tool = true }
            let raw = content.compactMap { b -> String? in
                b["type"] as? String == "text" ? b["text"] as? String : nil
            }.joined()
            if let tier = ModelSwitch.request(in: raw) { entry.tier = tier }
            messageRequests[mid] = entry
            lastAssistantMid = mid
        }
        if !isSub, let u = msg["usage"] as? [String: Any] {
            let used = ((u["input_tokens"] as? Int) ?? 0) + ((u["cache_read_input_tokens"] as? Int) ?? 0)
                + ((u["cache_creation_input_tokens"] as? Int) ?? 0)
            if used > 0 { contextUsed = used }
        }
        for block in content {
            switch block["type"] as? String {
            case "thinking":
                let t = ((block["thinking"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty || isSub { continue }
                if let (idx, sb) = takeStreamBlock(mid: mid, kind: "thinking") {
                    streamBlocks[idx]?.finalized = true
                    streamBlocks[idx]?.text = t
                    let secs = max(1, Date().timeIntervalSince(sb.startedAt))
                    if let i = place(of: sb.itemID),
                       case .thinking(_, _, let oldSecs) = items[i] {
                        items[i] = .thinking(id: mid, text: sb.base + t, seconds: oldSecs + (replaying ? 0 : secs))
                    } else {
                        items.append(.thinking(id: mid, text: sb.base + t, seconds: replaying ? 0 : secs))
                    }
                } else {
                    let secs = max(1, Date().timeIntervalSince(lastEvent))
                    if let i = place(of: "k-" + mid),
                       case .thinking(_, let old, let s) = items[i] {
                        items[i] = .thinking(id: mid, text: old + "\n\n" + t, seconds: s + (replaying ? 0 : secs))
                    } else {
                        items.append(.thinking(id: mid, text: t, seconds: replaying ? 0 : secs))
                    }
                }
            case "text":
                // Model marks are instructions for Backroom, not chat text.
                let t = ModelSwitch.display((block["text"] as? String) ?? "")
                if t.isEmpty || isSub { continue }
                if !replaying { turnText += t + "\n" }
                if let (idx, sb) = takeStreamBlock(mid: mid, kind: "text") {
                    streamBlocks[idx]?.finalized = true
                    streamBlocks[idx]?.text = t
                    if let i = place(of: sb.itemID),
                       case .assistant = items[i] {
                        items[i] = .assistant(id: mid, text: sb.base + t)
                    } else {
                        items.append(.assistant(id: mid, text: sb.base + t))
                    }
                } else if let i = place(of: "a-" + mid),
                          case .assistant(_, let old) = items[i] {
                    items[i] = .assistant(id: mid, text: old + t)
                } else {
                    items.append(.assistant(id: mid, text: t))
                }
            case "tool_use":
                let tid = (block["id"] as? String) ?? UUID().uuidString
                let name = (isSub ? "↳ " : "") + ((block["name"] as? String) ?? "tool")
                let input = block["input"] as? [String: Any] ?? [:]
                let raw = (block["name"] as? String) ?? ""
                if ["Write", "Edit", "MultiEdit", "NotebookEdit"].contains(raw),
                   let f = (input["file_path"] as? String) ?? (input["notebook_path"] as? String) {
                    outputs.removeAll { $0 == f }
                    outputs.append(f)
                }
                let meta = ToolMeta.make(raw, input, detail: Self.detail(raw, input))
                ToolMeta.store["t-" + tid] = meta
                if !replaying, meta.added + meta.removed > 0 { stretchLines += meta.added + meta.removed }
                items.append(.tool(id: tid, name: name, summary: Self.summary(name, input),
                                   result: nil, isError: false))
                if !replaying {
                    toolStart[tid] = Date()
                    if !isSub { mainTools[tid] = raw }
                    if !isSub, raw == "Agent" || raw == "Task" {
                        runningRoles[tid] = (input["subagent_type"] as? String) ?? "general-purpose"
                        stretchAgents += 1
                        if let limit = workLimit?(), stretchAgents > limit.agents {
                            extraAgents.insert(tid)
                            items.append(.note(text: "Stopped a sub-agent: at most \(limit.agents) per part"))
                        }
                    }
                    if raw == "Bash", (input["run_in_background"] as? Bool) == true {
                        backgroundRequested.insert(tid)
                    }
                }
            default: break
            }
        }
    }

    /// Results of tools, and messages it has taken from the queue.
    private func heard(_ o: [String: Any]) {
        guard let msg = o["message"] as? [String: Any] else { return }
        if (o["isReplay"] as? Bool) == true {
            if let id = o["uuid"] as? String { delivered(id) }
            return
        }
        if let s = msg["content"] as? String {
            if s.contains("<task-notification>") { handleTaskNotification(s) }
            return
        }
        guard let content = msg["content"] as? [[String: Any]] else { return }
        let now = Date()
        for block in content {
            if block["type"] as? String == "text", let t = block["text"] as? String,
               t.contains("<task-notification>") {
                handleTaskNotification(t)
                continue
            }
            guard block["type"] as? String == "tool_result" else { continue }
            let tid = (block["tool_use_id"] as? String) ?? ""
            let isErr = (block["is_error"] as? Bool) ?? false
            let text = Self.text(of: block["content"])
            incognito?.noteOutput(text)
            if let i = place(of: "t-" + tid),
               case .tool(let id, let name, let summary, _, _) = items[i] {
                items[i] = .tool(id: id, name: name, summary: summary,
                                 result: String(text.prefix(4000)), isError: isErr)
                if !replaying {
                    // Any other tool may only quote such words, from a file for example.
                    if ["Bash", "Agent", "Task"].contains(name) {
                        trackBackgroundResult(toolID: tid, name: name, summary: summary,
                                              text: text.utf8.count < 4000 ? text : String(text.prefix(2000)) + "\n" + text.suffix(1000),
                                              isError: isErr, now: now)
                    }
                    toolStart.removeValue(forKey: tid)
                    runningRoles.removeValue(forKey: tid)
                    mainTools.removeValue(forKey: tid)
                    backgroundRequested.remove(tid)
                }
            }
        }
    }

    /// It wants to use a tool that needs a yes.
    private func asked(_ o: [String: Any]) {
        guard running, let rid = o["request_id"] as? String,
              let req = o["request"] as? [String: Any],
              req["subtype"] as? String == "can_use_tool" else { return }
        let name = (req["tool_name"] as? String) ?? "tool"
        let input = req["input"] ?? [String: Any]()
        let detail = Self.approvalDetail(name, input as? [String: Any] ?? [:])
        var request = PermissionRequest(id: rid, toolName: name, detail: detail, input: input,
                                        suggestions: (req["permission_suggestions"] as? [Any]) ?? [])
        // AskUserQuestion is not a permission check: the user must pick an answer, in every
        // mode (including Bypass — Claude Code always routes it through the question dialog).
        if name == "AskUserQuestion" {
            pending.append(request)
            Self.markDock("!")
            return
        }
        if mode == .auto, let f = Self.editedFile(name, input), !allowedEdits.contains(f), let why = editGate?(f) {
            request.reason = why
            pending.append(request)
            Self.markDock("!")
            return
        }
        if mode == .auto {
            let dict = input as? [String: Any] ?? [:]
            let path = project.path, prov = provider, task = task, file = allowedFile
            let given = Set(items.flatMap { item -> [String] in if case .user(_, _, _, let files) = item { return files }; return [] })
            judging.insert(rid)
            Task { @MainActor in
                let v = await AutoJudge.judge(tool: name, input: dict, project: path, provider: prov, task: task,
                                              allowedFile: file, given: given)
                // Stopped, withdrawn or restarted while the check ran: the verdict is void.
                guard self.judging.remove(rid) != nil else { return }
                if v.allow {
                    self.write(["type": "control_response",
                                "response": ["subtype": "success", "request_id": rid,
                                             "response": ["behavior": "allow", "updatedInput": input]]])
                    self.items.append(.note(text: "Auto-allowed \(name): \(v.reason)"))
                } else {
                    request.reason = v.reason
                    self.pending.append(request)
                    Self.markDock("!")
                }
            }
            return
        }
        pending.append(request)
        Self.markDock("!")
    }

    /// The turn is over.
    private func turnEnded(_ o: [String: Any]) {
        busy = false
        lastUsed = Date()
        let wasInterrupted = interrupted
        interrupted = false
        let redirected = redirecting
        redirecting = false
        moveWhenPossible = false
        let wasCompacting = compacting || compactTurn
        compacting = false
        compactTurn = false
        markAnswer()
        let requested = requestedModel()
        messageRequests.removeAll()
        lastAssistantMid = nil
        finishRunningTools()
        if !wasCompacting, !stepIDs.isEmpty { stepsPerTurn = stepsPerTurn * 0.6 + Double(stepIDs.count) * 0.4 }
        let began = turnStart
        if let began { activeSeconds += Date().timeIntervalSince(began); turnStart = nil }
        // Not read before the turn ended: it would start a turn of its own.
        if let id = wrapUpID { takeBack(id); wrapUpID = nil }
        if !wasCompacting {
            if let limitReason { turnOutcome = .limit(limitReason) }
            else if wasInterrupted { turnOutcome = .stopped }
            else if (o["is_error"] as? Bool) == true, !redirected { turnOutcome = .failed }
            else { turnOutcome = wrapUpAt == nil ? .finished : .wrappedUp }
        }
        let failed = (o["is_error"] as? Bool) == true
        // Only a turn that ended normally: not stopped, redirected, failed, compacted, out of
        // limit or wrapped up.
        let completed = !wasCompacting && !wasInterrupted && !redirected && !failed
            && limitReason == nil && turnOutcome == .finished
        onTurnEnd?(TurnSummary(completed: completed, selfStarted: turnSelfStarted,
                               answer: completed ? answerInTurn() : ""))
        if let mu = o["modelUsage"] as? [String: [String: Any]] {
            addCost(o, began: began)
            let w = mu.values.compactMap { $0["contextWindow"] as? Int }.max() ?? 0
            if w > 0 { contextWindow = w }
        } else if !busy {
            clock.stop()
        }
        Self.markDock("✓")
        var paused = false
        var compactScheduled = false
        var switched = false
        if wasInterrupted {
            // Interrupted on purpose (Stop); queued messages wait instead of running at once,
            // and nothing from the stopped turn still needs an answer.
            paused = true
            pending.removeAll()
            judging.removeAll()
        } else if redirected {
            // Cut short for a message, which starts the next turn.
        } else if (o["is_error"] as? Bool) == true {
            // A turn that fails before it starts comes with a list instead of a result.
            let why = (o["result"] as? String) ?? (o["errors"] as? [String])?.joined(separator: "\n") ?? ""
            items.append(.note(text: "Error: " + (why.isEmpty ? "unknown" : why)))
            paused = true
        } else if !wasCompacting, pending.isEmpty, bgTasks.isEmpty, role != .triage, incognito == nil,
                  let want = requested, let effort = startedEffort, let provider = startedProvider,
                  want != modelTier, want == .main || (modelChoice == .pro && provider.canUsePro),
                  switchModel(to: want, effort: effort, provider: provider) {
            switched = true
        } else if !wasCompacting, pending.isEmpty, let limit = autoCompactLimit(), contextUsed > limit,
                  contextUsed > postCompact + 50_000, let effort = startedEffort, let provider = startedProvider {
            compactScheduled = true
            DispatchQueue.main.async { [weak self] in
                // The next part, or a message, may have started in the meantime.
                guard let self, !self.busy else { return }
                self.items.append(.note(text: "Auto-compacting: \(self.contextUsed / 1000)K over the \(limit / 1000)K limit"))
                self.compact(effort: effort, provider: provider)
            }
        }
        if !paused && !compactScheduled && !switched && !queue.isEmpty { drainQueue() }
    }

    // MARK: Partial streaming

    private func handleStreamEvent(_ o: [String: Any]) {
        // Subagent (reviewer) output stays hidden, like its final assistant messages.
        if o["parent_tool_use_id"] is String { return }
        guard let ev = o["event"] as? [String: Any], let kind = ev["type"] as? String else { return }
        switch kind {
        case "message_start":
            let mid = ((ev["message"] as? [String: Any])?["id"] as? String) ?? UUID().uuidString
            streamMid = mid
            streamBlocks.removeAll()
        case "content_block_start":
            guard let idx = ev["index"] as? Int, let mid = streamMid,
                  let cb = ev["content_block"] as? [String: Any], let type = cb["type"] as? String else { return }
            let now = Date()
            if type == "text" {
                let itemID = "a-" + mid
                var base = ""
                if let i = place(of: itemID), case .assistant(_, let old) = items[i] {
                    base = old
                } else {
                    items.append(.assistant(id: mid, text: ""))
                }
                streamBlocks[idx] = StreamBlock(mid: mid, kind: "text", itemID: itemID, base: base, startedAt: now)
            } else if type == "thinking" {
                let itemID = "k-" + mid
                var base = ""
                if let i = place(of: itemID), case .thinking(_, let old, _) = items[i] {
                    base = old.isEmpty ? "" : old + "\n\n"
                } else {
                    items.append(.thinking(id: mid, text: "", seconds: 0))
                }
                streamBlocks[idx] = StreamBlock(mid: mid, kind: "thinking", itemID: itemID, base: base, startedAt: now)
            }
        case "content_block_delta":
            guard let idx = ev["index"] as? Int, var block = streamBlocks[idx],
                  let delta = ev["delta"] as? [String: Any], let dt = delta["type"] as? String else { return }
            if block.kind == "text", dt == "text_delta", let t = delta["text"] as? String {
                block.text += t
                streamBlocks[idx] = block
                scheduleStreamFlush()
            } else if block.kind == "thinking", dt == "thinking_delta", let t = delta["thinking"] as? String {
                block.text += t
                streamBlocks[idx] = block
                scheduleStreamFlush()
            }
        case "message_stop":
            flushStreamItems()
            let ab = (ev["abandoned_blocks"] as? [String: Any]) ?? (o["abandoned_blocks"] as? [String: Any])
            let fromIdx = (ab?["from_block_index"] as? Int) ?? Int.max
            removeProvisionalBlocks(from: fromIdx)
            streamMid = nil
            streamBlocks.removeAll()
        default:
            break
        }
    }

    /// A block that never got its final `assistant` event (empty block, or a stream the CLI
    /// abandoned before retrying) must not leave an empty/stale bubble behind.
    private func removeProvisionalBlocks(from abandonedFrom: Int) {
        let sorted = streamBlocks.keys.sorted(by: >)
        for idx in sorted {
            guard let b = streamBlocks[idx] else { continue }
            if b.finalized && idx < abandonedFrom { continue }
            guard let i = place(of: b.itemID) else { continue }
            var base = b.base
            if b.kind == "thinking", base.hasSuffix("\n\n") { base = String(base.dropLast(2)) }
            if base.isEmpty {
                items.remove(at: i)
            } else if case .thinking(_, _, let secs) = items[i] {
                items[i] = .thinking(id: b.mid, text: base, seconds: secs)
            } else {
                items[i] = .assistant(id: b.mid, text: base)
            }
        }
    }

    private func scheduleStreamFlush() {
        guard !streamFlushScheduled else { return }
        streamFlushScheduled = true
        // A long reply is parsed again on every refresh, so it refreshes a little less often.
        let length = streamBlocks.values.reduce(0) { max($0, $1.text.utf8.count) }
        let delay = length < 8_000 ? 0.04 : (length < 30_000 ? 0.08 : 0.15)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.streamFlushScheduled = false
                self.flushStreamItems()
            }
        }
    }

    func flushStreamItems() {
        for (_, block) in streamBlocks where !block.finalized && !block.text.isEmpty {
            guard let i = place(of: block.itemID) else { continue }
            switch items[i] {
            case .assistant:
                items[i] = .assistant(id: block.mid, text: ModelSwitch.display(block.base + block.text))
            case .thinking(_, _, let secs):
                items[i] = .thinking(id: block.mid, text: block.base + block.text, seconds: secs)
            default:
                break
            }
        }
    }

    private func takeStreamBlock(mid: String, kind: String) -> (Int, StreamBlock)? {
        for idx in streamBlocks.keys.sorted() {
            if var b = streamBlocks[idx], !b.finalized, b.kind == kind, b.mid == mid {
                b.finalized = true
                streamBlocks[idx] = b
                return (idx, b)
            }
        }
        return nil
    }
}
