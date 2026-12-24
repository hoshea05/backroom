import SwiftUI
import AppKit

/// Markdown the way the Claude app shows it. Prose is one native text view and a code block is a
/// card, so a long conversation has few views to move. Remote images are never fetched.
struct MarkdownView: View {
    let text: String
    /// Folder that relative links and pictures refer to.
    var base: URL?
    @Environment(\.textZoom) private var zoom

    var body: some View {
        let parts = MarkdownText.parts(text, size: 14 * zoom, base: base)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                Group {
                    switch part.content {
                    case .text(let s): ProseView(text: s)
                    case .code(let language, let code): CodeBlockView(language: language, code: code)
                    case .image(let url): PictureView(url: url)
                    case .rule: Divider().padding(.vertical, 4)
                    }
                }
                .padding(.leading, part.indent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PictureView: View {
    let url: URL
    var body: some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFit()
                .frame(maxWidth: image.size.width)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
        }
    }
}

struct CodeBlockView: View {
    let language: String
    let code: NSAttributedString
    @Environment(\.textZoom) private var zoom

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                Text(language).ui(12).foregroundStyle(Color(nsColor: MDColor.quiet))
                    .padding(.leading, 14).padding(.top, 9)
            }
            CodeTextView(text: code)
                .padding(.top, language.isEmpty ? 12 : 7).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) { CopyCodeButton(code: code).padding(6) }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: MDColor.blockFill)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: MDColor.line)))
    }
}

private struct CopyCodeButton: View {
    let code: NSAttributedString
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code.string, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: MDColor.quiet))
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: MDColor.blockFill)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy code")
    }
}

// MARK: - Native text

/// Draws what attributed strings cannot: rounded inline code and quote bars.
private final class MDLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let chars = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            storage.enumerateAttribute(.mdQuote, in: chars) { value, range, _ in
                guard let bars = value as? [CGFloat] else { return }
                MDColor.line.setFill()
                let g = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                enumerateLineFragments(forGlyphRange: g) { rect, used, _, line, _ in
                    // The space below a line is filled only when the quote goes on.
                    let next = self.characterRange(forGlyphRange: line, actualGlyphRange: nil)
                    let goesOn = NSMaxRange(next) < storage.length
                        && storage.attribute(.mdQuote, at: NSMaxRange(next), effectiveRange: nil) != nil
                    for x in bars {
                        let bar = NSRect(x: origin.x + x, y: origin.y + rect.minY, width: 3,
                                         height: goesOn ? rect.height : used.maxY - rect.minY)
                        bar.fill()
                    }
                }
            }
            storage.enumerateAttribute(.mdCode, in: chars) { value, range, _ in
                guard value != nil, let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
                MDColor.codeFill.setFill()
                let g = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                enumerateLineFragments(forGlyphRange: g) { rect, _, _, line, _ in
                    let here = NSIntersectionRange(line, g)
                    guard here.length > 0 else { return }
                    let box = self.boundingRect(forGlyphRange: here, in: container)
                    let baseline = rect.minY + self.location(forGlyphAt: here.location).y
                    let top = baseline - font.ascender - 1.5
                    NSBezierPath(roundedRect: NSRect(x: origin.x + box.minX - 2.5, y: origin.y + top, width: box.width + 5,
                                                     height: font.ascender - font.descender + 3),
                                 xRadius: 4, yRadius: 4).fill()
                }
            }
        }
        super.drawBackground(forGlyphRange: glyphs, at: origin)
    }
}

/// A read-only text view that measures itself.
final class MDTextView: NSTextView {
    var open: ((URL) -> Void)?
    /// Code keeps its lines; prose wraps.
    private var wraps = true
    private var heights: [CGFloat: CGFloat] = [:]

    static func make(wraps: Bool) -> MDTextView {
        let storage = NSTextStorage()
        let manager = MDLayoutManager()
        manager.usesFontLeading = false
        storage.addLayoutManager(manager)
        let huge = CGFloat(1e7)
        let container = NSTextContainer(size: NSSize(width: wraps ? 100 : huge, height: huge))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        let v = MDTextView(frame: .zero, textContainer: container)
        v.wraps = wraps
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.usesFindBar = false
        v.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        v.setAccessibilityRole(.staticText)
        return v
    }

