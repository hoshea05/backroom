import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// An image or file the user attached. Images are sent inline; files are handed to the
/// model by path (it reads them with its Read tool, which handles text, code, PDFs and more).
struct Attachment: Identifiable {
    let id = UUID()
    let name: String
    var data: Data = Data()      // PNG or JPEG for images
    var mediaType: String = ""
    var fileURL: URL? = nil      // set for non-image files
    var isImage: Bool { fileURL == nil }
    @MainActor var thumbnail: NSImage? {
        if isImage { return ImageCache.image(data, key: id.uuidString) }
        return fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    static func from(url: URL) -> Attachment? {
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
           let img = NSImage(contentsOf: url) {
            return ComposerField.Coordinator.attachment(img, name: url.lastPathComponent)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        return Attachment(name: url.lastPathComponent + (isDir.boolValue ? "/" : ""), fileURL: url)
    }
}

/// Claude-style input: Return sends, Shift/Option+Return inserts a newline, Return while an
/// input method is composing (e.g. Pinyin) only confirms the text. Grows up to ~8 lines.
/// Pasting or dropping images attaches them instead of inserting text.
struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var focusToken: UUID
    var textColor: NSColor = .labelColor
    var fontSize: CGFloat = 14
    var onSend: () -> Void
    /// ⌘↩: send without waiting for the current step.
    var onSendNow: () -> Void = {}
    var onAttach: (Attachment) -> Void
    var onEscape: () -> Void
    var onComposing: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let old = scroll.documentView as! NSTextView
        let tv = ComposerTextView(frame: old.frame)
        tv.autoresizingMask = old.autoresizingMask
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.heightTracksTextView = false
        tv.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        tv.textColor = textColor
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.registerForDraggedTypes([.fileURL, .png, .tiff])
        tv.delegate = context.coordinator
        tv.owner = context.coordinator
        scroll.documentView = tv
        context.coordinator.textView = tv
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        tv.textColor = textColor
        // Only push text in when it changed from outside (sent, slash pick), never while the
        // user is typing or composing with an input method; that would drop keystrokes.
        let c = context.coordinator
        if tv.font?.pointSize != fontSize {
            tv.font = .systemFont(ofSize: fontSize)
            c.recalc()
        }
        if text != c.lastText, !tv.hasMarkedText() {
            c.lastText = text
            if tv.string != text {
                tv.string = text
                tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
                c.recalc()
            }
        }
        if context.coordinator.lastFocus != focusToken {
            context.coordinator.lastFocus = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        weak var textView: ComposerTextView?
        var lastFocus: UUID?
        var lastText = ""
        private var lastComposing = false

        func updateComposing(_ flag: Bool) {
            guard flag != lastComposing else { return }
            lastComposing = flag
            DispatchQueue.main.async { self.parent.onComposing(flag) }
        }

        init(_ parent: ComposerField) { self.parent = parent; self.lastFocus = parent.focusToken }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            lastText = tv.string
            parent.text = tv.string
            updateComposing(tv.hasMarkedText())
            recalc()
        }

        func recalc() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            // The empty line after a trailing newline is an "extra line fragment", not in usedRect.
            let content = max(used.maxY, lm.extraLineFragmentRect.maxY)
            let line = (tv.font?.boundingRectForFont.height ?? 18)
            let clamped = min(max(content + tv.textContainerInset.height * 2, line + 12), line * 8 + 12)
            if abs(clamped - parent.height) > 0.5 { DispatchQueue.main.async { self.parent.height = clamped } }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                if textView.hasMarkedText() { return false }              // IME confirm
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    if let cont = ListContinuation.nextLine(in: textView.string,
                                                            selection: textView.selectedRange()),
                       textView.shouldChangeText(in: cont.replace, replacementString: cont.insert) {
                        textView.textStorage?.replaceCharacters(in: cont.replace, with: cont.insert)
                        textView.setSelectedRange(NSRange(location: cont.replace.location
                                                          + (cont.insert as NSString).length, length: 0))
                        textView.didChangeText()
                    } else {
                        textView.insertNewlineIgnoringFieldEditor(nil)
                    }
                    return true
                }
                parent.onSend()
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }

        /// Returns true when the pasteboard held files or images and they were attached.
        func takeAttachments(from pb: NSPasteboard) -> Bool {
            var found = false
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
                for url in urls {
                    if let att = Attachment.from(url: url) { parent.onAttach(att); found = true }
                }
            }
            // Excel, Word and Numbers put a picture of the copied text next to it.
            if !found, let text = pb.string(forType: .string), !text.isEmpty { return false }
            let imageTypes: Set<String> = ["public.png", "public.tiff", "public.jpeg", "public.heic"]
            if !found, pb.types?.contains(where: { imageTypes.contains($0.rawValue) }) == true,
               let img = NSImage(pasteboard: pb), let att = Self.attachment(img, name: "Pasted image") {
                parent.onAttach(att)
                found = true
            }
            return found
        }

        /// Downscale to at most 2000 px on the long side and encode as PNG (JPEG if large).
        static func attachment(_ image: NSImage, name: String) -> Attachment? {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let maxSide: CGFloat = 2000
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let scale = min(1, maxSide / max(w, h))
            let size = NSSize(width: (w * scale).rounded(), height: (h * scale).rounded())
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSImage(cgImage: cg, size: size).draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]), png.count < 3_000_000 {
                return Attachment(name: name, data: png, mediaType: "image/png")
            }
            guard let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return nil }
            return Attachment(name: name, data: jpg, mediaType: "image/jpeg")
        }
    }
}

