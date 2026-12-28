import SwiftUI
import AppKit

/// Colours of the app-drawn title bar, taken from `docs/design/project-tabs.html`
/// (`--titlebar-top`, `--titlebar-bottom`, `--title-text`).
struct TitleBarPalette: Equatable {
    let top: UInt32
    let bottom: UInt32
    let title: UInt32
}

enum TitleBarStyle {
    static let height: CGFloat = 34
    static let light = TitleBarPalette(top: 0xF6F6F5, bottom: 0xEBEBE9, title: 0x3A3A3C)
    static let dark = TitleBarPalette(top: 0x18223C, bottom: 0x121B33, title: 0xB8C3DE)

    static func palette(dark isDark: Bool) -> TitleBarPalette { isDark ? dark : light }
}

/// The 34pt title bar drawn across the top of the main window, in place of the system title
/// bar's material: a themed gradient with a 1pt bottom line, the real traffic lights at the
/// left (drawn by the window), and **Backroom** centred across the whole window.
struct TitleBar: View {
    @Environment(\.colorScheme) private var colorScheme

    private var look: TitleBarLook { TitleBarLook(dark: colorScheme == .dark) }

    var body: some View {
        let look = self.look
        ZStack {
            LinearGradient(colors: [look.top, look.bottom], startPoint: .top, endPoint: .bottom)
            Text("Backroom")
                .font(.system(size: 13, weight: .semibold))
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
    }
}

private struct TitleBarLook {
    let dark: Bool

    private var palette: TitleBarPalette { TitleBarStyle.palette(dark: dark) }
    var top: Color { Color(hex: palette.top) }
    var bottom: Color { Color(hex: palette.bottom) }
    var title: Color { Color(hex: palette.title) }
    /// `--tab-line`, the same hairline the tab strip uses.
    var line: Color { dark ? .white.opacity(0.08) : .black.opacity(0.07) }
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
