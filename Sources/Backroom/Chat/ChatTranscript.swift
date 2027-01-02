import UniformTypeIdentifiers
import SwiftUI

/// The conversation itself. Separate from ChatView so typing, menus and other window updates do
/// not lay out the whole history again; finished messages are skipped while a reply streams.
struct ChatTranscript: View {
    @ObservedObject var session: ClaudeSession
    let project: Project
    let providerName: String
    let follow: ScrollFollow
    var gutter: CGFloat = 28
    @StateObject private var window = ChatWindow()

    private var introduction: String {
        if session.role == .triage {
            return "I am Triage. Tell me what you want done in \(project.name). I split it up, decide who does it, and tell you by myself how it goes, when I need you, and when it is finished."
        }
        if session.incognito != nil {
            return "New incognito session. Runs on \(providerName) in \(Paths.beta ? "a folder of the Beta" : "your home folder"). The conversation is not saved, and Claude's memory is off."
        }
        if project.id == AppStore.general.id {
            return "New session (General). Runs on \(providerName) in \(Paths.beta ? "a folder of the Beta" : "your home folder"); move it to a project anytime."
        }
        return "New session in \(project.name). Runs on \(providerName); nothing goes to Claude."
    }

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
                        VStack(spacing: 8) {
                            Text(session.incognito != nil ? "Incognito" : project.name).ui(20, .semibold)
                            Text(introduction).ui(14).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 440)
                        }
                        .padding(.top, 96).padding(.bottom, 24)
                        .frame(maxWidth: .infinity)
                    }
                    let blocks = DisplayBlock.group(session.items)
                    let start = window.start(blocks, following: follow.following, weight: \.weight)
                    if start > 0 {
                        EarlierMessages { showEarlier() }
                    }
                    ForEach(blocks[start...]) { block in
                        switch block {
                        case .single(let item):
                            if let tasks = session.about[item.id] {
                                VStack(alignment: .leading, spacing: 5) {
                                    AboutThreads(tasks: tasks, project: project.id)
                                    ItemView(item: item).equatable()
                                }
                                .id(item.id)
                            } else {
                                ItemView(item: item).equatable().id(item.id)
                            }
                        case .tools(let id, let items):
                            ToolGroupView(items: items, live: session.busy && block.id == blocks.last?.id)
                                .equatable()
                                .id(id)
                        }
                    }
                    if session.busy, blocks.last?.showsProgress != true {
                        HStack(spacing: 8) {
                            ChatSpinner()
                            Text("Working…").ui(13).foregroundStyle(.secondary)
                        }
                    }
                }
                Color.clear.frame(height: 20).id("bottom")   // the margin below the newest message
                }
                .background(ScrollWatcher(follow: follow))
                // A comfortable reading width, centered, like the Claude app.
                .frame(maxWidth: ChatLayout.width)
                .padding(.horizontal, gutter).padding(.top, 20)
                .frame(maxWidth: .infinity)
            }
            .opensAtBottom()
            // Recreate the scroll view once history has loaded, so that it opens like a new one.
            .id(session.loading)
            .overlay(alignment: .bottomTrailing) {
                JumpToBottomButton(follow: follow) {
                    window.reset()
                    DispatchQueue.main.async {
                        withAnimation(Motion.quick) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
            }
            .onReceive(follow.restingNearTop) { showEarlier() }
            // Follow the reply while it streams (text grows in place, so count alone misses it),
            // but only when the owner is already at the bottom so scrolling up stays put.
            // Sending a message jumps to the bottom once; a queued message or a new turn
            // never yanks you down while you are reading above.
            .onReceive(session.itemsDidChange) { _ in
                if follow.jumpOnSend {
                    follow.jumpOnSend = false
                    follow.jump()
                } else {
                    follow.pin()
                }
            }
            .onChange(of: session.busy) { follow.pin() }
            .onAppear {
                follow.jump()
                DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            // Moving the window to another display changes the scroll view's geometry/backing;
            // macOS then nudges the offset up a little, so pin it back unless you read further up.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { _ in if !follow.away { follow.jump() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeBackingPropertiesNotification)) { _ in if !follow.away { follow.jump() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in if !follow.away { follow.jump() } }
        }
    }

    private func showEarlier() {
        let blocks = DisplayBlock.group(session.items)
        let start = window.start(blocks, following: false, weight: \.weight)
        guard start > 0 else { return }
        follow.holdPlace()
        window.showEarlier(blocks, before: start, weight: \.weight)
    }
}

/// Above what Triage says by itself: the threads it is about. A click opens one.
private struct AboutThreads: View {
    @EnvironmentObject var store: AppStore
    /// Their short ids.
    let tasks: [String]
    let project: UUID

    var body: some View {
        let found = store.allTasks.filter { $0.projectID == project && tasks.contains($0.shortID) }
        ForEach(found) { t in
            Button { store.selection = .task(project: project, id: t.id) } label: {
                Text("↳ \(t.title)").ui(12).foregroundStyle(.secondary).lineLimit(1).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open this thread")
        }
    }
}

/// On top of a long conversation, whose earlier part is not laid out until asked for.
struct EarlierMessages: View {
    let show: () -> Void
    var body: some View {
        Button("Show earlier messages", action: show)
            .buttonStyle(.borderless)
            .ui(13)
            .frame(maxWidth: .infinity)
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
    @State private var follow = ScrollFollow()

    private func showEarlier() {
        let start = window.start(session.items, following: false, weight: \.weight)
        guard start > 0 else { return }
        follow.holdPlace()
        window.showEarlier(session.items, before: start, weight: \.weight)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if session.loading { LoadingConversation() }
                    let items = session.items
                    let start = window.start(items, following: false, weight: \.weight)
                    if start > 0 { EarlierMessages { showEarlier() } }
                    ForEach(items[start...]) { ItemView(item: $0).equatable() }
                }
                .background(ScrollWatcher(follow: follow))
                .padding(16)
            }
            .opensAtBottom()
            .id(session.loading)
            .onReceive(follow.restingNearTop) { showEarlier() }
            // macOS 26 opens a ScrollView at the top (see opensAtBottom).
            .task(id: session.loading) { if !session.loading { follow.jump() } }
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
