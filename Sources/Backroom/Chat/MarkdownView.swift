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
                    case .table(let s, let table): ProseView(text: s, table: table)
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
            if language.isEmpty {
                // Often a text to copy, such as a prompt: wrapped, so that all of it can be read.
                ProseView(text: code)
                    .padding(.top, 11).padding(.bottom, 13).padding(.leading, 14)
                    .padding(.trailing, 40)   // room for the copy button
            } else {
                CodeTextView(text: code).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) { CopyCodeButton(code: code).padding(.top, language.isEmpty ? 9 : 5).padding(.trailing, 7) }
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
                    let first = next.location == 0 || storage.attribute(.mdQuote, at: next.location - 1, effectiveRange: nil) == nil
                    // Whole points, so that no seam shows between two lines.
                    let top = (rect.minY + (first ? 4 : 0)).rounded(), bottom = (goesOn ? rect.maxY : used.maxY + 2).rounded()
                    for x in bars { NSRect(x: origin.x + x, y: origin.y + top, width: 3, height: bottom - top).fill() }
                }
            }
            storage.enumerateAttribute(.mdMarker, in: chars) { value, range, _ in
                guard let marker = (value as? Int).flatMap(MDMarker.init(rawValue:)), range.length > 0,
                      let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
                let glyph = glyphIndexForCharacter(at: range.location)
                let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), at = location(forGlyphAt: glyph)
                let baseline = NSPoint(x: origin.x + line.minX + at.x, y: origin.y + line.minY + at.y)
                draw(marker, baseline, font, storage.attribute(.mdQuote, at: range.location, effectiveRange: nil) == nil ? MDColor.text : MDColor.quiet)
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

    private func draw(_ marker: MDMarker, _ at: NSPoint, _ font: NSFont, _ color: NSColor) {
        let size = font.pointSize
        /// A square area around the middle of the small letters or of the capitals.
        func area(_ side: CGFloat, _ height: CGFloat, x: CGFloat) -> NSRect {
            NSRect(x: at.x + x, y: at.y - height / 2 - side / 2, width: side, height: side)
        }
        switch marker {
        case .disc:
            color.setFill()
            NSBezierPath(ovalIn: area(size * 0.36, font.xHeight, x: size * 0.2)).fill()
        case .ring:
            color.setStroke()
            let ring = NSBezierPath(ovalIn: area(size * 0.33, font.xHeight, x: size * 0.215))
            ring.lineWidth = 1.1
            ring.stroke()
        case .square:
            color.setFill()
            area(size * 0.3, font.xHeight, x: size * 0.23).fill()
        case .open, .done:
            let side = (size * 0.93).rounded()
            var box = area(side, font.capHeight, x: 0)
            box.origin = NSPoint(x: box.minX.rounded(), y: box.minY.rounded(.down))
            guard marker == .done else {
                MDColor.quiet.setStroke()
                NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3).stroke()
                return
            }
            MDColor.link.setFill()
            NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: box.minX + side * 0.24, y: box.minY + side * 0.52))
            tick.line(to: NSPoint(x: box.minX + side * 0.43, y: box.minY + side * 0.71))
            tick.line(to: NSPoint(x: box.minX + side * 0.77, y: box.minY + side * 0.31))
            tick.lineWidth = 1.6
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            MDColor.tick.setStroke()
            tick.stroke()
        }
    }
}

/// A read-only text view that measures itself.
final class MDTextView: NSTextView {
    var open: ((URL) -> Void)?
    /// Code keeps its lines; prose wraps.
    private var wraps = true
    private var heights: [CGFloat: CGFloat] = [:]
    private var measuring = false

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

    var table: MDTable?

    private func fit(_ width: CGFloat) {
        guard let container = textContainer, let storage = textStorage else { return }
        if let table, table.fit(width) {
            layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        }
        if container.size.width != width { container.size.width = width }
    }

    /// Fixed line heights leave their room above the letters; this puts half of it below.
    override var textContainerOrigin: NSPoint {
        let o = super.textContainerOrigin
        return wraps && table == nil ? NSPoint(x: o.x, y: o.y - 2) : o
    }

