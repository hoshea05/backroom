import UniformTypeIdentifiers
import SwiftUI

struct ChatView: View {
    @Environment(\.textZoom) private var textZoom
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: ClaudeSession
    let project: Project
    /// The task this conversation works on, shown above it.
    var taskID: UUID? = nil
    /// A thread, in the panel beside the project's chat.
    var inPanel = false
    @State private var draft = ""
    @State private var inputHeight: CGFloat = 30
    @State private var attachments: [Attachment] = []
    @State private var focusToken = UUID()
    @State private var composing = false
    @State private var follow = ScrollFollow()
    @State private var showChanges = false
    /// The height of this conversation column; the plan card caps its part list so it scrolls
    /// instead of pushing the input off the window.
    @State private var columnHeight: CGFloat = 0
    /// Off until asked for: the numbers are not needed to work. (Not the old "showInspector", which was on.)
    @AppStorage("showDetails") private var showInspector = false
    /// The project's chat, which hands out the work.
    private var isMain: Bool { session.role == .triage }

    private var theme: AppTheme { .of(colorScheme) }
    /// The side chat and the details belong to one of the conversations on screen.
    private var isShown: Bool { store.shownSession === session }
    private var gutter: CGFloat { inPanel ? 18 : 28 }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let taskID, let task = store.task(taskID) {
                    TaskHeader(task: task, showChanges: $showChanges)
                    Divider()
                } else if isMain {
                    SetupBar(project: project)
                } else if session.incognito != nil {
                    IncognitoHeader()
                    Divider()
                }
                if showChanges, let taskID, let task = store.task(taskID) {
                    ChangesView(task: task) { showChanges = false }
                } else {
                    conversation
                }
                if let taskID, let task = store.task(taskID), task.plan != nil, session.pending.isEmpty {
                    PlanCard(task: task, session: session, showChanges: $showChanges, columnHeight: columnHeight)
                }
                // Also while looking at the changes: the agent waits for the answer.
                PendingRequest(session: session)
                if !showChanges { composer }
            }
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { columnHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, h in columnHeight = h }
            })
            if store.sideChatOpen, isShown {
                Divider()
                SideChatView(session: session) { store.sideChatOpen = false }
                    .frame(width: PanelLayout.sideChat)
            }
            if showInspector, isShown {
                Divider()
                InspectorView(session: session, project: project)
                    .frame(width: PanelLayout.details)
                    .background(theme.inspectorBG)
            }
        }
        .background(ThemedBackground(theme: theme))
        .onAppear {
            if let taskID, store.showChangesOf == taskID {
                showChanges = true
                store.showChangesOf = nil
            }
            draft = session.draft
            attachments = session.draftAttachments
            // Ready to write in a new conversation and in a thread; in General the keyboard stays in
            // the list while browsing.
            if session.sessionID == nil || inPanel { focusToken = UUID() }
        }
        .onDisappear {
            session.draft = draft
            session.draftAttachments = attachments
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil, perform: handleDrop)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            NSApp.dockTile.badgeLabel = nil
        }
        .titleBarMenu(label: "More", systemImage: "ellipsis",
                      help: "Effort, permissions, details and more", front: inPanel) {
            ChatMenu(store: store, session: session, project: project, taskID: taskID)
        }
    }

    @ViewBuilder private var conversation: some View {
        ChatTranscript(session: session, project: project, providerName: store.activeProvider.name,
                       follow: follow, gutter: gutter)
            .environment(\.incognito, session.incognito)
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
                        Text(isMain ? "Tell Triage what you want done" : taskID != nil ? "Message this thread" : "Message…   ⇧↩ new line · / commands")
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
                    if session.mode == .plan {
                        Text("Plan only").ui(12).foregroundStyle(.secondary).help(session.mode.help + "\nChange it in the … menu.")
                    }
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
        .padding(.horizontal, gutter).padding(.top, 8).padding(.bottom, 14)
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
                .help(TooltipText.short(q.text, fallback: "Attachment"))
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
            } else if case .incognito(let token) = store.selection {
                store.endIncognito(token)
                store.newIncognito()
            } else if isMain {
                store.startChatOver(project.id)
            } else {
                store.newTask(in: project.id)
            }
            return
        }
        if text == "/btw" || text.hasPrefix("/btw ") {
            draft = ""
            store.sideChatOpen = true
            let question = String(text.dropFirst(4))
            guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard let provider = store.usableProvider() else {
                store.notice = store.noKeyMessage
                return
            }
            session.askSide(question, provider: provider)
            return
        }
        guard !text.isEmpty || !attachments.isEmpty, !session.loading else { return }
        guard let provider = store.usableProvider() else {
            session.items.append(.note(text: store.noKeyMessage))
            return
        }
        if !session.busy {
            follow.jumpOnSend = true
            // If nothing was sent, a later update must not move the chat.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                follow.jumpOnSend = false
            }
        }
        // A message that did not go out stays in the input.
        guard session.send(text, images: attachments, effort: session.effort, provider: provider) else { return }
        draft = ""
        attachments = []
    }
}