final class ComposerTextView: NSTextView {
    weak var owner: ComposerField.Coordinator?
    private var laidOutWidth: CGFloat = -1

    // Chinese/Japanese IME: keep the placeholder hidden while composed text is on screen.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        owner?.updateComposing(true)
    }

    override func unmarkText() {
        super.unmarkText()
        owner?.updateComposing(false)
    }

    /// Wrapping changes with the width (window resize, inspector toggle), so the height has to
    /// be measured again — otherwise the composer stays one line tall and clips the text.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - laidOutWidth) > 0.5 {
            laidOutWidth = newSize.width
            DispatchQueue.main.async { [weak self] in self?.owner?.recalc() }
        }
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, .fileURL, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic"),
    ]

    // A plain-text view treats image-only clipboards as "nothing to paste" and disables ⌘V.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + Self.imageTypes
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)),
           NSPasteboard.general.availableType(from: Self.imageTypes) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "v", window?.firstResponder === self {
            paste(nil)
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "\r", window?.firstResponder === self, !hasMarkedText() {
            owner?.parent.onSendNow()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        if owner?.takeAttachments(from: .general) == true { return }
        pasteAsPlainText(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if owner?.takeAttachments(from: sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }
}

/// Markdown list continuation for Shift/Option+Return, like Claude Code's terminal:
/// "1. foo" -> "2. ", "- foo" -> "- ", "- [ ] foo" -> "- [ ] ". Pressing it on an empty
/// item clears the marker instead of continuing the list.
enum ListContinuation {
    private static let ordered = try! NSRegularExpression(pattern: #"^([ \t]*)(\d+)([.)])([ \t]+)(.*)$"#)
    private static let task = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+])([ \t]+)\[([ xX])\]([ \t]+)(.*)$"#)
    private static let bullet = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+])([ \t]+)(.*)$"#)

    /// `replace` is the range to overwrite with `insert`; nil when the current line is not a list item.
    static func nextLine(in text: String, selection: NSRange) -> (replace: NSRange, insert: String)? {
        let ns = text as NSString
        guard selection.length == 0, selection.location <= ns.length else { return nil }
        let head = ns.substring(to: selection.location) as NSString
        let nl = head.range(of: "\n", options: .backwards).location
        let start = nl == NSNotFound ? 0 : nl + 1
        let line = ns.substring(with: NSRange(location: start, length: selection.location - start))
        let whole = NSRange(location: start, length: selection.location - start)
        let r = NSRange(location: 0, length: (line as NSString).length)

        if let m = ordered.firstMatch(in: line, range: r) {
            let indent = g(line, m, 1), num = g(line, m, 2), delim = g(line, m, 3)
            let space = g(line, m, 4), body = g(line, m, 5)
            if body.trimmingCharacters(in: .whitespaces).isEmpty { return (whole, "") }
            let n = (Int(num) ?? 1) + 1
            return (NSRange(location: selection.location, length: 0), "\n\(indent)\(n)\(delim)\(space)")
        }
        if let m = task.firstMatch(in: line, range: r) {
            let indent = g(line, m, 1), mark = g(line, m, 2), space = g(line, m, 3)
            let body = g(line, m, 6)
            if body.trimmingCharacters(in: .whitespaces).isEmpty { return (whole, "") }
            return (NSRange(location: selection.location, length: 0), "\n\(indent)\(mark)\(space)[ ]\(space)")
        }
        if let m = bullet.firstMatch(in: line, range: r) {
            let indent = g(line, m, 1), mark = g(line, m, 2), space = g(line, m, 3), body = g(line, m, 4)
            if body.trimmingCharacters(in: .whitespaces).isEmpty { return (whole, "") }
            return (NSRange(location: selection.location, length: 0), "\n\(indent)\(mark)\(space)")
        }
        return nil
    }

    private static func g(_ s: String, _ m: NSTextCheckingResult, _ i: Int) -> String {
        let r = m.range(at: i)
        return r.location == NSNotFound ? "" : (s as NSString).substring(with: r)
    }
}

/// Built-in Claude Code commands that need an interactive terminal; hidden from suggestions.
enum SlashCommands {
    static let hidden: Set<String> = [
        "config", "color", "agents", "mcp", "heapdump", "doctor", "output-style", "fast", "focus",
        "auto-mode-setup", "__remote-workflow", "workflow-launch-exec", "model", "effort", "rename",
        "autocompact", "reload-plugins", "reload-skills", "usage", "loop",
    ]
    static let descriptions: [String: String] = [
        "compact": "Summarize the conversation to free context",
        "clear": "Start a new task",
        "btw": "Ask in the side chat, next to the conversation",
        "context": "Show what fills the context",
        "init": "Create a CLAUDE.md for this project",
        "code-review": "Review the current changes",
        "security-review": "Security review of pending changes",
        "simplify": "Clean up the changed code",
        "roundtable": "Expert panel discussion",
        "pm": "Project manager check",
    ]
    /// Last list Claude Code reported (kept between sessions).
    static var known: [String] {
        get { UserDefaults.standard.stringArray(forKey: "slashCommands") ?? ["compact", "clear", "context", "init"] }
        set { UserDefaults.standard.set(newValue, forKey: "slashCommands") }
    }
    static func suggestions(for draft: String) -> [String] {
        guard draft.hasPrefix("/"), !draft.contains(" "), !draft.contains("\n") else { return [] }
        let q = draft.dropFirst().lowercased()
        let all = (known + ["clear", "btw"]).filter { !hidden.contains($0) }
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted && (q.isEmpty || $0.lowercased().hasPrefix(q) || $0.lowercased().contains(q)) }
            .prefix(8).map { $0 }
    }
}