    func height(for width: CGFloat) -> CGFloat {
        let width = max(width, 20)
        if let known = heights[width] { return known }
        // SwiftUI also tries widths it does not use, and then leaves the view as it is.
        if wraps, width != frame.width { needsDisplay = true }
        // Changing the container calls `setFrameSize` with the size the view still has.
        measuring = true
        defer { measuring = false }
        guard let container = textContainer, let manager = layoutManager else { return 0 }
        fit(width)
        manager.ensureLayout(for: container)
        // A table ends with a line break, whose empty line does not count.
        let extra = manager.extraLineFragmentRect
        let h = ceil(extra.height > 0 ? extra.minY : manager.usedRect(for: container).height)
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
        if wraps, !measuring, size.width > 20 { fit(size.width) }
    }

    /// The lines are broken for the width the view has, and not for one that was only measured: they
    /// would run over what comes below.
    override func viewWillDraw() {
        if wraps, frame.width > 20 { fit(frame.width) }
        super.viewWillDraw()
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
    var table: MDTable?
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
        v.table = table
        v.show(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MDTextView, context: Context) -> CGSize? {
        var width = proposal.width ?? ChatLayout.width
        if !width.isFinite { width = ChatLayout.width }
        return CGSize(width: width, height: nsView.height(for: width))
    }
}

/// Code that fits is a plain text view. Only wide code gets a scroll view around it, because each
/// one costs time whenever the chat scrolls.
private struct CodeTextView: NSViewRepresentable {
    let text: NSAttributedString
    private static let margin: CGFloat = 14

    /// Scrolls sideways; everything else goes to the chat around it.
    final class Sideways: NSScrollView {
        private var sideways = false

        override func scrollWheel(with event: NSEvent) {
            // One gesture goes one way until it ends, also while it rolls out.
            if event.phase == .began || event.phase == .mayBegin || (event.phase == [] && event.momentumPhase == []) {
                sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            } else if event.phase == .changed, !sideways, event.scrollingDeltaY == 0, event.scrollingDeltaX != 0 {
                sideways = true
            }
            if sideways { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
        }
    }

    final class Host: NSView {
        private let code = MDTextView.make(wraps: false)
        private var scroll: Sideways?
        private(set) var size = NSSize.zero

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true
            code.textContainerInset = NSSize(width: CodeTextView.margin, height: 0)
            addSubview(code)
        }
        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }

        func show(_ text: NSAttributedString) {
            code.show(text)
            size = code.natural
            fit()
        }

        override func setFrameSize(_ s: NSSize) {
            super.setFrameSize(s)
            fit()
        }

        private func isWide(_ width: CGFloat) -> Bool { size.width + 2 * CodeTextView.margin > width }

        /// With the space below the last line, where the scroller of wide code goes.
        func height(for width: CGFloat) -> CGFloat { size.height + (isWide(width) ? 18 : 13) }

        private func fit() {
            guard bounds.width > 0 else { return }
            let wide = isWide(bounds.width)
            if wide, scroll == nil {
                let s = Sideways(frame: bounds)
                s.drawsBackground = false
                s.borderType = .noBorder
                s.hasHorizontalScroller = true
                s.scrollerStyle = .overlay
                s.autohidesScrollers = true
                s.verticalScrollElasticity = .none
                s.horizontalScrollElasticity = .none
                addSubview(s)
                s.documentView = code
                scroll = s
            } else if !wide, let s = scroll {
                s.documentView = nil
                s.removeFromSuperview()
                scroll = nil
                addSubview(code)
                code.setFrameOrigin(.zero)
            }
            scroll?.frame = bounds
            let want = NSSize(width: max(size.width + 2 * CodeTextView.margin, bounds.width), height: size.height)
            if code.frame.size != want { code.setFrameSize(want) }
        }
    }

    func makeNSView(context: Context) -> Host {
        let v = Host()
        v.show(text)
        return v
    }

    func updateNSView(_ v: Host, context: Context) { v.show(text) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        var width = proposal.width ?? ChatLayout.width
        if !width.isFinite { width = ChatLayout.width }
        return CGSize(width: width, height: nsView.height(for: width))
    }
}
