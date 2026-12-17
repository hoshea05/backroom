import Foundation

/// An Anthropic-compatible model endpoint that Claude Code can talk to.
struct Provider: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var baseURL: String
    /// Keychain service holding the API key. Empty = no key needed (e.g. local Ollama).
    var keychainService: String
    var mainModel: String        // default model (and "sonnet" slot)
    var proModel: String         // "opus" slot: planning and verdicts in slow-cook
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

    /// Passed to `claude --settings`; overrides ~/.claude-ds/settings.json for this run only.
    func settingsJSON() -> String {
        let helper = needsKey
            ? "/usr/bin/security find-generic-password -s '\(keychainService)' -w"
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
        guard let data = FileManager.default.contents(atPath: file),
              let list = try? JSONDecoder().decode([Provider].self, from: data), !list.isEmpty
        else { return [.deepSeek, .ollama] }
        return list
    }

    static func save(_ list: [Provider]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(list) {
            FileManager.default.createFile(atPath: file, contents: data)
        }
    }
}

/// Keys live in the login Keychain, written and read through /usr/bin/security so the
/// apiKeyHelper (also /usr/bin/security) can read them without extra prompts.
enum KeyStore {
    static func hasKey(_ service: String) -> Bool {
        run(["find-generic-password", "-s", service]) == 0
    }

    @discardableResult
    static func save(_ key: String, service: String) -> Bool {
        // Remove every older item with this service (any account), so readers get the new key.
        var guardCount = 0
        while run(["delete-generic-password", "-s", service]) == 0 && guardCount < 10 { guardCount += 1 }
        return run(["add-generic-password", "-U", "-s", service, "-a", NSUserName(), "-w", key]) == 0
    }

    private static func run(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
