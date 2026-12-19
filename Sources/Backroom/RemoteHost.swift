import Foundation
import Darwin
import zlib

/// Embedded Backroom host: lets another Backroom on the same Tailscale network view and
/// control this machine. Plain HTTP + Server-Sent Events, bound to the Tailscale address only
/// (no other interface can reach it). Wire-compatible with windows/src/host.js:
///
///   GET  /ping    -> { app, version, name, os, running, usage }
///   GET  /events  -> SSE: first `state` and `session`, then live updates
///   POST /rpc     -> { name, payload } -> { ok, result } | { ok: false, error }
final class RemoteHost {
    struct Info {
        var name: String
        var os: String
        var version: String
        var running: () -> Int
        /// This machine's own daily spend history (raw, `{ "yyyy-MM-dd": CNY }`).
        var usage: () -> [String: Double] = { [:] }
    }

    enum HostError: LocalizedError {
        case bindFailed(String)
        case notStarted

        var errorDescription: String? {
            switch self {
            case .bindFailed(let msg): return msg
            case .notStarted: return "Host is not running"
            }
        }
    }

    typealias StateFn = () async -> Any
    typealias DispatchFn = (String, Any?) async throws -> Any?
    /// Raw image bytes + media type for `GET /image?key=&item=&index=`.
    typealias ImageFn = (_ key: String, _ itemID: String, _ index: Int) async -> (Data, String)?

    /// One SSE subscriber. Writes go through its own serial queue (never the caller's thread),
    /// so a stalled peer cannot block the app and chunk frames never interleave. The socket
    /// also has a 5 s send timeout, so a stuck write fails and the client is dropped.
    /// Streaming gzip encoder (RFC 1952) flushed after every SSE frame. Used only on the
    /// client's serial write queue.
    private final class GzipEncoder {
        private var stream = z_stream()
        private var ready = false

        init?() {
            let rc = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8,
                                   Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard rc == Z_OK else { return nil }
            ready = true
        }

        deinit { if ready { deflateEnd(&stream) } }

        func encode(_ input: Data) -> Data {
            guard ready, !input.isEmpty else { return Data() }
            var out = Data()
            let chunkSize = 64 * 1024
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            input.withUnsafeBytes { raw in
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                repeat {
                    let produced: Int = buffer.withUnsafeMutableBytes { ob in
                        stream.next_out = ob.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(chunkSize)
                        _ = deflate(&stream, Z_SYNC_FLUSH)
                        return chunkSize - Int(stream.avail_out)
                    }
                    if produced > 0 { out.append(buffer, count: produced) }
                } while stream.avail_in > 0 || stream.avail_out == 0
            }
            return out
        }
    }

    private final class Client {
        let fd: Int32
        let patchCapable: Bool
        // Last full/patch session baseline sent to this client (MainActor access only).
        var patchKey: String?
        var patchItems: [String]?
        var patchMeta: String?
        private let queue = DispatchQueue(label: "io.github.backroom.host.client")
        private var closed = false
        private let gzip: GzipEncoder?
        private let onClose: (() -> Void)?

        init(fd: Int32, patchCapable: Bool = false, gzip: Bool = false, onClose: (() -> Void)? = nil) {
            self.fd = fd
            self.patchCapable = patchCapable
            self.gzip = gzip ? GzipEncoder() : nil
            self.onClose = onClose
        }

        /// Send one raw SSE payload, chunk-framed and gzip-compressed when requested.
        func write(_ payload: Data) {
            queue.async { [fd] in
                guard !self.closed else { return }
                let framed: Data
                if let gz = self.gzip {
                    let compressed = gz.encode(payload)
                    if compressed.isEmpty { return }
                    var out = Data("\(String(compressed.count, radix: 16))\r\n".utf8)
                    out.append(compressed)
                    out.append(contentsOf: [0x0D, 0x0A])
                    framed = out
                } else {
                    framed = RemoteHost.chunkFrame(payload)
                }
                if !RemoteHost.writeAllRaw(fd, framed) { self.closeOnQueue() }
            }
        }

