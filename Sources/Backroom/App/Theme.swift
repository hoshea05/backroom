import SwiftUI
import AppKit

/// Two chosen UI directions: **A · Daylight Native** in light mode, **B · Ink** in dark mode
/// (matte blue-black surfaces, hairline borders, ice-blue accent; see `docs/design/dark-mode.html`).
struct AppTheme {
    let dark: Bool

    // base
    let accent: Color
    let text: Color
    let secondary: Color
    let windowBG: Color
    let inspectorBG: Color

    // chat
    let userBubble: Color
    let userBubbleBorder: Color

    // cards (question / approval)
    let cardFill: LinearGradient
    let cardBorder: Color

    // question options
    let optionBG: Color
    let optionBorder: Color
    let optionSelBG: Color
    let optionSelBorder: Color

    // composer
    let composerFill: LinearGradient
    let composerBorder: Color
    let composerText: Color
    let placeholder: Color
    let composerRadius: CGFloat
    let chipBG: Color
    let chipBorder: Color
    let chipText: Color
    let sendIcon: Color

    // inspector

    static func of(_ scheme: ColorScheme) -> AppTheme { scheme == .dark ? .dark : .light }

    static let light = AppTheme(
        dark: false,
        accent: Color(hex: 0xE8852A),
        text: Color(hex: 0x1D1D1F),
        secondary: Color(hex: 0x86868B),
        windowBG: Color(hex: 0xFFFFFF),
        inspectorBG: Color(hex: 0xFBFBFA),
        userBubble: Color(hex: 0xEDF2F9),
        userBubbleBorder: Color(hex: 0xDFE7F2),
        cardFill: LinearGradient(colors: [Color(hex: 0xFFF8EC), Color(hex: 0xFFF8EC)],
                                 startPoint: .top, endPoint: .bottom),
        cardBorder: Color(hex: 0xF0D7A6),
        optionBG: Color(hex: 0xFFFDF8),
        optionBorder: Color(hex: 0xE2D2B3),
        optionSelBG: Color(hex: 0xFFF3DF),
        optionSelBorder: Color(hex: 0xE8852A),
        composerFill: LinearGradient(colors: [Color(hex: 0xFFFFFF), Color(hex: 0xFFFFFF)],
                                     startPoint: .top, endPoint: .bottom),
        composerBorder: Color(hex: 0xDCDCDA),
        composerText: Color(hex: 0x1D1D1F),
        placeholder: Color(hex: 0x9A9A9E),
        composerRadius: 12,
        chipBG: Color(hex: 0xFFF4E3),
        chipBorder: Color(hex: 0xF0D7A6),
        chipText: Color(hex: 0xB45309),
        sendIcon: Color(hex: 0xFFFFFF),
    )

