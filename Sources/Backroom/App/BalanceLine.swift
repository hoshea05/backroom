import SwiftUI

/// What is left on the account, in the title bar, so it is in view whatever the window shows.
/// A click opens the costs.
struct BalanceLine: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @State private var balance: BalanceInfo?

    var body: some View {
        let provider = store.activeProvider
        Button { openWindow(id: "costs") } label: {
            Text(balance.map { "Balance \($0.text)" } ?? provider.name)
                .ui(12).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .help("What every turn cost, and the comparison with the bill")
            .task(id: provider.id) {
                balance = nil
                while !Task.isCancelled {
                    if let now = await Balance.fetch(provider) { balance = now }
                    try? await Task.sleep(nanoseconds: 180_000_000_000)
                }
            }
    }
}
