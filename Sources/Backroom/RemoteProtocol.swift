import Foundation
import AppKit

// MARK: - Terminal types

/// One entry of the toolbar terminal selector: this PC or a Tailscale peer running Backroom.
struct TerminalInfo: Identifiable, Equatable {
    let id: String          // "local" or the peer's Tailscale IPv4 address
    let name: String
    let os: String
    let ip: String
    let isSelf: Bool
    var online: Bool
    var available: Bool
    var running: Int
}

/// State of this Mac's own host (Settings → Remote access), always about this Mac even while
/// the window shows another terminal.
struct LocalHostStatus: Equatable {
    var enabled = false
    var running = false
    var address = ""
    var port = Tailscale.defaultPort
    var error = ""
}

struct PendingSwitch: Identifiable, Equatable {
    let id: String
    let name: String
    let running: Int
}

/// Thread-safe running-task count for the host's `/ping` (read from connection threads).
final class RunningCounter {
    private let lock = NSLock()
    private var value = 0
    func set(_ n: Int) { lock.lock(); value = n; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}

// MARK: - JSON helpers

enum JSONHelp {
    static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        return nil
    }
    static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }
    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let n = v as? NSNumber { return n.intValue }
        return nil
    }
    static func bool(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return false
    }
    static func dict(_ v: Any?) -> [String: Any]? { v as? [String: Any] }
    static func arr(_ v: Any?) -> [Any]? { v as? [Any] }
    static func date(_ v: Any?) -> Date? { num(v).map { Date(timeIntervalSince1970: $0 / 1000) } }
    static func ms(_ d: Date) -> Double { d.timeIntervalSince1970 * 1000 }
    static func jsonSafe(_ v: Any) -> Any {
        if v is NSNull || v is String || v is Bool || v is Int || v is Double || v is Float || v is NSNumber { return v }
        if let d = v as? [String: Any] {
            return d.mapValues { jsonSafe($0) }
        }
        if let a = v as? [Any] { return a.map { jsonSafe($0) } }
        return String(describing: v)
    }
    static func safeArray(_ a: [Any]) -> [Any] { a.map { jsonSafe($0) } }
}

// MARK: - State / session shape shared with the Windows line

extension SessionInfo {
    static func fromJSON(_ any: Any?) -> SessionInfo? {
        guard let d = JSONHelp.dict(any), let id = JSONHelp.str(d["id"]), let title = JSONHelp.str(d["title"]),
              let date = JSONHelp.date(d["date"]), let file = JSONHelp.str(d["file"]) else { return nil }
        return SessionInfo(id: id, title: title, date: date, file: file,
                           size: JSONHelp.int(d["size"]) ?? 0, cwd: JSONHelp.str(d["cwd"]),
                           fromClaude: JSONHelp.bool(d["fromClaude"]))
    }

    var json: [String: Any] {
        var d: [String: Any] = [
            "id": id, "title": title, "date": JSONHelp.ms(date), "file": file, "size": size, "fromClaude": fromClaude,
        ]
        d["cwd"] = cwd ?? NSNull()
        return d
    }
}

extension Provider {
    static func fromJSON(_ any: Any?) -> Provider? {
        guard let d = JSONHelp.dict(any), let id = JSONHelp.str(d["id"]).flatMap(UUID.init(uuidString:)) else { return nil }
        func price(_ v: Any?) -> Price {
            let p = JSONHelp.dict(v)
            return Price(cacheHit: JSONHelp.num(p?["cacheHit"]) ?? 0, input: JSONHelp.num(p?["input"]) ?? 0,
                         output: JSONHelp.num(p?["output"]) ?? 0)
        }
        return Provider(id: id, name: JSONHelp.str(d["name"]) ?? "", baseURL: JSONHelp.str(d["baseURL"]) ?? "",
                        keychainService: JSONHelp.str(d["keychainService"]) ?? "",
                        mainModel: JSONHelp.str(d["mainModel"]) ?? "", proModel: JSONHelp.str(d["proModel"]) ?? "",
                        fastModel: JSONHelp.str(d["fastModel"]) ?? "",
                        mainPrice: price(d["mainPrice"]), proPrice: price(d["proPrice"]),
                        offPeakHalfPrice: JSONHelp.bool(d["offPeakHalfPrice"]))
    }

    var json: [String: Any] {
        [
            "id": id.uuidString, "name": name, "baseURL": baseURL, "keychainService": keychainService,
            "mainModel": mainModel, "proModel": proModel, "fastModel": fastModel,
            "mainPrice": ["cacheHit": mainPrice.cacheHit, "input": mainPrice.input, "output": mainPrice.output],
            "proPrice": ["cacheHit": proPrice.cacheHit, "input": proPrice.input, "output": proPrice.output],
            "offPeakHalfPrice": offPeakHalfPrice,
        ]
    }
}

extension Project {
    static func fromJSON(_ any: Any?) -> Project? {
        guard let d = JSONHelp.dict(any), let id = JSONHelp.str(d["id"]).flatMap(UUID.init(uuidString:)) else { return nil }
        return Project(id: id, name: JSONHelp.str(d["name"]) ?? "", path: JSONHelp.str(d["path"]) ?? "",
                       lastSessionID: JSONHelp.str(d["lastSessionID"]))
    }

    var json: [String: Any] {
        var d: [String: Any] = ["id": id.uuidString, "name": name, "path": path]
        if let lastSessionID { d["lastSessionID"] = lastSessionID }
        return d
    }
}