    static let dark = AppTheme(
        dark: true,
        accent: Color(hex: 0x7FB2FF),
        text: Color(hex: 0xE9EDF5),
        secondary: Color(hex: 0x8B95AA),
        windowBG: Color(hex: 0x0B0E15),
        inspectorBG: Color(hex: 0x0B0E14),
        userBubble: Color(hex: 0x161D2D),
        userBubbleBorder: Color(hex: 0x2A3650),
        cardFill: LinearGradient(colors: [Color(hex: 0x161B27), Color(hex: 0x161B27)],
                                 startPoint: .top, endPoint: .bottom),
        cardBorder: Color(hex: 0x2A3448),
        optionBG: Color(hex: 0x141925),
        optionBorder: Color(hex: 0x252D3F),
        optionSelBG: Color(hex: 0x7FB2FF).opacity(0.16),
        optionSelBorder: Color(hex: 0x7FB2FF),
        composerFill: LinearGradient(colors: [Color(hex: 0x141925), Color(hex: 0x111621)],
                                     startPoint: .top, endPoint: .bottom),
        composerBorder: Color(hex: 0x263048),
        composerText: Color(hex: 0xE9EDF5),
        placeholder: Color(hex: 0x6A7690),
        composerRadius: 10,
        chipBG: Color(hex: 0x141925),
        chipBorder: Color(hex: 0x252D3F),
        chipText: Color(hex: 0xB4BED2),
        sendIcon: Color(hex: 0x071021),
    )
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Window backdrop: plain white in light mode and flat matte Ink (#0B0E15) in dark mode.
struct ThemedBackground: View {
    let theme: AppTheme
    var body: some View {
        theme.windowBG.ignoresSafeArea()
    }
}

/// Gives the hosting NSWindow the theme colour, so the macOS sidebar / toolbar / inspector
/// materials blend with the Ink blue-black in dark mode (and stay plain white in light mode).
struct WindowTheme: NSViewRepresentable {
    let theme: AppTheme

    final class View: NSView {
        var theme: AppTheme = .light
        private var observers: [NSObjectProtocol] = []
        private var scheduled = false
        /// The system puts its buttons back whenever it lays out the title bar.
        private var buttonObservers: [NSObjectProtocol] = []
        private weak var watchedButton: NSButton?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeWindow()
            apply()
            scheduleApply()
        }

        deinit { removeObservers() }

        private func observeWindow() {
            removeObservers()
            guard let window else { return }
            let nc = NotificationCenter.default
            let windowNames: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                NSWindow.didBecomeKeyNotification, NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didChangeBackingPropertiesNotification,
            ]
            for name in windowNames {
                observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.scheduleApply()
                })
            }
            // Sidebar and split resizes can recreate the split view's titlebar backgrounds.
            observers.append(nc.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleApply()
            })
        }

        private func removeObservers() {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            buttonObservers.forEach { NotificationCenter.default.removeObserver($0) }
            buttonObservers.removeAll()
            watchedButton = nil
        }

        private static let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

        private func watchButtons(of window: NSWindow) {
            guard let close = window.standardWindowButton(.closeButton), close !== watchedButton else { return }
            buttonObservers.forEach { NotificationCenter.default.removeObserver($0) }
            watchedButton = close
            buttonObservers = Self.buttons.compactMap { window.standardWindowButton($0) }.map { b -> NSObjectProtocol in
                b.postsFrameChangedNotifications = true
                // At once, so that they do not jump while the window is being resized.
                return NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: b, queue: nil) { [weak window] _ in
                    MainActor.assumeIsolated { if let window { Self.centreButtons(of: window) } }
                }
            }
        }

        /// The title row is higher than the system's title bar: the window buttons go to the middle of it.
        static func centreButtons(of window: NSWindow) {
            guard !window.styleMask.contains(.fullScreen) else { return }
            for (i, type) in buttons.enumerated() {
                guard let b = window.standardWindowButton(type), b.window === window, let bar = b.superview else { continue }
                let down = (TitleBarStyle.height - b.frame.height) / 2
                let place = NSPoint(x: TitleBarStyle.firstButton + CGFloat(i) * TitleBarStyle.buttonStep - b.frame.width / 2,
                                    y: bar.isFlipped ? down : bar.bounds.height - down - b.frame.height)
                if abs(b.frame.minX - place.x) > 0.5 || abs(b.frame.minY - place.y) > 0.5 { b.setFrameOrigin(place) }
            }
        }

        private func scheduleApply() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.apply()
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            scheduleApply()
        }

        func apply() {
            guard let window else { return }
            // The top bar is the app name alone; the project is chosen in the tab row below it.
            if window.title != "Backroom" { window.title = "Backroom" }
            if window.subtitle.isEmpty == false { window.subtitle = "" }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
            Self.hideTitlebarMaterial(in: window)
            Self.hideFullScreenBar(of: window)
            watchButtons(of: window)
            Self.centreButtons(of: window)
            if theme.dark {
                window.backgroundColor = NSColor(srgbRed: 11.0 / 255.0, green: 14.0 / 255.0, blue: 21.0 / 255.0, alpha: 1)
            } else {
                window.backgroundColor = .white
            }
        }

        /// In full screen the system moves the window buttons to a small window of its own that slides
        /// over the title row. The row has buttons itself then (`FullScreenButtons`).
        static func hideFullScreenBar(of window: NSWindow) {
            guard let bar = window.standardWindowButton(.closeButton)?.window, bar !== window else { return }
            let hidden = window.styleMask.contains(.fullScreen)
            // Not the window's own alpha: the system sets that again each time the menu bar slides in.
            bar.contentView?.superview?.alphaValue = hidden ? 0 : 1
            bar.backgroundColor = .clear
            bar.isOpaque = false
            bar.hasShadow = !hidden
            bar.ignoresMouseEvents = hidden
        }

        /// `NavigationSplitView` puts a system titlebar material over each column. Hide it so the
        /// window's own themed title bar shows through; the traffic-light buttons and toolbar
        /// items stay.
        static func hideTitlebarMaterial(in window: NSWindow) {
            guard let titlebar = window.standardWindowButton(.closeButton)?.superview else { return }
            for view in titlebar.subviews where view is NSVisualEffectView {
                if !view.isHidden { view.isHidden = true }
                if view.alphaValue != 0 { view.alphaValue = 0 }
            }
        }
    }

    func makeNSView(context: Context) -> View {
        let v = View()
        v.theme = theme
        return v
    }
    func updateNSView(_ nsView: View, context: Context) {
        nsView.theme = theme
        DispatchQueue.main.async { nsView.apply() }
    }
}

/// One short motion for folds, cards and the jump button; none with System Settings →
/// Accessibility → Reduce motion.
enum Motion {
    static var quick: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.15)
    }
}

/// Fold arrow that turns instead of switching pictures.
struct Chevron: View {
    let open: Bool
    var size: CGFloat = 9
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: size, weight: .semibold))
            .rotationEffect(.degrees(open ? 90 : 0))
    }
}

/// Fades a card in when it appears, without animating the layout around it.
struct FadeIn: ViewModifier {
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(Motion.quick) { shown = true } }
    }
}

enum ChatLayout {
    /// Max width of messages and the input bar; wider windows get side margins.
    static let width: CGFloat = 760
}

/// One type scale for the main window (panel 13, chat 14, notes 12),
/// times the zoom the owner picks with ⌘+ / ⌘− / ⌘0 or in Settings.
enum TextZoom {
    static let key = "textZoom"
    static let steps: [Double] = [0.8, 0.9, 1.0, 1.1, 1.2, 1.35, 1.5]
    static func bigger(_ z: Double) -> Double { steps.first { $0 > z + 0.001 } ?? steps.last! }
    static func smaller(_ z: Double) -> Double { steps.last { $0 < z - 0.001 } ?? steps.first! }
}

private struct TextZoomKey: EnvironmentKey { static let defaultValue = 1.0 }
extension EnvironmentValues {
    var textZoom: Double {
        get { self[TextZoomKey.self] }
        set { self[TextZoomKey.self] = newValue }
    }
}

private struct UIFont: ViewModifier {
    @Environment(\.textZoom) private var zoom
    let size: CGFloat
    let weight: Font.Weight
    let mono: Bool
    func body(content: Content) -> some View {
        content.font(.system(size: size * zoom, weight: weight, design: mono ? .monospaced : .default))
    }
}

extension View {
    /// A font from the app's type scale, scaled by the text zoom.
    func ui(_ size: CGFloat, _ weight: Font.Weight = .regular, mono: Bool = false) -> some View {
        modifier(UIFont(size: size, weight: weight, mono: mono))
    }
}
