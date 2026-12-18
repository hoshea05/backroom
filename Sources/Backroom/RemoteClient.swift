import Foundation

/// Parses text/event-stream blocks one complete line at a time.
final class SSEParser {
    private var event = "message"
    private var dataLines: [String] = []

    func feedLine(_ line: String) -> (event: String, data: String)? {
        if line.isEmpty {
            guard !dataLines.isEmpty else {
                event = "message"
                return nil
            }
            let msg = (event, dataLines.joined(separator: "\n"))
            event = "message"
            dataLines = []
            return msg
        }
        if line.hasPrefix(":") { return nil }
        let i = line.firstIndex(of: ":")
        let field = i.map { String(line[..<$0]) } ?? line
        var value = i.map { String(line[line.index(after: $0)...]) } ?? ""
        if value.hasPrefix(" ") { value.removeFirst() }
        if field == "event" { event = value } else if field == "data" { dataLines.append(value) }
        return nil
    }
}

/// One streaming /events connection, delivered chunk by chunk through URLSessionDataDelegate
/// (URLSession.AsyncBytes buffers on macOS and did not surface events while the stream stayed open).
final class SSEConnection: NSObject, URLSessionDataDelegate {
    private var session: URLSession!
    private var task: URLSessionDataTask?
    private let parser = SSEParser()
    private var byteBuffer = Data()
    private let onEvent: (String, String) -> Void
    private let onFinish: (Error?) -> Void
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var finished = false

    init(url: URL, onEvent: @escaping (String, String) -> Void, onFinish: @escaping (Error?) -> Void) {
        self.onEvent = onEvent
        self.onFinish = onFinish
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
        var req = URLRequest(url: url)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        task = session.dataTask(with: req)
    }

    func start() { task?.resume() }

    func stop() {
        task?.cancel()
        finish(nil)
    }

    private func finish(_ error: Error?) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        session.invalidateAndCancel()
        onFinish(error)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            completionHandler(.cancel)
            finish(BridgeError("Host refused the connection"))
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Split on newline bytes before decoding: a data callback can end in the middle of a
        // multi-byte UTF-8 character, but never inside a line once its "\n" has arrived.
        var pending: [(event: String, data: String)] = []
        lock.lock()
        if !finished {
            byteBuffer.append(data)
            var start = byteBuffer.startIndex
            while let nl = byteBuffer[start...].firstIndex(of: 0x0A) {
                var lineData = Data(byteBuffer[start..<nl])
                if lineData.last == 0x0D { lineData.removeLast() }
                let line = String(data: lineData, encoding: .utf8) ?? ""
                if let msg = parser.feedLine(line) { pending.append((msg.event, msg.data)) }
                start = byteBuffer.index(after: nl)
            }
            if start > byteBuffer.startIndex { byteBuffer = Data(byteBuffer[start...]) }
        }
        lock.unlock()
        for msg in pending { onEvent(msg.event, msg.data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(error)
    }
}

/// Client for another Backroom's embedded host (RemoteHost / windows/src/host.js):
/// one Server-Sent Events stream for state and session pushes, POST /rpc for actions.
@MainActor
final class RemoteClient {
    enum ConnStatus: String { case offline, connecting, online }

    enum ClientError: LocalizedError {
        case badReply(String)
        case host(String)

        var errorDescription: String? {
            switch self {
            case .badReply(let name): return "\(name) sent an invalid reply"
            case .host(let msg): return msg
            }
        }
    }

    let id: String
    let ip: String
    let port: Int
    let name: String
    private(set) var status: ConnStatus = .offline
    private(set) var lastState: [String: Any]?
    private(set) var lastSession: [String: Any]?

    var onState: (([String: Any]) -> Void)?
    var onSession: (([String: Any]) -> Void)?
    var onStatus: ((ConnStatus, String?) -> Void)?

    private var loopTask: Task<Void, Never>?
    private var sse: SSEConnection?
    private let retryMs: UInt64 = 1500
    private let urlSession: URLSession
    /// Session snapshots arrive many times per second while a reply streams; keep only the
    /// newest and apply it at most every 50 ms so rebuilding all items stays cheap.
    private let sessionCoalesceNs: UInt64 = 50_000_000
    private var pendingSession: [String: Any]?
    private var sessionApplyTask: Task<Void, Never>?
    // While a terminal switch is connecting, session events are also recorded here so the
    // new AppStore can replay the full snapshot plus every patch received before it took over.
    private var capturingSession = false
    private var replayFull: [String: Any]?
    private var replayPatches: [[String: Any]] = []

    init(id: String, ip: String, port: Int, name: String) {
        self.id = id
        self.ip = ip
        self.port = port
        self.name = name
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.urlSession = URLSession(configuration: cfg)
    }

