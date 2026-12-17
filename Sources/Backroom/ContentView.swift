import UniformTypeIdentifiers
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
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

    private var theme: AppTheme { .of(colorScheme) }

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
        .background(WindowTheme(theme: theme))
        .tint(theme.accent)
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
        .scrollContentBackground(.hidden)
        .background(theme.sidebarBG)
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
            set: { open in
                // Load the list before the rows appear, and skip the row animation: changing the
                // rows while they slide in drew old and new rows on top of each other.
                if open { store.refresh(p.id) }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    if open { store.expanded.insert(p.id) } else { store.expanded.remove(p.id) }
                }
            })
        ) {
            if case .newTask(let pid, let token) = store.selection, pid == p.id {
                Label("New session", systemImage: "bubble.left")
                    .tag(Selection.newTask(project: pid, token: token))
            }
            ForEach(store.conversations(in: p.id)) { s in
                sessionRow(s, in: p)
            }
        } label: {
            ProjectHeader(project: p, isGeneral: isGeneral) { store.newTask(in: p.id) }
                .help(p.path)
                .contentShape(Rectangle())
                .modifier(ProjectDrag(enabled: !isGeneral, id: AppStore.dragID(project: p.id)))
                .dropDestination(for: String.self) { items, _ in store.drop(items, onto: p.id) }
                .contextMenu {
                    Button("New Session") { store.newTask(in: p.id) }
                    Button("Summarize All Titles") { store.summarizeAll(in: p.id) }
                        .help("Give every conversation without a name of its own a short title")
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
            if store.titling.contains(s.id) { ProgressView().controlSize(.mini) }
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
            Button("Summarize Title") { store.summarizeTitle(s, in: p.id) }
            Button(s.fromClaude ? "Hide" : "Delete", role: .destructive) { store.delete(s, in: p.id) }
        }
    }
}

