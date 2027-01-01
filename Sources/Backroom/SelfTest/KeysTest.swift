import Foundation

extension SelfTest {
    /// Saving an API key, with a made-up one in the real login Keychain. It takes its items out again.
    static func runKeysTest() {
        guard !KeyStore.closed else {
            print("KEYS: SKIPPED, it needs the real home folder, where the login Keychain is")
            exit(0)
        }
        let check = Checks("KEYS")
        let service = "backroom-selftest-" + UUID().uuidString
        func security(_ args: String...) -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return -1 }
            p.waitUntilExit()
            return p.terminationStatus
        }
        check("an older item of another account", security("add-generic-password", "-s", service, "-a", "someone-else", "-w", "old") == 0)
        check("a key is saved", KeyStore.save("sk-first", service: service) && KeyStore.read(service) == "sk-first")
        check("the older item is gone", KeyStore.read(service, account: "someone-else") == nil)
        check("with signs in it", KeyStore.save(" a\"b\\\\c'd $e \n", service: service) && KeyStore.read(service) == "a\"b\\\\c'd $e")
        check("nothing typed changes nothing", !KeyStore.save("  ", service: service) && KeyStore.read(service) == "a\"b\\\\c'd $e")
        check("there is one item", security("delete-generic-password", "-s", service) == 0 && security("delete-generic-password", "-s", service) != 0)
        check.finish()
    }
}
