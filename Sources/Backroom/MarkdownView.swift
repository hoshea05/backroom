import SwiftUI
import MarkdownUI

/// Chat and FAQ Markdown, rendered with MarkdownUI (GitHub style) on a clear background.
/// Remote images are never fetched; a small label is shown instead.
struct MarkdownView: View {
    let text: String

    var body: some View {
        Markdown(text)
            .markdownTheme(Self.theme)
            .markdownImageProvider(NoRemoteImages())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor static let theme: Theme = Theme.gitHub
        .text {
            ForegroundColor(.primary)
            BackgroundColor(nil)
            FontSize(14)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            BackgroundColor(Color.secondary.opacity(0.15))
        }
}

struct NoRemoteImages: ImageProvider {
    func makeImage(url: URL?) -> some View {
        Label(url?.lastPathComponent ?? "image", systemImage: "photo")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