struct ChatView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let project: Project
    @State private var draft = ""
    @State private var inputHeight: CGFloat = 30
    @State private var attachments: [Attachment] = []
    @State private var focusToken = UUID()
    @State private var slashIndex = 0
    @State private var metrics = ScrollMetricsBox()
    @State private var showJumpToBottom = false
    @AppStorage("showInspector") private var showInspector = true

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if session.loading {
                            LoadingConversation()
                        } else if session.items.isEmpty {
                            Text(project.id == AppStore.general.id ? "New session (General). Runs on \(store.activeProvider.name) in your home folder; move it to a project anytime." : "New session in \(project.name). Runs on \(store.activeProvider.name); nothing goes to Claude.")
                                .foregroundStyle(.secondary)
                                .padding(.top, 40)
                                .frame(maxWidth: .infinity)
                        }
                        let blocks = DisplayBlock.group(session.items)
                        ForEach(blocks) { block in
                            switch block {
                            case .single(let item): ItemView(item: item).id(item.id)
                            case .tools(let id, let items):
                                ToolGroupView(items: items, live: session.busy && block.id == blocks.last?.id)
                                    .id(id)
                            }
                        }
                        if session.busy {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Working…").foregroundStyle(.secondary)
                            }
                        }
                        // Fixed anchor: the last item may sit inside a folded group with no id of its own.
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(16)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ChatMetricsKey.self,
                                               value: ChatMetrics(topY: g.frame(in: .named("chat")).minY,
                                                                  height: g.size.height))
                    })
                }
                .coordinateSpace(name: "chat")
                .defaultScrollAnchor(.bottom)
                .background(GeometryReader { geo in
                    Color.clear
                        .onAppear { metrics.viewport = geo.size.height }
                        .onChange(of: geo.size) { _, s in
                            metrics.viewport = s.height
                            updateJumpToBottom()
                        }
                })
                .onPreferenceChange(ChatMetricsKey.self) { m in
                    metrics.topY = m.topY
                    metrics.height = m.height
                    updateJumpToBottom()
                }
                .overlay(alignment: .bottomTrailing) {
                    if showJumpToBottom {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("bottom", anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(theme.accent)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(theme.dark ? Color(hex: 0x1B2542) : Color.white))
                                .overlay(Circle().stroke(theme.dark ? Color.white.opacity(0.22) : Color.black.opacity(0.12)))
                                .shadow(color: .black.opacity(theme.dark ? 0.35 : 0.18), radius: 8, y: 3)
                        }
                        .buttonStyle(.plain)
                        .help("Jump to the newest message")
                        .padding(.trailing, 18)
                        .padding(.bottom, 10)
                        .transition(.opacity)
                    }
                }
                // Follow the reply while it streams (text grows in place, so count alone misses it).
                .onReceive(session.$items) { _ in
                    if session.busy { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
                .onChange(of: session.busy) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.loading) { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onAppear { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
                // Moving the window to another display changes the scroll view's geometry/backing;
                // macOS then nudges the offset up a little, so pin it back to the newest message.
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { _ in pinBottom(proxy) }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeBackingPropertiesNotification)) { _ in pinBottom(proxy) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in pinBottom(proxy) }
            }
            Divider()
            if let req = session.pending.first {
                if req.toolName == "AskUserQuestion" {
                    QuestionView(request: req, session: session).id(req.id)
                } else {
                    ApprovalView(request: req, session: session)
                }
            }
            composer
        }
        .background(ThemedBackground(theme: theme))
        .inspector(isPresented: $showInspector) {
            InspectorView(session: session, project: project)
                .inspectorColumnWidth(min: 220, ideal: 260, max: 340)
        }
        .onAppear {
            draft = session.draft
            attachments = session.draftAttachments
            // Focus the input for a new task; leave keyboard focus in the sidebar when browsing.
            if session.sessionID == nil { focusToken = UUID() }
        }
        .onDisappear {
            session.draft = draft
            session.draftAttachments = attachments
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil, perform: handleDrop)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            NSApp.dockTile.badgeLabel = nil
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
                    Label("New Session", systemImage: "square.and.pencil")
                }
                .help("Start a fresh conversation in this project")
                Button {
                    showInspector.toggle()
                } label: {
                    Label("Info", systemImage: "sidebar.right")
                }
                .help("Show or hide the info panel")
            }
        }
    }

    private var suggestions: [String] { SlashCommands.suggestions(for: draft) }

    /// Show the jump-to-bottom arrow once the newest message is well below the viewport.
    private func updateJumpToBottom() {
        let should = metrics.distanceFromBottom > 260
        if should != showJumpToBottom {
            withAnimation(.easeOut(duration: 0.15)) { showJumpToBottom = should }
        }
    }

    /// Re-pin the chat to the newest message after the window moves to another display
    /// (a second pass while macOS finishes re-laying out the scroll view).
    private func pinBottom(_ proxy: ScrollViewProxy) {
        for delay in [0.0, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { i, cmd in
                        Button {
                            draft = "/" + cmd + " "
                            focusToken = UUID()
                        } label: {
                            HStack {
                                Text("/" + cmd).font(.system(.body, design: .monospaced))
                                Text(SlashCommands.descriptions[cmd] ?? "").foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(i == 0 ? Color.accentColor.opacity(0.15) : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }
            if !attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { a in
                            ZStack(alignment: .topTrailing) {
                                if a.isImage, let img = a.thumbnail {
                                    Image(nsImage: img).resizable().scaledToFill()
                                        .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 6))
                                } else {
                                    VStack(spacing: 2) {
                                        if let icon = a.thumbnail { Image(nsImage: icon).resizable().frame(width: 32, height: 32) }
                                        Text(a.name).font(.caption2).lineLimit(1).truncationMode(.middle)
                                    }
                                    .frame(width: 88, height: 64)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                                }
                                Button { attachments.removeAll { $0.id == a.id } } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                                }
                                .buttonStyle(.plain).padding(2)
                            }
                            .help(a.name)
                        }
                    }
                }
            }
            VStack(spacing: 4) {
                ZStack(alignment: .topLeading) {
                    ComposerField(text: $draft, height: $inputHeight, focusToken: focusToken,
                                  textColor: NSColor(theme.composerText),
                                  onSend: send,
                                  onAttach: { attachments.append($0) },
                                  onEscape: { if session.busy && session.pending.isEmpty { session.interrupt() } })
                        .frame(height: inputHeight)
                    if draft.isEmpty {
                        Text("Message…   ⇧↩ new line · / commands")
                            .foregroundStyle(theme.placeholder)
                            .padding(.leading, 9).padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                }
                HStack(spacing: 10) {
                    Button { pickFiles() } label: {
                        Image(systemName: "paperclip").font(.system(size: 14, weight: .medium))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Attach files or images (or drop / paste them)")
                    Spacer()
                    ModeChip(session: session)
                    if session.busy {
                        Button { session.interrupt() } label: {
                            Image(systemName: "stop.circle.fill").font(.system(size: 24))
                        }
                        .buttonStyle(.plain)
                        .help("Stop (Esc)")
                    } else {
                        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
                        Button { send() } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(empty ? theme.secondary.opacity(0.5) : theme.accent)
                        .disabled(empty)
                        .help("Send (Return)")
                    }
                }
            }
            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 6)
            .background(RoundedRectangle(cornerRadius: theme.composerRadius).fill(theme.composerFill))
            .overlay(RoundedRectangle(cornerRadius: theme.composerRadius).stroke(theme.composerBorder))
        }
        .padding(12)
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: project.path)
        guard panel.runModal() == .OK else { return }
        attachments += panel.urls.compactMap(Attachment.from(url:))
        focusToken = UUID()
    }

    /// Drop anywhere in the conversation: files, folders, images (incl. screenshot thumbnails).
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, let att = Attachment.from(url: url) else { return }
                    DispatchQueue.main.async { attachments.append(att) }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let img = NSImage(data: data),
                          let att = ComposerField.Coordinator.attachment(img, name: "Dropped image") else { return }
                    DispatchQueue.main.async { attachments.append(att) }
                }
            }
        }
        return true
    }

    private func send() {
        // Return with the slash menu open picks the first command.
        if let first = suggestions.first, draft != "/" + first,
           first.lowercased().hasPrefix(draft.dropFirst().lowercased()) {
            draft = "/" + first + " "
            return
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "/clear" { draft = ""; store.newTask(in: project.id); return }
        guard !text.isEmpty || !attachments.isEmpty, !session.busy, !session.loading else { return }
        let provider = store.activeProvider
        if provider.needsKey && !KeyStore.hasKey(provider.keychainService) {
            session.items.append(.note(text: "No API key for \(provider.name). Add it in Settings → Providers."))
            return
        }
        session.send(text, images: attachments, effort: store.effort, provider: provider)
        draft = ""
        attachments = []
    }
}

