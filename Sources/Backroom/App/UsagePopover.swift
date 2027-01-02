import SwiftUI

/// What opens under the balance: how long the money lasts, how full the conversation is, and which
/// threads cost the most this week. Every single turn is in the window behind **See all**.
struct UsagePopover: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    let balance: BalanceInfo?
    let left: Outlook.Text?
    @State var week: UsageWeek? = nil

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        let provider = store.activeProvider
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(provider.name).ui(12).foregroundStyle(.secondary)
                    if provider.offPeakHalfPrice { RateBadge() }
                    Spacer()
                    Button { dismiss(); openWindow(id: "costs") } label: {
                        HStack(spacing: 4) { Text("See all"); Image(systemName: "arrow.right").ui(10, .medium) }.ui(12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Every turn with its cost, and the comparison with the bill")
                }
                if let balance {
                    HStack(alignment: .firstTextBaseline) {
                        Text(balance.text).ui(20, .semibold).monospacedDigit()
                        Spacer()
                        if let left {
                            Text(left.short).ui(13).monospacedDigit()
                                .foregroundStyle(left.low ? TaskDot.color(.needsYou, theme: theme) : .secondary)
                                .help(left.detail)
                        }
                    }
                    if let left {
                        Text(left.note).ui(11).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).help(left.detail)
                    }
                }
            }
            if let session = store.usageSession {
                Divider()
                ConversationUsage(session: session, provider: provider, bar: theme.dark ? theme.accent : Color(hex: 0x2F6FD0))
            }
            if let week, !week.top.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Threads that cost the most")
                        Spacer()
                        Text("7 days, \(CostsView.money(week.total))").monospacedDigit()
                    }
                    .ui(12).foregroundStyle(.secondary).padding(.bottom, 4)
                    ForEach(week.top) { item in
                        ThreadCost(item: item, share: item.cost / week.total) {
                            dismiss()
                            week.open(item, in: store)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .foregroundStyle(theme.text)
        .task {
            let now = Date()
            let records = await Task.detached {
                TurnLog.read(from: now.addingTimeInterval(-7 * 86400), to: now.addingTimeInterval(60))
            }.value
            week = UsageWeek(records, store: store)
        }
    }
}

/// How full the conversation in front is, and what it used.
private struct ConversationUsage: View {
    @ObservedObject var session: ClaudeSession
    let provider: Provider
    let bar: Color

    var body: some View {
        let used = Double(session.contextUsed), limit = Double(max(session.contextWindow, 1))
        let share = min(used / limit, 1)
        let tokens = session.tokensIn + session.tokensCached + session.tokensOut
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("This conversation").ui(13)
                Spacer()
                Text("\(CostsView.count(used)) of \(CostsView.count(limit))").ui(12).foregroundStyle(.secondary)
                Text("\(Int((share * 100).rounded()))%").ui(13, .medium)
            }
            .monospacedDigit()
            GeometryReader { geo in
                Capsule().fill(Color.primary.opacity(0.10))
                    .overlay(alignment: .leading) {
                        Capsule().fill(share > 0.7 ? Color.red : bar).frame(width: max(used > 0 ? 5 : 0, geo.size.width * share))
                    }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.shownModel(provider)).lineLimit(1).truncationMode(.middle)
                    if tokens > 0 {
                        Text("\(CostsView.money(session.costCNY)), \(CostsView.count(tokens)) tokens\(cached)")
                            .lineLimit(1).monospacedDigit()
                            .help("An estimate from the prices in Settings. Cached tokens cost far less.")
                    }
                }
                .ui(12).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(session.compacting ? "Compacting…" : "Compact") {
                    session.compact(effort: session.effort, provider: provider)
                }
                .controlSize(.small)
                .disabled(session.busy || session.sessionID == nil)
                .help("Summarize the conversation so far, so each step costs less (same as /compact)")
            }
        }
    }

    private var cached: String {
        let read = session.tokensIn + session.tokensCached
        return read > 0 ? String(format: ", %.0f%% cached", session.tokensCached / read * 100) : ""
    }
}

private struct ThreadCost: View {
    let item: UsageWeek.Item
    let share: Double
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Text(item.title).ui(13).lineLimit(1)
                Spacer(minLength: 8)
                Text("\(CostsView.money(item.cost)) · \(Int((share * 100).rounded()))%")
                    .ui(12).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering && item.place != nil ? Color.primary.opacity(0.06) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .allowsHitTesting(item.place != nil)
        .onHover { hovering = $0 }
        .help(item.project.map { "\($0): \(item.title)" } ?? item.title)
    }
}

/// What the last days cost, by thread.
@MainActor
struct UsageWeek {
    enum Place: Equatable { case chat(UUID), at(Selection) }
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let project: String?
        /// Where a click goes; nil = it cannot be opened.
        let place: Place?
        var cost: Double
    }
    private(set) var total = 0.0
    private(set) var top: [Item] = []

    init(_ records: [TurnRecord], store: AppStore, most: Int = 5) {
        var tasks: [String: WorkTask] = [:]
        for t in store.allTasks { for c in t.conversations { tasks[c.id] = t } }
        var items: [String: Item] = [:]
        for r in records {
            total += r.cost
            let item = Self.item(r, task: r.session.flatMap { tasks[$0] }, store: store)
            items[item.id, default: item].cost += r.cost
        }
        top = Array(items.values.filter { $0.cost > 0 }.sorted { ($0.cost, $1.id) > ($1.cost, $0.id) }.prefix(most))
    }

    private static func item(_ r: TurnRecord, task: WorkTask?, store: AppStore) -> Item {
        let project = r.project.flatMap(store.project)
        if r.kind == .incognito { return Item(id: "incognito", title: "Incognito sessions", project: nil, place: nil, cost: 0) }
        if let t = task { return Item(id: t.id.uuidString, title: t.title, project: project?.name, place: .at(.task(project: t.projectID, id: t.id)), cost: 0) }
        guard let id = r.session else { return Item(id: "other", title: "Backroom’s own small calls", project: nil, place: nil, cost: 0) }
        if let p = store.projects.first(where: { $0.triageSession == id }) {
            return Item(id: "triage" + p.id.uuidString, title: "Triage, \(p.name)", project: p.name, place: .chat(p.id), cost: 0)
        }
        if let p = project, let s = store.sessionLists[p.id]?.first(where: { $0.id == id }) {
            return Item(id: id, title: s.title, project: p.name, place: .at(.session(project: p.id, id: id)), cost: 0)
        }
        // Gone, or its project's list has not been read yet: together, by project.
        return Item(id: "past" + (project?.id.uuidString ?? ""), title: project.map { "Other conversations, \($0.name)" } ?? "Other conversations",
                    project: project?.name, place: nil, cost: 0)
    }

    func open(_ item: Item, in store: AppStore) {
        switch item.place {
        case .chat(let id): store.openChat(id)
        case .at(let place): store.selection = place
        case nil: break
        }
    }
}
