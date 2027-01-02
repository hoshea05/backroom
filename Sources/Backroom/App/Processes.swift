import SwiftUI
import AppKit

/// Commands and helpers that go on in the background of a conversation, in its input bar while there
/// are any. A click lists them, and each can be stopped there.
struct RunningButton: View {
    @ObservedObject var session: ClaudeSession
    @State private var open = false

    var body: some View {
        // What the current step runs comes and goes too fast, and the stop button ends it.
        let list = session.processes.filter { $0.kind == .background }
        if !list.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("\(list.count) running").ui(12).monospacedDigit()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6).frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("What goes on in the background")
            .popover(isPresented: $open, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(list) { ProcessRow(session: session, process: $0) }
                }
                .padding(14)
                .frame(width: 320, alignment: .leading)
            }
        }
    }
}

/// Something running now: what it is in full, what it is doing, and for how long. A click shows
/// the command or request with its output or steps.
private struct ProcessRow: View {
    @ObservedObject var session: ClaudeSession
    let process: RunningProcess
    @State private var open = false

    private static func duration(_ s: Double) -> String {
        let m = Int(s) / 60, sec = Int(s) % 60
        return m > 0 ? "\(m)m \(sec)s" : "\(sec)s"
    }
    private var agent: Bool { process.kind == .background && process.name != "Bash" }
    private var kind: String { process.kind == .background && !agent ? "Background" : process.name }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            ProgressView().controlSize(.mini).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(process.summary.isEmpty ? kind : process.summary)
                    .ui(13).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(kind + " · " + Self.duration(max(0, context.date.timeIntervalSince(process.startedAt)))
                         + (process.steps.isEmpty ? "" : " · \(process.steps.count) step\(process.steps.count == 1 ? "" : "s")"))
                        .ui(12).foregroundStyle(.secondary).monospacedDigit()
                }
                if !process.detail.isEmpty {
                    Text(process.detail).ui(12).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Button { _ = session.stopProcess(process.id) } label: {
                Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.quaternary.opacity(0.5)))
                    .overlay(Circle().stroke(.quaternary))
            }
            .buttonStyle(.plain)
            .help(process.kind == .background ? "Stop it; the rest goes on" : "Stop the running tool (stops this turn)")
        }
        .contentShape(Rectangle())
        .onTapGesture { open = true }
        .help("Click for details")
        .popover(isPresented: $open, arrowEdge: .leading) { ProcessDetail(process: process) }
    }
}

private struct ProcessDetail: View {
    let process: RunningProcess
    @State private var output = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(process.summary.isEmpty ? process.name : process.summary).ui(14, .semibold)
                .fixedSize(horizontal: false, vertical: true)
            if !process.request.isEmpty { block(process.request, limit: 140) }
            if !process.steps.isEmpty {
                Text("Steps").ui(12, .medium).foregroundStyle(.secondary)
                block(process.steps.joined(separator: "\n"), limit: 220)
            }
            if !output.isEmpty {
                Text("Output").ui(12, .medium).foregroundStyle(.secondary)
                block(output, limit: 260)
            }
        }
        .padding(14)
        .frame(width: 460, alignment: .leading)
        .task {
            // Agents write a transcript there, not text for people.
            guard process.name == "Bash", !process.outputPath.isEmpty else { return }
            while !Task.isCancelled {
                let path = process.outputPath
                let text = await Task.detached { Self.tail(path) }.value
                if text != output { output = text }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func block(_ text: String, limit: CGFloat) -> some View {
        let t = Text(text).ui(12, mono: true).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        return ViewThatFits(in: .vertical) {
            t
            ScrollView { t }.defaultScrollAnchor(.bottom)
        }
        .frame(maxHeight: limit)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
    }

    /// The end of a file that may be very large.
    nonisolated private static func tail(_ path: String) -> String {
        guard let h = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 8000 ? size - 8000 : 0)
        return String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    }
}
