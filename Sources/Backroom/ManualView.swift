import SwiftUI
import MarkdownUI

/// The user manual: the Markdown pages in `docs/manual`, which are also read on GitHub.
/// `build-app.sh` copies the folder into the app.
struct Manual {
    static let windowTitle = "Backroom Manual"
    static let index = "README.md"
    static let onGitHub = URL(string: "https://github.com/hoshea05/backroom/blob/mac/dev/docs/manual/README.md")!

    struct Page: Identifiable, Equatable {
        let file: String
        let title: String
        let text: String
        var id: String { file }
    }

    let folder: URL
    /// The table of contents first, then its pages in the order it lists them.
    let pages: [Page]

    func page(_ file: String) -> Page? { pages.first { $0.file == file } }

    /// Pages whose title or text contains the words searched for.
    func pages(matching query: String) -> [Page] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? pages : pages.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.text.localizedCaseInsensitiveContains(q) }
    }

    /// nil when the folder has no table of contents.
    static func load(_ folder: URL) -> Manual? {
        func read(_ file: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8) }
        guard let contents = read(index) else { return nil }
        var pages = [Page(file: index, title: title(of: contents) ?? "Manual", text: contents)]
        // Lines such as `3. [Title](page.md)`.
        for m in contents.matches(of: #/(?m)^\d+\. \[([^\]]+)\]\(([\w-]+\.md)\)/#) {
            let file = String(m.output.2)
            if let text = read(file) { pages.append(Page(file: file, title: String(m.output.1), text: text)) }
        }
        return Manual(folder: folder, pages: pages)
    }

    /// Inside the app; next to the sources when run with `swift run`.
    static func load() -> Manual? {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("Manual", isDirectory: true)
        let source = URL(fileURLWithPath: "docs/manual", isDirectory: true)
        return bundled.flatMap(load) ?? load(source)
    }

    /// The first heading.
    private static func title(of text: String) -> String? {
        text.split(separator: "\n").first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) }
    }

    /// Links and pictures in a page that point to files the manual does not have.
    func brokenLinks(in page: Page) -> [String] {
        page.text.matches(of: #/\]\(([^)\s]+)\)/#).map { String($0.output.1) }.filter { target in
            guard !target.hasPrefix("https://") else { return false }
            return target.hasSuffix(".md") ? self.page(target) == nil
                : NSImage(contentsOf: folder.appendingPathComponent(target)) == nil
        }
    }
}

struct ManualView: View {
    @AppStorage(TextZoom.key) private var textZoom = 1.0
    @State private var manual = Manual.load()
    @State private var current: String? = Manual.index
    @State private var query = ""

    var body: some View {
        if let manual {
            NavigationSplitView {
                List(manual.pages(matching: query), selection: $current) { Text($0.title) }
                    .navigationSplitViewColumnWidth(min: 200, ideal: 240)
                    .searchable(text: $query, placement: .sidebar)
            } detail: {
                if let page = manual.page(current ?? Manual.index) {
                    ScrollView { content(page, manual) }
                        .id(page.id)   // a new page starts at its top
                }
            }
            .frame(minWidth: 720, minHeight: 480)
        } else {
            ContentUnavailableView {
                Label("The manual is missing in this copy of Backroom", systemImage: "book")
            } actions: {
                Link("Open it on GitHub", destination: Manual.onGitHub)
            }
            .frame(minWidth: 480, minHeight: 320)
        }
    }

    private func content(_ page: Manual.Page, _ manual: Manual) -> some View {
        Markdown(page.text, baseURL: manual.folder, imageBaseURL: manual.folder)
            .markdownTheme(MarkdownView.theme(size: 14 * textZoom))
            .markdownImageProvider(ManualImages())
            .textSelection(.enabled)
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: .infinity)
            .environment(\.openURL, OpenURLAction { url in
                guard url.isFileURL else { return .systemAction }
                if manual.page(url.lastPathComponent) != nil { current = url.lastPathComponent }
                return .handled
            })
    }
}

/// Pictures that come with the manual; nothing is fetched.
private struct ManualImages: ImageProvider {
    @ViewBuilder func makeImage(url: URL?) -> some View {
        if let url, url.isFileURL, let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFit()
                .frame(maxWidth: image.size.width)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
        }
    }
}

struct OpenManualButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(Manual.windowTitle) { openWindow(id: "manual") }
            .keyboardShortcut("?", modifiers: .command)
    }
}
