import SwiftUI

/// Above an incognito session: what is not kept, and the way out.
struct IncognitoHeader: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash").ui(13)
            Text("Incognito").ui(13, .semibold)
            Text("Not saved, and gone when you end it or quit Backroom").ui(13).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            if case .incognito(let token) = store.selection {
                Button("End") { store.endIncognito(token) }
                    .help("End this session. Its messages cannot be brought back.")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .help("Claude does not use or write memory here. Files it changes stay changed, the messages still go to the provider, and the cost counts as usual.")
    }
}

private struct IncognitoKey: EnvironmentKey { static let defaultValue: IncognitoFiles? = nil }
extension EnvironmentValues {
    /// The files of the incognito session the view belongs to.
    var incognito: IncognitoFiles? {
        get { self[IncognitoKey.self] }
        set { self[IncognitoKey.self] = newValue }
    }
}
