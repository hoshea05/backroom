import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @State private var alert: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selection) {
                Section("Projects") {
                    ForEach(store.projects) { p in
                        Label(p.name, systemImage: "folder")
                            .tag(p.id)
                            .help(p.path)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p.path)
                                }
                                Button("Remove from list", role: .destructive) { store.remove(p) }
                            }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                Button {
                    alert = store.addProject()
                } label: {
                    Label("Add Project", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            if let id = store.selection, let p = store.projects.first(where: { $0.id == id }) {
                ChatView(session: store.session(for: p), project: p)
                    .id(p.id)
            } else {
                ContentUnavailableView("Add a project", systemImage: "folder.badge.plus",
                                       description: Text("Pick a code folder to start."))
            }
        }
        .alert(alert ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK") { alert = nil }
        }
    }
}

struct ChatView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var session: ClaudeSession
    let project: Project
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if session.items.isEmpty {
                            Text(project.lastSessionID == nil
                                 ? "New task in \(project.name). Runs on DeepSeek; nothing goes to Claude."
                                 : "Continues the last task in \(project.name). Use New Task to start fresh.")
                                .foregroundStyle(.secondary)
                                .padding(.top, 40)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(session.items) { item in
                            ItemView(item: item).id(item.id)
                        }
                        if session.busy {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Working…").foregroundStyle(.secondary)
                            }
                            .id("busy")
                        }
                    }
                    .padding(16)
                }
                .onChange(of: session.items.count) {
                    withAnimation { proxy.scrollTo(session.busy ? "busy" : session.items.last?.id, anchor: .bottom) }
                }
            }
            Divider()
            if let req = session.pending.first {
                ApprovalView(request: req, session: session)
            }
            composer
        }
        .navigationTitle(project.name)
        .navigationSubtitle(project.path.replacingOccurrences(of: Paths.home, with: "~"))
        .toolbar {
            ToolbarItemGroup {
                Picker("Slow-cook", selection: Binding(get: { store.slowLevel }, set: { store.slowLevel = $0 })) {
                    ForEach(SlowLevel.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Slow-cook: how many plan/review rounds each task gets")
                Picker("Thinking", selection: Binding(get: { store.thinking }, set: { store.thinking = $0 })) {
                    ForEach(Thinking.allCases) { Text("Think: \($0.rawValue)").tag($0) }
                }
                .help("Model thinking effort")
                Button {
                    store.newTask(for: project)
                } label: {
                    Label("New Task", systemImage: "square.and.pencil")
                }
                .help("Start a fresh conversation")
            }
        }
        .onAppear {
            if session.sessionID == nil { session.sessionID = project.lastSessionID }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Describe the task…  (⌘↩ to send)", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.command) { send(); return .handled }
                    return .ignored
                }
            VStack(alignment: .trailing, spacing: 4) {
                if session.busy {
                    Button("Stop") { session.interrupt() }
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button("Send") { send() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text(String(format: "¥%.2f", session.costCNY))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("DeepSeek cost of this session (estimate, CNY)")
            }
        }
        .padding(12)
    }

    private func send() {
        session.send(draft, level: store.slowLevel, thinking: store.thinking)
        draft = ""
    }
}

struct ItemView: View {
    let item: ChatItem
    @State private var expanded = false

    var body: some View {
        switch item {
        case .user(_, let text):
            Text(text)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
        case .assistant(_, let text):
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool(_, let name, let summary, let result, let isError):
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: result == nil ? "circle.dotted" : (isError ? "xmark.circle" : "checkmark.circle"))
                            .foregroundStyle(result == nil ? Color.secondary : (isError ? Color.red : Color.green))
                        Text(name).bold()
                        Text(summary).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    .font(.system(.callout, design: .monospaced))
                }
                .buttonStyle(.plain)
                if expanded, let result {
                    Text(result)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                }
            }
        case .note(_, let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
    }
}

struct ApprovalView: View {
    let request: PermissionRequest
    @ObservedObject var session: ClaudeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text("Allow \(request.toolName)?").bold()
                if session.pending.count > 1 {
                    Text("(+\(session.pending.count - 1) more)").foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text(request.detail)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            HStack {
                Button("Deny", role: .destructive) { session.answer(request, allow: false) }
                    .keyboardShortcut(.escape, modifiers: [])
                Spacer()
                if !request.suggestions.isEmpty && ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(request.toolName) {
                    Button("Allow all edits this task") { session.answer(request, allow: true, always: true) }
                }
                Button("Allow") { session.answer(request, allow: true) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Form {
            Picker("Default slow-cook level", selection: Binding(get: { store.slowLevel }, set: { store.slowLevel = $0 })) {
                ForEach(SlowLevel.allCases) { Text($0.label).tag($0) }
            }
            Picker("Thinking effort", selection: Binding(get: { store.thinking }, set: { store.thinking = $0 })) {
                ForEach(Thinking.allCases) { Text($0.rawValue).tag($0) }
            }
            LabeledContent("Config folder", value: Paths.configDir.replacingOccurrences(of: Paths.home, with: "~"))
            LabeledContent("Blocked folders", value: "\(Paths.blockedRoots().count) in blocked-paths.txt")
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
        .frame(width: 460)
    }
}