struct ItemView: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: ChatItem
    @State private var expanded = false

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        switch item {
        case .user(_, let text, let images, let files):
            VStack(alignment: .leading, spacing: 8) {
                if !images.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, d in
                            if let img = NSImage(data: d) {
                                Image(nsImage: img).resizable().scaledToFit()
                                    .frame(maxWidth: 240, maxHeight: 180)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .onTapGesture(count: 2) { QuickLook.open(d) }
                                    .help("Double-click to open")
                            }
                        }
                    }
                }
                if !files.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(files, id: \.self) { f in
                            Label(URL(fileURLWithPath: f).lastPathComponent, systemImage: "doc")
                                .font(.caption)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(Capsule().fill(.quaternary.opacity(0.6)))
                                .help(f)
                        }
                    }
                }
                if !text.isEmpty { Text(text).textSelection(.enabled) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(theme.userBubble))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.userBubbleBorder))
        case .assistant(_, let text):
            VStack(alignment: .leading, spacing: 4) {
                MarkdownView(text: text)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: { Label("Copy", systemImage: "doc.on.doc").font(.caption) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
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
        case .thinking(_, let text, let seconds):
            ThinkingView(text: text, seconds: seconds)
        case .note(_, let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(theme.accent)
                .textSelection(.enabled)
        }
    }
}

