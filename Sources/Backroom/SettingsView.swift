import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ProviderSettings()
                .tabItem { Label("Providers", systemImage: "server.rack") }
        }
        .frame(width: 620, height: 520)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var store: AppStore
    @AppStorage(TextZoom.key) private var textZoom = 1.0
    @State private var importReport = ""

    var body: some View {
        Form {
            Picker("Stops", selection: Binding(get: { store.effort }, set: { store.effort = $0 })) {
                ForEach(Effort.allCases) { Text($0.label).tag($0) }
            }
            Text(store.effort.help + " Default for new conversations; each conversation remembers its own.").font(.caption).foregroundStyle(.secondary)
            Stepper("One stretch of work takes at most \(store.partMinutes) minutes", value: Binding(get: { store.partMinutes }, set: { store.partMinutes = $0 }), in: 2...60)
                .disabled(store.isRemote)
            Stepper("and changes at most \(store.partLines) lines", value: Binding(get: { store.partLines }, set: { store.partLines = $0 }), in: 50...1000, step: 25)
                .disabled(store.isRemote)
            Stepper("and starts at most \(store.partAgents) sub-agent\(store.partAgents == 1 ? "" : "s")", value: Binding(get: { store.partAgents }, set: { store.partAgents = $0 }), in: 0...5)
                .disabled(store.isRemote)
            Stepper("Wait for me after \(store.aloneMinutes) minutes on its own", value: Binding(get: { store.aloneMinutes }, set: { store.aloneMinutes = $0 }), in: 5...240, step: 5)
                .disabled(store.isRemote)
            Text("After each stretch Claude checks its own work before it goes on. If it does not stop by itself, Backroom stops it. Waiting for you does not count.").font(.caption).foregroundStyle(.secondary)
            Picker("Text size", selection: $textZoom) {
                ForEach(TextZoom.steps, id: \.self) { Text("\(Int(($0 * 100).rounded()))%").tag($0) }
            }
            .help("Same as View → Zoom In (⌘+), Zoom Out (⌘−) and Actual Size (⌘0)")
            Toggle("Allow bypass permissions", isOn: Binding(get: { store.allowBypass }, set: { store.allowBypass = $0 }))
                .disabled(store.isRemote)
            Text("Adds “Bypass permissions” to the mode menu: everything runs without asking. Blocked folders and deny rules still apply."
                 + (store.isRemote ? " Bypass can only be turned on at the terminal itself." : ""))
                .font(.caption).foregroundStyle(.secondary)
            Section("Remote access (Tailscale)") {
                Toggle("Let other machines on Tailscale control this Backroom",
                       isOn: Binding(get: { store.localHostStatus.enabled },
                                     set: { v in Task { await store.setLocalHost(v) } }))
                Text(store.localHostStatusText).font(.caption).foregroundStyle(.secondary)
                Text("Daily spend history is shared with the other Backrooms on Tailscale — it is sent to a terminal you control, and offered to other machines while this toggle is on — so the balance ETA is one combined estimate.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Config folder", value: store.configDirPath.replacingOccurrences(of: store.homePath, with: "~"))
            LabeledContent("Blocked folders", value: "\(store.blockedFolderCount) in blocked-paths.txt")
            Section("Claude Code") {
                Button("Import from Claude Code") {
                    Task { importReport = (await store.importClaudeConfig()).joined(separator: "\n") }
                }
                .help("Links ~/.claude instructions, subagents, skills and memory. ~/.claude is not changed.")
                if !importReport.isEmpty {
                    Text(importReport).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Open config folder") { store.openConfigFolder() }
                Button("Edit blocked folders") { store.editBlocked() }
            }
        }
        .padding(20)
    }
}

struct ProviderSettings: View {
    @EnvironmentObject var store: AppStore
    @State private var selected: Provider.ID?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    ForEach(store.providers) { p in
                        HStack {
                            Text(p.name)
                            Spacer()
                            if p.id == store.activeProvider.id {
                                Text("Active").font(.caption).foregroundStyle(.green)
                            }
                        }
                        .tag(p.id)
                    }
                }
                HStack {
                    Menu {
                        Button("DeepSeek") { add("deepseek") }
                        Button("Ollama (local)") { add("ollama") }
                        Button("Custom (Anthropic-compatible)") { add("custom") }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Button {
                        guard let id = selected, store.providers.count > 1 else { return }
                        Task {
                            if await store.removeProvider(id) { selected = store.providers.first(where: { $0.id != id })?.id }
                        }
                    } label: { Image(systemName: "minus") }
                    .buttonStyle(.borderless)
                    .disabled(store.providers.count <= 1)
                    Spacer()
                }
                .padding(6)
            }
            .frame(minWidth: 170, maxWidth: 200)

            if let p = store.providers.first(where: { $0.id == selected }) {
                ProviderEditor(provider: Binding(
                    get: { store.providers.first { $0.id == p.id } ?? p },
                    set: { store.setProvider($0) }))
                    .id(p.id)
            } else {
                Text("Select a provider").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { selected = selected ?? store.activeProvider.id }
    }

    private func add(_ kind: String) {
        Task {
            if let id = await store.addProvider(kind) { selected = id }
        }
    }
}