/// The remote terminal's state as the host sends it (Windows state shape). The Mac's own local
/// state stays untouched in AppStore and comes back when you switch back.
struct RemoteMirror {
    var home: String
    var configDir: String
    var blockedCount: Int
    var allProjects: [Project]
    var providers: [Provider]
    var activeProviderId: UUID?
    var activeProviderHasKey: Bool
    var effortRaw: String
    var modeRaw: String
    var allowBypass: Bool
    var autoCompact: String
    var selection: Selection?
    var selectionKey: String?
    var expanded: Set<UUID>
    var sessionLists: [UUID: [SessionInfo]]
    var claudeLists: [UUID: [SessionInfo]]
    var titling: Set<String>
    var balances: [UUID: BalanceInfo]
    var balanceLoading: Bool
    var pace: (perDay: Double, days: Int)?
    /// The host included its raw daily spend map; the shared pace is computed locally from
    /// local + peer maps instead of trusting the host's aggregate.
    var hasUsage: Bool = false
    var remoteName: String
    var remoteStatus: RemoteClient.ConnStatus

    var projects: [Project] { allProjects.filter { $0.id != RemoteProtocol.generalID } }
    var activeProvider: Provider? { providers.first { $0.id == activeProviderId } ?? providers.first }
}

/// What the terminal list says about a selection (Windows selection JSON).
enum SelectionJSON {
    static func encode(_ sel: Selection?) -> Any {
        guard let sel else { return NSNull() }
        switch sel {
        case .newTask(let project, let token):
            return ["kind": "newTask", "projectId": project.uuidString, "token": token.uuidString.lowercased()]
        case .session(let project, let id):
            return ["kind": "session", "projectId": project.uuidString, "id": id]
        case .claude(let project, let file):
            return ["kind": "claude", "projectId": project.uuidString, "file": file]
        case .task, .home, .compose, .incognito:
            return NSNull()   // tasks and project pages are not part of the remote protocol yet; incognito stays here
        }
    }

    static func decode(_ any: Any?) -> Selection? {
        guard let d = JSONHelp.dict(any), let kind = JSONHelp.str(d["kind"]),
              let pid = JSONHelp.str(d["projectId"]).flatMap(UUID.init(uuidString:)) else { return nil }
        switch kind {
        case "newTask":
            return .newTask(project: pid, token: JSONHelp.str(d["token"]).flatMap(UUID.init(uuidString:)) ?? UUID())
        case "session":
            guard let id = JSONHelp.str(d["id"]) else { return nil }
            return .session(project: pid, id: id)
        case "claude":
            guard let file = JSONHelp.str(d["file"]) else { return nil }
            return .claude(project: pid, file: file)
        default:
            return nil
        }
    }

    static func key(_ sel: Selection?) -> Any {
        guard let sel else { return NSNull() }
        switch sel {
        case .newTask(let project, let token):
            return "new:\(project.uuidString):\(token.uuidString.lowercased())"
        case .session(let project, let id):
            return "s:\(project.uuidString):\(id)"
        case .claude(let project, let file):
            return "c:\(project.uuidString):\(file)"
        case .task, .home, .compose, .incognito:
            return NSNull()
        }
    }

    static func selection(fromKey key: String) -> Selection? {
        let parts = key.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let pid = UUID(uuidString: parts[1]) else { return nil }
        switch parts[0] {
        case "new": return .newTask(project: pid, token: UUID(uuidString: parts[2]) ?? UUID())
        case "s": return .session(project: pid, id: parts[2])
        case "c": return .claude(project: pid, file: parts[2])
        default: return nil
        }
    }
}

