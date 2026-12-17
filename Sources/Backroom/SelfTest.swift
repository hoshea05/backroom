import SwiftUI
import Foundation
import AppKit

/// Headless check of the session pipeline (used during development):
/// BACKROOM_SELFTEST_DIR=<empty dir> BACKROOM_SELFTEST_PROMPT="..." Backroom
/// Auto-allows the first permission request, denies the rest, prints items, exits.
@MainActor
enum SelfTest {
    static var timer: Timer?

    static func run(dir: String) {
        let env = ProcessInfo.processInfo.environment
        if let out = env["BACKROOM_SELFTEST_RENDERCHAT"], let file = env["BACKROOM_SELFTEST_FILE"] {
            let info = SessionInfo(id: "x", title: "x", date: Date(), file: file)
            let s = ClaudeSession(project: Project(name: "x", path: dir), resume: info)
            let blocks = DisplayBlock.group(s.items)
            let view = VStack(alignment: .leading, spacing: 10) {
                ForEach(blocks) { b in
                    switch b {
                    case .single(let item): ItemView(item: item)
                    case .tools(_, let items): ToolGroupView(items: items, live: false)
                    }
                }
            }.padding(16).frame(width: 640).background(Color(nsColor: .windowBackgroundColor))
            let r = ImageRenderer(content: view)
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: out)); print("RENDERED")
            }
            exit(0)
        }
        if let out = env["BACKROOM_SELFTEST_RENDER"] {
            let store = AppStore()
            let md = env["BACKROOM_SELFTEST_MD"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? FAQView.faq(store.activeProvider); let view = MarkdownView(text: md).padding(24).frame(width: 640)
                .background(Color(nsColor: .windowBackgroundColor))
            let r = ImageRenderer(content: view)
            r.scale = 1
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: out))
                print("RENDERED", out)
            }
            exit(0)
        }
        if let file = env["BACKROOM_SELFTEST_TITLE"] {
            Task {
                let t = await TitleMaker.make(for: file, provider: AppStore().activeProvider)
                print("TITLE:", t ?? "nil"); exit(0)
            }
            return
        }
        if env["BACKROOM_SELFTEST_CLAUDE"] != nil {
            let start = Date()
            let result = ClaudeImport.assign(projects: ProjectStore.load())
            for p in ProjectStore.load() {
                let list = result[p.id] ?? []
                print("PROJECT:", p.name, list.count)
                for s in list.prefix(4) { print("   ", s.title.prefix(50)) }
            }
            print(String(format: "TIME: %.1fs", Date().timeIntervalSince(start)))
            exit(0)
        }
        if env["BACKROOM_SELFTEST_LIST"] != nil {
            let list = SessionIndex.list(projectPath: dir)
            for s in list { print("SESSION:", s.id.prefix(8), s.date, s.title) }
            if let first = list.first {
                let replayed = ClaudeSession(project: Project(name: "x", path: dir), resume: first)
                print("REPLAY items:", replayed.items.count)
                for item in replayed.items.prefix(6) { print("  ", item.id.prefix(10), String(describing: item).prefix(110)) }
            }
            exit(0)
        }
        let prompt = env["BACKROOM_SELFTEST_PROMPT"] ?? "Create hello.txt containing hi, then run `cat hello.txt`."
        let effort = Effort(rawValue: env["BACKROOM_SELFTEST_LEVEL"] ?? "quick") ?? .quick
        let session = ClaudeSession(project: Project(name: "selftest", path: dir))
        var answered = 0
        var started = Date()
        var imgs: [Attachment] = []
        if let path = env["BACKROOM_SELFTEST_IMAGE"], let img = NSImage(contentsOfFile: path),
           let att = ComposerField.Coordinator.attachment(img, name: "test") { imgs.append(att) }
        if let m = env["BACKROOM_SELFTEST_MODE"], let pm = PermissionMode(rawValue: m) { session.mode = pm }
        session.onModeChange = { print("MODE CHANGED:", $0.label) }
        session.send(prompt, images: imgs, effort: effort, provider: ProviderStore.load().first ?? .deepSeek)
        started = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                if let req = session.pending.first {
                    print("PERMISSION:", req.toolName, "|", req.detail.prefix(120).replacingOccurrences(of: "\n", with: " "))
                    session.answer(req, allow: answered < (Int(env["BACKROOM_SELFTEST_ALLOW"] ?? "2") ?? 2))
                    answered += 1
                }
                let timedOut = Date().timeIntervalSince(started) > 900
                if (!session.busy && Date().timeIntervalSince(started) > 3) || timedOut {
                    for item in session.items {
                        switch item {
                        case .user(_, let t, let im, let f): print("USER:", t, im.count, f)
                        case .assistant(_, let t): print("ASSISTANT:", t.prefix(300))
                        case .tool(_, let n, let s, let r, let e):
                            print("TOOL:", n, s, "->", e ? "ERROR" : "ok", (r ?? "nil").prefix(80))
                        case .note(_, let t): print("NOTE:", t)
                        case .thinking(_, let t, let sec): print("THINKING:", Int(sec), "s", t.prefix(60))
                        }
                    }
                    print(String(format: "COST: ¥%.4f  session=%@  timedOut=%@", session.costCNY,
                                 session.sessionID ?? "nil", timedOut ? "yes" : "no"))
                    session.stop()
                    exit(0)
                }
            }
        }
    }
}