        func close() {
            queue.async { self.closeOnQueue() }
        }

        private func closeOnQueue() {
            guard !closed else { return }
            closed = true
            // Unregister first: once closed, the number can belong to a new connection.
            onClose?()
            Darwin.close(fd)
        }
    }

    private let bindAddress: String
    private let requestedPort: Int
    private let info: Info
    private let stateFn: StateFn
    private let sessionFn: StateFn
    private let dispatch: DispatchFn
    private let imageFn: ImageFn?
    private let heartbeatMs: Int
    private let lock = NSLock()
    private let connQueue = DispatchQueue(label: "io.github.backroom.host.conn", attributes: .concurrent)
    private let acceptQueue = DispatchQueue(label: "io.github.backroom.host.accept")
    private var clients: [Int32: Client] = [:]
    /// Subscribers whose first snapshot is still being prepared.
    private var connecting = 0
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var started = false
    private var stopped = false
    private var activePort = 0

    init(bindAddress: String, port: Int, info: Info, heartbeatMs: Int = 15_000,
         state: @escaping StateFn, session: @escaping StateFn, dispatch: @escaping DispatchFn,
         image: ImageFn? = nil) {
        self.bindAddress = bindAddress
        self.requestedPort = port
        self.info = info
        self.heartbeatMs = heartbeatMs
        self.stateFn = state
        self.sessionFn = session
        self.dispatch = dispatch
        self.imageFn = image
    }

    // MARK: Start / stop

