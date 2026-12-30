import Foundation
import Testing
@testable import KiriKit

@Suite struct MarkdownFormatterTests {
    private func format(_ text: String, _ width: Int = 20, wrap: ProseWrap? = .always, name: String = "a.md") throws -> String {
        var options = FormatOptions()
        options.width = width
        options.proseWrap = wrap
        let out = try MarkdownFormatter().formatted(FormatSource(text: text, fileName: name), options: options)
        #expect(try MarkdownFormatter().formatted(FormatSource(text: out, fileName: name), options: options) == out, "the second run")
        return out
    }

    private func stays(_ text: String, _ width: Int = 10, name: String = "a.md", _ location: SourceLocation = #_sourceLocation) throws {
        #expect(try format(text, width, name: name) == text, sourceLocation: location)
    }

    // MARK: Paragraphs

    @Test func paragraphsAreFilled() throws {
        #expect(try format("one two three four five six\n\nseven\neight\n") == "one two three four\nfive six\n\nseven eight\n")
        // A line may have all of the columns.
        #expect(try format("aaaa bbbb", 9) == "aaaa bbbb")
        #expect(try format("aaaa bbbb", 8) == "aaaa\nbbbb")
        #expect(try format("ééé ééé", 7) == "ééé ééé")
        // A word that is too long has a line of its own.
        #expect(try format("a https://example.com/long b", 10) == "a\nhttps://example.com/long\nb")
        #expect(try format("one\ntwo  three\n", wrap: .never) == "one two three\n")
        try stays("")
        try stays("\n\n")
    }

    @Test func listsAndQuotes() throws {
        #expect(try format("- one two three four\n- five\n  six\n") == "- one two three four\n- five six\n")
        #expect(try format("- one two three four five\n", 20) == "- one two three four\n  five\n")
        #expect(try format("10. one two three four\n", 20) == "10. one two three\n    four\n")
        #expect(try format("> one two three four five\n") == "> one two three four\n> five\n")
        #expect(try format("> - one two three four\n>   - five six seven eight\n") == "> - one two three\n>   four\n>   - five six seven\n>     eight\n")
        #expect(try format(">- one two three four five\n") == ">- one two three\n>   four five\n")
        #expect(try format("- one\n\n  two three four five six\n") == "- one\n\n  two three four\n  five six\n")
        #expect(try format("-\tone two three four\n", 16) == "-\tone two\n \tthree four\n")
        // A line without the markup of its paragraph gets it.
        #expect(try format("> one\ntwo\n") == "> one two\n")
        #expect(try format("- one two three\nfour five six\n") == "- one two three four\n  five six\n")
        #expect(try format("- [ ] one two three four\n") == "- [ ] one two three\n      four\n")
        #expect(try format("[^1]: one two three four\n") == "[^1]: one two three\n    four\n")
    }

    @Test func definitions() throws {
        #expect(try format("Name\nOther\n: one two three four five\n") == "Name\nOther\n: one two three four\n  five\n")
        #expect(try format("- Name\n  - : one two three four five\n") == "- Name\n  - : one two three\n    four five\n")
    }

    // MARK: What stays in a paragraph

    @Test func lineBreaksThatShow() throws {
        try stays("one  \ntwo\\\nthree<br>\nfour<br />\nfive\n", 80)
        #expect(try format("one two three  \nfour five\nsix", 8) == "one two\nthree  \nfour\nfive six")
        // A "\" at the end of a word is none, and must not become one.
        #expect(try format("one C:\\ two", 6) == "one\nC:\\ two")
        #expect(try format("one\\\\\ntwo", 80) == "one\\\\ two")
    }

