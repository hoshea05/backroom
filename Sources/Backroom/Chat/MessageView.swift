import UniformTypeIdentifiers
import SwiftUI

struct ItemView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.incognito) private var incognito
    let item: ChatItem
    nonisolated static func == (a: ItemView, b: ItemView) -> Bool { a.item == b.item }
    @State private var expanded = false
    @State private var expandedInput = false

    private var theme: AppTheme { .of(colorScheme) }

    /// A pasted log or long prompt takes over the chat if shown in full; fold it to 8 lines.
    static func isLongInput(_ text: String) -> Bool {
        if text.count > 1000 { return true }
        return text.split(separator: "\n", omittingEmptySubsequences: false).count > 12
    }

    var body: some View {
        switch item {
        case .user(let id, let text, let images, let files):
            VStack(alignment: .leading, spacing: 8) {
                if !images.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                            if let img = ImageCache.image(d, key: "\(id)-\(i)") {
                                Image(nsImage: img).resizable().scaledToFit()
                                    .frame(maxWidth: 240, maxHeight: 180)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .onTapGesture(count: 2) { QuickLook.open(d, incognito: incognito) }
                                    .help("Double-click to open")
                            }
                        }
                    }
                }
                if !files.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(files, id: \.self) { f in
                            Label(URL(fileURLWithPath: f).lastPathComponent, systemImage: "doc")
                                .ui(12)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(Capsule().fill(.quaternary.opacity(0.6)))
                                .help(f)
                        }
                    }
                }
                if !text.isEmpty {
                    let long = Self.isLongInput(text)
                    let folded = long && !expandedInput
                    ZStack(alignment: .bottomLeading) {
                        // Laying out all of a pasted log only to show eight lines takes long.
                        Text(folded ? String(text.prefix(1500)) : text).ui(14).textSelection(.enabled)
                            .lineSpacing(4)   // as in the replies
                            .lineLimit(folded ? 8 : nil)
                        if folded {
                            LinearGradient(colors: [theme.userBubble.opacity(0), theme.userBubble],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 34)
                                .allowsHitTesting(false)
                        }
                    }
                    if long {
                        Button { withAnimation(Motion.quick) { expandedInput.toggle() } } label: {
                            HStack(spacing: 3) {
                                Image(systemName: expandedInput ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(expandedInput ? "Show less" : "Show more")
                            }
                            .ui(12)
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(expandedInput ? "Fold this message" : "Show the whole message")
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(theme.userBubble))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.userBubbleBorder))
        case .assistant(_, let text):
            // A plan is shown as a card, not as the data it came in.
            let text = Dispatch.visible(TaskPlan.visible(text))
            if !text.isEmpty { VStack(alignment: .leading, spacing: 8) {
                MarkdownView(text: text)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: { Image(systemName: "doc.on.doc").ui(11).foregroundStyle(Color(nsColor: MDColor.quiet)).padding(6).contentShape(Rectangle()).padding(-6) }
                .buttonStyle(.plain)
                .help("Copy this reply")
                .accessibilityLabel("Copy")
            } }
        case .tool(_, let name, let summary, let result, let isError):
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(Motion.quick) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: result == nil ? "circle.dotted" : (isError ? "xmark.circle" : "checkmark.circle"))
                            .foregroundStyle(result == nil ? Color.secondary : (isError ? Color.red : Color.green))
                        Text(name).bold()
                        Text(summary).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    .ui(13, mono: true)
                }
                .buttonStyle(.plain)
                if expanded, let result {
                    Text(result)
                        .ui(12, mono: true)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                }
            }
        case .thinking(_, let text, let seconds):
            ThinkingView(text: text, seconds: seconds)
        case .note(_, let text):
            Text(text)
                .ui(12)
                .foregroundStyle(theme.accent)
                .textSelection(.enabled)
        }
    }
}

/// Collapsed model reasoning, like Claude's "Thought for 8s".
struct ThinkingView: View {
    let text: String
    let seconds: Double
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.quick) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Chevron(open: open, size: 10).frame(width: 10)
                    Text(seconds >= 1 ? "Thought for \(Int(seconds.rounded()))s" : "Thought")
                }
                .ui(13).foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(text)
                    .ui(13).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Decoded pictures, so a redraw does not decode them again.
@MainActor
enum ImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        return c
    }()

    static func image(_ data: Data, key: String) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let k = "\(key)-\(data.count)" as NSString
        if let hit = cache.object(forKey: k) { return hit }
        guard let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: k)
        return img
    }
}

/// Opens image data in the default viewer.
enum QuickLook {
    static func open(_ data: Data, incognito: IncognitoFiles? = nil) {
        let dir = incognito?.pictureFolder() ?? FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("backroom-\(UUID().uuidString).png")
        try? data.write(to: url)
        NSWorkspace.shared.open(url)
    }
}

extension ChatItem {
    /// Space it takes in the chat, see ChatWindow. Long input, reasoning and results are folded.
    var weight: Int {
        switch self {
        case .assistant(_, let text): return ChatWindow.weight(text)
        case .user(_, let text, let images, _): return min(8, ChatWindow.weight(text)) + (images.isEmpty ? 0 : 5)
        default: return 1
        }
    }
}

/// Consecutive tool calls (and their allow/deny notes) fold into one line, like Claude.
enum DisplayBlock: Identifiable {
    case single(ChatItem)
    case tools(id: String, items: [ChatItem])

    var id: String {
        switch self {
        case .single(let i): return i.id
        case .tools(let id, _): return id
        }
    }

    /// Space it takes in the chat, see ChatWindow. Folded steps are one line.
    var weight: Int {
        if case .single(let item) = self { return item.weight }
        return 1
    }

    /// Its line has a spinner of its own while Claude is at it ("Thinking…"), so no second one is needed.
    @MainActor var showsProgress: Bool {
        if case .tools(_, let items) = self { return StepBuilder.liveLine(items) != nil }
        return false
    }

    static func isFoldable(_ item: ChatItem) -> Bool {
        switch item {
        case .tool, .thinking: return true
        case .note(_, let t): return t.hasPrefix("Allowed:") || t.hasPrefix("Auto-allowed") || t.hasPrefix("Denied:")
        default: return false
        }
    }

    static func group(_ items: [ChatItem]) -> [DisplayBlock] {
        var out: [DisplayBlock] = []
        var run: [ChatItem] = []
        func flush() {
            if !run.isEmpty { out.append(.tools(id: "g-" + run[0].id, items: run)); run = [] }
        }
        for item in items {
            if isFoldable(item) { run.append(item) } else { flush(); out.append(.single(item)) }
        }
        flush()
        return out
    }
}
