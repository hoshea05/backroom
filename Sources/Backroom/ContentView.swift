import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @State private var alert: String?
    @State private var renaming: RenameTarget?
    @State private var renameText = ""
    @State private var confirmDelete: (SessionInfo, UUID)?
    @State private var showClaude = false

    enum RenameTarget: Identifiable {
        case project(UUID)
        case session(SessionInfo, UUID)
        var id: String {
            switch self {
            case .project(let p): return "p" + p.uuidString
            case .session(let s, _): return "s" + s.id
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if let sel = store.selection, case .claude(let file) = sel,
               let info = store.claudeInfo(file), let session = store.session(for: sel) {
                ImportedView(session: session, info: info) { alert = store.continueClaude(info) }
                    .id(sel)
            } else if let sel = store.selection, let pid = sel.projectID, let project = store.project(pid),
               let session = store.session(for: sel) {
                ChatView(session: session, project: project)
                    .id(sel)
            } else {
                ContentUnavailableView("Add a project", systemImage: "folder.badge.plus",
                                       description: Text("Pick a code folder to start."))
            }
        }
        .alert(alert ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK") { alert = nil }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                switch renaming {
                case .project(let id): store.renameProject(id, to: renameText)
                case .session(let s, let pid): store.renameSession(s, in: pid, to: renameText)
                case nil: break
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Move this conversation to the Trash?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let (s, pid) = confirmDelete { store.deleteSession(s, in: pid) }
                confirmDelete = nil
            }
        }
    }

    private var sidebar: some View {
        List(selection: $store.selection) {
            ForEach(store.projects) { p in
                DisclosureGroup(isExpanded: Binding(
                    get: { store.expanded.contains(p.id) },
                    set: { if $0 { store.expanded.insert(p.id); store.refresh(p.id) } else { store.expanded.remove(p.id) } })
                ) {
                    Button {
                        store.newTask(in: p.id)
                    } label: {
                        Label("New Task", systemImage: "plus.bubble")
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    if case .newTask(let pid, let token) = store.selection, pid == p.id {
                        Label("New task", systemImage: "bubble.left")
                            .tag(Selection.newTask(project: pid, token: token))
                    }
                    ForEach(store.sessionLists[p.id] ?? []) { s in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.title).lineLimit(1)
                            Text(s.date, format: .relative(presentation: .named))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .tag(Selection.session(project: p.id, id: s.id))
                        .contextMenu {
                            Button("Rename…") { renameText = s.title; renaming = .session(s, p.id) }
                            Button("Move to Trash…", role: .destructive) { confirmDelete = (s, p.id) }
                        }
                    }
                } label: {
                    Label(p.name, systemImage: "folder")
                        .help(p.path)
                        .contextMenu {
                            Button("New Task") { store.newTask(in: p.id) }
                            Button("Rename…") { renameText = p.name; renaming = .project(p.id) }
                            Button("Move Up") { store.moveProject(p.id, by: -1) }
                            Button("Move Down") { store.moveProject(p.id, by: 1) }
                            Button("Show in Finder") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p.path)
                            }
                            Divider()
                            Button("Remove from list", role: .destructive) { store.removeProject(p.id) }
                        }
                }
            }
            Section {
                DisclosureGroup(isExpanded: $showClaude) {
                    if store.claudeGroups.isEmpty {
                        Text("No conversations found").foregroundStyle(.secondary)
                    }
                    ForEach(store.claudeGroups) { g in
                        DisclosureGroup(isExpanded: Binding(
                            get: { store.claudeExpanded.contains(g.cwd) },
                            set: { if $0 { store.claudeExpanded.insert(g.cwd) } else { store.claudeExpanded.remove(g.cwd) } })
                        ) {
                            ForEach(g.sessions) { s in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title).lineLimit(1)
                                    Text("\(s.date.formatted(.relative(presentation: .named))) · \(ByteCountFormatter.string(fromByteCount: Int64(s.size), countStyle: .file))")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                .tag(Selection.claude(file: s.file))
                            }
                        } label: {
                            Label("\(g.name) (\(g.sessions.count))", systemImage: "clock.arrow.circlepath")
                                .help(g.cwd)
                        }
                    }
                } label: {
                    Label("From Claude Code", systemImage: "square.and.arrow.down")
                }
                .onChange(of: showClaude) { if showClaude { store.loadClaudeConversations() } }
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 250)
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
                            Text("New task in \(project.name). Runs on \(store.activeProvider.name); nothing goes to Claude.")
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
                .onAppear { proxy.scrollTo(session.items.last?.id, anchor: .bottom) }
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
                Picker("Provider", selection: Binding(get: { store.activeProvider.id },
                                                      set: { id in if let p = store.providers.first(where: { $0.id == id }) { store.activeProvider = p } })) {
                    ForEach(store.providers) { Text($0.name).tag($0.id) }
                }
                .help("Model provider (edit in Settings)")
                Button {
                    store.newTask(in: project.id)
                } label: {
                    Label("New Task", systemImage: "square.and.pencil")
                }
                .help("Start a fresh conversation in this project")
            }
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
                    .help("Estimated cost of this conversation since it was opened")
            }
        }
        .padding(12)
    }

    private func send() {
        let provider = store.activeProvider
        if provider.needsKey && !KeyStore.hasKey(provider.keychainService) {
            session.items.append(.note(text: "No API key for \(provider.name). Add it in Settings → Providers."))
            return
        }
        session.send(draft, level: store.slowLevel, thinking: store.thinking, provider: provider)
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

/// A Claude Code conversation shown read-only, with a button to continue it on the active provider.
struct ImportedView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var session: ClaudeSession
    let info: SessionInfo
    let onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(session.items) { ItemView(item: $0) }
                }
                .padding(16)
            }
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("From Claude Code · read-only").bold()
                    Text(info.size > 3_000_000
                         ? "Long conversation (\(ByteCountFormatter.string(fromByteCount: Int64(info.size), countStyle: .file))). Continuing resends its history; a New Task is cheaper."
                         : "Continuing copies it into Backroom; the original stays untouched.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Continue with \(store.activeProvider.name)", action: onContinue)
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .navigationTitle(info.title)
        .navigationSubtitle((info.cwd ?? "").replacingOccurrences(of: Paths.home, with: "~"))
    }
}