    @Test func partsThatStayInOneLine() throws {
        for part in ["`a b  c`", "``a ` b``", "[a b](c)", "[a b][c d]", "[a `b c` d](<e f> \"g h\")", "![a b](c 'd e')", "[![a b](c)](d)",
                     "[[a b]]", "{{ a b }}", "{% a b %}", "$a + b$", "[a](b){:c d}"] {
            #expect(try format("x \(part) y", 2) == "x\n\(part)\ny", "\(part)")
        }
        // HTML could start a block, so it also stays with the word before it.
        for part in ["<a href=\"b c\">", "<!-- a b -->"] { #expect(try format("x \(part) y", 2) == "x \(part)\ny", "\(part)") }
        #expect(try format("costs $5 or $6", 5) == "costs\n$5 or\n$6")
        #expect(try format("a [b\nc](d) `e\nf`", 80) == "a [b c](d) `e f`")
        // A line break in a tag or in an address is not a space.
        try stays("one <a\nhref=b> two\nthree", 80)
        try stays("one [a](b\n\"c\") two\nthree", 80)
    }

    @Test func aWordThatWouldStartABlockStaysInItsLine() throws {
        for word in ["-", "+", "*", "1.", "23)", "#", "###", ">", ">x", "---", "===", "=", "***", "```", "~~~", "|", "|x", ":", ":::", "!!!", "$$",
                     "<div>", "</p>", "<!--", "{:.x}", "[^1]:"] {
            #expect(try format("aaa \(word) bbb", 5) == "aaa \(word)\nbbb", "\(word)")
        }
        #expect(try format("aaa <https://a.b> 1.5 -x #x", 5) == "aaa\n<https://a.b>\n1.5\n-x #x")
        // A tag alone in the first line would be HTML.
        #expect(try format("<b class=\"x\"> bbb ccc", 5) == "<b class=\"x\"> bbb\nccc")
    }

    @Test func rowsOfPicturesStay() throws {
        try stays("[![a](b)](c)\n[![d](e)](f)\n![g](h)\n", 80)
    }

    @Test func chineseLinesAreNotJoined() throws {
        try stays("防止修改\n从集群\n", 80)
        #expect(try format("防止修改\nKubernetes\n", 80) == "防止修改 Kubernetes\n")
    }

    // MARK: What stays

    @Test func otherBlocksStay() throws {
        for text in [
            "# one two three four\n", "one two three\nfour five six\n===\n", "one two three four\n---\n",
            "```\none two three\nfour\n\nfive\n```\n", "~~~ a\none two three\n```\nfour five six\n~~~\n", "- ```\n  one two three\n  four\n  ```\n",
            "    one two three four\n    five\n", "- one\n\n      two three four five\n",
            "<div>\none two three four\nfive\n</div>\n", "<!--\none two three\n\nfour five six\n-->\n", "<b>\none two three\n</b>\n",
            "| one | two | three |\n|---|---|---|\n| four | five | six |\n", "one | two three\n--- | ---\nfour | five six\n",
            "[one]: https://example.com \"two three\"\n[two]: https://example.com\n", "$$\none two three\nfour\n$$\n",
            "one two  three\n---- ----------\nfour four four\nfive\n", "\\begin{a}\none two three\n\\end{a}\n",
            "!!! note \"one two\"\n    three four five\n    six\n", "{: .one .two .three }\n",
            "* * * * * * * *\n", "one\n2. two three four\n5. six\n",
        ] {
            try stays(text)
        }
    }

    @Test func frontMatterStays() throws {
        try stays("---\ntitle: one two three\nother: 1\n---\n\none\n")
        try stays("+++\ntitle = \"one two\"\nother = 1\n+++\none\n")
        #expect(try format("---\n\none two three\n") == "---\n\none two three\n")
    }

    @Test func alertsAndContainersKeepTheirFirstLine() throws {
        #expect(try format("> [!NOTE]\n> one\n> two\n") == "> [!NOTE]\n> one two\n")
        #expect(try format("::: tip\none\ntwo\n:::\nthree\n") == "::: tip\none two\n:::\nthree\n")
        #expect(try format("{% if a %}\none\ntwo\n{% endif %}\n") == "{% if a %}\none two\n{% endif %}\n")
    }

    @Test func ignoredBlocksStay() throws {
        #expect(try format("<!-- prettier-ignore -->\none\ntwo\n\nthree\nfour\n") == "<!-- prettier-ignore -->\none\ntwo\n\nthree four\n")
        #expect(try format("<!-- prettier-ignore -->\n- one\n  two\n\n- three\n  four\n\nfive\nsix\n")
            == "<!-- prettier-ignore -->\n- one\n  two\n\n- three\n  four\n\nfive six\n")
        #expect(try format("<!-- prettier-ignore-start -->\n\none\ntwo\n\nthree\nfour\n\n<!-- prettier-ignore-end -->\n\nfive\nsix\n")
            == "<!-- prettier-ignore-start -->\n\none\ntwo\n\nthree\nfour\n\n<!-- prettier-ignore-end -->\n\nfive six\n")
    }

    @Test func codeOfMDXStays() throws {
        let text = "import A from 'a'\nimport B from 'b'\n\n<A\n  b={1}\n/>\n\none\ntwo\n"
        #expect(try format(text, 80, name: "a.mdx") == text.replacingOccurrences(of: "one\ntwo", with: "one two"))
    }

    // MARK: The rules

    @Test func withoutALineLength() throws {
        #expect(throws: FormatError.self) { try format("one\ntwo\n", wrap: nil) }
        #expect(try format("one\ntwo three four five six\n", wrap: .preserve) == "one\ntwo three four five six\n")
    }

    @Test func theEndOfTheText() throws {
        func end(_ text: String, _ finalNewline: Bool?, wrap: ProseWrap? = .always) throws -> String {
            var options = FormatOptions()
            options.finalNewline = finalNewline
            options.proseWrap = wrap
            return try MarkdownFormatter().formatted(FormatSource(text: text, fileName: "a.md"), options: options)
        }
        #expect(try end("one", nil) == "one")
        #expect(try end("one", true) == "one\n")
        #expect(try end("one\n\n", false) == "one")
        #expect(try end("one\n\n", true) == "one\n\n")
        #expect(try end("", true).isEmpty)
        // Also when there is no line length.
        #expect(try end("one", true, wrap: nil) == "one\n")
    }

    // MARK: Speed

    /// (One after the other: the time limits of other suites run at the same time.)
    @Test func aLongTextIsFast() throws {
        var options = FormatOptions()
        options.proseWrap = .always
        for part in ["one two three four five six seven\n", "[a ", "![a ", "$a ", "`a ``b ", "<a b='c ", "{{ a ", "<!-- a ", "> ", "- "] {
            let text = String(repeating: part, count: 100_000 / part.utf8.count)
            let time = try ContinuousClock().measure {
                _ = try MarkdownFormatter().formatted(FormatSource(text: text, fileName: "a.md"), options: options)
            }
            #expect(time < timeLimit(.seconds(1)), "\(part)")
        }
    }
}
