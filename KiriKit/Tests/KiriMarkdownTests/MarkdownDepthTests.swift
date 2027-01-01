import Foundation
import Testing
@testable import KiriMarkdown

/// Texts with many blocks or marks in one another, which once filled the
/// stack and ended the app. Each runs in a task, as the preview does: there
/// the stack is small.
@Suite struct MarkdownDepthTests {
    private static let deep: [(name: String, text: @Sendable (Int) -> String)] = [
        ("quotes", { String(repeating: "> ", count: $0) + "hello" }),
        ("emphasis", { String(repeating: "*a **b ", count: $0 / 2) + "hello" + String(repeating: " b** a*", count: $0 / 2) }),
        ("pictures", { String(repeating: "![", count: $0) + "hello" + String(repeating: "](a.png)", count: $0) }),
        ("strikethrough", { String(repeating: "~~a ~b ", count: $0 / 2) + "hello" + String(repeating: " b~ a~~", count: $0 / 2) }),
        ("lists", { n in (0..<n).map { String(repeating: "  ", count: $0) + "- hello" }.joined(separator: "\n") }),
        ("lists on a line", { String(repeating: "- ", count: $0) + "hello" }),
        ("quoted lists", { String(repeating: "> - ", count: $0 / 2) + "hello" }),
    ]

    @Test(arguments: [10, 70, 400, 3000], deep.indices)
    func aDeepTextRenders(levels: Int, kind: Int) async {
        let text = Self.deep[kind].text(levels)
        let html = await Task.detached { MarkdownHTML.render(text).html }.value
        #expect(html.contains("hello"), "\(Self.deep[kind].name), \(levels) levels")
    }

    @Test func quotesShowUpToTheLimit() async {
        func quotes(_ levels: Int) async -> Int {
            let text = String(repeating: "> ", count: levels) + "hello"
            let html = await Task.detached { MarkdownHTML.render(text).html }.value
            return html.components(separatedBy: "<blockquote").count - 1
        }
        // (The paragraph and its text are levels too.)
        #expect(await quotes(MarkdownDepth.limit - 2) == MarkdownDepth.limit - 2)
        #expect(await quotes(MarkdownDepth.limit - 1) == 0)
    }

    @Test func aTextThatIsTooDeepShowsAsItIs() {
        let text = "a <b> & c\n\n" + String(repeating: ">", count: 100_000) + " hello"
        let html = MarkdownHTML.render(text).html
        #expect(html.contains("<pre><code>a &lt;b&gt; &amp; c\n\n&gt;&gt;"))
        #expect(!html.contains("<blockquote"))
    }

    @Test(arguments: [400, 3000])
    func placesAndHeadingsInADeepText(levels: Int) async {
        let text = "# Title\n\n" + String(repeating: "> ", count: levels) + "hello\n\nSome words\n"
        let (place, line) = await Task.detached {
            (MarkdownHTML.place(of: "words", after: 0, inBlockAt: 5, of: text), MarkdownHTML.line(ofHeading: "Title", in: text))
        }.value
        let isRead = levels <= MarkdownDepth.limit
        #expect(place == MarkdownPlace(line: 5, column: isRead ? 6 : 1))
        #expect(line == (isRead ? 1 : nil))
    }

    @Test func theDepthIsTheOneOfTheTree() {
        #expect(MarkdownDepth.depth(of: "") == 0)
        #expect(MarkdownDepth.depth(of: "# Title\n\nSome *words*\n") == 3)
        #expect(MarkdownDepth.depth(of: "> > a") == 4)
        #expect(MarkdownDepth.depth(of: "| a |\n|---|\n| **b** |") == 5)
    }

    @Test(arguments: [40, 5000])
    func listsInListsInTheFrontMatter(levels: Int) async {
        let flow = "---\na: " + String(repeating: "[", count: levels) + "hello" + String(repeating: "]", count: levels) + "\n---\n"
        let html = await Task.detached { MarkdownHTML.render(flow).html }.value
        #expect(html.contains("hello"))
    }

    @Test(arguments: [40, 1000])
    func mapsInMapsInTheFrontMatter(levels: Int) async {
        let maps = "---\n" + (0..<levels).map { String(repeating: " ", count: $0) + "a:\n" }.joined()
            + String(repeating: " ", count: levels) + "b: hello\n---\n"
        let html = await Task.detached { MarkdownHTML.render(maps).html }.value
        #expect(html.contains("hello"))
        #expect(html.contains("<table>") == (levels == 40))
    }
}
