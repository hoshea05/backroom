import SwiftUI
import AppKit

extension SelfTest {
    /// Checks the Markdown parser. With a folder in `out`, also draws a sample in light and dark.
    static func runMarkdownTest() {
        let out = option("OUT")
        var failed = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failed += 1 } }
        func parse(_ s: String) -> [MDBlock] { MarkdownParser.parse(s) }
        check("bold next to Chinese punctuation",
              parse("**注意：**请看 `a**b` 和**“重点”**内容") == [.paragraph([
                .strong([.text("注意：")]), .text("请看 "), .code("a**b"), .text(" 和"), .strong([.text("“重点”")]), .text("内容")])])
        check("lines of Chinese join without a space", parse("中文\n换行 a\nb") == [.paragraph([.text("中文换行 a b")])])
        check("a list with code and tasks", parse("1. a\n   ```sh\n   ls\n   ```\n2. - [x] b") == [.list(start: 1, tight: true, [
            MDItem(checked: nil, blocks: [.paragraph([.text("a")]), .code(language: "sh", "ls")]),
            MDItem(checked: nil, blocks: [.list(start: nil, tight: true, [MDItem(checked: true, blocks: [.paragraph([.text("b")])])])]),
        ])])
        check("a table", parse("| a | b |\n|:-:|--:|\n| 1 | 2 |") == [.table([.center, .right], [[[.text("a")], [.text("b")]], [[.text("1")], [.text("2")]]])])
        check("half a code block, as while it is written", parse("```py\nx = 1") == [.code(language: "py", "x = 1")])
        let code = "let x = \"a\" // b"
        check("code is coloured", CodeHighlighter.pieces(code, language: "swift").map { (code as NSString).substring(with: $0.range) } == ["let", "\"a\"", "// b"])
        // A reply that grows piece by piece ends up like one that is drawn at once.
        func look(_ parts: [MDPart]) -> [String] {
            parts.map { part in
                switch part.content {
                case .text(let s): return "text " + s.string
                case .table(let s, _): return "table " + s.string
                case .code(let language, let s): return "code \(language) \(part.indent) " + s.string
                case .image(let url): return "image " + url.path
                case .rule: return "rule"
                }
            }
        }
        let long = Array(repeating: markdownSample, count: 3).joined(separator: "\n\n")
        var same = true
        for end in stride(from: 1, through: long.count, by: 7) {
            let text = String(long.prefix(end))
            if look(MarkdownText.parts(text, size: 14)) != look(MarkdownText.whole(text, size: 14, base: nil).parts) {
                print("differs at", end); same = false; break
            }
        }
        check("a growing reply looks the same as a finished one", same)
        // SwiftUI measures at widths it then does not use; the text has to stay as wide as its view.
        let words = NSAttributedString(string: String(repeating: "some words that wrap ", count: 30), attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let prose = MDTextView.make(wraps: true)
        prose.show(words)
        prose.setFrameSize(NSSize(width: 600, height: prose.height(for: 600)))
        let room = prose.frame.height
        check("narrower text is longer", prose.height(for: 300) > room)
        prose.viewWillDraw()
        prose.layoutManager?.ensureLayout(for: prose.textContainer!)
        check("text fits its view after another width was only measured", (prose.layoutManager?.usedRect(for: prose.textContainer!).height ?? 0) <= room)
        if let out {
            let view = MarkdownView(text: markdownSample).padding(24).frame(width: 768).background(Color(nsColor: .windowBackgroundColor))
            snapshot(view, out + "/light.png", dark: false)
            snapshot(view, out + "/dark.png", dark: true)
        }
        print(failed == 0 ? "MARKDOWN OK" : "MARKDOWN FAILED \(failed)")
        exit(failed == 0 ? 0 : 1)
    }

    private static let markdownSample = """
    # 标题一 Heading one
    A paragraph with **bold**, *italic*, ~~struck~~ text, `inline code` and a [link](https://example.com). It is long enough to wrap onto a second line, so that the space between the lines can be seen, and `a longer piece of inline code that may wrap` too.

    **注意：**这一段是中文，用来检查 `代码` 和标点旁边的**加粗**效果，也要足够长，才能看到换行以后的行距是否合适，读起来是不是舒服。
    ## Heading two
    - first point
    - second point with `code` that is long enough to wrap onto the next line, which has to start under the text and not under the bullet
      - nested point
        - third level
      - another one
    - last point

    ### Heading three
    1. Run the build:
       ```bash
       cd ~/project && swift build -c release # quiet
       ```
    2. Then look at the result.

       A second paragraph in the same item.
    10. Tenth

    - [x] done
    - [ ] still open

    > A quote with **bold** text that is long enough to wrap onto a second line, so that the bar at its left can be checked.
    >
    > > And a quote in it.

    ```swift
    /// Loads the rules.
    @MainActor func load(_ path: String) async throws -> [Rule] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] } // a long line that needs to scroll sideways
        return text.split(separator: "\\n").map { Rule(String($0), weight: 1.5) }
    }
    ```

    | File | 说明 | Lines |
    |:-----|:----:|------:|
    | `Rules.swift` | reads the list **once** | 120 |
    | `MarkdownText.swift` | 把 Markdown 变成文字，这一格比较长，需要换行才能放得下全部的内容 | 1,024 |

    ---

    ```
    plain text without a language, such as a prompt to copy, whose long lines wrap instead of running out of the card at the right
    ```
    ```diff
    + added
    - removed
    ```
    The end.
    """
}
