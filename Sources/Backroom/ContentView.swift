import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @State private var alert: String?
    @State private var renaming: RenameTarget?
    @State private var renameText = ""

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
            if let sel = store.selection, let project = store.project(sel.projectID),
               let session = store.session(for: sel) {
                if case .claude = sel, let info = store.info(for: sel) {
                    ImportedView(session: session, info: info, project: project) {
                        alert = store.continueClaude(info, in: project.id)
                    }
                    .id(sel)
                } else {
                    ChatView(session: session, project: project)
                        .id(sel)
                }
            } else {
                ContentUnavailableView("Start a task", systemImage: "square.and.pencil",
                                       description: Text("Pick a project or General on the left."))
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
                case .session(let s, let pid): store.rename(s, in: pid, to: renameText)
                case nil: break
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var sidebar: some View {
        List(selection: $store.selection) {
            ForEach(store.allProjects) { p in
                projectGroup(p)
            }
        }
        .onDeleteCommand {
            guard let sel = store.selection, let s = store.info(for: sel) else { return }
            store.delete(s, in: sel.projectID)
        }
        .navigationSplitViewColumnWidth(min: 210, ideal: 260)
        .safeAreaInset(edge: .top) {
            Button {
                store.newTask(in: AppStore.general.id)
            } label: {
                Label("New Session", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .help("A new conversation not tied to a project (runs in your home folder). Move it to a project later.")
            .padding(.horizontal, 10)
            .padding(.top, 6)
        }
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

    @ViewBuilder
    private func projectGroup(_ p: Project) -> some View {
        let isGeneral = p.id == AppStore.general.id
        DisclosureGroup(isExpanded: Binding(
            get: { store.expanded.contains(p.id) },
            set: { if $0 { store.expanded.insert(p.id); store.refresh(p.id) } else { store.expanded.remove(p.id) } })
        ) {
            if !isGeneral {
                Button {
                    store.newTask(in: p.id)
                } label: {
                    Label("New Task", systemImage: "plus.bubble").foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
            if case .newTask(let pid, let token) = store.selection, pid == p.id {
                Label("New task", systemImage: "bubble.left")
                    .tag(Selection.newTask(project: pid, token: token))
            }
            ForEach(store.conversations(in: p.id)) { s in
                sessionRow(s, in: p)
            }
        } label: {
            Label(p.name, systemImage: isGeneral ? "tray" : "folder")
                .help(p.path)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .modifier(ProjectDrag(enabled: !isGeneral, id: AppStore.dragID(project: p.id)))
                .dropDestination(for: String.self) { items, _ in store.drop(items, onto: p.id) }
                .contextMenu {
                    Button("New Task") { store.newTask(in: p.id) }
                    if !isGeneral {
                        Button("Rename…") { renameText = p.name; renaming = .project(p.id) }
                        Button("Show in Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p.path)
                        }
                        Divider()
                        Button("Remove from list", role: .destructive) { store.removeProject(p.id) }
                    }
                }
        }
    }

    private func sessionRow(_ s: SessionInfo, in p: Project) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).lineLimit(1)
                Text(s.date, format: .relative(presentation: .named))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if s.fromClaude {
                Text("Claude")
                    .font(.caption2)
                    .padding(.horizontal, 4)
                    .background(Capsule().stroke(.secondary.opacity(0.5)))
                    .foregroundStyle(.secondary)
                    .help("From Claude Code. Opens read-only until you continue it.")
            }
        }
        .tag(s.fromClaude ? Selection.claude(project: p.id, file: s.file) : Selection.session(project: p.id, id: s.id))
        .draggable(AppStore.dragID(session: s, in: p.id))
        .contextMenu {
            Menu("Move to") {
                ForEach(store.allProjects.filter { $0.id != p.id }) { dest in
                    Button(dest.name) { alert = store.move(s, from: p.id, to: dest.id) }
                }
            }
            Button("Rename…") { renameText = s.title; renaming = .session(s, p.id) }
            Button(s.fromClaude ? "Hide" : "Delete", role: .destructive) { store.delete(s, in: p.id) }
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
                            Text(project.id == AppStore.general.id ? "New session (General). Runs on \(store.activeProvider.name) in your home folder; move it to a project anytime." : "New task in \(project.name). Runs on \(store.activeProvider.name); nothing goes to Claude.")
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
                Picker("Effort", selection: Binding(get: { store.effort }, set: { store.effort = $0 })) {
                    ForEach(Effort.allCases) { Text($0.label).tag($0).help($0.help) }
                }
                .pickerStyle(.segmented)
                .help(store.effort.help)
                Picker("Provider", selection: Binding(get: { store.activeProvider.id },
                                                      set: { id in if let p = store.providers.first(where: { $0.id == id }) { store.activeProvider = p } })) {
                    ForEach(store.providers) { Text($0.name).tag($0.id) }
                }
                .help("Model provider (edit in Settings)")
                FAQToolbarButton()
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
        session.send(draft, effort: store.effort, provider: provider)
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
            MarkdownView(text: text)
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
    let project: Project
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
                         : "Continuing copies it into \(project.name); the original stays untouched.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Continue with \(store.activeProvider.name)", action: onContinue)
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .navigationTitle(info.title)
        .navigationSubtitle(project.name)
    }
}

struct ProjectDrag: ViewModifier {
    let enabled: Bool
    let id: String
    func body(content: Content) -> some View {
        if enabled { content.draggable(id) } else { content }
    }
}

struct FAQToolbarButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button { openWindow(id: "faq") } label: { Label("FAQ", systemImage: "questionmark.circle") }
            .help("What each Effort does and which models it uses")
    }
}
