import Foundation

/// One running `claude` in stream-json mode. Messages are written and answers are read and parsed
/// off the main thread, so neither a big picture nor a long output holds up the window.
final class ClaudeProcess: @unchecked Sendable {
    /// Lines of one piece of output, parsed.
    struct Events: @unchecked Sendable { let list: [[String: Any]] }
    private struct Message: @unchecked Sendable { let object: [String: Any] }

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let writer = DispatchQueue(label: "backroom.claude.input", qos: .userInitiated)
    private let ended = DispatchSemaphore(value: 0)
    // Only used by the reader of the pipe they belong to.
    private var lines = LineBuffer(), errorLines = LineBuffer()

    init(_ claude: String, _ arguments: [String], folder: String, environment: [String: String]) {
        process.executableURL = URL(fileURLWithPath: claude)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    var isRunning: Bool { process.isRunning }

    /// All three are called on the main thread, and in order: everything it said comes before its end.
    func run(onEvents: @escaping @MainActor (Events) -> Void, onError: @escaping @MainActor (String) -> Void,
             onEnd: @escaping @MainActor (_ status: Int32, _ signal: Bool) -> Void) throws {
        // Writing to a Claude Code that just exited must fail, not kill the app with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        // An empty read is the end of the output; the handler has to go then, or it keeps firing.
        output.fileHandleForReading.readabilityHandler = { [self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; ended.signal(); return }
            let events = Events(list: lines.add(data).compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
            if !events.list.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { onEvents(events) } } }
        }
        errors.fileHandleForReading.readabilityHandler = { [self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }
            defer { if data.isEmpty { ended.signal() } }
            let text = errorLines.add(data.isEmpty ? Data([0x0A]) : data).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespaces) }
                // Known harmless warning for non-Claude model names.
                .filter { !$0.isEmpty && !$0.contains("unrecognized_model") }.joined(separator: "\n")
            if !text.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { onError(text) } } }
        }
        process.terminationHandler = { [self] p in
            // Both outputs first. A command it left in the background can hold them open for good.
            let latest = DispatchTime.now() + 1
            for _ in 0..<2 { _ = ended.wait(timeout: latest) }
            let status = p.terminationStatus, signal = p.terminationReason == .uncaughtSignal
            DispatchQueue.main.async { MainActor.assumeIsolated { onEnd(status, signal) } }
        }
        try process.run()
    }

    /// Queues a message; they go out in this order. One that cannot be delivered is followed by `onEnd`.
    func write(_ object: [String: Any]) {
        let message = Message(object: object)
        writer.async { [self] in
            guard var data = try? JSONSerialization.data(withJSONObject: message.object) else { return }
            data.append(0x0A)
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
    }

    func terminate() { if process.isRunning { process.terminate() } }

    /// Waits until it is really gone, so nothing writes to its folder any more.
    func waitForEnd(seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < end { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
    }
}

/// Puts the pieces of an output together to lines.
struct LineBuffer {
    private var rest = Data()

    /// The lines that `data` completes.
    mutating func add(_ data: Data) -> [Data] {
        // A line with a picture in it comes in hundreds of pieces: look only at the new piece.
        guard let end = data.lastIndex(of: 0x0A) else { rest.append(data); return [] }
        rest.append(data[data.startIndex..<end])
        let lines = rest.split(separator: 0x0A).map { Data($0) }
        rest = Data(data[(end + 1)...])
        return lines
    }
}
