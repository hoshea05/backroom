import Foundation

extension SelfTest {
    /// How long the window stands still in four situations. Prints times and checks nothing: the
    /// numbers depend on the Mac. Only runs in an empty test home, which it fills.
    static func runPerfTest(_ dir: String) {
        guard !FileManager.default.fileExists(atPath: Paths.projectsFile) else {
            print("PERF: set HOME and CFFIXED_USER_HOME to an empty folder"); exit(1)
        }
        // 12 projects with 100 conversations each, and one with 400.
        let text = String(repeating: "The parser keeps every line. ", count: 30)
        var projects: [Project] = []
        for p in 0..<13 {
            let project = Project(name: "p\(p)", path: dir + "/p\(p)")
            projects.append(project)
            try? FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
            for i in 0..<(p == 12 ? 400 : 100) {
                var lines = ["{\"type\":\"user\",\"cwd\":\"\(project.path)\",\"message\":{\"role\":\"user\",\"content\":\"Question \(i)\"}}"]
                for n in 0..<40 {
                    lines.append("{\"type\":\"assistant\",\"message\":{\"id\":\"m\(n)\",\"content\":[{\"type\":\"text\",\"text\":\"\(text)\"}]}}")
                }
                SafeFile.write(Data((lines.joined(separator: "\n") + "\n").utf8), to: SessionIndex.folder(for: project.path) + "/s\(p)-\(i).jsonl")
            }
        }
        SafeFile.write((try? JSONEncoder().encode(projects)) ?? Data(), to: Paths.projectsFile)
        try? Data(repeating: UInt8(ascii: "x"), count: 300_000).write(to: URL(fileURLWithPath: dir + "/long.txt"))
        // Slow to start, as the real one; then a long run of commands with long outputs.
        fakeClaude(dir, "perf", #"""
        #!/bin/sh
        [ "$1" = "--help" ] && exit 0
        sleep 1
        printf '{"type":"system","subtype":"init","session_id":"PERF","slash_commands":[]}\n'
        while read -r line; do
          case "$line" in *commands*)
            i=0
            while [ $i -lt 200 ]; do
              i=$((i+1))
              printf '{"type":"assistant","message":{"id":"m%s","content":[{"type":"tool_use","id":"t%s","name":"Read","input":{"file_path":"/x/a.txt"}}],"usage":{"input_tokens":1}}}\n' $i $i
              printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t%s","content":"' $i
              cat "$(dirname "$0")/long.txt"
              printf '"}]}}\n'
            done;;
          esac
          printf '{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}\n'
        done
        """#)

        Task { @MainActor in
            let freeze = FreezeMeter()
            func report(_ what: String, _ started: Date) {
                print(String(format: "PERF %@: %.0f ms in all, longest freeze %.0f ms, frozen %.0f ms", what,
                             Date().timeIntervalSince(started) * 1000, freeze.longest * 1000, freeze.total * 1000))
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            freeze.reset()
            var start = Date()
            let store = AppStore()
            let ready = Date().timeIntervalSince(start)
            await wait(60) { projects.allSatisfy { store.sessionLists[$0.id] != nil } }
            await freeze.settle()
            print(String(format: "PERF window ready: %.0f ms", ready * 1000))
            report("launch, 1600 conversations", start)

            freeze.reset()
            start = Date()
            store.refresh(projects[12].id)
            await freeze.settle()
            report("end of a turn, 400 conversations", start)

            let s = ClaudeSession(project: projects[0])
            freeze.reset()
            start = Date()
            s.send("look", images: [Attachment(name: "big", data: Data(count: 5_000_000), mediaType: "image/png")],
                   effort: .natural, provider: fakeProvider)
            await wait(60) { !s.busy }
            await freeze.settle()
            report("sending a 5 MB picture", start)

            freeze.reset()
            start = Date()
            s.send("commands", effort: .natural, provider: fakeProvider)
            await wait(120) { !s.busy }
            await freeze.settle()
            report("200 outputs of 300 KB", start)
            s.stop()
            exit(0)
        }
    }

    /// Asks the main thread for a sign of life all the time and notes how long each answer takes.
    private final class FreezeMeter: @unchecked Sendable {
        private let lock = NSLock()
        private var longestSeen = 0.0, sum = 0.0

        init() {
            Thread.detachNewThread { [self] in
                let answer = DispatchSemaphore(value: 0)
                while true {
                    let asked = Date()
                    DispatchQueue.main.async { answer.signal() }
                    answer.wait()
                    let took = Date().timeIntervalSince(asked)
                    lock.withLock {
                        longestSeen = max(longestSeen, took)
                        // A frame of a 60 Hz screen is missed.
                        if took > 0.016 { sum += took }
                    }
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }
        }
        var longest: Double { lock.withLock { longestSeen } }
        var total: Double { lock.withLock { sum } }
        func reset() { lock.withLock { longestSeen = 0; sum = 0 } }
        /// Lets the last freeze be seen.
        @MainActor func settle() async { for _ in 0..<5 { try? await Task.sleep(nanoseconds: 20_000_000) } }
    }
}