/// Auto, or one fixed thinking depth.
struct ThinkingChoices: View {
    var body: some View {
        Text("Auto").tag(Thinking?.none)
        ForEach(Thinking.allCases, id: \.self) { Text($0.label).tag(Thinking?.some($0)) }
    }
}

/// The "…" menu of a conversation: everything that is not needed every day. The title bar draws it
/// outside the page, so it watches the conversation and the settings itself; otherwise it would keep
/// showing what was chosen when the page opened.
private struct ChatMenu: View {
    @ObservedObject var store: AppStore
    @ObservedObject var session: ClaudeSession
    let project: Project
    let taskID: UUID?
    @AppStorage("showDetails") private var showInspector = false

    var body: some View {
        Picker("Effort", selection: Binding(get: { session.fixedThinking }, set: { session.fixThinking($0) })) { ThinkingChoices() }
            .pickerStyle(.menu)
            .help("How deep it thinks. Auto decides for each message and part.")
        Picker("Stops", selection: Binding(get: { session.effort }, set: { session.setEffort($0) })) {
            ForEach(Effort.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.menu)
        .disabled(session.stopsFixed)
        .help(session.effort.help)
        if store.activeProvider.canUsePro {
            Picker("Model", selection: Binding(get: { session.modelChoice }, set: { choice in
                if let taskID { store.setTaskModel(taskID, to: choice) }
                else { session.setModelChoice(choice, provider: store.activeProvider) }
            })) {
                ForEach(ModelChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            .disabled(session.stopsFixed)
            .help(session.modelChoice.help)
        }
        Picker("Permissions", selection: Binding(get: { session.mode }, set: { store.pick($0, for: session) })) {
            ForEach(store.permissionModes, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.menu)
        .help(session.mode.help)
        Divider()
        if store.shownSession === session {
            Button(store.sideChatOpen ? "Close Side Chat  ⌘;" : "Side Chat  ⌘;") { store.toggleSideChat() }
                .help("Ask something on the side, without adding to this conversation. Each conversation keeps its own thread (⌘;).")
            Button(showInspector ? "Hide Details" : "Show Details") { showInspector.toggle() }
                .help("What runs, what it costs, and how full the conversation is")
        }
        // Triage is the one to talk to; the project's menu still has this.
        if session.incognito == nil, session.role != .triage {
            Button("New Separate Chat") { store.newTask(in: project.id) }
                .help("A conversation of its own that works in the project folder itself")
        }
        CommonMenu()
    }
}

/// The end of every "…" menu.
struct CommonMenu: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Divider()
        Button("Weekly Report") { openWindow(id: "week") }
        Button("Costs and Bill") { openWindow(id: "costs") }
        Button("Manual  ⌘?") { openWindow(id: "manual") }
    }
}
