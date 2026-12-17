import Foundation

/// One short, non-streaming request to the provider's Anthropic-compatible endpoint.
/// Used for small helper jobs (Auto mode checks, titles). Returns nil on any failure.
enum ProviderCall {
    static func complete(_ provider: Provider, system: String, user: String,
                         maxTokens: Int = 120, timeout: TimeInterval = 15) async -> String? {
        guard let url = URL(string: provider.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/messages")
        else { return nil }
        let key = provider.needsKey ? (KeyStore.read(provider.keychainService) ?? "") : "local"
        let body: [String: Any] = [
            "model": provider.fastModel.isEmpty ? provider.mainModel : provider.fastModel,
            "max_tokens": maxTokens,
            "thinking": ["type": "disabled"],
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = o["content"] as? [[String: Any]] else { return nil }
        let text = content.compactMap { $0["text"] as? String }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// A hand-off note so a fresh session can pick up where a long one stopped.
enum HandOff {
    static func make(for file: String, provider: Provider) async -> String? {
        let first = SessionIndex.excerpt(file, limit: 1500)
        let last = SessionIndex.tail(file)
        guard !last.isEmpty else { return nil }
        let system = """
        You write a hand-off note so a new coding session can continue this conversation without its history.
        Use the same language as the user's messages. At most 180 words, plain bullet points:
        goal; decisions and owner preferences; what is done (with file names); what is next or still open.
        No greetings, no commentary.
        """
        return await ProviderCall.complete(provider, system: system,
                                           user: "Start of the conversation:\n\(first)\n\nLatest part:\n\(last)",
                                           maxTokens: 700, timeout: 60)
    }
}

/// Short conversation titles, in the conversation's own language.
enum TitleMaker {
    static func make(for file: String, provider: Provider) async -> String? {
        let excerpt = SessionIndex.excerpt(file)
        guard !excerpt.isEmpty else { return nil }
        let system = """
        Write a short title for this conversation, in the same language as the user's messages.
        Chinese: at most 12 characters. Other languages: at most 6 words. Name the topic or task,
        not the people. No quotes, no trailing punctuation, no emoji. Reply with the title only.
        """
        guard var t = await ProviderCall.complete(provider, system: system, user: excerpt, maxTokens: 40)
        else { return nil }
        t = t.components(separatedBy: .newlines).first ?? t
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’「」《》。.:：#*"))
        return t.isEmpty ? nil : String(t.prefix(40))
    }
}
