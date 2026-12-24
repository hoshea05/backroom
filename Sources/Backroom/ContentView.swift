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
        case task(UUID)
        var id: String {
            switch self {
            case .project(let p): return "p" + p.uuidString
            case .session(let s, _): return "s" + s.id
            case .task(let t): return "t" + t.uuidString
            }
        }
    }

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        NavigationSplitView {
            SidebarView(alert: $alert, renaming: $renaming, renameText: $renameText)
        } detail: {
            if store.isRemote, store.remotePage != nil, let p = store.project(store.page) {
                RemoteProjectPage(project: p).id(p.id)
            } else if !store.isRemote, case .task(_, let id) = store.selection, let task = store.task(id) {
                TaskPane(task: task).id(id)
            } else if !store.isRemote, case .home(let id) = store.selection, let p = store.project(id) {
                ProjectPage(project: p).id(id)
            } else if !store.isRemote, case .compose(let id, let role) = store.selection, let p = store.project(id) {
                NewWorkPage(project: p, role: role).id(store.selection)
            } else if let sel = store.selection, !sel.localOnly, let project = store.project(sel.projectID),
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
                case .task(let id): store.renameTask(id, to: renameText)
                case nil: break
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert(store.remoteAlert ?? "", isPresented: Binding(get: { store.remoteAlert != nil }, set: { if !$0 { store.remoteAlert = nil } })) {
            Button("OK") { store.remoteAlert = nil }
        }
        .alert(store.notice ?? "", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("OK") { store.notice = nil }
        }
        .alert("Switch terminal", isPresented: Binding(get: { store.pendingSwitch != nil }, set: { if !$0 { store.pendingSwitch = nil } }), presenting: store.pendingSwitch) { p in
            Button("Cancel", role: .cancel) { store.pendingSwitch = nil }
            Button("Switch") { store.confirmPendingSwitch() }
        } message: { p in
            Text("\(p.running) task\(p.running == 1 ? " is" : "s are") still running on this Mac. \(p.running == 1 ? "It keeps" : "They keep") running in the background while you look at \(p.name); switch back anytime to see \(p.running == 1 ? "it" : "them").")
        }
    }
}

/// Auto, or one fixed thinking depth.
struct ThinkingChoices: View {
    var body: some View {
        Text("Auto").tag(Thinking?.none)
        ForEach(Thinking.allCases, id: \.self) { Text($0.label).tag(Thinking?.some($0)) }
    }
}

