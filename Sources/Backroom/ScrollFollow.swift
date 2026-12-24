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
    /// Counts moves towards older messages, which only the reader makes.
    private(set) var movesUp = 0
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

    func moved(to distance: CGFloat, fromTop: CGFloat, screen: CGFloat) {
        let sameSize = abs((distance + fromTop + screen) - (distanceFromBottom + self.fromTop + self.screen)) < 0.5
        if sameSize, screen == self.screen, fromTop < self.fromTop - 0.5 { movesUp += 1 }
        distanceFromBottom = distance
        self.fromTop = fromTop
        self.screen = screen
        lastMove = CACurrentMediaTime()
        if nearTop, !waiting { waiting = true; waitForRest() }
        guard (distance > 260) != away else { return }
        // Not during the layout that moved it, and a reply that grows is followed a moment later.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let now = self.distanceFromBottom > 260
            if now != self.away { withAnimation(Motion.quick) { self.away = now } }
        }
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

        @objc private func moved() {
            guard let scroll, let doc = scroll.documentView, let follow else { return }
            let clip = scroll.contentView
            var below = doc.isFlipped ? doc.frame.maxY - clip.bounds.maxY : clip.bounds.minY - doc.frame.minY
            if let held = follow.held, abs(below - held) > 0.5 {
                let y = clip.bounds.minY + (doc.isFlipped ? below - held : held - below)
                below = held
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                scroll.reflectScrolledClipView(clip)
            }
            follow.moved(to: below, fromTop: doc.frame.height - clip.bounds.height - below, screen: clip.bounds.height)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
                    .background(Circle().fill(theme.dark ? Color(hex: 0x1B2542) : Color.white))
                    .overlay(Circle().stroke(theme.dark ? Color.white.opacity(0.22) : Color.black.opacity(0.12)))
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