enum RemoteProtocol {
    static let generalID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static func decodeState(_ json: [String: Any], remoteName: String, status: RemoteClient.ConnStatus) -> RemoteMirror? {
        guard let projectList = json["projects"] as? [[String: Any]] ?? (json["projects"] as? [Any])?.compactMap({ $0 as? [String: Any] }) else {
            return nil
        }
        let allProjects = projectList.compactMap { Project.fromJSON($0) }
        let providers = ((json["providers"] as? [Any]) ?? []).compactMap { Provider.fromJSON($0) }
        let prefs = JSONHelp.dict(json["prefs"]) ?? [:]
        let effortRaw = (Effort(wire: JSONHelp.str(prefs["effort"]) ?? "") ?? .natural).rawValue
        let modeRaw = PermissionMode(rawValue: JSONHelp.str(prefs["permMode"]) ?? "")?.rawValue ?? PermissionMode.auto.rawValue
        let activeProviderId = (JSONHelp.str(json["activeProviderId"]) ?? JSONHelp.str(prefs["activeProvider"]) ?? "")
            .flatMap(UUID.init(uuidString:))
        func decodeLists(_ key: String) -> [UUID: [SessionInfo]] {
            var out: [UUID: [SessionInfo]] = [:]
            guard let d = JSONHelp.dict(json[key]) else { return out }
            for (k, v) in d {
                guard let pid = UUID(uuidString: k) else { continue }
                out[pid] = ((v as? [Any]) ?? []).compactMap { SessionInfo.fromJSON($0) }
            }
            return out
        }
        var expanded = Set<UUID>()
        for v in (json["expanded"] as? [Any]) ?? [] {
            if let s = v as? String, let id = UUID(uuidString: s) { expanded.insert(id) }
        }
        let selection = SelectionJSON.decode(json["selection"])
        var selectionKey = JSONHelp.str(json["selectionKey"])
        if selectionKey == nil, let sel = selection { selectionKey = SelectionJSON.key(sel) as? String }
        let titling = Set(((json["titling"] as? [Any]) ?? []).compactMap { $0 as? String })
        var balances: [UUID: BalanceInfo] = [:]
        if let bd = JSONHelp.dict(json["balances"]) {
            for (k, v) in bd {
                guard let pid = UUID(uuidString: k), let d = JSONHelp.dict(v) else { continue }
                balances[pid] = BalanceInfo(text: JSONHelp.str(d["text"]) ?? "–", cny: JSONHelp.num(d["cny"]))
            }
        }
        var pace: (perDay: Double, days: Int)?
        if let pd = JSONHelp.dict(json["pace"]), let perDay = JSONHelp.num(pd["perDay"]), let days = JSONHelp.int(pd["days"]) {
            pace = (perDay, days)
        }
        return RemoteMirror(
            home: JSONHelp.str(json["home"]) ?? "",
            configDir: JSONHelp.str(json["configDir"]) ?? "",
            blockedCount: JSONHelp.int(json["blockedCount"]) ?? 0,
            allProjects: allProjects,
            providers: providers,
            activeProviderId: activeProviderId,
            activeProviderHasKey: JSONHelp.bool(json["activeProviderHasKey"]),
            effortRaw: effortRaw,
            modeRaw: modeRaw,
            allowBypass: JSONHelp.bool(prefs["allowBypass"]),
            autoCompact: JSONHelp.str(prefs["autoCompact"]) ?? "auto",
            selection: selection,
            selectionKey: selectionKey,
            expanded: expanded,
            sessionLists: decodeLists("sessionLists"),
            claudeLists: decodeLists("claudeLists"),
            titling: titling,
            balances: balances,
            balanceLoading: JSONHelp.bool(json["balanceLoading"]),
            pace: pace,
            hasUsage: JSONHelp.dict(json["usage"]) != nil,
            remoteName: remoteName,
            remoteStatus: status)
    }
}

// MARK: - Session item encoding / decoding

extension ToolMeta.Kind {
    var wireName: String {
        switch self {
        case .run: return "run"
        case .read: return "read"
        case .search: return "search"
        case .create: return "create"
        case .edit: return "edit"
        case .web: return "web"
        case .agent: return "agent"
        case .other: return "other"
        }
    }

    static func fromWire(_ s: String?) -> ToolMeta.Kind {
        switch s {
        case "run": return .run
        case "read": return .read
        case "search": return .search
        case "create": return .create
        case "edit": return .edit
        case "web": return .web
        case "agent": return .agent
        default: return .other
        }
    }
}

extension ClaudeSession {
    /// This session as the Windows state/session JSON shape other Backrooms expect.
    /// `inlineImages: false` leaves out the image bytes (current clients fetch them from `/image`).
    func hostSnapshot(inlineImages: Bool = true) -> [String: Any] {
        var itemsOut: [[String: Any]] = []
        for item in items {
            switch item {
            case .user(let id, let text, let images, let files):
                itemsOut.append([
                    "type": "user", "id": id.uuidString, "text": text,
                    "images": images.map { ["mediaType": "image/png", "data": inlineImages ? $0.base64EncodedString() : ""] },
                    "files": files,
                ])
            case .assistant(let id, let text):
                itemsOut.append(["type": "assistant", "id": id, "text": text])
            case .tool(let id, let name, let summary, let result, let isError):
                var d: [String: Any] = [
                    "type": "tool", "id": id, "name": name, "summary": summary,
                    "result": result ?? NSNull(), "isError": isError,
                ]
                if let m = ToolMeta.store["t-" + id] {
                    d["meta"] = [
                        "kind": m.kind.wireName, "label": m.label, "path": m.path,
                        "added": m.added, "removed": m.removed, "detail": m.detail,
                    ]
                }
                itemsOut.append(d)
            case .note(let id, let text):
                itemsOut.append(["type": "note", "id": id.uuidString, "text": text])
            case .thinking(let id, let text, let seconds):
                itemsOut.append(["type": "thinking", "id": id, "text": text, "seconds": seconds])
            }
        }
        let pendingOut: [[String: Any]] = pending.map { req in
            [
                "id": req.id, "toolName": req.toolName, "detail": req.detail,
                "input": JSONHelp.jsonSafe(req.input), "suggestions": JSONHelp.safeArray(req.suggestions),
                "reason": req.reason,
            ]
        }
        let queueOut: [[String: Any]] = queue.map { q in
            [
                "id": q.id, "text": q.text,
                "attachments": q.attachments.map { ["name": $0.name, "isImage": $0.isImage] },
                "queuedAt": JSONHelp.ms(q.queuedAt), "handedOver": q.handedOver,
            ]
        }
        let processesOut: [[String: Any]] = processes.map { p in
            [
                "id": p.id, "kind": p.kind == .background ? "background" : "tool", "name": p.name,
                "summary": p.summary, "startedAt": JSONHelp.ms(p.startedAt),
                "outputPath": p.outputPath, "taskId": p.taskId,
                "detail": p.detail, "request": p.request, "steps": p.steps,
            ]
        }
        return [
            "items": itemsOut,
            "pending": pendingOut,
            "busy": busy,
            "running": running,
            "costCNY": costCNY,
            "sessionID": sessionID ?? NSNull(),
            "loading": loading,
            "tokensIn": tokensIn,
            "tokensOut": tokensOut,
            "tokensCached": tokensCached,
            "contextUsed": contextUsed,
            "contextWindow": contextWindow,
            "outputs": outputs,
            "activeSeconds": activeSeconds,
            "compacting": compacting,
            "mode": mode.rawValue,
            "effort": effort.wire,
            "stepsPerTurn": stepsPerTurn,
            "draft": draft,
            "queue": queueOut,
            "processes": processesOut,
        ]
    }