struct ChatView: View {
    @Environment(\.textZoom) private var textZoom
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let project: Project
    /// The task this conversation works on, shown above it.
    var taskID: UUID? = nil
    @State private var draft = ""
    @State private var inputHeight: CGFloat = 30
    @State private var attachments: [Attachment] = []
    @State private var focusToken = UUID()
    @State private var composing = false
    @State private var slashIndex = 0
    @State private var follow = ScrollFollow()
    @State private var remoteDraftKey: String?
    @State private var showChanges = false
    @State private var showSide = false
    @AppStorage("showInspector") private var showInspector = true

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            if let taskID, let task = store.task(taskID) {
                TaskHeader(task: task, showChanges: $showChanges)
                Divider()
            } else if session.role == .triage {
                TriageHeader(project: project)
                Divider()
            }
            if showChanges, let taskID, let task = store.task(taskID) {
                ChangesView(task: task) { showChanges = false }
            } else {
                conversation
            }
            if let taskID, let task = store.task(taskID), task.plan != nil, session.pending.isEmpty {
                PlanCard(task: task, session: session, showChanges: $showChanges)
            }
            // Also while looking at the changes: the agent waits for the answer.
            if let req = session.pending.first {
                Group {
                    if req.toolName == "AskUserQuestion" {
                        QuestionView(request: req, session: session)
                    } else {
                        ApprovalView(request: req, session: session)
                    }
                }
                .modifier(FadeIn())
                .id(req.id)
            }
            if !showChanges { composer }
        }
        .background(ThemedBackground(theme: theme))
        .inspector(isPresented: $showInspector) {
            Group {
                if showSide {
                    SideChatView(session: session) { showSide = false }
                } else {
                    InspectorView(session: session, project: project)
                }
            }
            .inspectorColumnWidth(min: 220, ideal: 260, max: 480)
        }
        .onAppear {
            draft = session.draft
            attachments = session.draftAttachments
            remoteDraftKey = store.isRemote ? store.remoteMirror?.selectionKey : nil
            // Focus the input for a new task; leave keyboard focus in the sidebar when browsing.
            if session.sessionID == nil { focusToken = UUID() }
        }
        .onDisappear {
            if store.isRemote {
                // The remote side owns the draft (the proxy is shared between conversations).
                store.saveDraft(draft, key: remoteDraftKey)
            } else {
                session.draft = draft
                session.draftAttachments = attachments
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil, perform: handleDrop)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            NSApp.dockTile.badgeLabel = nil
        }
        .navigationTitle(project.name)
        .navigationSubtitle(project.path.replacingOccurrences(of: store.homePath, with: "~"))
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    // Another machine only takes the second choice.
                    if !store.isRemote, session.role != .triage {
                        Picker("Effort", selection: Binding(get: { session.fixedThinking }, set: { session.fixThinking($0) })) {
                            ThinkingChoices()
                        }
                        .pickerStyle(.inline)
                    }
                    Picker("Stops", selection: Binding(get: { session.effort }, set: { session.setEffort($0) })) {
                        ForEach(Effort.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("Effort: \(session.fixedThinking?.label ?? "Auto")\(session.effort == .steps ? " · stops after every part" : "")")
                }
                .help("Effort: how deep it thinks; Auto decides for each message and part.\nStops: \(session.effort.help)")
                TerminalPicker()
                if store.activeProvider.offPeakHalfPrice { RateBadge() }
                ManualToolbarButton()
                Button {
                    store.startNew(in: project.id)
                } label: {
                    Label("New", systemImage: "square.and.pencil")
                }
                .help("New work in this project")
                if !store.isRemote {
                    Button { openSide(!(showSide && showInspector)) } label: {
                        Label("Side chat", systemImage: "bubble.left.and.text.bubble.right")
                    }
                    .keyboardShortcut(";", modifiers: .command)
                    .help("Ask something on the side, without adding to this conversation (⌘;)")
                }
                Button {
                    if showSide, showInspector { showSide = false } else { showInspector.toggle() }
                } label: {
                    Label("Info", systemImage: "sidebar.right")
                }
                .help("Show or hide the info panel")
            }
        }
    }

    @ViewBuilder private var conversation: some View {
        ChatTranscript(session: session, project: project, providerName: store.activeProvider.name,
                       follow: follow)
        Divider()
        if session.contextUsed > ContextGuard.threshold, !session.busy, session.pending.isEmpty {
            ContextGuard(session: session, project: project)
        }
    }

    private var suggestions: [String] { SlashCommands.suggestions(for: draft) }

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
                                Text("/" + cmd).ui(14, mono: true)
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
            if !session.queue.isEmpty {
                queueView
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
                                        Text(a.name).ui(11).lineLimit(1).truncationMode(.middle)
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
                                  textColor: NSColor(theme.composerText), fontSize: 14 * textZoom,
                                  onSend: send,
                                  onSendNow: sendNow,
                                  onAttach: { attachments.append($0) },
                                  onEscape: { if session.busy && session.pending.isEmpty { session.interrupt() } },
                                  onComposing: { composing = $0 })
                        .frame(height: inputHeight)
                    if draft.isEmpty && !composing {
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
                    }
                    let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
                    Button { send() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(empty ? theme.secondary.opacity(0.5) : theme.accent)
                    .disabled(empty)
                    .help(session.busy ? "Send while it works (Return), or without waiting for the current step (⌘↩)" : "Send (Return)")
                }
            }
            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 6)
            .background(RoundedRectangle(cornerRadius: theme.composerRadius).fill(theme.composerFill))
            .overlay(RoundedRectangle(cornerRadius: theme.composerRadius).stroke(theme.composerBorder))
        }
        .frame(maxWidth: ChatLayout.width)
        .padding(.horizontal, 28).padding(.top, 8).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
    }

    /// Messages typed while a reply is running; they sit above the input and send in order.
    private var queueView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if session.busy {
                    let read = session.queue.contains(where: \.handedOver)
                    Text(read ? "Queued · read after the current step" : "Queued · sends after this turn")
                        .ui(12).foregroundStyle(.secondary)
                    if read {
                        Spacer(minLength: 8)
                        Button("Send now") { session.sendQueuedNow() }
                            .buttonStyle(.borderless)
                            .help("Do not wait (⌘↩). A running command goes on in the background; a reply being written is cut short.")
                    }
                } else {
                    Text("\(session.queue.count) queued · paused")
                        .ui(12).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Resume") { _ = session.resumeQueue() }
                        .buttonStyle(.borderless)
                    Button("Clear") { session.clearQueue() }
                        .buttonStyle(.borderless)
                }
            }
            ForEach(session.queue) { q in
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(q.text.isEmpty ? "Attachment" : q.text)
                        .ui(13).lineLimit(1).truncationMode(.middle)
                    if !q.attachments.isEmpty {
                        Text("\(q.attachments.count) file\(q.attachments.count == 1 ? "" : "s")")
                            .ui(11).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button { session.removeQueued(q.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Remove from queue")
                }
                .help(q.text.isEmpty ? "Attachment" : q.text)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.35)))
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

    private func openSide(_ open: Bool) {
        showSide = open
        if open { showInspector = true }
    }

    private func sendNow() {
        send()
        if session.busy, !session.queue.isEmpty { session.sendQueuedNow() }
    }

    private func send() {
        // Return with the slash menu open picks the first command.
        if let first = suggestions.first, draft != "/" + first,
           first.lowercased().hasPrefix(draft.dropFirst().lowercased()) {
            draft = "/" + first + " "
            return
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "/clear" {
            draft = ""
            // A fresh session would leave the task and work in the project folder.
            if session.task != nil {
                session.items.append(.note(text: "A task keeps one conversation. Use /compact to shorten it, or create a new task."))
            } else {
                store.newTask(in: project.id)
            }
            return
        }
        if text == "/btw" || text.hasPrefix("/btw "), !store.isRemote {
            draft = ""
            openSide(true)
            session.askSide(String(text.dropFirst(4)), provider: store.activeProvider)
            return
        }
        guard !text.isEmpty || !attachments.isEmpty, !session.loading else { return }
        let provider = store.activeProvider
        // Local key check only; on a remote terminal the host checks and notes a missing key.
        if !store.isRemote && provider.needsKey && !KeyStore.hasKey(provider.keychainService) {
            session.items.append(.note(text: "No API key for \(provider.name). Add it in Settings → Providers."))
            return
        }
        if !session.busy {
            follow.jumpOnSend = true
            // If the send never produces an item (e.g. a failed remote RPC), drop the flag so
            // a later update does not jump the chat unexpectedly.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                follow.jumpOnSend = false
            }
        }
        // A message that did not go out stays in (or goes back to) the input.
        let files = attachments
        let sent = session.send(text, images: files, effort: session.effort, provider: provider) {
            guard draft.isEmpty, attachments.isEmpty else { return }
            draft = text
            attachments = files
        }
        guard sent else { return }
        draft = ""
        attachments = []
    }
}

