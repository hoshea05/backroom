import SwiftUI
import AppKit

/// Colours of the app-drawn title bar: light from `docs/design/project-tabs.html`
/// (`--titlebar-top`, `--titlebar-bottom`, `--title-text`), dark from the Ink title bar
/// (`--titlebar-bg`, `--title-text`) in `docs/design/dark-mode.html`.
struct TitleBarPalette: Equatable {
    let top: UInt32
    let bottom: UInt32
    let title: UInt32
}

enum TitleBarStyle {
    static let height: CGFloat = 40
    /// The middle of the first window button, and how far apart they are.
    static let firstButton: CGFloat = 19, buttonStep: CGFloat = 20
    static let light = TitleBarPalette(top: 0xF6F6F5, bottom: 0xEBEBE9, title: 0x3A3A3C)
    static let dark = TitleBarPalette(top: 0x0F1219, bottom: 0x0F1219, title: 0x9BA6BC)

    static func palette(dark isDark: Bool) -> TitleBarPalette { isDark ? dark : light }
}

/// The title bar drawn across the top of the main window, in place of the system title
/// bar's material: a themed gradient with a 1pt bottom line, the real traffic lights at the
/// left (drawn by the window, and by `FullScreenButtons` in full screen), and **Backroom** centred across the whole window. A
/// conversation puts its "…" menu at the far right of this row
/// through `TitleBarMenuHost`, instead of a system toolbar item that the hidden title bar would
/// draw over the centre.
struct TitleBar: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var menu: TitleBarMenuHost

    private var look: TitleBarLook { TitleBarLook(dark: colorScheme == .dark) }

    var body: some View {
        let look = self.look
        ZStack {
            LinearGradient(colors: [look.top, look.bottom], startPoint: .top, endPoint: .bottom)
            Text(Paths.beta ? "Backroom Beta" : "Backroom")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(look.title)
                .lineLimit(1)
                .allowsHitTesting(false)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity)
        .frame(height: TitleBarStyle.height)
        .overlay(alignment: .bottom) {
            Rectangle().fill(look.line).frame(height: 1)
        }
        .overlay(WindowDragArea().frame(maxWidth: .infinity, maxHeight: .infinity))
        .overlay(alignment: .leading) {
            FullScreenButtons().frame(width: FullScreenButtons.width, height: TitleBarStyle.height)
        }
        .overlay(alignment: .trailing) {
            HStack(spacing: 10) {
                BalanceLine()
                if let entry = menu.entry { TitleBarMenuButton(entry: entry, look: look) }
                // General is a list of conversations: it is always there.
                if store.page != AppStore.general.id { PanelToggle(look: look) }
            }
            .padding(.trailing, 12)
        }
    }
}

/// What the conversations on screen put at the right end of the app-drawn title bar. Each one
/// registers its "…" menu while it is shown and removes it when it goes away. An open thread comes
/// before the project's chat beside it.
final class TitleBarMenuHost: ObservableObject {
    struct Entry {
        let owner: UUID
        /// It belongs to the thread in the panel.
        let front: Bool
        let label: String
        let systemImage: String
        let help: String
        let content: AnyView
    }

    @Published private var entries: [Entry] = []
    var entry: Entry? { entries.last(where: \.front) ?? entries.last }

    func show(_ entry: Entry) {
        entries.removeAll { $0.owner == entry.owner }
        entries.append(entry)
    }

    func hide(owner: UUID) {
        entries.removeAll { $0.owner == owner }
    }
}

private struct TitleBarMenuHostKey: EnvironmentKey {
    static let defaultValue: TitleBarMenuHost? = nil
}

extension EnvironmentValues {
    var titleBarMenuHost: TitleBarMenuHost? {
        get { self[TitleBarMenuHostKey.self] }
        set { self[TitleBarMenuHostKey.self] = newValue }
    }
}

private struct TitleBarMenuButton: View {
    let entry: TitleBarMenuHost.Entry
    let look: TitleBarLook
    @State private var hovering = false