    /// Fill this proxy's published fields from a full remote session snapshot.
    func applyRemoteSnapshot(_ json: [String: Any]) {
        items = Self.parseRemoteItems((json["items"] as? [Any]) ?? [])
        applyRemoteMeta(json)
    }

    /// Apply an incremental snapshot: keep `items[0..<itemsFrom]` and replace the rest with
    /// `tail` (wire item dictionaries). Metadata in `meta` is applied as usual.
    @discardableResult
    func applyRemotePatch(itemsFrom: Int, items tail: [Any], meta: [String: Any]) -> Bool {
        guard itemsFrom >= 0, itemsFrom <= items.count else { return false }
        let parsed = Self.parseRemoteItems(tail)
        items = Array(items.prefix(itemsFrom)) + parsed
        applyRemoteMeta(meta)
        return true
    }

    private static func parseRemoteItems(_ list: [Any]) -> [ChatItem] {
        var newItems: [ChatItem] = []
        for any in list {
            guard let d = JSONHelp.dict(any), let type = JSONHelp.str(d["type"]) else { continue }
            switch type {
            case "user":
                let id = JSONHelp.str(d["id"]).flatMap(UUID.init(uuidString:)) ?? UUID()
                var pics: [Data] = []
                for img in (d["images"] as? [Any]) ?? [] {
                    // Incremental snapshots strip image bytes; keep an empty placeholder so
                    // AppStore knows to fetch it from `/image`.
                    guard let idict = JSONHelp.dict(img) else { continue }
                    if let b64 = JSONHelp.str(idict["data"]), let data = Data(base64Encoded: b64), !data.isEmpty {
                        pics.append(data)
                    } else {
                        pics.append(Data())
                    }
                }
                let files = ((d["files"] as? [Any]) ?? []).compactMap { $0 as? String }
                newItems.append(.user(id: id, text: JSONHelp.str(d["text"]) ?? "", images: pics, files: files))
            case "assistant":
                newItems.append(.assistant(id: JSONHelp.str(d["id"]) ?? UUID().uuidString, text: JSONHelp.str(d["text"]) ?? ""))
            case "tool":
                let tid = JSONHelp.str(d["id"]) ?? UUID().uuidString
                let name = JSONHelp.str(d["name"]) ?? "tool"
                let summary = JSONHelp.str(d["summary"]) ?? ""
                let result: String? = d["result"] == nil || d["result"] is NSNull ? nil : (JSONHelp.str(d["result"]) ?? "")
                let isError = JSONHelp.bool(d["isError"])
                if let m = JSONHelp.dict(d["meta"]) {
                    ToolMeta.store["t-" + tid] = ToolMeta(
                        kind: ToolMeta.Kind.fromWire(JSONHelp.str(m["kind"])),
                        label: JSONHelp.str(m["label"]) ?? summary,
                        path: JSONHelp.str(m["path"]) ?? "",
                        added: JSONHelp.int(m["added"]) ?? 0,
                        removed: JSONHelp.int(m["removed"]) ?? 0,
                        detail: JSONHelp.str(m["detail"]) ?? "")
                } else {
                    ToolMeta.store["t-" + tid] = ToolMeta(kind: .other, label: name.replacingOccurrences(of: "↳ ", with: ""), detail: summary)
                }
                newItems.append(.tool(id: tid, name: name, summary: summary, result: result, isError: isError))
            case "note":
                let id = JSONHelp.str(d["id"]).flatMap(UUID.init(uuidString:)) ?? UUID()
                newItems.append(.note(id: id, text: JSONHelp.str(d["text"]) ?? ""))
            case "thinking":
                newItems.append(.thinking(id: JSONHelp.str(d["id"]) ?? UUID().uuidString,
                                          text: JSONHelp.str(d["text"]) ?? "",
                                          seconds: JSONHelp.num(d["seconds"]) ?? 0))
            default:
                break
            }
        }
        return newItems
    }

