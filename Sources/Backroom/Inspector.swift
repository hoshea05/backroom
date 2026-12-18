import SwiftUI

/// Right-hand info panel, like Claude's: where it runs, balance, session usage, context, outputs.
struct InspectorView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let project: Project
    @State private var balance: BalanceInfo?
    @State private var loadingBalance = false
    @State private var showAllOutputs = false

    private var theme: AppTheme { .of(colorScheme) }
    private var shownBalance: BalanceInfo? { store.isRemote ? store.balanceInfo(for: store.activeProvider) : balance }
    private var shownLoading: Bool { store.isRemote ? store.remoteBalanceLoading : loadingBalance }

    var body: some View {
        let provider = store.activeProvider
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Environment") {
                    // Effort and Mode show in the toolbar and the input bar.
                    row("Folder", URL(fileURLWithPath: project.path).lastPathComponent)
                        .help(project.path.replacingOccurrences(of: store.homePath, with: "~"))
                    row("Provider", provider.name)
                    row("Model", session.effort.worker(provider).replacingOccurrences(of: "[1m]", with: ""))
                }

                section("Usage") {
                    if provider.baseURL.contains("api.deepseek.com") {
                        HStack {
                            Text("Balance").foregroundStyle(.secondary)
                            Spacer()
                            if shownLoading { ProgressView().controlSize(.mini) }
                            Text(shownBalance?.text ?? "–").monospacedDigit()
                            Button { Task { await refreshBalance(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(.borderless).help("Refresh balance")
                        }
                        if let cny = shownBalance?.cny {
                            let eta = UsageLog.eta(balance: cny, sessionCost: session.costCNY,
                                                   activeSeconds: session.activeSeconds,
                                                   pace: store.pace)
                            HStack(alignment: .firstTextBaseline) {
                                Text("Est. runs out in").foregroundStyle(.secondary)
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(eta?.text ?? "–").monospacedDigit()
                                    if let detail = eta?.detail {
                                        Text(detail).ui(12).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .ui(13)
                            .help(eta == nil
                                  ? "Shows after the first completed task (needs a little spend history)."
                                  : "Estimated time until the balance runs out at your recent spend. Display only — no limit is enforced.")
                        }
                    }
                    if session.tokensIn + session.tokensCached + session.tokensOut > 0 {
                        Text("This session").ui(12).foregroundStyle(.secondary).padding(.top, 4)
                        row("Tokens", Self.short(session.tokensIn + session.tokensCached + session.tokensOut))
                        row("Cache hit", cacheHit)
                        row("Cost (est.)", String(format: "¥%.2f", session.costCNY))
                        row("Active", Self.duration(session.activeSeconds))
                    }
                }

                section("Context") {
                    let used = Double(session.contextUsed), limit = Double(max(session.contextWindow, 1))
                    HStack {
                        Text("\(Self.short(used)) / \(Self.short(limit))").monospacedDigit()
                        Spacer()
                        Text(String(format: "%.0f%%", used / limit * 100)).foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(used / limit, 1))
                        .tint(used / limit > 0.7 ? .red : theme.accent)
                    Button {
                        session.compact(effort: session.effort, provider: provider)
                    } label: {
                        Label(session.compacting ? "Compacting…" : "Compact", systemImage: "rectangle.compress.vertical")
                    }
                    .disabled(session.busy || session.sessionID == nil)
                    .help("Summarize the conversation so far to free context (same as /compact)")
                    Picker("Auto-compact at", selection: Binding(get: { store.autoCompactSetting },
                                                                 set: { store.autoCompactSetting = $0 })) {
                        ForEach(AutoCompact.choices, id: \.value) { c in
                            if c.value == "auto" {
                                let l = AutoCompact.autoLimit(window: session.contextWindow, stepsPerTurn: session.stepsPerTurn,
                                                              price: provider.mainPrice)
                                Text("Auto (\(l / 1000)K)").tag(c.value)
                            } else {
                                Text(c.label).tag(c.value)
                            }
                        }
                    }
                    .help("After a turn, compact when the context is over this size. Auto weighs the cost of compacting against what it saves on later steps, kept between 250K and 400K.")
                }

                let processes = session.processes
                if !processes.isEmpty {
                    section("Processes") {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(processes) { p in
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.mini)
                                        Text(p.kind == .background ? "Background" : p.name)
                                            .foregroundStyle(.secondary).lineLimit(1)
                                        Text(p.summary).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 4)
                                        Text(Self.duration(max(0, context.date.timeIntervalSince(p.startedAt))))
                                            .ui(12).foregroundStyle(.secondary).monospacedDigit()
                                        Button { _ = session.stopProcess(p.id) } label: {
                                            Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                                                .frame(width: 20, height: 20)
                                                .background(Circle().fill(.quaternary.opacity(0.5)))
                                                .overlay(Circle().stroke(.quaternary))
                                        }
                                        .buttonStyle(.plain)
                                        .help(p.kind == .background ? "Stop this background task"
                                              : "Stop the running tool (stops this turn)")
                                    }
                                    .ui(13)
                                    .help(processHelp(p))
                                }
                            }
                        }
                    }
                }

                if !session.outputs.isEmpty {
                    section("Outputs") {
                        let all = Array(session.outputs.reversed())
                        ForEach(showAllOutputs ? all : Array(all.prefix(5)), id: \.self) { f in
                            Button {
                                store.openPath(f)
                            } label: {
                                Label(URL(fileURLWithPath: f).lastPathComponent, systemImage: "doc.text")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderless)
                            .help(f)
                            .contextMenu {
                                Button("Show in Finder") {
                                    store.showInFolder(f)
                                }
                            }
                        }
                        if session.outputs.count > 5 {
                            Button(showAllOutputs ? "Show fewer" : "Show all (\(session.outputs.count))") { showAllOutputs.toggle() }
                                .buttonStyle(.borderless).ui(12)
                        }
                    }
                }
            }
            .padding(14)
        }
        .background(theme.inspectorBG)
        .task(id: provider.id) { await refreshBalance() }
        .onChange(of: session.busy) { if !session.busy { Task { await refreshBalance() } } }
    }

    private func processHelp(_ p: RunningProcess) -> String {
        if p.kind == .background {
            return "Background command" + (p.summary.isEmpty ? "" : ": " + p.summary)
                + (p.outputPath.isEmpty ? "" : "\nOutput: " + p.outputPath)
        }
        return p.name + (p.summary.isEmpty ? "" : ": " + p.summary)
    }

    private var cacheHit: String {
        let total = session.tokensIn + session.tokensCached
        return total > 0 ? String(format: "%.0f%%", session.tokensCached / total * 100) : "–"
    }

    private func refreshBalance(force: Bool = false) async {
        if store.isRemote {
            if force || store.balanceInfo(for: store.activeProvider) == nil { store.refreshBalance() }
            return
        }
        loadingBalance = true
        balance = await Balance.fetch(store.activeProvider)
        loadingBalance = false
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).ui(13, .medium).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).multilineTextAlignment(.trailing).lineLimit(2).truncationMode(.middle).monospacedDigit()
        }
        .ui(13)
    }

    static func short(_ n: Double) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", n / 1_000_000)
            : n >= 1_000 ? String(format: "%.1fk", n / 1_000) : String(format: "%.0f", n)
    }

    static func duration(_ s: Double) -> String {
        let m = Int(s) / 60, sec = Int(s) % 60
        return m > 0 ? "\(m)m \(sec)s" : "\(sec)s"
    }
}