    var body: some View {
        Menu {
            entry.content
        } label: {
            Image(systemName: entry.systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(hovering ? look.title : look.icon)
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? look.hover : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(entry.help)
        .accessibilityLabel(entry.label)
    }
}

/// Folds the panel away and brings it back. While it is folded, it says how many threads wait for the owner.
private struct PanelToggle: View {
    @EnvironmentObject var store: AppStore
    let look: TitleBarLook
    @State private var hovering = false

    var body: some View {
        let shown = store.panelShown
        let waiting = shown ? 0 : store.taskLanes(in: store.page).needsYou.count
        let what = "threads"
        Button { store.togglePanel() } label: {
            HStack(spacing: 5) {
                if waiting > 0 {
                    TaskDot(state: .needsYou)
                    Text("\(waiting)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
                Image(systemName: "sidebar.right").font(.system(size: 15, weight: .medium))
            }
            .foregroundStyle(hovering ? look.title : look.icon)
            .padding(.horizontal, 5).frame(minWidth: 30, minHeight: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? look.hover : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help((shown ? "Hide the \(what) (⌥⌘0)" : "Show the \(what) (⌥⌘0)") + (waiting > 0 ? ". \(waiting) need\(waiting == 1 ? "s" : "") you." : ""))
        .accessibilityLabel(shown ? "Hide the \(what)" : "Show the \(what)")
        .accessibilityValue(waiting > 0 ? "\(waiting) waiting for you" : "")
    }
}

/// Puts the "…" menu of a page at the right end of the app-drawn title bar while the page is on
/// screen.
private struct TitleBarMenuSource<MenuContent: View>: View {
    @Environment(\.titleBarMenuHost) private var host
    let label: String
    let systemImage: String
    let help: String
    let front: Bool
    let menu: MenuContent
    @State private var owner = UUID()

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                host?.show(TitleBarMenuHost.Entry(owner: owner, front: front, label: label, systemImage: systemImage,
                                                  help: help, content: AnyView(menu)))
            }
            .onDisappear { host?.hide(owner: owner) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Puts a "…" menu at the right end of the app-drawn title bar while this view is on screen.
    func titleBarMenu<MenuContent: View>(label: String, systemImage: String = "ellipsis",
                                         help: String, front: Bool = false, @ViewBuilder content: () -> MenuContent) -> some View {
        background(TitleBarMenuSource(label: label, systemImage: systemImage, help: help, front: front, menu: content()))
    }
}

private struct TitleBarLook {
    let dark: Bool

    private var palette: TitleBarPalette { TitleBarStyle.palette(dark: dark) }
    var top: Color { Color(hex: palette.top) }
    var bottom: Color { Color(hex: palette.bottom) }
    var title: Color { Color(hex: palette.title) }
    /// The "…" icon in the theme's text colour, and its hover pill.
    var icon: Color { dark ? Color(hex: 0x9BA6BC) : Color(hex: 0x4A4A4F) }
    var hover: Color { dark ? .white.opacity(0.045) : .black.opacity(0.06) }
    /// `--tab-line`, the same hairline the tab strip uses.
    var line: Color { dark ? Color(hex: 0x222A3B) : .black.opacity(0.07) }
}

/// The three window buttons in full screen. macOS keeps its own on a bar that slides over the window
/// together with the menu bar; `WindowTheme` hides that bar, and these stay in the title row.
struct FullScreenButtons: NSViewRepresentable {
    static let width: CGFloat = 74

    func makeNSView(context: Context) -> Row { Row() }
    func updateNSView(_ v: Row, context: Context) {}

    final class Row: NSView {
        private var inside = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            isHidden = true
            let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
            let buttons: [(NSWindow.ButtonType, Selector)] = [
                (.closeButton, #selector(closeWindow)), (.miniaturizeButton, #selector(closeWindow)),
                (.zoomButton, #selector(leaveFullScreen)),
            ]
            for (type, action) in buttons {
                guard let b = NSWindow.standardWindowButton(type, for: style) else { continue }
                b.target = self
                b.action = action
                // A window in full screen cannot be minimised.
                b.isEnabled = type != .miniaturizeButton
                addSubview(b)
            }
        }
        required init?(coder: NSCoder) { nil }
        deinit { NotificationCenter.default.removeObserver(self) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            center.addObserver(self, selector: #selector(show), name: NSWindow.didEnterFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(hide), name: NSWindow.willExitFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(redraw), name: NSWindow.didBecomeMainNotification, object: window)
            center.addObserver(self, selector: #selector(redraw), name: NSWindow.didResignMainNotification, object: window)
            isHidden = !window.styleMask.contains(.fullScreen)
        }

        /// In the middle of the row, where `WindowTheme` puts the system's in a window.
        override func layout() {
            super.layout()
            for (i, b) in subviews.enumerated() {
                b.setFrameOrigin(NSPoint(x: TitleBarStyle.firstButton + CGFloat(i) * TitleBarStyle.buttonStep - b.frame.width / 2, y: (bounds.height - b.frame.height) / 2))
            }
        }

        @objc private func show() { isHidden = false; needsLayout = true }
        @objc private func hide() { isHidden = true }
        @objc private func redraw() { subviews.forEach { $0.needsDisplay = true } }
        @objc private func closeWindow() { window?.performClose(nil) }
        @objc private func leaveFullScreen() { window?.toggleFullScreen(nil) }

        // The signs in the buttons show while the pointer is over any of the three: they ask this.
        @objc(_mouseInGroup:) func mouseInGroup(_ button: NSButton) -> Bool { inside }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: NSRect(x: 9, y: (bounds.height - 20) / 2, width: 60, height: 20), options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { inside = true; redraw() }
        override func mouseExited(with event: NSEvent) { inside = false; redraw() }
    }
}

/// What a double-click on the title bar does, from the system setting
/// "Double-click a window's title bar to" (`AppleActionOnDoubleClick` in NSGlobalDomain).
enum TitleBarDoubleClickAction: Equatable {
    case zoom
    case minimize
    case none

    /// A missing or unknown value is the system default: zoom (maximise/fill).
    static func systemPreference(_ raw: String?) -> TitleBarDoubleClickAction {
        switch raw?.lowercased() {
        case "minimize": return .minimize
        case "none", "do nothing": return .none
        default: return .zoom
        }
    }
}

/// The empty part of the title bar drags the window like a system title bar, and a double-click
/// zooms or minimises as the system preference asks. The real traffic-light buttons sit above
/// this view in the window's titlebar, so they stay clickable.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            if !window.isKeyWindow { window.makeKey() }
            if event.clickCount >= 2 {
                switch TitleBarDoubleClickAction.systemPreference(UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")) {
                case .zoom: window.performZoom(nil)
                case .minimize: window.miniaturize(nil)
                case .none: break
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}