    func start() throws -> (address: String, port: Int) {
        if started { return (bindAddress, activePort) }
        signal(SIGPIPE, SIG_IGN)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(requestedPort).bigEndian)
        guard inet_pton(AF_INET, bindAddress, &addr.sin_addr) == 1 else {
            throw HostError.bindFailed("Bad address \(bindAddress)")
        }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HostError.bindFailed("Could not open a socket") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            let msg = String(cString: strerror(errno))
            Darwin.close(fd)
            throw HostError.bindFailed("Could not listen on \(bindAddress):\(requestedPort): \(msg)")
        }
        guard listen(fd, 16) == 0 else {
            let msg = String(cString: strerror(errno))
            Darwin.close(fd)
            throw HostError.bindFailed("Could not listen on \(bindAddress):\(requestedPort): \(msg)")
        }
        // Learn the bound port (useful when port 0 is requested in tests).
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gs = withUnsafeMutablePointer(to: &bound) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &len)
            }
        }
        activePort = gs == 0 ? Int(UInt16(bigEndian: bound.sin_port)) : requestedPort
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        lock.lock()
        listenFD = fd
        started = true
        stopped = false
        lock.unlock()
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        src.setEventHandler { [weak self] in self?.acceptPending() }
        src.setCancelHandler { Darwin.close(fd) }
        lock.lock()
        source = src
        lock.unlock()
        src.resume()
        startHeartbeat()
        return (bindAddress, activePort)
    }

    func close() {
        lock.lock()
        if stopped || !started {
            stopped = true
            lock.unlock()
            return
        }
        stopped = true
        started = false
        let conns = Array(clients.values)
        clients.removeAll()
        let src = source
        source = nil
        let beat = timer
        timer = nil
        listenFD = -1
        lock.unlock()
        for c in conns { c.close() }
        beat?.cancel()
        src?.cancel()
    }

    private func startHeartbeat() {
        let t = DispatchSource.makeTimerSource(queue: acceptQueue)
        t.schedule(deadline: .now() + .milliseconds(heartbeatMs), repeating: .milliseconds(heartbeatMs))
        t.setEventHandler { [weak self] in self?.heartbeat() }
        lock.lock()
        timer = t
        lock.unlock()
        t.resume()
    }

    private func heartbeat() {
        let frame = Data(": ping\n\n".utf8)
        lock.lock()
        let conns = Array(clients.values)
        lock.unlock()
        for c in conns { c.write(frame) }
    }

    // MARK: Broadcast

    /// Nobody connected (or connecting): the app need not prepare snapshots at all.
    var hasClients: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connecting > 0 || !clients.isEmpty
    }

    /// Older clients (no `?patch=1`) need image bytes inside the snapshot.
    var needsInlineImages: Bool {
        lock.lock()
        defer { lock.unlock() }
        return clients.values.contains { !$0.patchCapable }
    }

    func broadcast(event: String, json: Any) {
        lock.lock()
        let conns = Array(clients.values)
        lock.unlock()
        if event == "session" {
            // Clients that asked for `?patch=1` get a diff against their own last baseline
            // after the first full snapshot; older clients keep getting full snapshots.
            var fullFrame: Data?
            for c in conns {
                if c.patchCapable {
                    if let frame = sessionFrame(for: json, client: c) { c.write(frame) }
                } else {
                    if fullFrame == nil { fullFrame = Self.encodeEvent(event, json) }
                    if let f = fullFrame { c.write(f) }
                }
            }
            return
        }
        guard let payload = Self.encodeEvent(event, json) else { return }
        for c in conns { c.write(payload) }
    }

    private static func jsonText(_ value: Any) -> String? {
        var wrapped: Any = value
        let isString = value is String
        if isString { wrapped = [value] }
        guard JSONSerialization.isValidJSONObject(wrapped),
              let d = try? JSONSerialization.data(withJSONObject: wrapped, options: [.sortedKeys]),
              let text = String(data: d, encoding: .utf8) else { return nil }
        return isString ? String(text.dropFirst().dropLast()) : text
    }

    /// Forget every client's incremental baseline so the next session broadcast is a full
    /// snapshot for all of them (used when a client asks to resynchronise).
    func resetPatchBaselines() {
        lock.lock()
        let conns = Array(clients.values)
        lock.unlock()
        for c in conns {
            c.patchKey = nil
            c.patchItems = nil
            c.patchMeta = nil
        }
    }

    private func registerClient(_ client: Client, fd: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if stopped { return false }
        clients[fd] = client
        return true
    }

    private func doneConnecting() {
        lock.lock()
        connecting -= 1
        lock.unlock()
    }

    private func removeClient(_ fd: Int32) {
        lock.lock()
        clients.removeValue(forKey: fd)
        lock.unlock()
    }

    private func setPatchBaseline(_ client: Client, payload: Any) {
        guard let dict = payload as? [String: Any],
              let key = dict["key"] as? String,
              let state = dict["state"] as? [String: Any] else {
            client.patchKey = nil
            client.patchItems = nil
            client.patchMeta = nil
            return
        }
        let items = (state["items"] as? [Any]) ?? []
        var meta = state
        meta.removeValue(forKey: "items")
        client.patchKey = key
        client.patchItems = items.map { Self.jsonText($0) ?? "null" }
        client.patchMeta = Self.jsonText(meta) ?? "{}"
    }

    /// Patch-capable clients fetch user images separately via `/image`, so their session
    /// snapshots carry only the image count/metadata without the (large) base64 bytes.
    private static func stripImageData(_ payload: Any) -> Any {
        guard var dict = payload as? [String: Any],
              var state = dict["state"] as? [String: Any],
              let items = state["items"] as? [Any] else { return payload }
        state["items"] = items.map { item -> Any in
            guard var d = item as? [String: Any],
                  let imgs = d["images"] as? [Any], !imgs.isEmpty else { return item }
            d["images"] = imgs.map { img -> Any in
                guard var m = img as? [String: Any] else { return img }
                m["data"] = ""
                return m
            }
            return d
        }
        dict["state"] = state
        return dict
    }

    /// One SSE frame for a patch-capable client: full on first send or key change, otherwise
    /// only metadata plus the items from the first difference onward. Nil when nothing changed.
    private func sessionFrame(for payload: Any, client: Client) -> Data? {
        let payload = Self.stripImageData(payload)
        guard let dict = payload as? [String: Any],
              let key = dict["key"] as? String,
              let state = dict["state"] as? [String: Any],
              let keyText = Self.jsonText(key) else {
            setPatchBaseline(client, payload: payload)
            return Self.encodeEvent("session", payload)
        }
        let items = (state["items"] as? [Any]) ?? []
        let itemStrings = items.map { Self.jsonText($0) ?? "null" }
        var meta = state
        meta.removeValue(forKey: "items")
        let metaText = Self.jsonText(meta) ?? "{}"
        if client.patchKey == key, let oldItems = client.patchItems {
            var from = 0
            let n = min(oldItems.count, itemStrings.count)
            while from < n && oldItems[from] == itemStrings[from] { from += 1 }
            if from == oldItems.count && from == itemStrings.count && client.patchMeta == metaText {
                return nil
            }
            client.patchItems = itemStrings
            client.patchMeta = metaText
            let tail = itemStrings[from...].joined(separator: ",")
            let json = "{\"key\":\(keyText),\"state\":\(metaText),\"itemsFrom\":\(from),\"items\":[\(tail)]}"
            var out = Data("event: session\ndata: ".utf8)
            out.append(Data(json.utf8))
            out.append(contentsOf: [0x0A, 0x0A])
            return out
        }
        client.patchKey = key
        client.patchItems = itemStrings
        client.patchMeta = metaText
        return Self.encodeEvent("session", payload)
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return started && !stopped
    }

    private static func encodeEvent(_ event: String, _ json: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json, options: []) else { return nil }
        var out = Data("event: \(event)\ndata: ".utf8)
        out.append(data)
        out.append(contentsOf: [0x0A, 0x0A])
        return out
    }

    /// One HTTP/1.1 chunk for the SSE stream.
    private static func chunkFrame(_ data: Data) -> Data {
        var out = Data("\(String(data.count, radix: 16))\r\n".utf8)
        out.append(data)
        out.append(contentsOf: [0x0D, 0x0A])
        return out
    }

    // MARK: Accept / connection handling

    private func acceptPending() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { break }
            // BSD/macOS accepted sockets inherit O_NONBLOCK from the listener; connection
            // threads use blocking reads/writes, with a send timeout for SSE subscribers.
            _ = fcntl(fd, F_SETFL, 0)
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            // A connection that never sends its request must not hold a thread forever.
            var rtv = timeval(tv_sec: 30, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))
            connQueue.async { [weak self] in self?.handle(fd) }
        }
    }

    private func handle(_ fd: Int32) {
        guard let req = readRequest(fd) else {
            Darwin.close(fd)
            return
        }
        guard Self.hostAllowed(req.headers["host"]) else {
            respond(fd, status: 403, reason: "Forbidden", json: ["error": "Host not allowed"])
            Darwin.close(fd)
            return
        }
        let path = req.path
        if req.method == "GET" && path == "/ping" {
            let body: [String: Any] = [
                "app": "backroom",
                "version": info.version,
                "name": info.name,
                "os": info.os,
                "running": info.running(),
                "usage": info.usage(),
            ]
            respond(fd, status: 200, reason: "OK", json: body)
            Darwin.close(fd)
            return
        }
        if req.method == "GET" && path == "/events" {
            let wantsPatch = req.query.split(separator: "&").contains { $0 == "patch=1" }
            let wantsGzip = (req.headers["accept-encoding"] ?? "").lowercased().contains("gzip")
            serveEvents(fd, patchCapable: wantsPatch, gzip: wantsGzip)
            return
        }
        if req.method == "GET" && path == "/image" {
            serveImage(fd, req)
            return
        }
        if req.method == "POST" && path == "/rpc" {
            serveRPC(fd, req)
            return
        }
        respond(fd, status: 404, reason: "Not Found", json: ["error": "Not found"])
        Darwin.close(fd)
    }

    /// The host has no login: it trusts the tailnet. A web page must not get in by pointing its
    /// own domain name at this address (DNS rebinding), so only IPs and tailnet names are served.
    static func hostAllowed(_ header: String?) -> Bool {
        guard let header, var name = URLComponents(string: "http://" + header)?.host?.lowercased(), !name.isEmpty
        else { return false }
        if name.hasSuffix(".") { name.removeLast() }
        return !name.contains(".") || name.hasSuffix(".ts.net")
            || name.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
    }

    private func serveEvents(_ fd: Int32, patchCapable: Bool, gzip: Bool) {
        // Chunked encoding: URLSession (the Mac client) only streams a body as events
        // arrive when its length is framed; Node fetch (the Windows client) reads it too.
        // With gzip, every frame is flushed so the stream stays incremental.
        let head = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: text/event-stream; charset=utf-8\r\n"
            + (gzip ? "Content-Encoding: gzip\r\nVary: Accept-Encoding\r\n" : "")
            + "Cache-Control: no-cache, no-transform\r\n"
            + "Connection: keep-alive\r\n"
            + "Transfer-Encoding: chunked\r\n"
            + "X-Accel-Buffering: no\r\n\r\n"
        guard writeAll(fd, Data(head.utf8)) else {
            Darwin.close(fd)
            return
        }
        lock.lock()
        connecting += 1
        lock.unlock()
        let client = Client(fd: fd, patchCapable: patchCapable, gzip: gzip,
                            onClose: { [weak self] in self?.removeClient(fd) })
        client.write(Data(": connected\n\n".utf8))
        Task { @MainActor [weak self] in
            guard let self else { client.close(); return }
            let state = await self.stateFn()
            let session = await self.sessionFn()
            let registered = self.registerClient(client, fd: fd)
            self.doneConnecting()
            guard registered else {
                client.close()
                return
            }
            let wireSession = patchCapable ? Self.stripImageData(session) : session
            if patchCapable { self.setPatchBaseline(client, payload: wireSession) }
            if let d = Self.encodeEvent("state", state) { client.write(d) }
            if let d = Self.encodeEvent("session", wireSession) { client.write(d) }
        }
    }

    static func canonicalIDForImage(_ s: String) -> String {
        UUID(uuidString: s)?.uuidString.lowercased() ?? s.lowercased()
    }

    /// `GET /image?key=<session key>&item=<item id>&index=<n>` -> raw image bytes.
    private func serveImage(_ fd: Int32, _ req: HTTPRequest) {
        let items = URLComponents(string: "http://localhost/image?" + req.query)?.queryItems ?? []
        func param(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let key = param("key"), let itemID = param("item"),
              let index = param("index").flatMap(Int.init) else {
            respond(fd, status: 400, reason: "Bad Request", json: ["error": "Bad image request"])
            Darwin.close(fd)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { Darwin.close(fd); return }
            var resolved: (Data, String)?
            if let fn = self.imageFn {
                resolved = await fn(key, itemID, index)
            } else {
                // Fallback for hosts without a direct image lookup: read the active snapshot.
                let payload = await self.sessionFn()
                if let dict = payload as? [String: Any], (dict["key"] as? String) == key,
                   let state = dict["state"] as? [String: Any],
                   let list = state["items"] as? [Any] {
                    let want = Self.canonicalIDForImage(itemID)
                    for any in list {
                        guard let d = any as? [String: Any], let rawID = d["id"] as? String,
                              Self.canonicalIDForImage(rawID) == want,
                              let imgs = d["images"] as? [Any], index >= 0, index < imgs.count,
                              let img = imgs[index] as? [String: Any] else { continue }
                        let media = (img["mediaType"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "image/png"
                        if let b64 = img["data"] as? String, let data = Data(base64Encoded: b64), !data.isEmpty {
                            resolved = (data, media)
                        }
                        break
                    }
                }
            }
            guard let (body, mediaType) = resolved, !body.isEmpty else {
                self.respond(fd, status: 404, reason: "Not Found", json: ["error": "No image"])
                Darwin.close(fd)
                return
            }
            // Write large bodies off the main actor so a slow link cannot freeze the host UI.
            DispatchQueue.global(qos: .utility).async {
                var tv = timeval(tv_sec: 120, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                self.respondRaw(fd, status: 200, reason: "OK", contentType: mediaType, body: body)
                Darwin.close(fd)
            }
        }
    }

    private func serveRPC(_ fd: Int32, _ req: HTTPRequest) {
        // Only Backroom's own main process may call this: browsers always send Origin on a
        // cross-origin POST, and it sends JSON. Refuse anything else (blocks drive-by pages).
        if req.headers["origin"] != nil {
            respond(fd, status: 403, reason: "Forbidden", json: ["ok": false, "error": "Origin not allowed"])
            Darwin.close(fd)
            return
        }
        let ct = req.headers["content-type"] ?? ""
        if !ct.lowercased().hasPrefix("application/json") {
            respond(fd, status: 415, reason: "Unsupported Media Type", json: ["ok": false, "error": "Expected JSON"])
            Darwin.close(fd)
            return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
            respond(fd, status: 400, reason: "Bad Request", json: ["ok": false, "error": "Bad request"])
            Darwin.close(fd)
            return
        }
        let name = String(describing: obj["name"] as? String ?? "")
        let payload = obj["payload"]
        Task { [weak self] in
            guard let self else { Darwin.close(fd); return }
            do {
                let result = try await self.dispatch(name, payload)
                let body: [String: Any] = ["ok": true, "result": result ?? NSNull()]
                self.respond(fd, status: 200, reason: "OK", json: body)
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.respond(fd, status: 200, reason: "OK", json: ["ok": false, "error": msg])
            }
            Darwin.close(fd)
        }
    }

    // MARK: HTTP helpers

    private struct HTTPRequest {
        let method: String
        let path: String
        let query: String
        let headers: [String: String]
        let body: Data
    }

    private func readRequest(_ fd: Int32) -> HTTPRequest? {
        let maxHeader = 64 * 1024
        let maxBody = 64 * 1024 * 1024
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        var headerRange: Range<Data.Index>?
        var contentLength = 0
        while true {
            if let r = headerRange {
                let bodyBytes = buf.count - r.upperBound
                if bodyBytes >= contentLength {
                    let head = String(data: buf.subdata(in: buf.startIndex..<r.lowerBound), encoding: .utf8) ?? ""
                    let lines = head.components(separatedBy: "\r\n")
                    guard let first = lines.first else { return nil }
                    let parts = first.split(separator: " ")
                    guard parts.count >= 2 else { return nil }
                    let method = String(parts[0])
                    var path = String(parts[1])
                    var query = ""
                    if let q = path.firstIndex(of: "?") {
                        query = String(path[path.index(after: q)...])
                        path = String(path[..<q])
                    }
                    var headers: [String: String] = [:]
                    for line in lines.dropFirst() {
                        guard let i = line.firstIndex(of: ":") else { continue }
                        let k = line[..<i].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                    let body = buf.subdata(in: r.upperBound..<buf.endIndex)
                    return HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
                }
            }
            let n = chunk.withUnsafeMutableBytes { b in
                recv(fd, b.baseAddress, b.count, 0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { return nil }
            buf.append(contentsOf: chunk[0..<n])
            if headerRange == nil {
                if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                    headerRange = r
                    let head = String(data: buf.subdata(in: buf.startIndex..<r.lowerBound), encoding: .utf8) ?? ""
                    for line in head.components(separatedBy: "\r\n").dropFirst() {
                        guard let i = line.firstIndex(of: ":") else { continue }
                        if line[..<i].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                            contentLength = Int(line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)) ?? 0
                        }
                    }
                    if contentLength > maxBody { return nil }
                } else if buf.count > maxHeader {
                    return nil
                }
            }
        }
    }

    private func respond(_ fd: Int32, status: Int, reason: String, json: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: application/json\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        _ = writeAll(fd, out)
    }

    private func respondRaw(_ fd: Int32, status: Int, reason: String, contentType: String, body: Data) {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        _ = writeAll(fd, out)
    }

    @discardableResult
    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        Self.writeAllRaw(fd, data)
    }

    static func writeAllRaw(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
            var off = 0
            while off < data.count {
                let n = send(fd, base + off, data.count - off, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                off += n
            }
            return true
        }
    }
}