struct ProviderEditor: View {
    @EnvironmentObject var store: AppStore
    @Binding var provider: Provider
    @State private var keyStatus = ""
    @State private var keySaved = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $provider.name)
                TextField("Base URL", text: $provider.baseURL)
                    .help("Anthropic-compatible endpoint. DeepSeek: https://api.deepseek.com/anthropic · Ollama: http://localhost:11434")
            }
            Section("Models") {
                TextField("Main", text: $provider.mainModel)
                TextField("Pro (optional)", text: $provider.proModel)
                TextField("Fast (subagents)", text: $provider.fastModel)
            }
            Section("API key") {
                Toggle("Needs an API key", isOn: Binding(
                    get: { provider.needsKey },
                    set: { provider.keychainService = $0 ? "backroom-\(provider.id.uuidString.prefix(8))" : "" }))
                if provider.needsKey {
                    LabeledContent("Keychain item", value: provider.keychainService)
                    HStack {
                        Text(keySaved ? "Key saved" : "No key yet")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(keySaved ? "Replace Key…" : "Add Key…") {
                            if let key = KeyPrompt.ask(provider: provider.name) {
                                let prov = provider
                                Task {
                                    keyStatus = await store.saveKey(prov, key)
                                    keySaved = await store.providerHasKey(prov)
                                }
                            }
                        }
                    }
                    if !keyStatus.isEmpty { Text(keyStatus).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section("Prices per 1M tokens (for the cost estimate)") {
                priceRow("Main", $provider.mainPrice)
                priceRow("Pro", $provider.proPrice)
                Toggle("Half price off-peak (DeepSeek hours)", isOn: $provider.offPeakHalfPrice)
            }
            HStack {
                Spacer()
                Button("Use this provider") { store.activeProvider = provider }
                    .disabled(provider.id == store.activeProvider.id)
            }
        }
        .formStyle(.grouped)
        .onChange(of: provider) { store.saveProviders() }
        .task(id: provider.id) { keySaved = await store.providerHasKey(provider) }
        .onChange(of: provider.keychainService) { _, _ in Task { keySaved = await store.providerHasKey(provider) } }
    }

    private func priceRow(_ label: String, _ price: Binding<Provider.Price>) -> some View {
        HStack {
            Text(label).frame(width: 40, alignment: .leading)
            TextField("Input", value: price.input, format: .number)
            TextField("Cached", value: price.cacheHit, format: .number)
            TextField("Output", value: price.output, format: .number)
        }
        .textFieldStyle(.roundedBorder)
    }
}

import AppKit

/// Native secure prompt; SwiftUI SecureField in a grouped Form does not update reliably.
enum KeyPrompt {
    @MainActor
    static func ask(provider: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "API key for \(provider)"
        alert.informativeText = "Paste the key. It is stored in your login Keychain."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }
}
