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
    static let height: CGFloat = 34
    static let light = TitleBarPalette(top: 0xF6F6F5, bottom: 0xEBEBE9, title: 0x3A3A3C)
    static let dark = TitleBarPalette(top: 0x0F1219, bottom: 0x0F1219, title: 0x9BA6BC)

    static func palette(dark isDark: Bool) -> TitleBarPalette { isDark ? dark : light }
}

/// The 34pt title bar drawn across the top of the main window, in place of the system title
/// bar's material: a themed gradient with a 1pt bottom line, the real traffic lights at the
/// left (drawn by the window), and **Backroom** centred across the whole window. A
/// conversation puts its "…" menu at the far right of this row
/// through `TitleBarMenuHost`, instead of a system toolbar item that the hidden title bar would
/// draw over the centre.
struct TitleBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var menu: TitleBarMenuHost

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
        .overlay(alignment: .trailing) {
            HStack(spacing: 10) {
                BalanceLine()
                if let entry = menu.entry { TitleBarMenuButton(entry: entry, look: look) }
                PanelToggle(look: look)
            }
            .padding(.trailing, 10)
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? look.title : look.icon)
                .frame(width: 28, height: 22)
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
        let what = store.page == AppStore.general.id ? "conversations" : "threads"
        Button { store.togglePanel() } label: {
            HStack(spacing: 5) {
                if waiting > 0 {
                    TaskDot(state: .needsYou)
                    Text("\(waiting)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
                Image(systemName: "sidebar.right").font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(hovering ? look.title : look.icon)
            .padding(.horizontal, 5).frame(minWidth: 28, minHeight: 22)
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
