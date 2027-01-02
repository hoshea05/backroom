import Foundation
import Security

/// An Anthropic-compatible model endpoint that Claude Code can talk to.
struct Provider: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var baseURL: String
    /// Keychain service holding the API key. Empty = no key needed (e.g. local Ollama).
    var keychainService: String
    var mainModel: String        // default model (and "sonnet" slot)
    var proModel: String         // "opus" slot: hard work on DeepSeek when set and different from main
    var fastModel: String        // "haiku" slot and subagents
    /// CNY (or any currency) per 1M tokens.
    var mainPrice = Price()
    var proPrice = Price()
    var offPeakHalfPrice = false

    struct Price: Codable, Hashable {
        var cacheHit: Double = 0
        var input: Double = 0
        var output: Double = 0
    }

    var needsKey: Bool { !keychainService.isEmpty }

    /// Model names as shown to people (without Claude Code's `[1m]` marker).
    var mainName: String { mainModel.replacingOccurrences(of: "[1m]", with: "") }
    var proName: String { proModel.replacingOccurrences(of: "[1m]", with: "") }

    /// The Pro model can be used on demand only on DeepSeek, and only when a Pro model is set
    /// that differs from the main one. Everywhere else conversations stay on the main model.
    var canUsePro: Bool {
        baseURL.contains("api.deepseek.com") && !proModel.isEmpty && proName != mainName
    }

    /// How much dearer the Pro model is than the main one per token, from the prices set here,
    /// e.g. "3–8×". nil when Pro cannot be used or its prices are not higher.
    var proCostRange: String? {
        guard canUsePro else { return nil }
        let ratios = [(mainPrice.cacheHit, proPrice.cacheHit), (mainPrice.input, proPrice.input),
                      (mainPrice.output, proPrice.output)]
            .filter { $0.0 > 0 && $0.1 > 0 }.map { $0.1 / $0.0 }
        guard let low = ratios.min(), let high = ratios.max(), high > 1.05 else { return nil }
        let a = "\(max(1, Int(low.rounded())))", b = "\(max(1, Int(high.rounded())))"
        return a == b ? "\(a)×" : "\(a)–\(b)×"
    }

    /// Passed to `claude --settings`; overrides ~/.claude-ds/settings.json for this run only.
    func settingsJSON() -> String {
        let helper = needsKey
            ? "/usr/bin/security find-generic-password -s '\(KeyStore.item(keychainService))' -w"
            : "echo local"
        let obj: [String: Any] = [
            "apiKeyHelper": helper,
            "env": [
                "ANTHROPIC_BASE_URL": baseURL,
                "ANTHROPIC_MODEL": mainModel,
                "ANTHROPIC_DEFAULT_SONNET_MODEL": mainModel,
                "ANTHROPIC_DEFAULT_OPUS_MODEL": proModel,
                "ANTHROPIC_DEFAULT_HAIKU_MODEL": fastModel,
                "CLAUDE_CODE_SUBAGENT_MODEL": fastModel,
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// What `usage` (tokens per model, as Claude Code reports them) costs right now. Also goes into
    /// the record of every turn (TurnLog), from which `Outlook` tells how long the balance lasts.
    func charge(_ usage: UsageMeter.Usage, for source: ChargeSource) -> Double {
        let now = Date(), rate = offPeakHalfPrice ? Pricing.multiplier(at: now) : 1
        let use = usage.sorted { $0.key < $1.key }.map { model, u in
            func count(_ key: String) -> Double { (u[key] as? Double) ?? 0 }
            return TurnRecord.Use(model: model.replacingOccurrences(of: "[1m]", with: ""), miss: count("inputTokens"),
                                  hit: count("cacheReadInputTokens"), out: count("outputTokens"),
                                  cost: Pricing.cost(price(for: model), usage: u) * rate)
        }.filter { $0.tokens > 0 }
        let deepSeek = baseURL.contains("api.deepseek.com")
        let record = TurnRecord(start: min(source.start, now), end: now, kind: source.kind, project: source.project,
                                session: source.session, provider: name, deepSeek: deepSeek, use: use, worked: source.worked)
        TurnLog.add(record)
        return record.cost
    }

    func price(for model: String) -> Price {
        let m = model.replacingOccurrences(of: "[1m]", with: "")
        return (!proModel.isEmpty && m == proModel.replacingOccurrences(of: "[1m]", with: "")) ? proPrice : mainPrice
    }

    static let deepSeek = Provider(
        name: "DeepSeek",
        baseURL: "https://api.deepseek.com/anthropic",
        keychainService: "deepseek-api-key",
        mainModel: "deepseek-flash[1m]",
        proModel: "deepseek-v4-pro",
        fastModel: "deepseek-flash",
        mainPrice: Price(cacheHit: 0.04, input: 2.0, output: 8.0),
        proPrice: Price(cacheHit: 0.3, input: 9.0, output: 27.0),
        offPeakHalfPrice: true)

    static let ollama = Provider(
        name: "Ollama (local)",
        baseURL: "http://localhost:11434",
        keychainService: "",
        mainModel: "qwen3-coder",
        proModel: "qwen3-coder",
        fastModel: "qwen3-coder")

    static func custom() -> Provider {
        Provider(name: "Custom", baseURL: "https://", keychainService: "backroom-custom-\(UUID().uuidString.prefix(8))",
                 mainModel: "", proModel: "", fastModel: "")
    }
}

enum ProviderStore {
    static var file: String { Paths.configDir + "/backroom-providers.json" }

    static func load() -> [Provider] {
        guard let list = SafeFile.read([Provider].self, from: file), !list.isEmpty else { return [.deepSeek, .ollama] }
        return list
    }

    static func save(_ list: [Provider]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(list) {
            SafeFile.write(data, to: file)
        }
    }
}

/// Keys live in the login Keychain, written and read through /usr/bin/security so the
/// apiKeyHelper (also /usr/bin/security) can read them without extra prompts.
enum KeyStore {
    /// A self-test in a home folder of its own stays out of the Keychain: there is none there, and
    /// macOS would ask the person at the Mac whether to make one.
    static let closed: Bool = {
        let env = ProcessInfo.processInfo.environment
        guard env["BACKROOM_SELFTEST_DIR"] != nil, let real = getpwuid(getuid())?.pointee.pw_dir else { return false }
        return env["CFFIXED_USER_HOME"] != nil || env["HOME"] != String(cString: real)
    }()

    /// The Keychain item a key is read from. The Beta uses the real app's key until it is given one of its own,
    /// which goes into another item: it never changes the real one.
    static func item(_ service: String) -> String {
        guard Paths.beta, !service.isEmpty else { return service }
        lock.lock()
        let known = own[service]
        lock.unlock()
        let has = known ?? (run(["find-generic-password", "-s", service + "-beta"]) == 0)
        lock.lock()
        own[service] = has
        lock.unlock()
        return has ? service + "-beta" : service
    }

    /// Asking starts a system program, so the answer is kept for a while (a missing key only
    /// briefly, in case it is added outside Backroom).
    static func hasKey(_ service: String) -> Bool {
        lock.lock()
        let known = cache[service]
        lock.unlock()
        if let known, Date().timeIntervalSince(known.at) < (known.has ? 300 : 5) { return known.has }
        let has = run(["find-generic-password", "-s", item(service)]) == 0
        lock.lock()
        cache[service] = (has, Date())
        lock.unlock()
        return has
    }

    private static let lock = NSLock()
    private static var cache: [String: (has: Bool, at: Date)] = [:]
    /// Services the Beta has a key of its own for.
    private static var own: [String: Bool] = [:]

    @discardableResult
    static func save(_ key: String, service: String) -> Bool {
        defer {
            lock.lock()
            cache[service] = nil
            own[service] = nil
            lock.unlock()
        }
        let item = Paths.beta ? service + "-beta" : service
        return store(key, service: item)
    }

    private static func store(_ key: String, service: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = NSUserName()
        guard !key.isEmpty else { return false }
        // The old key goes only once the new one is there.
        if !put(key, service: service, account: account) {
            // An item made by another program can refuse the change: replace it, or put it back.
            guard let old = read(service, account: account) else { return false }
            guard run(["delete-generic-password", "-s", service, "-a", account]) == 0 else { return false }
            guard put(key, service: service, account: account) else {
                _ = put(old, service: service, account: account)
                return false
            }
        }
        // Older items of other accounts would hide it from readers, which ask by service alone.
        for other in accounts(service) where other != account {
            _ = run(["delete-generic-password", "-s", service, "-a", other])
        }
        return read(service) == key
    }

    /// Adds or changes an item and reads it again. The key goes through a pipe: every program can
    /// see the arguments of a running one.
    private static func put(_ key: String, service: String, account: String) -> Bool {
        func quoted(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let hex = key.utf8.map { String(format: "%02x", $0) }.joined()
        let line = "add-generic-password -U -s \(quoted(service)) -a \(quoted(account)) -X \(hex)\n"
        _ = run(["-i"], input: line)
        return read(service, account: account) == key
    }

    /// Everyone who has an item for this service. Reads no key, so the Mac does not ask.
    private static func accounts(_ service: String) -> [String] {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return [] }
        return (found as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
    }

    /// Reads a key (used only to ask the provider for the account balance).
    static func read(_ service: String, account: String? = nil) -> String? {
        guard !closed else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", service] + (account.map { ["-a", $0] } ?? []) + ["-w"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let s = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (s?.isEmpty ?? true) ? nil : s
    }

    private static func run(_ args: [String], input: String? = nil) -> Int32 {
        guard !closed else { return -1 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let pipe = input == nil ? nil : Pipe()
        if let pipe { p.standardInput = pipe }
        do { try p.run() } catch { return -1 }
        if let pipe, let input {
            try? pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? pipe.fileHandleForWriting.close()
        }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

/// Account balance, for providers that offer it (DeepSeek: GET /user/balance).
struct BalanceInfo {
    let text: String       // what is shown, e.g. "¥12.50"
    let cny: Double?       // numeric CNY total (nil if there is no positive CNY balance)
}

enum Balance {
    /// What a self-test shows instead of asking the provider.
    nonisolated(unsafe) static var sample: BalanceInfo?

    static func fetch(_ p: Provider) async -> BalanceInfo? {
        if let sample { return sample }
        guard p.baseURL.contains("api.deepseek.com"), p.needsKey,
              let key = KeyStore.read(KeyStore.item(p.keychainService)),
              let url = URL(string: "https://api.deepseek.com/user/balance") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let infos = o["balance_infos"] as? [[String: Any]] else { return nil }
        var parts: [String] = []
        var cny: Double?
        for b in infos {
            guard let cur = b["currency"] as? String, let total = b["total_balance"] as? String,
                  let v = Double(total), v > 0 else { continue }
            if cur == "CNY" { cny = (cny ?? 0) + v }
            parts.append((cur == "CNY" ? "¥" : cur == "USD" ? "$" : cur + " ") + total)
        }
        return BalanceInfo(text: parts.isEmpty ? "0" : parts.joined(separator: " · "), cny: cny)
    }
}
