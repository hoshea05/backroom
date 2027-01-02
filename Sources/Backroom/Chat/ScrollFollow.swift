import SwiftUI
import AppKit
import Combine

/// Where the chat is scrolled to. It is read from the scroll view itself, so scrolling updates no
/// SwiftUI view; only the arrow follows `away`.
@MainActor
final class ScrollFollow: ObservableObject {
    /// A message was just sent: jump to the newest message once.
    var jumpOnSend = false
    private(set) var distanceFromBottom: CGFloat = 0
    /// The newest message is well below the window.
    @Published private(set) var away = false

    /// Scrolling has stopped not far below the top: time to add earlier messages, unnoticed.
    let restingNearTop = PassthroughSubject<Void, Never>()
    private var fromTop: CGFloat = 0
    /// The newest message stays in view while the chat grows. Any move up by the reader ends it,
    /// coming back to the bottom starts it again.
    private(set) var following = true
    private var pinning = false
    private var pins = 0
    /// Scrolls to the end at once; set by the watcher. SwiftUI's own scrollTo is carried out in a
    /// later layout, and could pull back a reader who scrolled up in the meantime.
    var scrollToEnd: (() -> Void)?

    /// The chat is about to change its size: stay at its end, if the reader is there.
    func pin(for time: Double = 0.3) {
        guard following else { return }
        pinning = true
        pins += 1
        let mine = pins
        DispatchQueue.main.async { [weak self] in self?.atEnd() }
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { [weak self] in
            guard let self, self.pins == mine else { return }
            self.atEnd()
            self.pinning = false
        }
    }

    /// Go to the newest message and follow it, wherever the reader is.
    func jump() {
        following = true
        pin()
    }

    var staysAtEnd: Bool { following && pinning }
    private func atEnd() { if staysAtEnd { scrollToEnd?() } }
    private var screen: CGFloat = 0
    private var lastMove = 0.0
    private var waiting = false

    /// Distance to the newest message that must not change while earlier ones are added on top.
    private(set) var held: CGFloat?
    private var holds = 0

    /// Keep the reader's place during the next layout.
    func holdPlace() {
        held = distanceFromBottom
        holds += 1
        let mine = holds
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            if let self, self.holds == mine { self.held = nil }
        }
    }

    /// Returns whether it was only scrolled, with the content and the window as they were.
    @discardableResult
    func moved(to distance: CGFloat, fromTop: CGFloat, screen: CGFloat) -> Bool {
        let sameSize = abs((distance + fromTop) - (distanceFromBottom + self.fromTop)) < 0.5 && screen == self.screen
        if sameSize {
            // A gesture can start with half a point at a time. Less is only rounding to pixels.
            if fromTop < self.fromTop - 0.3, distance > 0.4 { following = false }
            if fromTop > self.fromTop + 0.3, distance < 40 { following = true }
        } else if distance > 80, !pinning {
            following = false   // something was unfolded here: do not run away from it
        }
        if distance <= 0.4 { following = true }
        distanceFromBottom = distance
        self.fromTop = fromTop
        self.screen = screen
        lastMove = CACurrentMediaTime()
        if nearTop, !waiting { waiting = true; waitForRest() }
        guard (distance > 260) != away else { return sameSize }
        // Not during the layout that moved it, and a reply that grows is followed a moment later.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let now = self.distanceFromBottom > 260
            if now != self.away { withAnimation(Motion.quick) { self.away = now } }
        }
        return sameSize
    }

    private var nearTop: Bool { screen > 0 && fromTop < screen * 1.5 }

    private func waitForRest() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            if CACurrentMediaTime() - self.lastMove < 0.2 { self.waitForRest(); return }
            self.waiting = false
            if self.nearTop { self.restingNearTop.send() }
        }
    }
}

/// Goes behind the content of a ScrollView and reports its position.
struct ScrollWatcher: NSViewRepresentable {
    let follow: ScrollFollow

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.follow = follow
        return v
    }

    func updateNSView(_ v: Probe, context: Context) { v.follow = follow }

    final class Probe: NSView {
        weak var follow: ScrollFollow?
        private weak var scroll: NSScrollView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let found = enclosingScrollView, found !== scroll else { return }
            NotificationCenter.default.removeObserver(self)
            scroll = found
            found.contentView.postsBoundsChangedNotifications = true
            found.contentView.postsFrameChangedNotifications = true
            found.documentView?.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: found.contentView)
            center.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: found.contentView)
            if let doc = found.documentView {
                center.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: doc)
            }
            moved()
        }

        private var size = NSSize.zero
        private var width: CGFloat = 0

        @objc private func moved() {
            guard let scroll, let doc = scroll.documentView, let follow else { return }
            let clip = scroll.contentView
            // Text that gets narrower gets longer, and can do so before the window around it changes.
            if clip.bounds.size != size || doc.frame.width != width {
                size = clip.bounds.size
                width = doc.frame.width
                follow.pin(for: 0.6)
            }
            follow.scrollToEnd = { [weak self] in self?.moved() }
            let below = doc.isFlipped ? doc.frame.maxY - clip.bounds.maxY : clip.bounds.minY - doc.frame.minY
            // What the reader did counts first.
            let scrolled = follow.moved(to: below, fromTop: doc.frame.height - clip.bounds.height - below, screen: clip.bounds.height)
            guard let target = follow.held ?? (follow.staysAtEnd ? 0 : nil), abs(below - target) > 0.3,
                  !(scrolled && below < 0),   // let it bounce at the end
                  doc.frame.height > clip.bounds.height else { return }
            // Moving it calls this again, with the new place.
            let y = clip.bounds.minY + (doc.isFlipped ? below - target : target - below)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    /// Opens at the newest message. Later, ScrollFollow decides: SwiftUI would also hold the bottom
    /// when something is unfolded there, and move the clicked line away.
    @ViewBuilder func opensAtBottom() -> some View {
        if #available(macOS 15, *) {
            self   // an anchor for the opening lasts longer, and can take a reader back down
        } else {
            defaultScrollAnchor(.bottom)
        }
    }
}

/// Jump-to-bottom arrow. On its own, so that showing it does not touch the conversation.
struct JumpToBottomButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var follow: ScrollFollow
    let jump: () -> Void

    var body: some View {
        let theme = AppTheme.of(colorScheme)
        if follow.away {
            Button(action: jump) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(theme.dark ? Color(hex: 0x1A2030) : Color.white))
                    .overlay(Circle().stroke(theme.dark ? Color(hex: 0x303A50) : Color.black.opacity(0.12)))
                    .shadow(color: .black.opacity(theme.dark ? 0.35 : 0.18), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .help("Jump to the newest message")
            .padding(.trailing, 18)
            .padding(.bottom, 10)
            .transition(.opacity)
        }
    }
}
