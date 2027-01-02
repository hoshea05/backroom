import Foundation

/// One short, non-streaming request to the provider's Anthropic-compatible endpoint.
/// Used for small helper jobs (Auto mode checks, titles). Returns nil on any failure.
enum ProviderCall {
    static func complete(_ provider: Provider, for job: TurnRecord.Kind, system: String, user: String,
                         maxTokens: Int = 120, timeout: TimeInterval = 15) async -> String? {
        guard let url = URL(string: provider.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/messages")
        else { return nil }
        let key = provider.needsKey ? (KeyStore.read(KeyStore.item(provider.keychainService)) ?? "") : "local"
        let model = provider.fastModel.isEmpty ? provider.mainModel : provider.fastModel
        let body: [String: Any] = [
            "model": model,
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
        let start = Date()
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let u = o["usage"] as? [String: Any] { _ = provider.charge([model: usage(u)], for: ChargeSource(kind: job, start: start)) }
        guard let content = o["content"] as? [[String: Any]] else { return nil }
        let text = content.compactMap { $0["text"] as? String }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The API's names for what Claude Code calls `inputTokens` and so on.
    static func usage(_ u: [String: Any]) -> [String: Any] {
        func count(_ key: String) -> Double { (u[key] as? NSNumber)?.doubleValue ?? 0 }
        return ["inputTokens": count("input_tokens") + count("cache_creation_input_tokens"),
                "cacheReadInputTokens": count("cache_read_input_tokens"), "outputTokens": count("output_tokens")]
    }
}

/// Whether a request needs the most thought there is. Costs a tiny call; without a clear answer it
/// gets the usual depth.
enum DepthJudge {
    static func judge(_ text: String, provider: Provider) async -> Thinking {
        guard text.count >= 6, !text.hasPrefix("/") else { return .usual }
        let system = """
        You rate one message an owner sends to a coding agent. Reply with one word only.
        high = hard to get right: a bug with an unclear cause, a design with real trade-offs, concurrency, security, data
        migration, or a change across many files. low = everything else: questions, small or ordinary changes, running something.
        """
        let answer = await ProviderCall.complete(provider, for: .depth, system: system, user: String(text.prefix(4000)), maxTokens: 5, timeout: 8)
        return answer?.lowercased().hasPrefix("high") == true ? .max : .usual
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
        return await ProviderCall.complete(provider, for: .handOff, system: system,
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
        guard var t = await ProviderCall.complete(provider, for: .title, system: system, user: excerpt, maxTokens: 40)
        else { return nil }
        t = t.components(separatedBy: .newlines).first ?? t
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’「」《》。.:：#*"))
        return t.isEmpty ? nil : String(t.prefix(40))
    }
}
