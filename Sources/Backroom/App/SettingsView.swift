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
            Stepper("and changes at most \(store.partLines) lines", value: Binding(get: { store.partLines }, set: { store.partLines = $0 }), in: 50...1000, step: 25)
            Stepper("and starts at most \(store.partAgents) sub-agent\(store.partAgents == 1 ? "" : "s")", value: Binding(get: { store.partAgents }, set: { store.partAgents = $0 }), in: 0...5)
            Stepper("Wait for me after \(store.aloneMinutes) minutes on its own", value: Binding(get: { store.aloneMinutes }, set: { store.aloneMinutes = $0 }), in: 5...240, step: 5)
            Text("After each stretch Claude checks its own work before it goes on. Time without a changed file counts only towards the last limit. If it does not stop by itself, Backroom stops it. Waiting for you does not count.").font(.caption).foregroundStyle(.secondary)
            Picker("Compact long conversations at", selection: Binding(get: { store.autoCompactSetting }, set: { store.autoCompactSetting = $0 })) {
                ForEach(AutoCompact.choices, id: \.value) { Text($0.label).tag($0.value) }
            }
            .help("After a turn, when the conversation is longer than this. Auto weighs the cost of compacting against what it saves on later steps, between 250K and 400K tokens.")
            Picker("Text size", selection: $textZoom) {
                ForEach(TextZoom.steps, id: \.self) { Text("\(Int(($0 * 100).rounded()))%").tag($0) }
            }
            .help("Same as View → Zoom In (⌘+), Zoom Out (⌘−) and Actual Size (⌘0)")
            Toggle("Allow bypass permissions", isOn: Binding(get: { store.allowBypass }, set: { store.allowBypass = $0 }))
            Text("Adds “Bypass permissions” to the mode menu: everything runs without asking. Blocked folders and deny rules still apply.")
                .font(.caption).foregroundStyle(.secondary)
            if store.activeProvider.canUsePro {
                Toggle("Ask before Triage starts a task on Pro", isOn: $store.askBeforePro)
                Text("A task Triage assigns the Pro model to waits on its card until you pick Start on Main or Start on Pro. Off: it starts on Pro at once.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Config folder", value: Paths.configDir.replacingOccurrences(of: Paths.home, with: "~"))
            LabeledContent("Blocked folders", value: "\(Paths.blockedRoots().count) in blocked-paths.txt")
            Section("Claude Code") {
                Button("Import from Claude Code") {
                    importReport = ClaudeImport.importConfig().joined(separator: "\n")
                }
                .help("Links ~/.claude instructions, subagents, skills and memory. ~/.claude is not changed.")
                if !importReport.isEmpty {
                    Text(importReport).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Open config folder") { NSWorkspace.shared.open(URL(fileURLWithPath: Paths.configDir)) }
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
                        Button("DeepSeek") { selected = store.addProvider(.deepSeek) }
                        Button("Ollama (local)") { selected = store.addProvider(.ollama) }
                        Button("Custom (Anthropic-compatible)") { selected = store.addProvider(.custom()) }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Button {
                        guard let id = selected else { return }
                        store.removeProvider(id)
                        selected = store.providers.first?.id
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
}

struct ProviderEditor: View {
    @EnvironmentObject var store: AppStore
    @Binding var provider: Provider
    @State private var keyStatus = ""
    @State private var keySaved = false
    /// The Keychain item before "Needs an API key" was turned off.
    @State private var formerItem = ""

    /// A key that was saved once is found again.
    private var keychainItem: String {
        if !formerItem.isEmpty { return formerItem }
        return provider.baseURL == Provider.deepSeek.baseURL ? Provider.deepSeek.keychainService : "backroom-\(provider.id.uuidString.prefix(8))"
    }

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
                    .help("Used only for genuinely hard work and hard steps on DeepSeek when set to a different model than Main. Triage's Pro tasks wait for your OK in General.")
                TextField("Fast (subagents)", text: $provider.fastModel)
            }
            Section("API key") {
                Toggle("Needs an API key", isOn: Binding(
                    get: { provider.needsKey },
                    set: { on in
                        if !on { formerItem = provider.keychainService }
                        provider.keychainService = on ? keychainItem : ""
                    }))
                if provider.needsKey {
                    LabeledContent("Keychain item", value: KeyStore.item(provider.keychainService))
                    HStack {
                        Text(keySaved ? "Key saved" : "No key yet")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(keySaved ? "Replace Key…" : "Add Key…") {
                            if let key = KeyPrompt.ask(provider: provider.name) {
                                keyStatus = KeyStore.save(key, service: provider.keychainService)
                                    ? "Saved (\(key.count) characters)" : "Could not save the key"
                                keySaved = store.hasKey(provider)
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
        .onAppear { keySaved = store.hasKey(provider) }
        .onChange(of: provider.keychainService) { keySaved = store.hasKey(provider) }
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
