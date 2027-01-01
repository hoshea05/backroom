import SwiftUI

/// What is left on the account and how much work it is enough for, in the title bar, so it is in view whatever the window shows.
/// A click opens the costs.
struct BalanceLine: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var outlook = OutlookModel.shared
    @State private var balance: BalanceInfo?

    var body: some View {
        let provider = store.activeProvider
        let left = balance?.cny.flatMap { outlook.text(balance: $0) }
        let low = Color(hex: colorScheme == .dark ? 0xFF9E5E : 0x2F6FD0)
        Button { openWindow(id: "costs") } label: {
            HStack(spacing: 6) {
                Text(balance.map { "Balance \($0.text)" } ?? provider.name).foregroundStyle(.secondary)
                if let left { Text(left.short).foregroundStyle(left.low ? low : Color.secondary) }
            }
                .ui(12).monospacedDigit().lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .help((left.map { $0.detail + "\n\n" } ?? "") + "Click for what every turn cost, and the comparison with the bill.")
            .task(id: provider.id) {
                balance = nil
                while !Task.isCancelled {
                    if let now = await Balance.fetch(provider) { balance = now }
                    try? await Task.sleep(nanoseconds: 180_000_000_000)
                }
            }
    }
}
