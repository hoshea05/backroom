import AppKit
import Foundation
import SwiftUI

extension SelfTest {
    /// The lists of projects and conversations: naming, moving, deleting, dragging. Uses folders of
    /// its own, whose transcripts it removes at the end.
    static func runProjectsTest(_ dir: String) {
        let check = Checks("PROJECTS")
        let fm = FileManager.default
        fakeClaude(dir, "projects", #"""
        #!/bin/sh
        [ "$1" = "--help" ] && exit 0
        id="PROJECTS-$$"
        printf '{"type":"system","subtype":"init","session_id":"%s","slash_commands":[]}\n' "$id"
        while read -r line; do
          printf '{"type":"system","subtype":"init","session_id":"%s","slash_commands":[]}\n' "$id"
          printf '{"type":"assistant","message":{"id":"m","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":1}}}\n{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}\n'
        done
        """#)
        let list = ["a", "b", "c"].map { name -> Project in
            try? fm.createDirectory(atPath: dir + "/" + name, withIntermediateDirectories: true)
            return Project(name: name, path: dir + "/" + name)
        }
        let folders = list.map { SessionIndex.folder(for: $0.path) }
        func write(_ id: String, in i: Int) {
            SafeFile.write(Data("{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"hello \(id)\"}}\n".utf8), to: folders[i] + "/\(id).jsonl")
        }
        write("one", in: 0)
        write("two", in: 0)
        write("two", in: 1)
        write("chat", in: 0)

        let store = AppStore()
        store.projects = list
        store.projects[0].triageSession = "chat"
        store.providers = [fakeProvider]
        store.activeProvider = fakeProvider
        let a = list[0].id, b = list[1].id, c = list[2].id
        @MainActor func ids(_ p: UUID) -> Set<String> { Set((store.sessionLists[p] ?? []).map(\.id)) }

        Task { @MainActor in
            // The window's own title bar (Sources/Backroom/App/TitleBar.swift).
            check("the title bar is 34pt, matching the mockup", TitleBarStyle.height == 34)
            check("the dark palette matches the Ink mockup", TitleBarStyle.palette(dark: true)
                  == TitleBarPalette(top: 0x0F1219, bottom: 0x0F1219, title: 0x9BA6BC))
            check("the light palette matches the mockup", TitleBarStyle.palette(dark: false)
                  == TitleBarPalette(top: 0xF6F6F5, bottom: 0xEBEBE9, title: 0x3A3A3C))
            func rgb(_ c: Color) -> UInt32? {
                guard let ns = NSColor(c).usingColorSpace(.sRGB) else { return nil }
                return UInt32((ns.redComponent * 255).rounded()) << 16
                    | UInt32((ns.greenComponent * 255).rounded()) << 8
                    | UInt32((ns.blueComponent * 255).rounded())
            }
            check("the dark theme is Ink: ice-blue accent on a matte blue-black background",
                  rgb(AppTheme.dark.accent) == 0x7FB2FF && rgb(AppTheme.dark.windowBG) == 0x0B0E15)
            check("double-click follows the system preference",
                  TitleBarDoubleClickAction.systemPreference("minimize") == .minimize
                  && TitleBarDoubleClickAction.systemPreference("Minimize") == .minimize
                  && TitleBarDoubleClickAction.systemPreference("None") == .none
                  && TitleBarDoubleClickAction.systemPreference("Maximize") == .zoom
                  && TitleBarDoubleClickAction.systemPreference(nil) == .zoom
                  && TitleBarDoubleClickAction.systemPreference("junk") == .zoom)

            // The title-bar "…" menu: a page that goes away must not clear the menu the next
            // page has already put there (each page owns its entry until it disappears).
            let host = TitleBarMenuHost()
            let ownerA = UUID(), ownerB = UUID()
            host.show(TitleBarMenuHost.Entry(owner: ownerA, label: "A", systemImage: "ellipsis", help: "", content: AnyView(EmptyView())))
            host.show(TitleBarMenuHost.Entry(owner: ownerB, label: "B", systemImage: "ellipsis", help: "", content: AnyView(EmptyView())))
            host.hide(owner: ownerA)
            check("a leaving page does not clear the next page's title-bar menu", host.entry?.owner == ownerB)
            host.hide(owner: ownerB)
            check("the last page to leave clears the title-bar menu", host.entry == nil)

            check("the project's chat is found before the lists are read", store.triageSelection(a) == .session(project: a, id: "chat"))
            store.refresh(a)
            store.refresh(a)
            store.refresh(b)
            check("reading does not hold up the window", store.sessionLists[a] == nil)
            await wait(10) { store.sessionLists[a] != nil && store.sessionLists[b] != nil }
            check("the lists are read", ids(a) == ["one", "two", "chat"] && ids(b) == ["two"], "\(ids(a))")

            // Naming: one row per conversation.
            store.newTask(in: a)
            guard let first = store.selection, let s = store.session(for: first) else { check("a session", false); check.finish() }
            s.send("hi", effort: .natural, provider: fakeProvider)
            await wait(10) { s.sessionID != nil && !s.busy }
            let key = Selection.session(project: a, id: s.sessionID ?? "")
            check("a named conversation has one row", store.sessions[key] === s && store.sessions[first] == nil && store.selection == key
                  && store.sessions.values.filter { $0 === s }.count == 1)

            // Moving.
            @MainActor func info(_ id: String) -> SessionInfo { store.sessionLists[a]?.first { $0.id == id } ?? SessionInfo(id: id, title: "", date: Date(), file: "") }
            check("the project's chat stays", store.move(info("chat"), from: a, to: b) != nil)
            check("nothing is replaced", store.move(info("two"), from: a, to: b) != nil && fm.fileExists(atPath: folders[0] + "/two.jsonl"))
            check("a move", store.move(info("one"), from: a, to: c) == nil)
            await wait(10) { store.selection == .session(project: c, id: "one") && ids(c) == ["one"] && ids(a) == ["two", "chat"] }
            check("it is where it belongs", ids(c) == ["one"] && ids(a) == ["two", "chat"] && fm.fileExists(atPath: folders[2] + "/one.jsonl"), "\(ids(a)) \(ids(c))")

            // Deleting.
            store.delete(info("chat"), in: a)
            check("the project's chat cannot be deleted by a key", fm.fileExists(atPath: folders[0] + "/chat.jsonl") && ids(a).contains("chat"))
            store.selection = .session(project: a, id: "two")
            store.delete(info("two"), in: a)
            await wait(10) { !fm.fileExists(atPath: folders[0] + "/two.jsonl") && ids(a) == ["chat"] }
            check("a deleted one is gone", !fm.fileExists(atPath: folders[0] + "/two.jsonl") && ids(a) == ["chat"])
            check("and the project's chat is shown", store.selection.map { store.isTriage($0) } == true)

            // /clear in the project's chat.
            store.startChatOver(a)
            check("the chat starts over", store.selection.map { store.isTriage($0) && $0 != .session(project: a, id: "chat") } == true
                  && fm.fileExists(atPath: folders[0] + "/chat.jsonl") && store.history(in: a).map(\.id).contains("chat"))

            // The order of projects.
            @MainActor func drag(_ p: UUID, _ to: UUID) -> String {
                _ = store.drop([AppStore.dragID(project: p)], onto: to)
                return store.projects.map(\.name).joined()
            }
            check("to the last place", drag(a, c) == "bca")
            check("and back to the first", drag(a, b) == "abc")
            check("onto General: first", drag(c, AppStore.general.id) == "cab")

            // Reordering by dragging a tab: slots count from 0 (after General) to the end.
            check("a tab dragged to the front", { _ = store.moveProject(b, toSlot: 0); return store.projects.map(\.name).joined() }() == "bca")
            check("a tab dragged to the end", { _ = store.moveProject(b, toSlot: 3); return store.projects.map(\.name).joined() }() == "cab")
            check("General stays first", !store.moveProject(AppStore.general.id, toSlot: 0) && store.projects.map(\.name).joined() == "cab")
            check("dropping a tab on its own place does nothing", !store.moveProject(a, toSlot: 1) && !store.moveProject(a, toSlot: 2))
            let order = [c, a, b]
            let frames = Dictionary(uniqueKeysWithValues: order.enumerated().map { i, id in
                (id, CGRect(x: CGFloat(i) * 100, y: 0, width: 100, height: 30))
            })
            check("a pointer decides the slot between tabs", TabDrop.slot(at: 10, frames: frames, projects: order) == 0
                  && TabDrop.slot(at: 120, frames: frames, projects: order) == 1
                  && TabDrop.slot(at: 220, frames: frames, projects: order) == 2
                  && TabDrop.slot(at: 999, frames: frames, projects: order) == 3)
            check("a slot at the tab's own place is no move", !TabDrop.moves(from: 1, to: 1) && !TabDrop.moves(from: 1, to: 2)
                  && TabDrop.moves(from: 1, to: 0) && TabDrop.moves(from: 1, to: 3))
            // The lifted-tab drag's live slot: the number of other tabs whose midpoint the pointer
            // has passed (dragging a = index 1 in [c, a, b]).
            check("the live slot follows the pointer across the other tabs",
                  TabDrop.liveSlot(at: 50, dragging: a, frames: frames, projects: order) == 1
                  && TabDrop.liveSlot(at: 150, dragging: a, frames: frames, projects: order) == 1
                  && TabDrop.liveSlot(at: 260, dragging: a, frames: frames, projects: order) == 2
                  && TabDrop.liveSlot(at: 999, dragging: b, frames: frames, projects: order) == 2)
            check("the dragged tab is reinserted at the live slot",
                  TabDrop.order(dragging: a, slot: 0, projects: order) == [a, c, b]
                  && TabDrop.order(dragging: a, slot: 2, projects: order) == [c, b, a]
                  && TabDrop.order(dragging: a, slot: 1, projects: order) == [c, a, b])
            check("a live slot maps to the original-list slot for saving",
                  TabDrop.moveSlot(from: 1, restSlot: 0) == 0
                  && TabDrop.moveSlot(from: 1, restSlot: 1) == 1
                  && TabDrop.moveSlot(from: 1, restSlot: 2) == 3)
            check("the bar scrolls at its edges", TabDrop.edge(x: 10, width: 400) == -1 && TabDrop.edge(x: 390, width: 400) == 1
                  && TabDrop.edge(x: 200, width: 400) == 0 && TabDrop.edge(x: 10, width: 60) == 0)
            check("the quick-switch order follows the list", store.allProjects.map(\.name).joined() == "Generalcab")

            // General behaves like a project tab: it returns you to the General conversation you
            // were in instead of always starting a new one.
            let gid = AppStore.general.id
            store.sessionLists[gid] = [SessionInfo(id: "general-chat", title: "General chat", date: Date(), file: "/tmp/general-chat.jsonl")]
            store.claudeLists[gid] = []
            store.selection = .session(project: gid, id: "general-chat")
            check("being in General remembers its conversation", store.lastGeneralSelection == .session(project: gid, id: "general-chat"))
            store.openProject(a)
            store.openProject(gid)
            check("switching back to General restores the conversation, not a new one",
                  store.selection == .session(project: gid, id: "general-chat"),
                  "\(String(describing: store.selection))")
            let restored = store.selection
            store.openProject(gid)
            check("a second switch while already there keeps the same selection", store.selection == restored)

            // A running General conversation keeps its identity, the same session object.
            let running = ClaudeSession(project: AppStore.general)
            running.busy = true
            let runningSel = Selection.session(project: gid, id: "running")
            store.sessions[runningSel] = running
            store.selection = runningSel
            store.openProject(a)
            store.openProject(gid)
            check("a running General conversation keeps its identity",
                  store.selection == runningSel && store.session(for: runningSel) === running
                  && store.chatState(runningSel) == .working)

            // With no General conversation at all, it still starts a fresh one.
            store.sessionLists[gid] = []
            store.claudeLists[gid] = []
            store.lastGeneralSelection = nil
            store.sessions = store.sessions.filter { $0.key.projectID != gid }
            store.incognito = []
            store.selection = .session(project: a, id: "one")
            store.openProject(gid)
            check("General with no conversations still starts a fresh one",
                  { if case .newTask(project: gid, _) = store.selection { return true }; return false }(),
                  "\(String(describing: store.selection))")

            store.removeProject(a)
            check("nothing stays of a removed project", store.sessions.keys.allSatisfy { $0.projectID != a } && store.sessionLists[a] == nil
                  && !s.running && store.page != a)
            check("its conversations stay on disk", fm.fileExists(atPath: folders[0] + "/chat.jsonl"))
            for f in folders { try? fm.removeItem(atPath: f) }

            // A check that does not listen is stopped all the same.
            let setup = TaskSetup(), alive = dir + "/alive", asked = Date()
            let job = Task.detached { setup.runCommand("trap '' TERM; while :; do date > alive; sleep 0.2; done", in: dir) { _ in } }
            await wait(10) { fm.fileExists(atPath: alive) }
            let ran = fm.fileExists(atPath: alive)
            setup.stop()
            _ = await job.value
            try? await Task.sleep(nanoseconds: 300_000_000)
            try? fm.removeItem(atPath: alive)
            try? await Task.sleep(nanoseconds: 600_000_000)
            check("Stop ends a command that ignores it", ran && !fm.fileExists(atPath: alive) && Date().timeIntervalSince(asked) < 15)
            check.finish()
        }
    }
}
