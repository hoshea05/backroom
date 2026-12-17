import SwiftUI
import MarkdownUI

/// Chat and FAQ Markdown, rendered with MarkdownUI (GitHub style) on a clear background.
/// Remote images are never fetched; a small label is shown instead.
struct MarkdownView: View {
    let text: String
    @Environment(\.textZoom) private var zoom

    var body: some View {
        Markdown(text)
            .markdownTheme(zoom == 1 ? Self.theme : Self.theme(size: 14 * zoom))
            .markdownImageProvider(NoRemoteImages())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor static let theme: Theme = theme(size: 14)

    /// The chat theme at a given body size (text zoom); headings and code scale with it.
    @MainActor static func theme(size: CGFloat) -> Theme {
        Theme.gitHub
        .text {
            ForegroundColor(.primary)
            BackgroundColor(nil)
            FontSize(size)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            BackgroundColor(Color.secondary.opacity(0.15))
        }
    }
}

struct NoRemoteImages: ImageProvider {
    func makeImage(url: URL?) -> some View {
        Label(url?.lastPathComponent ?? "image", systemImage: "photo")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