struct ApprovalView: View {
    @Environment(\.colorScheme) private var colorScheme
    let request: PermissionRequest
    @ObservedObject var session: ClaudeSession

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: request.toolName == "ExitPlanMode" ? "list.bullet.clipboard.fill" : "hand.raised.fill")
                    .foregroundStyle(theme.accent)
                Text(request.toolName == "ExitPlanMode" ? "Approve this plan?" : "Allow \(request.toolName)?").bold()
                if session.pending.count > 1 {
                    Text("(+\(session.pending.count - 1) more)").foregroundStyle(.secondary)
                }
                if !request.reason.isEmpty {
                    Text("· " + request.reason).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ScrollView {
                if request.toolName == "ExitPlanMode" {
                    MarkdownView(text: request.detail)
                } else {
                    Text(request.detail)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: request.toolName == "ExitPlanMode" ? 360 : 180)
            HStack {
                Button(request.toolName == "ExitPlanMode" ? "Keep planning" : "Deny", role: .destructive) { session.answer(request, allow: false) }
                Spacer()
                if !request.suggestions.isEmpty && ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(request.toolName) {
                    Button("Allow all edits this task") { session.answer(request, allow: true, always: true) }
                }
                Button { session.answer(request, allow: true) } label: {
                    Text(request.toolName == "ExitPlanMode" ? "Approve" : "Allow")
                        .foregroundStyle(theme.sendIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
            }
        }
        .padding(12)
        .background(theme.cardFill)
        .overlay(alignment: .top) { Rectangle().fill(theme.accent).frame(height: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(theme.cardBorder).frame(height: 1) }
    }
}

/// Claude Code's AskUserQuestion: pick answers instead of Allow / Deny (shown in every mode).
struct QuestionView: View {
    @Environment(\.colorScheme) private var colorScheme
    let request: PermissionRequest
    @ObservedObject var session: ClaudeSession
    @State private var picks: [Int: Set<String>] = [:]
    @State private var others: [Int: String] = [:]

    private var theme: AppTheme { .of(colorScheme) }
    private var questions: [AskQuestion] { AskUserQuestion.parse(request.input) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(theme.accent)
                Text("Claude has a question").bold()
                if session.pending.count > 1 {
                    Text("(+\(session.pending.count - 1) more)").foregroundStyle(.secondary)
                }
            }
            if questions.isEmpty {
                Text(request.detail).font(.system(.caption, design: .monospaced))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(questions) { q in
                        VStack(alignment: .leading, spacing: 6) {
                            if !q.header.isEmpty {
                                Text(q.header.uppercased()).font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(q.text).font(.callout).bold().fixedSize(horizontal: false, vertical: true)
                            if q.multiSelect {
                                Text("Pick one or more").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(q.options) { opt in optionRow(q, opt) }
                            TextField("Other answer…", text: Binding(
                                get: { others[q.id] ?? "" },
                                set: { v in
                                    others[q.id] = v
                                    if !v.trimmingCharacters(in: .whitespaces).isEmpty { picks[q.id] = [] }
                                }))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Button("Skip") { session.skipQuestion(request) }
                Spacer()
                Button { submit() } label: {
                    Text("Send answer").foregroundStyle(theme.sendIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .disabled(!answeredAll)
            }
        }
        .padding(12)
        .background(theme.cardFill)
        .overlay(alignment: .top) { Rectangle().fill(theme.accent).frame(height: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(theme.cardBorder).frame(height: 1) }
    }

    private func optionRow(_ q: AskQuestion, _ opt: AskQuestion.Option) -> some View {
        let chosen = picks[q.id]?.contains(opt.label) ?? false
        return Button {
            var set = picks[q.id] ?? []
            if q.multiSelect {
                if chosen { set.remove(opt.label) } else { set.insert(opt.label) }
            } else {
                set = chosen ? [] : [opt.label]
            }
            picks[q.id] = set
            if !set.isEmpty { others[q.id] = "" }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: q.multiSelect
                      ? (chosen ? "checkmark.square.fill" : "square")
                      : (chosen ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(chosen ? theme.accent : theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(opt.label)
                    if !opt.detail.isEmpty {
                        Text(opt.detail).font(.caption).foregroundStyle(theme.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(chosen ? theme.optionSelBG : theme.optionBG))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(chosen ? theme.optionSelBorder : theme.optionBorder))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var answerValues: [String: String] {
        var out: [String: String] = [:]
        for q in questions {
            let other = (others[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !other.isEmpty { out[q.text] = other; continue }
            let picked = q.options.map(\.label).filter { picks[q.id]?.contains($0) == true }
            if !picked.isEmpty { out[q.text] = picked.joined(separator: ", ") }
        }
        return out
    }

    private var answeredAll: Bool {
        !questions.isEmpty && questions.allSatisfy { q in
            let other = (others[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !other.isEmpty || !(picks[q.id]?.isEmpty ?? true)
        }
    }

    private func submit() {
        session.answerQuestion(request, answers: answerValues)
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
                    if session.loading { LoadingConversation() }
                    ForEach(session.items) { ItemView(item: $0) }
                }
                .padding(16)
            }
            .defaultScrollAnchor(.bottom)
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

/// Project row: name on the left, a + on hover (like the Claude app) for a new session in it.
struct ProjectHeader: View {
    let project: Project
    let isGeneral: Bool
    let onNew: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 4) {
            Label(project.name, systemImage: isGeneral ? "tray" : "folder")
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(action: onNew) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .opacity(hover ? 1 : 0)
            .help("New session in \(project.name)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hover = $0 }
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

/// Shown while a long conversation is read from disk.
struct LoadingConversation: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading conversation…").foregroundStyle(.secondary)
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity)
    }
}

/// Claude-style permission mode picker: title, description, checkmark.
struct ModeChip: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    @AppStorage("allowBypass") private var allowBypass = false
    @State private var open = false

    private var theme: AppTheme { .of(colorScheme) }
    private var modes: [PermissionMode] {
        [.auto, .manual, .acceptEdits, .plan] + (allowBypass ? [.bypass] : [])
    }

    var body: some View {
        let bypass = session.mode == .bypass
        Button { open.toggle() } label: {
            Text(session.mode.label)
                .font(.callout)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(bypass ? theme.chipBG : Color.primary.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(bypass ? theme.chipBorder : Color.clear))
                .foregroundStyle(bypass ? theme.chipText : theme.text)
        }
        .buttonStyle(.plain)
        .help("Permission mode: \(session.mode.help)")
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Permission mode · this session")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.bottom, 4)
                ForEach(modes, id: \.self) { m in
                    Button { pick(m) } label: {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.label)
                                Text(m.help).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 16)
                            if m == session.mode {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if !allowBypass {
                    Divider().padding(.vertical, 4)
                    SettingsLink {
                        Text("Allow bypass permissions in Settings").padding(.horizontal, 10).padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 10)
            .frame(width: 330)
        }
    }

    private func pick(_ m: PermissionMode) {
        store.mode = m
        session.setMode(m)
        open = false
    }
}

/// Chat content position/size relative to the scroll viewport, for the jump-to-bottom arrow.
/// Measured on the (non-lazy) content container so it keeps reporting even when scrolled far up.
private struct ChatMetrics: Equatable {
    var topY: CGFloat = 0
    var height: CGFloat = 0
}
private struct ChatMetricsKey: PreferenceKey {
    static var defaultValue = ChatMetrics()
    static func reduce(value: inout ChatMetrics, nextValue: () -> ChatMetrics) { value = nextValue() }
}
/// Reference box so per-scroll measurements do not invalidate the whole view.
private final class ScrollMetricsBox {
    var topY: CGFloat = 0
    var height: CGFloat = 0
    var viewport: CGFloat = 0
    var distanceFromBottom: CGFloat { topY + height - viewport }
}

/// Opens image data in the default viewer.
enum QuickLook {
    static func open(_ data: Data) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("backroom-\(UUID().uuidString).png")
        try? data.write(to: url)
        NSWorkspace.shared.open(url)
    }
}

/// Consecutive tool calls (and their allow/deny notes) fold into one line, like Claude.
enum DisplayBlock: Identifiable {
    case single(ChatItem)
    case tools(id: String, items: [ChatItem])

    var id: String {
        switch self {
        case .single(let i): return i.id
        case .tools(let id, _): return id
        }
    }

    static func isFoldable(_ item: ChatItem) -> Bool {
        switch item {
        case .tool, .thinking: return true
        case .note(_, let t): return t.hasPrefix("Allowed:") || t.hasPrefix("Auto-allowed") || t.hasPrefix("Denied:")
        default: return false
        }
    }

    static func group(_ items: [ChatItem]) -> [DisplayBlock] {
        var out: [DisplayBlock] = []
        var run: [ChatItem] = []
        func flush() {
            if !run.isEmpty { out.append(.tools(id: "g-" + run[0].id, items: run)); run = [] }
        }
        for item in items {
            if isFoldable(item) { run.append(item) } else { flush(); out.append(.single(item)) }
        }
        flush()
        return out
    }
}

struct ToolGroupView: View {
    let items: [ChatItem]
    let live: Bool
    @State private var open = false

    private var thinkingOnly: Bool { items.allSatisfy { if case .thinking = $0 { return true }; return false } }

    private var tools: [(name: String, summary: String, done: Bool, failed: Bool)] {
        items.compactMap {
            if case .tool(_, let n, let s, let r, let e) = $0 { return (n, s, r != nil, e) }
            return nil
        }
    }

    var body: some View {
        let t = tools
        let failed = t.contains { $0.failed } || items.contains {
            if case .note(_, let s) = $0 { return s.hasPrefix("Denied:") }; return false
        }
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 10)
                    if live && t.contains(where: { !$0.done }) {
                        ProgressView().controlSize(.mini)
                    }
                    Text(title(t)).lineLimit(1)
                    if failed { Image(systemName: "exclamationmark.circle").foregroundStyle(.red) }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { ItemView(item: $0) }
                }
                .padding(.leading, 16)
            }
        }
    }

    private func title(_ t: [(name: String, summary: String, done: Bool, failed: Bool)]) -> String {
        if t.isEmpty {
            let secs = items.reduce(0.0) { if case .thinking(_, _, let s) = $1 { return $0 + s }; return $0 }
            return secs >= 1 ? "Thought for \(Int(secs.rounded()))s" : "Thought"
        }
        if live, let current = t.last(where: { !$0.done }) {
            return current.name.replacingOccurrences(of: "↳ ", with: "") + "  " + current.summary
        }
        let names = Set(t.map { $0.name.replacingOccurrences(of: "↳ ", with: "") })
        if t.count == 1, let one = t.first { return one.name + "  " + one.summary }
        if names == ["Bash"] { return "Ran \(t.count) commands" }
        if names.isSubset(of: ["Read", "Glob", "Grep", "LS"]) { return "Read \(t.count) files" }
        return "Used \(t.count) tools"
    }
}

/// Collapsed model reasoning, like Claude's "Thought for 8s".
struct ThinkingView: View {
    let text: String
    let seconds: Double
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 10)
                    Text(seconds >= 1 ? "Thought for \(Int(seconds.rounded()))s" : "Thought")
                }
                .font(.callout).foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(text)
                    .font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
