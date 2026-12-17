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
        sidebarBG: Color.white.opacity(0.055),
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
                    Circle().fill(Color(hex: 0xFFAA50).opacity(0.22))
                        .frame(width: geo.size.width * 0.42, height: geo.size.width * 0.42)
                        .blur(radius: 80)
                        .position(x: geo.size.width * 0.34, y: geo.size.height * 0.80)
                    Circle().fill(Color(hex: 0x5A82FF).opacity(0.26))
                        .frame(width: geo.size.width * 0.42, height: geo.size.width * 0.42)
                        .blur(radius: 80)
                        .position(x: geo.size.width * 0.92, y: geo.size.height * 0.06)
                }
            }
            .ignoresSafeArea()
        } else {
            theme.windowBG.ignoresSafeArea()
        }
    }
}