    /// Shows `text`. A reply that grows keeps the layout of what has not changed.
    func show(_ text: NSAttributedString) {
        guard let storage = textStorage, !storage.isEqual(to: text) else { return }
        heights = [:]
        let old = storage.string as NSString, new = text.string as NSString
        var same = 0
        let limit = min(old.length, new.length)
        while same < limit, old.character(at: same) == new.character(at: same) { same += 1 }
        // Whole paragraphs only, and not the last one: its look can still change.
        if same > 0 { same = new.paragraphRange(for: NSRange(location: same - 1, length: 0)).location }
        if same > 0 { same = new.paragraphRange(for: NSRange(location: same - 1, length: 0)).location }
        let head = NSRange(location: 0, length: same)
        if same > 0, storage.attributedSubstring(from: head).isEqual(to: text.attributedSubstring(from: head)) {
            storage.replaceCharacters(in: NSRange(location: same, length: old.length - same),
                                      with: text.attributedSubstring(from: NSRange(location: same, length: new.length - same)))
        } else {
            storage.setAttributedString(text)
        }
        needsDisplay = true
    }

    func height(for width: CGFloat) -> CGFloat {
        let width = max(width, 20)
        if let known = heights[width] { return known }
        guard let container = textContainer, let manager = layoutManager else { return 0 }
        if container.size.width != width { container.size.width = width }
        manager.ensureLayout(for: container)
        let h = ceil(manager.usedRect(for: container).height)
        heights[width] = h
        return h
    }

    /// Size of text that does not wrap.
    var natural: NSSize {
        guard let container = textContainer, let manager = layoutManager else { return .zero }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        return NSSize(width: ceil(used.width), height: ceil(used.height))
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if wraps, let container = textContainer, size.width > 20, container.size.width != size.width { container.size.width = size.width }
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) { open?(url) }
    }

    /// Only one message shows a selection at a time.
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { setSelectedRange(NSRange(location: 0, length: 0)) }
        return ok
    }
}

private struct ProseView: NSViewRepresentable {
    let text: NSAttributedString
    @Environment(\.openURL) private var openURL

    func makeNSView(context: Context) -> MDTextView {
        let v = MDTextView.make(wraps: true)
        update(v)
        return v
    }

    func updateNSView(_ v: MDTextView, context: Context) { update(v) }

    private func update(_ v: MDTextView) {
        let openURL = openURL
        v.open = { openURL($0) }
        v.show(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MDTextView, context: Context) -> CGSize? {
        var width = proposal.width ?? ChatLayout.width
        if !width.isFinite { width = ChatLayout.width }
        return CGSize(width: width, height: nsView.height(for: width))
    }
}

/// Code scrolls sideways when it is wide; everything else goes to the chat around it.
private struct CodeTextView: NSViewRepresentable {
    let text: NSAttributedString
    private static let margin: CGFloat = 14

    final class Scroll: NSScrollView {
        let code = MDTextView.make(wraps: false)
        var size = NSSize.zero
        private var sideways = false

        func show(_ text: NSAttributedString) {
            code.show(text)
            size = code.natural
            fit()
        }

        override func setFrameSize(_ s: NSSize) {
            super.setFrameSize(s)
            fit()
        }

        private func fit() {
            let want = NSSize(width: max(size.width + 2 * CodeTextView.margin, contentSize.width), height: size.height)
            if code.frame.size != want { code.setFrameSize(want) }
        }

        override func scrollWheel(with event: NSEvent) {
            let fits = code.frame.width <= contentSize.width + 0.5
            // One gesture goes one way until it ends, also while it rolls out.
            if event.phase == .began || event.phase == .mayBegin || (event.phase == [] && event.momentumPhase == []) {
                sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            } else if event.phase == .changed, !sideways, event.scrollingDeltaY == 0, event.scrollingDeltaX != 0 {
                sideways = true
            }
            if fits || !sideways { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
        }
    }

    func makeNSView(context: Context) -> Scroll {
        let v = Scroll()
        v.drawsBackground = false
        v.borderType = .noBorder
        v.scrollerStyle = .overlay
        v.autohidesScrollers = true
        v.hasVerticalScroller = false
        v.hasHorizontalScroller = true
        v.verticalScrollElasticity = .none
        v.horizontalScrollElasticity = .none
        v.code.textContainerInset = NSSize(width: Self.margin, height: 0)
        v.documentView = v.code
        v.show(text)
        return v
    }

    func updateNSView(_ v: Scroll, context: Context) { v.show(text) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Scroll, context: Context) -> CGSize? {
        var width = proposal.width ?? ChatLayout.width
        if !width.isFinite { width = ChatLayout.width }
        return CGSize(width: width, height: nsView.size.height)
    }
}
