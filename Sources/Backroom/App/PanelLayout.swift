import SwiftUI

/// How the window is divided between the project's chat on the left and the panel on the right.
enum PanelLayout {
    /// What the panel shows.
    enum Content { case list, thread, board, page }

    struct Sizes: Equatable {
        /// 0 = the panel has the whole window.
        var chat: CGFloat
        /// 0 = it is folded away.
        var panel: CGFloat
    }

    static let minChat: CGFloat = 380
    static let minPanel: CGFloat = 340
    /// The line between the two; it can be grabbed a few points to each side.
    static let handle: CGFloat = 8
    static let sideChat: CGFloat = 300

    /// `wanted`: the width the owner dragged the panel to; 0 = none yet. `chatExtra`, `panelExtra`: columns
    /// beside a conversation (the side chat), which must not squeeze it.
    static func sizes(width: CGFloat, content: Content, wanted: CGFloat = 0, chatExtra: CGFloat = 0,
                      panelExtra: CGFloat = 0, full: Bool = false, folded: Bool = false) -> Sizes {
        guard !folded else { return Sizes(chat: width, panel: 0) }
        guard !full else { return Sizes(chat: 0, panel: width) }
        let room = width - handle
        switch content {
        case .board:
            let chat = min(max(width * 0.32, minChat), 460)
            return Sizes(chat: chat, panel: max(0, room - chat))
        case .page:
            let panel = min(max(width * 0.5, 420), 760, room - minChat)
            return Sizes(chat: room - panel, panel: panel)
        case .list, .thread:
            let base = wanted > 0 ? wanted : min(max(width * 0.36, 360), 520)
            let panel = clamp(base, width: width, extras: chatExtra + panelExtra) + panelExtra
            let chat = room - panel
            // A conversation with its columns leaves no room for the other one.
            if content == .thread, chat < minChat { return Sizes(chat: 0, panel: width) }
            return Sizes(chat: chat, panel: panel)
        }
    }

    /// Keeps both sides wide enough to read.
    static func clamp(_ panel: CGFloat, width: CGFloat, extras: CGFloat = 0) -> CGFloat {
        max(minPanel, min(panel, width - handle - minChat - extras))
    }
}

/// The line between the chat and the panel. Dragging it left widens the panel.
struct PanelHandle: View {
    let theme: AppTheme
    /// The panel's width now, without the columns beside its conversation.
    let panel: CGFloat
    let resize: (CGFloat) -> Void
    @State private var startWidth: CGFloat?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            Rectangle().fill(lineColor).frame(width: 1)
        }
        .frame(width: PanelLayout.handle)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let start = startWidth ?? panel
                    if startWidth == nil {
                        startWidth = start
                        NSCursor.resizeLeftRight.set()
                    }
                    resize((start + value.startLocation.x - value.location.x).rounded())
                }
                .onEnded { _ in
                    startWidth = nil
                    if hovering { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                }
        )
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if hovering { NSCursor.pop(); hovering = false }
        }
        .help("Drag to make the panel wider or narrower")
        .accessibilityLabel("Panel width")
        .accessibilityValue("\(Int(panel)) points wide")
        .accessibilityAdjustableAction { direction in
            resize(panel + (direction == .increment ? 20 : -20))
        }
    }

    private var lineColor: Color {
        if hovering || startWidth != nil { return theme.accent.opacity(0.7) }
        return theme.dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.08)
    }
}