    private func applyRemoteMeta(_ json: [String: Any]) {
        var newPending: [PermissionRequest] = []
        for any in (json["pending"] as? [Any]) ?? [] {
            guard let d = JSONHelp.dict(any), let id = JSONHelp.str(d["id"]) else { continue }
            newPending.append(PermissionRequest(
                id: id,
                toolName: JSONHelp.str(d["toolName"]) ?? "tool",
                detail: JSONHelp.str(d["detail"]) ?? "",
                input: d["input"] ?? [String: Any](),
                suggestions: (d["suggestions"] as? [Any]) ?? [],
                reason: JSONHelp.str(d["reason"]) ?? ""))
        }
        pending = newPending

        var newQueue: [QueuedMessage] = []
        for any in (json["queue"] as? [Any]) ?? [] {
            guard let d = JSONHelp.dict(any) else { continue }
            let atts: [Attachment] = ((d["attachments"] as? [Any]) ?? []).compactMap { a in
                guard let ad = JSONHelp.dict(a) else { return nil }
                let name = JSONHelp.str(ad["name"]) ?? "Attachment"
                return Attachment(name: name, fileURL: URL(fileURLWithPath: "/" + name))
            }
            newQueue.append(QueuedMessage(
                id: JSONHelp.str(d["id"]) ?? UUID().uuidString,
                text: JSONHelp.str(d["text"]) ?? "",
                attachments: atts,
                queuedAt: JSONHelp.date(d["queuedAt"]) ?? Date(),
                handedOver: JSONHelp.bool(d["handedOver"])))
        }
        queue = newQueue

        var newProcesses: [RunningProcess]? = nil
        if let list = json["processes"] as? [Any] {
            newProcesses = list.compactMap { any -> RunningProcess? in
                guard let d = JSONHelp.dict(any), let id = JSONHelp.str(d["id"]) else { return nil }
                let kind: RunningProcess.Kind = JSONHelp.str(d["kind"]) == "background" ? .background : .tool
                return RunningProcess(
                    id: id, kind: kind,
                    name: JSONHelp.str(d["name"]) ?? "",
                    summary: JSONHelp.str(d["summary"]) ?? "",
                    startedAt: JSONHelp.date(d["startedAt"]) ?? Date(),
                    outputPath: JSONHelp.str(d["outputPath"]) ?? "",
                    taskId: JSONHelp.str(d["taskId"]) ?? "",
                    detail: JSONHelp.str(d["detail"]) ?? "",
                    request: JSONHelp.str(d["request"]) ?? "",
                    steps: ((d["steps"] as? [Any]) ?? []).compactMap { $0 as? String })
            }
        }
        remoteProcesses = newProcesses

        busy = JSONHelp.bool(json["busy"])
        running = JSONHelp.bool(json["running"])
        costCNY = JSONHelp.num(json["costCNY"]) ?? 0
        sessionID = JSONHelp.str(json["sessionID"])
        loading = JSONHelp.bool(json["loading"])
        tokensIn = JSONHelp.num(json["tokensIn"]) ?? 0
        tokensOut = JSONHelp.num(json["tokensOut"]) ?? 0
        tokensCached = JSONHelp.num(json["tokensCached"]) ?? 0
        contextUsed = JSONHelp.int(json["contextUsed"]) ?? 0
        contextWindow = JSONHelp.int(json["contextWindow"]) ?? 1_000_000
        outputs = ((json["outputs"] as? [Any]) ?? []).compactMap { $0 as? String }
        activeSeconds = JSONHelp.num(json["activeSeconds"]) ?? 0
        compacting = JSONHelp.bool(json["compacting"])
        if let raw = JSONHelp.str(json["mode"]), let m = PermissionMode(rawValue: raw) { mode = m }
        if let raw = JSONHelp.str(json["effort"]), let e = Effort(wire: raw) { effort = e }
        stepsPerTurn = JSONHelp.num(json["stepsPerTurn"]) ?? 15
        draft = JSONHelp.str(json["draft"]) ?? ""
    }
}

// MARK: - Remote session bridge (proxy actions)

/// Sends a proxy session's actions to the remote host over RPC.
@MainActor
final class RemoteSessionBridge {
    private let rpc: (String, Any?) async throws -> Any?
    private let targetName: String
    private let onError: (String) -> Void
    static let maxUpload = 30 * 1024 * 1024

    init(targetName: String, rpc: @escaping (String, Any?) async throws -> Any?, onError: @escaping (String) -> Void) {
        self.targetName = targetName
        self.rpc = rpc
        self.onError = onError
    }

    func fire(_ name: String, _ payload: Any?, onFailed: (() -> Void)? = nil) {
        let rpc = self.rpc
        let onError = self.onError
        Task {
            do {
                _ = try await rpc(name, payload)
            } catch {
                onError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                onFailed?()
            }
        }
    }

    private func uploads(_ attachments: [Attachment]) throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        for a in attachments {
            if a.isImage {
                out.append(["name": a.name, "isImage": true,
                            "mediaType": a.mediaType.isEmpty ? "image/png" : a.mediaType,
                            "data": a.data.base64EncodedString()])
            } else if let url = a.fileURL {
                let label = a.name
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                    throw BridgeError("Cannot send \(label) to \(targetName): the file is not on this Mac")
                }
                if isDir.boolValue {
                    throw BridgeError("Cannot send \(label) to \(targetName): only files can be sent")
                }
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                if size > Self.maxUpload {
                    throw BridgeError("\(label) is too large to send to \(targetName) (max 30 MB)")
                }
                guard let data = try? Data(contentsOf: url) else {
                    throw BridgeError("Cannot read \(label) to send it to \(targetName)")
                }
                out.append(["name": label, "isImage": false, "upload": data.base64EncodedString()])
            }
        }
        return out
    }

    /// False when an attachment cannot be sent; `onFailed` runs if the other terminal refuses
    /// the message or cannot be reached.
    func send(text: String, attachments: [Attachment], onFailed: (() -> Void)? = nil) -> Bool {
        do {
            let encoded = try uploads(attachments)
            fire("send", ["text": text, "attachments": encoded], onFailed: onFailed)
            return true
        } catch {
            onError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return false
        }
    }
}

struct BridgeError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