/// The conversation itself. Separate from ChatView so typing, menus and other window updates do
/// not lay out the whole history again; finished messages are skipped while a reply streams.
struct ChatTranscript: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let project: Project
    let providerName: String
    let follow: ScrollFollow
    @StateObject private var window = ChatWindow()
    @State private var showJumpToBottom = false

    private var theme: AppTheme { .of(colorScheme) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                // A plain VStack (not lazy): LazyVStack rows could stay blank when the chat
                // grew or loaded until scrolled. ChatWindow keeps the number of rows small.
                VStack(alignment: .leading, spacing: 16) {
                    if session.loading {
                        LoadingConversation()
                    } else if session.items.isEmpty {
                        Text(project.id == AppStore.general.id ? "New session (General). Runs on \(providerName) in your home folder; move it to a project anytime." : "New session in \(project.name). Runs on \(providerName); nothing goes to Claude.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                            .frame(maxWidth: .infinity)
                    }
                    let blocks = DisplayBlock.group(session.items)
                    let start = window.start(blocks, following: follow.distanceFromBottom < 80, weight: \.weight)
                    if start > 0 {
                        EarlierMessages {
                            let reading = blocks[start].id
                            window.showEarlier(blocks, before: start, weight: \.weight)
                            DispatchQueue.main.async { proxy.scrollTo(reading, anchor: .top) }
                        }
                    }
                    ForEach(blocks[start...]) { block in
                        switch block {
                        case .single(let item): ItemView(item: item).equatable().id(item.id)
                        case .tools(let id, let items):
                            ToolGroupView(items: items, live: session.busy && block.id == blocks.last?.id)
                                .equatable()
                                .id(id)
                        }
                    }
                    if session.busy {
                        HStack(spacing: 8) {
                            ChatSpinner()
                            Text("Working…").ui(13).foregroundStyle(.secondary)
                        }
                    }
                }
                // The newest-message anchor lives outside the message stack so its geometry is
                // always reported, even after scrolling far up in a long conversation.
                Color.clear.frame(height: 1).id("bottom")
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ChatMetricsKey.self,
                                               value: ChatMetrics(y: g.frame(in: .named("chat")).minY))
                    })
                }
                // A comfortable reading width, centered, like the Claude app.
                .frame(maxWidth: ChatLayout.width)
                .padding(.horizontal, 28).padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: "chat")
            .defaultScrollAnchor(.bottom)
            // Recreate the scroll view once history has loaded: a LazyVStack that fills in
            // after the scroll view appeared could stay blank until scrolled.
            .id(session.loading)
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { follow.viewport = geo.size.height }
                    .onChange(of: geo.size) { _, s in
                        follow.viewport = s.height
                        updateJumpToBottom()
                    }
            })
            .onPreferenceChange(ChatMetricsKey.self) { m in
                follow.markerY = m.y
                updateJumpToBottom()
            }
            .overlay(alignment: .bottomTrailing) {
                if showJumpToBottom {
                    Button {
                        window.reset()
                        DispatchQueue.main.async {
                            withAnimation(Motion.quick) { proxy.scrollTo("bottom", anchor: .bottom) }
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
            // Follow the reply while it streams (text grows in place, so count alone misses it),
            // but only when the owner is already at the bottom so scrolling up stays put.
            // Sending a message jumps to the bottom once; a queued message or a new turn
            // never yanks you down while you are reading above.
            .onReceive(session.itemsDidChange) { _ in
                if follow.jumpOnSend {
                    follow.jumpOnSend = false
                    DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
                    return
                }
                guard follow.distanceFromBottom < 80 else { return }
                DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: session.busy) { _, busy in
                if !busy && follow.distanceFromBottom < 80 {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onAppear { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
            // Moving the window to another display changes the scroll view's geometry/backing;
            // macOS then nudges the offset up a little, so pin it back to the newest message.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { _ in pinBottom(proxy) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeBackingPropertiesNotification)) { _ in pinBottom(proxy) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in pinBottom(proxy) }
            // Resizing reflows the chat: stay pinned to the newest message when following,
            // and leave the position alone when scrolled up.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { _ in
                if follow.distanceFromBottom < 80 { pinBottom(proxy) }
            }
        }
    }

    /// Show the jump-to-bottom arrow once the newest message is well below the viewport.
    private func updateJumpToBottom() {
        let should = follow.distanceFromBottom > 260
        if should != showJumpToBottom {
            withAnimation(Motion.quick) { showJumpToBottom = should }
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
}

/// On top of a long conversation, whose earlier part is not laid out until asked for.
private struct EarlierMessages: View {
    let show: () -> Void
    var body: some View {
        Button("Show earlier messages", action: show)
            .buttonStyle(.borderless)
            .ui(13)
            .frame(maxWidth: .infinity)
    }
}

struct ItemView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    let item: ChatItem
    nonisolated static func == (a: ItemView, b: ItemView) -> Bool { a.item == b.item }
    @State private var expanded = false
    @State private var expandedInput = false

    private var theme: AppTheme { .of(colorScheme) }

    /// A pasted log or long prompt takes over the chat if shown in full; fold it to 8 lines.
    static func isLongInput(_ text: String) -> Bool {
        if text.count > 1000 { return true }
        return text.split(separator: "\n", omittingEmptySubsequences: false).count > 12
    }

    var body: some View {
        switch item {
        case .user(let id, let text, let images, let files):
            VStack(alignment: .leading, spacing: 8) {
                if !images.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                            if let img = ImageCache.image(d, key: "\(id)-\(i)") {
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
                                .ui(12)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(Capsule().fill(.quaternary.opacity(0.6)))
                                .help(f)
                        }
                    }
                }
                if !text.isEmpty {
                    let long = Self.isLongInput(text)
                    let folded = long && !expandedInput
                    ZStack(alignment: .bottom) {
                        Text(text).ui(14).textSelection(.enabled)
                            .lineLimit(folded ? 8 : nil)
                        if folded {
                            LinearGradient(colors: [theme.userBubble.opacity(0), theme.userBubble],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 34)
                                .allowsHitTesting(false)
                        }
                    }
                    if long {
                        Button { withAnimation(Motion.quick) { expandedInput.toggle() } } label: {
                            HStack(spacing: 3) {
                                Chevron(open: expandedInput, size: 10)
                                Text(expandedInput ? "Show less" : "Show more")
                            }
                            .ui(12)
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(expandedInput ? "Fold this message" : "Show the whole message")
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(theme.userBubble))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.userBubbleBorder))
        case .assistant(_, let text):
            // A plan is shown as a card, not as the data it came in.
            let text = TaskPlan.visible(text)
            if !text.isEmpty { VStack(alignment: .leading, spacing: 4) {
                MarkdownView(text: text)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: { Label("Copy", systemImage: "doc.on.doc").ui(12) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            } }
        case .tool(_, let name, let summary, let result, let isError):
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(Motion.quick) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: result == nil ? "circle.dotted" : (isError ? "xmark.circle" : "checkmark.circle"))
                            .foregroundStyle(result == nil ? Color.secondary : (isError ? Color.red : Color.green))
                        Text(name).bold()
                        Text(summary).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    .ui(13, mono: true)
                }
                .buttonStyle(.plain)
                if expanded, let result {
                    Text(result)
                        .ui(12, mono: true)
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
                .ui(12)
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
                        .ui(12, mono: true)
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
                Text(request.detail).ui(12, mono: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(questions) { q in
                        VStack(alignment: .leading, spacing: 6) {
                            if !q.header.isEmpty {
                                Text(q.header.uppercased()).ui(11).foregroundStyle(.secondary)
                            }
                            Text(q.text).ui(13).bold().fixedSize(horizontal: false, vertical: true)
                            if q.multiSelect {
                                Text("Pick one or more").ui(12).foregroundStyle(.secondary)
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
                        Text(opt.detail).ui(12).foregroundStyle(theme.secondary)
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
    @StateObject private var window = ChatWindow()

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if session.loading { LoadingConversation() }
                        let items = session.items
                        let start = window.start(items, following: false, weight: \.weight)
                        if start > 0 {
                            EarlierMessages {
                                let reading = items[start].id
                                window.showEarlier(items, before: start, weight: \.weight)
                                DispatchQueue.main.async { proxy.scrollTo(reading, anchor: .top) }
                            }
                        }
                        ForEach(items[start...]) { ItemView(item: $0).equatable().id($0.id) }
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
                .id(session.loading)
            }
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("From Claude Code · read-only").bold()
                    Text(info.size > 3_000_000
                         ? "Long conversation (\(ByteCountFormatter.string(fromByteCount: Int64(info.size), countStyle: .file))). Continuing resends its history; a new session is cheaper."
                         : "Continuing copies it into \(project.name); the original stays untouched.")
                        .ui(12).foregroundStyle(.secondary)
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

/// Toolbar terminal selector (replaces the old provider dropdown): this Mac or another
/// Backroom on the Tailscale network. Providers stay in Settings → Providers and the info panel.
struct TerminalPicker: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Menu {
            ForEach(store.terminalList) { t in
                Button {
                    Task { await store.requestSwitchTerminal(t.id) }
                } label: {
                    let label = optionLabel(t)
                    if t.id == store.activeTerminalID {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
                .disabled(!t.isSelf && !t.available && t.id != store.activeTerminalID)
            }
        } label: {
            Label(selectorLabel, systemImage: "desktopcomputer")
        }
        .help("Terminal: the machine whose sessions, chat and info panel this window shows. Turn on Settings → Remote access on a machine to let other machines connect to it.")
        .disabled(store.switchingTerminal)
    }

    private var selectorLabel: String {
        if store.switchingTerminal { return "Switching…" }
        var label = store.activeTerminalName
        if store.activeTerminalID != "local" && store.remoteConnStatus != .online { label += " — offline" }
        return label
    }

    private func optionLabel(_ t: TerminalInfo) -> String {
        if t.isSelf { return "\(t.name) (This Mac)" }
        let base = "\(t.name)\(t.os.isEmpty ? "" : " · " + t.os)"
        if !t.available { return base + " — not sharing" }
        if t.id == store.activeTerminalID && store.remoteConnStatus != .online { return base + " — offline" }
        return base
    }
}

struct ManualToolbarButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button { openWindow(id: "manual") } label: { Label("Manual", systemImage: "questionmark.circle") }
            .help("Open the manual (⌘?)")
    }
}

/// One consistent pending spinner for chat rows ("Thinking…", "Working…", running steps).
struct ChatSpinner: View {
    var body: some View {
        ProgressView().controlSize(.small)
            .frame(width: 16, height: 16)
    }
}

/// Shown while a long conversation is read from disk.
struct LoadingConversation: View {
    var body: some View {
        HStack(spacing: 8) {
            ChatSpinner()
            Text("Loading conversation…").ui(13).foregroundStyle(.secondary)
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
    @State private var open = false

    private var theme: AppTheme { .of(colorScheme) }
    private var modes: [PermissionMode] {
        [.auto, .plan] + (store.allowBypass ? [.bypass] : [])
    }

    var body: some View {
        let bypass = session.mode == .bypass
        Button { open.toggle() } label: {
            Text(session.mode.label)
                .ui(13)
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
                    .ui(12).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.bottom, 4)
                ForEach(modes, id: \.self) { m in
                    Button { pick(m) } label: {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.label)
                                Text(m.help).ui(12).foregroundStyle(.secondary)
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
                if !store.allowBypass {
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
        if !store.isRemote { store.mode = m }
        session.setMode(m)
        open = false
    }
}

/// Vertical position of the newest-message anchor in the scroll viewport, for the jump-to-bottom arrow.
private struct ChatMetrics: Equatable {
    var y: CGFloat = 0
}
private struct ChatMetricsKey: PreferenceKey {
    static var defaultValue = ChatMetrics()
    static func reduce(value: inout ChatMetrics, nextValue: () -> ChatMetrics) { value = nextValue() }
}
/// Reference box so per-scroll measurements do not invalidate any view.
final class ScrollFollow {
    /// A message was just sent: jump to the newest message once.
    var jumpOnSend = false
    var markerY: CGFloat = 0
    var viewport: CGFloat = 0
    var distanceFromBottom: CGFloat { markerY - viewport }
}

/// Decoded pictures, so a redraw does not decode them again. The size is part of the key: a
/// remote picture starts empty and arrives later under the same name.
@MainActor
enum ImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        return c
    }()

    static func image(_ data: Data, key: String) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let k = "\(key)-\(data.count)" as NSString
        if let hit = cache.object(forKey: k) { return hit }
        guard let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: k)
        return img
    }
}

/// Opens image data in the default viewer.
enum QuickLook {
    static func open(_ data: Data) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("backroom-\(UUID().uuidString).png")
        try? data.write(to: url)
        NSWorkspace.shared.open(url)
    }
}

extension ChatItem {
    /// Space it takes in the chat, see ChatWindow. Long input, reasoning and results are folded.
    var weight: Int {
        if case .assistant(_, let text) = self { return ChatWindow.weight(text) }
        return 1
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

    /// Space it takes in the chat, see ChatWindow. Folded steps are one line.
    var weight: Int {
        if case .single(let item) = self { return item.weight }
        return 1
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

/// Collapsed model reasoning, like Claude's "Thought for 8s".
struct ThinkingView: View {
    let text: String
    let seconds: Double
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.quick) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Chevron(open: open, size: 10).frame(width: 10)
                    Text(seconds >= 1 ? "Thought for \(Int(seconds.rounded()))s" : "Thought")
                }
                .ui(13).foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(text)
                    .ui(13).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
