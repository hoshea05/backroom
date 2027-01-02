import SwiftUI

/// What is left on the account and how much work it is enough for, in the title bar, so it is in view whatever the window shows.
/// A click opens the numbers in a small popover.
struct BalanceLine: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var outlook = OutlookModel.shared
    @State private var balance = Balance.sample
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        let provider = store.activeProvider
        let theme = AppTheme.of(colorScheme)
        let left = balance?.cny.flatMap { outlook.text(balance: $0) }
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Text(balance?.text ?? provider.name).foregroundStyle(.secondary)
                if let left { Text(left.short).foregroundStyle(left.low ? TaskDot.color(.needsYou, theme: theme) : Color.secondary) }
                Image(systemName: "chevron.down").ui(9, .semibold).foregroundStyle(hovering || open ? theme.text : .secondary)
            }
                .ui(12).monospacedDigit().lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7).frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering || open ? theme.text.opacity(0.06) : .clear))
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("What is left, and what costs the most")
            .accessibilityLabel(balance.map { "Balance \($0.text)" } ?? "Usage")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                UsagePopover(balance: balance, left: left).environmentObject(store)
            }
            .task(id: provider.id) {
                balance = Balance.sample
                while !Task.isCancelled {
                    if let now = await Balance.fetch(provider) { balance = now }
                    try? await Task.sleep(nanoseconds: 180_000_000_000)
                }
            }
            .onChange(of: open) { if open { Task { if let now = await Balance.fetch(provider) { balance = now } } } }
    }
}