// MARK: - Host side: encode this Mac's local state and dispatch Windows-line RPC names

extension AppStore {
    func hostName() -> String {
        let h = ProcessInfo.processInfo.hostName
        return h.hasSuffix(".local") ? String(h.dropLast(6)) : h
    }

    func appVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.2.3"
    }

    func encodeStateForHost() -> [String: Any] {
        let defaults = UserDefaults.standard
        let activeP = localProviders.first { $0.id.uuidString == activeProviderRaw } ?? localProviders.first ?? .deepSeek
        var sl: [String: Any] = [:]
        for (pid, list) in localSessionLists { sl[pid.uuidString] = list.map(\.json) }
        var cl: [String: Any] = [:]
        for (pid, list) in localClaudeLists { cl[pid.uuidString] = list.map(\.json) }
        var balances: [String: Any] = [:]
        for (pid, b) in localBalances { balances[pid.uuidString] = b.cny.map { ["text": b.text, "cny": $0] } ?? ["text": b.text, "cny": NSNull()] }
        var paceVal: Any = NSNull()
        if let p = UsageLog.combinedPace() { paceVal = ["perDay": p.perDay, "days": p.days] }
        let prefs: [String: Any] = [
            "effort": localEffort.wire,
            "permMode": modeRaw,
            "activeProvider": activeProviderRaw,
            "allowBypass": defaults.bool(forKey: "allowBypass"),
            "autoCompact": defaults.string(forKey: AutoCompact.key) ?? "auto",
            "textZoom": defaults.double(forKey: TextZoom.key) == 0 ? 1.0 : defaults.double(forKey: TextZoom.key),
            "showInspector": defaults.object(forKey: "showInspector") == nil ? true : defaults.bool(forKey: "showInspector"),
            "slashCommands": defaults.stringArray(forKey: "slashCommands") ?? ["compact", "clear", "context", "init"],
        ]
        return [
            "home": Paths.home,
            "configDir": Paths.configDir,
            "blockedCount": Paths.blockedRoots().count,
            "projects": ([AppStore.general] + localProjects).map(\.json),
            "providers": localProviders.map(\.json),
            "activeProviderId": activeP.id.uuidString,
            "activeProviderHasKey": !activeP.needsKey || KeyStore.hasKey(activeP.keychainService),
            "prefs": prefs,
            "selection": SelectionJSON.encode(localSelection),
            "selectionKey": SelectionJSON.key(localSelection),
            "expanded": localExpanded.map(\.uuidString),
            "sessionLists": sl,
            "claudeLists": cl,
            "titling": Array(localTitling),
            "balances": balances,
            "balanceLoading": localBalanceLoading,
            "pace": paceVal,
            // Raw local map only: peers merge maps per machine, merged totals would double count.
            "usage": UsageLog.days(),
        ]
    }

    /// { key, state } for the active local session (what `/events` sends as `session`).
    func hostActiveSessionPayload(inlineImages: Bool = true) -> [String: Any] {
        // A task or project page open on this Mac shows as "nothing selected" on another machine.
        guard let sel = localSelection, !sel.localOnly else { return ["key": NSNull(), "state": NSNull()] }
        let s = localSessionFor(sel)
        return ["key": SelectionJSON.key(sel), "state": s?.hostSnapshot(inlineImages: inlineImages) ?? NSNull()]
    }

    func continueFreshActiveLocal() async -> Bool {
        guard let sel = localSelection, !sel.localOnly, let s = localSessionFor(sel), let project = localProject(sel.projectID) else { return false }
        return await continueFreshLocal(from: s, project: project)
    }

    func pendingRequest(_ reqId: String, in s: ClaudeSession) -> PermissionRequest? {
        s.pending.first { $0.id == reqId }
    }

    func materializeUploads(_ payload: Any?) -> [Attachment] {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("backroom-uploads")
        var out: [Attachment] = []
        for any in (JSONHelp.dict(payload)?["attachments"] as? [Any]) ?? [] {
            guard let d = JSONHelp.dict(any) else { continue }
            let name = JSONHelp.str(d["name"]) ?? "file"
            let isImage = JSONHelp.bool(d["isImage"]) || d["data"] != nil
            if isImage, let b64 = JSONHelp.str(d["data"]), let data = Data(base64Encoded: b64) {
                out.append(Attachment(name: name, data: data, mediaType: JSONHelp.str(d["mediaType"]) ?? "image/png"))
            } else if let upload = JSONHelp.str(d["upload"]) {
                let base = name.replacingOccurrences(of: #"[^\w.\- ]+"#, with: "_", options: .regularExpression)
                let file = (dir as NSString).appendingPathComponent(String(UUID().uuidString.prefix(8)) + "-" + (base.isEmpty ? "file" : base))
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if let data = Data(base64Encoded: upload), FileManager.default.createFile(atPath: file, contents: data) {
                    out.append(Attachment(name: name, fileURL: URL(fileURLWithPath: file)))
                }
            } else if let path = JSONHelp.str(d["path"]) {
                out.append(Attachment(name: name, fileURL: URL(fileURLWithPath: path)))
            }
        }
        return out
    }

    /// Handles one RPC from another Backroom connected to this Mac's host. Names and payloads
    /// match the Windows line's handlers so both apps can control each other.
    func hostDispatch(_ name: String, _ payload: Any?) async throws -> Any? {
        let p = JSONHelp.dict(payload)
        switch name {
        case "resyncSession":
            resyncHostSession()
            return NSNull()
        case "select":
            if let sel = SelectionJSON.decode(payload) { selectLocal(sel) }
            return NSNull()
        case "newTask":
            if let s = payload as? String, let id = UUID(uuidString: s) { newTaskLocal(in: id) }
            return NSNull()
        case "toggleProject":
            if let s = payload as? String, let id = UUID(uuidString: s) { toggleProjectLocal(id) }
            return NSNull()
        case "addProjectPath":
            var path = JSONHelp.str(p?["path"]) ?? ""
            if path.hasPrefix("~") {
                let home = Paths.home
                path = path.hasPrefix("~/") ? home + path.dropFirst() : path
            }
            return addProjectPathLocal(path) ?? NSNull()
        case "renameProject":
            if let id = JSONHelp.str(p?["id"]).flatMap(UUID.init(uuidString:)) {
                renameProjectLocal(id, to: JSONHelp.str(p?["name"]) ?? "")
            }
            return NSNull()
        case "removeProject":
            if let id = (payload as? String).flatMap(UUID.init(uuidString:)) { removeProjectLocal(id) }
            return NSNull()
        case "drop":
            let items = ((p?["items"] as? [Any]) ?? []).compactMap { $0 as? String }
            if let tid = JSONHelp.str(p?["targetId"]).flatMap(UUID.init(uuidString:)) {
                return dropLocal(items, onto: tid)
            }
            return false
        case "renameSession":
            if let s = SessionInfo.fromJSON(p?["session"]), let pid = JSONHelp.str(p?["projectId"]).flatMap(UUID.init(uuidString:)) {
                renameLocal(s, in: pid, to: JSONHelp.str(p?["title"]) ?? "")
            }
            return NSNull()
        case "summarizeTitle":
            if let s = SessionInfo.fromJSON(p?["session"]), let pid = JSONHelp.str(p?["projectId"]).flatMap(UUID.init(uuidString:)) {
                summarizeTitleLocal(s, in: pid)
            }
            return NSNull()
        case "summarizeAll":
            if let pid = (payload as? String).flatMap(UUID.init(uuidString:)) { summarizeAllLocal(in: pid) }
            return NSNull()
        case "deleteSession":
            if let s = SessionInfo.fromJSON(p?["session"]), let pid = JSONHelp.str(p?["projectId"]).flatMap(UUID.init(uuidString:)) {
                deleteLocal(s, in: pid)
            }
            return NSNull()
        case "moveSession":
            if let s = SessionInfo.fromJSON(p?["session"]),
               let from = JSONHelp.str(p?["from"]).flatMap(UUID.init(uuidString:)),
               let to = JSONHelp.str(p?["to"]).flatMap(UUID.init(uuidString:)) {
                return moveLocal(s, from: from, to: to) ?? NSNull()
            }
            return NSNull()
        case "continueClaude":
            if let info = SessionInfo.fromJSON(p?["info"]), let pid = JSONHelp.str(p?["projectId"]).flatMap(UUID.init(uuidString:)) {
                return continueClaudeLocal(info, in: pid) ?? NSNull()
            }
            return NSNull()
        case "continueFresh":
            return await continueFreshActiveLocal()
        case "send":
            guard let s = localActiveSessionForDispatch() else {
                if localSelection?.localOnly == true { throw BridgeError("\(hostName()) has no conversation open. Pick one first.") }
                return NSNull()
            }
            let text = JSONHelp.str(p?["text"]) ?? ""
            let atts = materializeUploads(payload)
            let provider = localActiveProvider
            if provider.needsKey && !KeyStore.hasKey(provider.keychainService) {
                s.items.append(.note(text: "No API key for \(provider.name). Add it in Settings → Providers."))
            } else if !s.send(text, images: atts, effort: s.effort, provider: provider) {
                throw BridgeError("The message could not be sent on \(hostName())")
            }
            return NSNull()
        case "removeQueued":
            if let id = JSONHelp.str(p?["id"]) { localActiveSessionForDispatch()?.removeQueued(id) }
            return NSNull()
        case "resumeQueue":
            _ = localActiveSessionForDispatch()?.resumeQueue()
            return NSNull()
        case "sendQueuedNow":
            localActiveSessionForDispatch()?.sendQueuedNow()
            return NSNull()
        case "clearQueue":
            localActiveSessionForDispatch()?.clearQueue()
            return NSNull()
        case "compact":
            if let s = localActiveSessionForDispatch() {
                s.compact(effort: s.effort, provider: localActiveProvider)
            }
            return NSNull()
        case "interrupt":
            localActiveSessionForDispatch()?.interrupt()
            return NSNull()
        case "stopProcess":
            return localActiveSessionForDispatch()?.stopProcess(payload as? String ?? "") ?? false
        case "answer":
            if let s = localActiveSessionForDispatch(), let reqId = JSONHelp.str(p?["reqId"]),
               let req = pendingRequest(reqId, in: s) {
                s.answer(req, allow: JSONHelp.bool(p?["allow"]), always: JSONHelp.bool(p?["always"]))
            }
            return NSNull()
        case "answerQuestion":
            if let s = localActiveSessionForDispatch(), let reqId = JSONHelp.str(p?["reqId"]),
               let req = pendingRequest(reqId, in: s) {
                var answers: [String: String] = [:]
                if let ad = JSONHelp.dict(p?["answers"]) {
                    for (k, v) in ad { answers[k] = JSONHelp.str(v) ?? String(describing: v) }
                }
                s.answerQuestion(req, answers: answers)
            }
            return NSNull()
        case "skipQuestion":
            if let s = localActiveSessionForDispatch(), let reqId = JSONHelp.str(p?["reqId"]),
               let req = pendingRequest(reqId, in: s) {
                s.skipQuestion(req)
            }
            return NSNull()
        case "setMode":
            if let raw = payload as? String, let m = PermissionMode(rawValue: raw) {
                if m == .bypass && !UserDefaults.standard.bool(forKey: "allowBypass") { return NSNull() }
                modeRaw = m.rawValue
                localActiveSessionForDispatch()?.setMode(m)
                objectWillChange.send()
            }
            return NSNull()
        case "setEffort":
            // Toolbar picker: Effort belongs to the active conversation (saved per session).
            if let raw = payload as? String, let e = Effort(wire: raw) {
                if let s = localActiveSessionForDispatch() { s.setEffort(e) }
                objectWillChange.send()
            }
            return NSNull()
        case "setDefaultEffort":
            // Settings: the default for new conversations.
            if let raw = payload as? String, let e = Effort(wire: raw) {
                effortRaw = e.rawValue
                objectWillChange.send()
            }
            return NSNull()
        case "setProvider", "useProvider":
            if let s = payload as? String, let id = UUID(uuidString: s),
               localProviders.contains(where: { $0.id == id }) {
                activeProviderRaw = id.uuidString
                objectWillChange.send()
                Task { await refreshBalanceLocal() }
            }
            return NSNull()
        case "setPref":
            guard let key = JSONHelp.str(p?["key"]) else { return NSNull() }
            if key == "allowBypass" { throw BridgeError("Action not allowed: setPref") }
            if ["autoCompact", "textZoom", "showInspector"].contains(key) {
                UserDefaults.standard.set(JSONHelp.jsonSafe(p?["value"] ?? NSNull()), forKey: key)
                objectWillChange.send()
            }
            return NSNull()
        case "setDraft":
            if let key = JSONHelp.str(p?["key"]), let text = JSONHelp.str(p?["text"]),
               let sel = SelectionJSON.selection(fromKey: key),
               let s = sessions[sel] ?? (localSelection == sel ? localSessionFor(sel) : nil) {
                s.draft = text
            }
            return NSNull()
        case "refreshBalance":
            await refreshBalanceLocal()
            return NSNull()
        case "shareUsage":
            // A controlling client sends its own raw daily spend so this host's shared pace
            // includes it even when the client's host is off (keyed by the client's id).
            if let id = JSONHelp.str(p?["id"]), !id.isEmpty, let days = UsageLog.parseDays(p?["days"]),
               UsageLog.mergePeer(id, days: days) {
                usageRevision += 1
                objectWillChange.send()
            }
            return NSNull()
        case "saveProvider":
            if let updated = Provider.fromJSON(payload), let i = localProviders.firstIndex(where: { $0.id == updated.id }) {
                localProviders[i] = updated
                saveProvidersLocal()
                objectWillChange.send()
                if localActiveProvider.id == updated.id { Task { await refreshBalanceLocal() } }
            }
            return NSNull()
        case "addProvider":
            return addProviderLocal((payload as? String) ?? "custom").uuidString
        case "removeProvider":
            guard let id = (payload as? String).flatMap(UUID.init(uuidString:)), removeProviderLocal(id) else { return false }
            Task { await refreshBalanceLocal() }
            return true
        case "saveKey":
            guard let pid = JSONHelp.str(p?["providerId"]).flatMap(UUID.init(uuidString:)),
                  let prov = localProviders.first(where: { $0.id == pid }), !prov.keychainService.isEmpty else {
                return ["ok": false, "length": 0]
            }
            let key = (JSONHelp.str(p?["key"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty { return ["ok": false, "length": 0] }
            let ok = KeyStore.save(key, service: prov.keychainService)
            if ok { objectWillChange.send() }
            return ["ok": ok, "length": key.count]
        case "hasKey":
            guard let pid = JSONHelp.str(payload).flatMap(UUID.init(uuidString:)),
                  let prov = localProviders.first(where: { $0.id == pid }), !prov.keychainService.isEmpty else { return false }
            return KeyStore.hasKey(prov.keychainService)
        case "importClaudeConfig":
            return ClaudeImport.importConfig()
        case "openConfigFolder":
            NSWorkspace.shared.open(URL(fileURLWithPath: Paths.configDir))
            return NSNull()
        case "editBlocked":
            editBlockedLocal()
            return NSNull()
        case "openPath":
            let path = (payload as? String) ?? ""
            if !path.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            return NSNull()
        case "showInFolder":
            let path = (payload as? String) ?? ""
            if !path.isEmpty { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            return NSNull()
        default:
            throw BridgeError("Action not allowed: \(name)")
        }
    }

    /// Fetch the DeepSeek balance for the active local provider (host side, for remote clients).
    func refreshBalanceLocal() async {
        let provider = localActiveProvider
        balanceLoadingLocal = true
        objectWillChange.send()
        let info = await Balance.fetch(provider)
        balanceLoadingLocal = false
        if let info { localBalances[provider.id] = info } else { localBalances.removeValue(forKey: provider.id) }
        objectWillChange.send()
    }
}
