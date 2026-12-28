import SwiftUI
import AppKit

/// Two chosen UI directions: **A · Daylight Native** in light mode, **C · Midnight Glass** in dark mode.
/// Draft mockups live in ~/Desktop/Backroom/design/ui/.
struct AppTheme {
    let dark: Bool

    // base
    let accent: Color
    let text: Color
    let secondary: Color
    let windowBG: Color
    let sidebarBG: Color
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
        sidebarBG: Color(hex: 0xF3F3F1),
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
        accent: Color(hex: 0xFFB454),
        text: Color(hex: 0xE9EDF8),
        secondary: Color(hex: 0x8E9BBB),
        windowBG: Color(hex: 0x0D1428),
        sidebarBG: Color(hex: 0x121C33),
        inspectorBG: Color.white.opacity(0.05),
        userBubble: Color.white.opacity(0.10),
        userBubbleBorder: Color.white.opacity(0.16),
        cardFill: LinearGradient(colors: [Color(hex: 0xFFB454).opacity(0.16), Color.white.opacity(0.06)],
                                 startPoint: .top, endPoint: .bottom),
        cardBorder: Color(hex: 0xFFBE6E).opacity(0.42),
        optionBG: Color.white.opacity(0.07),
        optionBorder: Color.white.opacity(0.16),
        optionSelBG: Color(hex: 0xFFB454).opacity(0.18),
        optionSelBorder: Color(hex: 0xFFB454),
        composerFill: LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.07)],
                                     startPoint: .top, endPoint: .bottom),
        composerBorder: Color.white.opacity(0.20),
        composerText: Color(hex: 0xF0F3FB),
        placeholder: Color(hex: 0x8E9BBB),
        composerRadius: 18,
        chipBG: Color(hex: 0xFFBE64).opacity(0.18),
        chipBorder: Color(hex: 0xFFBE64).opacity(0.45),
        chipText: Color(hex: 0xFFD08A),
        sendIcon: Color(hex: 0x221604),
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

/// Window backdrop: plain white in light mode; deep navy gradient with warm/cool glow blobs in dark mode.
struct ThemedBackground: View {
    let theme: AppTheme
    var body: some View {
        if theme.dark {
            GeometryReader { geo in
                ZStack {
                    LinearGradient(colors: [Color(hex: 0x0B1124), Color(hex: 0x15224A), Color(hex: 0x0D1428)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle().fill(Color(hex: 0xFFAA50).opacity(0.30))
                        .frame(width: geo.size.width * 0.46, height: geo.size.width * 0.46)
                        .blur(radius: 90)
                        .position(x: geo.size.width * 0.30, y: geo.size.height * 0.82)
                    Circle().fill(Color(hex: 0x5A82FF).opacity(0.34))
                        .frame(width: geo.size.width * 0.46, height: geo.size.width * 0.46)
                        .blur(radius: 90)
                        .position(x: geo.size.width * 0.94, y: geo.size.height * 0.04)
                }
                // Drawn once: a live blur is computed again for every frame that scrolls over it.
                .drawingGroup()
            }
            .ignoresSafeArea()
        } else {
            theme.windowBG.ignoresSafeArea()
        }
    }
}

/// Gives the hosting NSWindow the theme colour, so the macOS sidebar / toolbar / inspector
/// materials blend with Midnight Glass navy in dark mode (and stay plain white in light mode).
struct WindowTheme: NSViewRepresentable {
    let theme: AppTheme

    final class View: NSView {
        var theme: AppTheme = .light
        private var observers: [NSObjectProtocol] = []
        private var scheduled = false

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
            if theme.dark {
                window.backgroundColor = NSColor(srgbRed: 13.0 / 255.0, green: 20.0 / 255.0, blue: 40.0 / 255.0, alpha: 1)
            } else {
                window.backgroundColor = .white
            }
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

/// One type scale for the main window (sidebar 13, chat 14, info panel 13, notes 12),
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
