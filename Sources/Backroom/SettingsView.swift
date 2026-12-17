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
    @AppStorage("allowBypass") private var allowBypass = false
    @AppStorage(ClaudeSession.checkpointKey) private var checkpointSteps = 25
    @AppStorage(TextZoom.key) private var textZoom = 1.0
    @State private var importReport = ""

    var body: some View {
        Form {
            Picker("Effort", selection: Binding(get: { store.effort }, set: { store.effort = $0 })) {
                ForEach(Effort.allCases) { Text($0.label).tag($0) }
            }
            Text(store.effort.help).font(.caption).foregroundStyle(.secondary)
            Picker("Text size", selection: $textZoom) {
                ForEach(TextZoom.steps, id: \.self) { Text("\(Int(($0 * 100).rounded()))%").tag($0) }
            }
            .help("Same as View → Zoom In (⌘+), Zoom Out (⌘−) and Actual Size (⌘0)")
            Picker("Pause to check in after", selection: $checkpointSteps) {
                Text("Off").tag(0)
                ForEach([15, 25, 40, 60], id: \.self) { Text("\($0) steps").tag($0) }
            }
            Text("A long turn stops after this many model steps and asks Continue, or type a correction. Each step costs about the same thinking, so this caps runaway turns.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Allow bypass permissions", isOn: $allowBypass)
            Text("Adds “Bypass permissions” to the mode menu: everything runs without asking. Blocked folders and deny rules still apply.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Config folder", value: Paths.configDir.replacingOccurrences(of: Paths.home, with: "~"))
            LabeledContent("Blocked folders", value: "\(Paths.blockedRoots().count) in blocked-paths.txt")
            Section("Claude Code") {
                Button("Import from Claude Code") { importReport = ClaudeImport.importConfig().joined(separator: "\n") }
                    .help("Links ~/.claude instructions, subagents, skills and memory. ~/.claude is not changed.")
                if !importReport.isEmpty {
                    Text(importReport).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Open config folder") { NSWorkspace.shared.open(URL(fileURLWithPath: Paths.configDir)) }
                Button("Edit blocked folders") {
                    if !FileManager.default.fileExists(atPath: Paths.blockedFile) {
                        FileManager.default.createFile(atPath: Paths.blockedFile,
                                                       contents: Data("# One folder per line. Backroom never runs inside these.\n".utf8))
                    }
                    NSWorkspace.shared.open(URL(fileURLWithPath: Paths.blockedFile))
                }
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
                        Button("DeepSeek") { add(.deepSeek) }
                        Button("Ollama (local)") { add(.ollama) }
                        Button("Custom (Anthropic-compatible)") { add(.custom()) }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Button {
                        if let id = selected, store.providers.count > 1 {
                            store.providers.removeAll { $0.id == id }
                            store.saveProviders()
                            selected = store.providers.first?.id
                        }
                    } label: { Image(systemName: "minus") }
                    .buttonStyle(.borderless)
                    .disabled(store.providers.count <= 1)
                    Spacer()
                }
                .padding(6)
            }
            .frame(minWidth: 170, maxWidth: 200)

            if let i = store.providers.firstIndex(where: { $0.id == selected }) {
                ProviderEditor(provider: $store.providers[i])
                    .id(store.providers[i].id)
            } else {
                Text("Select a provider").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { selected = selected ?? store.activeProvider.id }
    }

    private func add(_ template: Provider) {
        var p = template
        p.id = UUID()
        store.providers.append(p)
        store.saveProviders()
        selected = p.id
    }
}

struct ProviderEditor: View {
    @EnvironmentObject var store: AppStore
    @Binding var provider: Provider
    @State private var keyStatus = ""

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $provider.name)
                TextField("Base URL", text: $provider.baseURL)
                    .help("Anthropic-compatible endpoint. DeepSeek: https://api.deepseek.com/anthropic · Ollama: http://localhost:11434")
            }
            Section("Models") {
                TextField("Main", text: $provider.mainModel)
                TextField("Pro (plans, verdicts)", text: $provider.proModel)
                TextField("Fast (subagents)", text: $provider.fastModel)
            }
            Section("API key") {
                Toggle("Needs an API key", isOn: Binding(
                    get: { provider.needsKey },
                    set: { provider.keychainService = $0 ? "backroom-\(provider.id.uuidString.prefix(8))" : "" }))
                if provider.needsKey {
                    LabeledContent("Keychain item", value: provider.keychainService)
                    HStack {
                        Text(KeyStore.hasKey(provider.keychainService) ? "Key saved" : "No key yet")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(KeyStore.hasKey(provider.keychainService) ? "Replace Key…" : "Add Key…") {
                            if let key = KeyPrompt.ask(provider: provider.name) {
                                keyStatus = KeyStore.save(key, service: provider.keychainService)
                                    ? "Saved (\(key.count) characters)" : "Could not save the key"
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