    var baseURL: String { "http://\(ip):\(port)" }

    private func setStatus(_ next: ConnStatus, error: String? = nil) {
        guard status != next else { return }
        status = next
        onStatus?(next, error)
    }

    static func ping(ip: String, port: Int, timeout: TimeInterval = 1.0) async -> [String: Any]? {
        guard let url = URL(string: "http://\(ip):\(port)/ping") else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: cfg)
        defer { s.finishTasksAndInvalidate() }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        guard let (data, resp) = try? await s.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["app"] as? String) == "backroom" else { return nil }
        return json
    }

    func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.setStatus(.connecting)
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    guard let url = URL(string: self.baseURL + "/events?patch=1") else {
                        cont.resume()
                        return
                    }
                    let conn = SSEConnection(url: url, onEvent: { [weak self] event, data in
                        // Parse on the SSE delegate queue (off the main thread): session
                        // snapshots carry the whole conversation and can be large.
                        guard let d = data.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: d) else { return }
                        Task { @MainActor in self?.handle(event: event, obj: obj) }
                    }, onFinish: { _ in
                        cont.resume()
                    })
                    self.sse = conn
                    conn.start()
                }
                if Task.isCancelled { break }
                self.sse = nil
                self.setStatus(.offline)
                try? await Task.sleep(nanoseconds: self.retryMs * 1_000_000)
            }
        }
    }

    private func handle(event: String, obj: Any) {
        switch event {
        case "state":
            guard let dict = obj as? [String: Any] else { return }
            lastState = dict
            setStatus(.online)
            onState?(dict)
        case "session":
            guard let dict = obj as? [String: Any] else { return }
            lastSession = dict
            if capturingSession {
                if dict["itemsFrom"] != nil {
                    replayPatches.append(dict)
                } else {
                    replayFull = dict
                    replayPatches.removeAll()
                }
            }
            if dict["itemsFrom"] != nil {
                // Incremental patch: must be applied in order (it is relative to the previous
                // snapshot), but first deliver any full snapshot still waiting to apply.
                flushPendingSession()
                onSession?(dict)
            } else {
                // Full snapshot: keep only the newest and apply at most every 50 ms.
                pendingSession = dict
                guard sessionApplyTask == nil else { return }
                let delay = sessionCoalesceNs
                sessionApplyTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: delay)
                    guard let self else { return }
                    self.sessionApplyTask = nil
                    guard !Task.isCancelled else { return }
                    self.flushPendingSession()
                }
            }
        default:
            break
        }
    }

    /// Record session events from now on so `takeSessionReplay()` can hand the complete
    /// state (last full snapshot + patches after it) to a newly selected terminal.
    func startCapturingSession() {
        capturingSession = true
        replayFull = nil
        replayPatches = []
    }

    func takeSessionReplay() -> [[String: Any]] {
        capturingSession = false
        var out: [[String: Any]] = []
        if let full = replayFull { out.append(full) }
        out += replayPatches
        replayFull = nil
        replayPatches = []
        return out
    }

    private func flushPendingSession() {
        sessionApplyTask?.cancel()
        sessionApplyTask = nil
        guard let latest = pendingSession else { return }
        pendingSession = nil
        onSession?(latest)
    }

    func waitOnline(timeout: TimeInterval = 6) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if status == .online, lastState != nil { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        throw ClientError.host("Timed out connecting to \(name)")
    }

    func rpc(_ name: String, _ payload: Any? = nil, timeout: TimeInterval = 120) async throws -> Any? {
        guard let url = URL(string: baseURL + "/rpc") else { throw ClientError.badReply(self.name) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = timeout
        let body: [String: Any] = ["name": name, "payload": payload ?? NSNull()]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: req)
        } catch {
            throw ClientError.host("Cannot reach \(self.name)")
        }
        guard response is HTTPURLResponse else { throw ClientError.badReply(self.name) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.badReply(self.name)
        }
        if (json["ok"] as? Bool) == true { return json["result"] }
        throw ClientError.host((json["error"] as? String) ?? "\(self.name) rejected \(name)")
    }

    /// Fetch one user-image's bytes from the host (`/image`), used when a patch-capable host
    /// strips image data out of session snapshots.
    func fetchImage(key: String, itemID: String, index: Int) async -> Data? {
        var comps = URLComponents(string: baseURL + "/image")
        comps?.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "item", value: itemID),
            URLQueryItem(name: "index", value: String(index)),
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        return data
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        sessionApplyTask?.cancel()
        sessionApplyTask = nil
        pendingSession = nil
        capturingSession = false
        replayFull = nil
        replayPatches = []
        sse?.stop()
        sse = nil
        urlSession.invalidateAndCancel()
        if status != .offline {
            status = .offline
            onStatus?(.offline, nil)
        }
    }
}
