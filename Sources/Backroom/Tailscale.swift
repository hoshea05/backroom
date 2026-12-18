import Foundation

/// One machine on the tailnet as `tailscale status --json` reports it.
struct TailscaleNode {
    let name: String
    let dnsName: String
    let os: String
    let ip: String
    let online: Bool
}

struct TailscaleStatus {
    let selfNode: TailscaleNode
    let peers: [TailscaleNode]
}

/// Tailscale helpers: list the machines on the tailnet (via the local `tailscale` CLI)
/// and find this machine's Tailscale IPv4 address. Mirrors windows/src/tailscale.js.
enum Tailscale {
    /// The port every Backroom host listens on (fixed, like the Windows line).
    static let defaultPort = 47810

    static func candidateBins() -> [String] {
        var list: [String] = []
        if let b = ProcessInfo.processInfo.environment["BACKROOM_TAILSCALE_BIN"], !b.isEmpty { list.append(b) }
        list += [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
            "tailscale",
        ]
        return list
    }

    /// Prefers a 100.x Tailscale address, else any IPv4 address, else "".
    static func ipv4(_ addrs: Any?) -> String {
        let list = (addrs as? [Any])?.map { String(describing: $0) } ?? []
        if let v = list.first(where: { $0.range(of: #"^100\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil }) { return v }
        if let v = list.first(where: { $0.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil }) { return v }
        return ""
    }

    static func cleanName(_ node: [String: Any]) -> String {
        if let h = node["HostName"] as? String, !h.isEmpty { return h }
        let dns = (node["DNSName"] as? String) ?? ""
        return String(dns.split(separator: ".").first ?? "")
    }

    private static func trimDot(_ s: String) -> String {
        s.hasSuffix(".") ? String(s.dropLast()) : s
    }

    /// Parse `tailscale status --json` into { self, peers }. Missing or malformed input yields nil.
    static func parseStatus(_ obj: Any?) -> TailscaleStatus? {
        guard let dict = obj as? [String: Any], let selfObj = dict["Self"] as? [String: Any] else { return nil }
        let selfNode = TailscaleNode(
            name: cleanName(selfObj),
            dnsName: trimDot((selfObj["DNSName"] as? String) ?? ""),
            os: (selfObj["OS"] as? String) ?? "",
            ip: ipv4(selfObj["TailscaleIPs"]),
            online: true)
        var peers: [TailscaleNode] = []
        if let peerObj = dict["Peer"] as? [String: Any] {
            for (_, v) in peerObj {
                guard let p = v as? [String: Any] else { continue }
                let ip = ipv4(p["TailscaleIPs"])
                guard !ip.isEmpty else { continue }
                peers.append(TailscaleNode(
                    name: cleanName(p),
                    dnsName: trimDot((p["DNSName"] as? String) ?? ""),
                    os: (p["OS"] as? String) ?? "",
                    ip: ip,
                    online: (p["Online"] as? Bool) ?? false))
            }
            peers.sort { $0.ip < $1.ip }
        }
        return TailscaleStatus(selfNode: selfNode, peers: peers)
    }

    private static func run(_ bin: String, _ args: [String], timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                if bin.contains("/") {
                    p.executableURL = URL(fileURLWithPath: bin)
                    p.arguments = args
                } else {
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                    p.arguments = [bin] + args
                }
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if p.isRunning { p.terminate() }
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    cont.resume(returning: String(data: data, encoding: .utf8))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    /// Runs `tailscale status --json`; returns the parsed status or an error message.
    static func runStatus(timeout: TimeInterval = 4) async -> (selfNode: TailscaleNode?, peers: [TailscaleNode], error: String?) {
        var lastError: String?
        for bin in candidateBins() {
            if bin.contains("/") && !FileManager.default.isExecutableFile(atPath: bin) { continue }
            guard let text = await run(bin, ["status", "--json"], timeout: timeout) else {
                lastError = "tailscale status failed"
                continue
            }
            if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
               let st = parseStatus(obj) {
                return (st.selfNode, st.peers, nil)
            }
            lastError = "Tailscale returned no status"
        }
        return (nil, [], lastError ?? "Tailscale is not available")
    }
}
