import Foundation
import Testing
@testable import KiriKit

/// The rules of Expand Selection for files without a syntax tree. In the
/// samples, `¦` is the caret, and two of them are the ends of the selection.
@Suite struct SelectionStructureTests {
    private struct Sample {
        let text: NSString
        let lines: LineIndex
        let selection: Range<Int>

        init(_ marked: String) {
            let parts = marked.components(separatedBy: "¦")
            text = NSString(string: parts.joined())
            lines = LineIndex(parts.joined())
            let start = parts[0].utf16.count
            selection = start..<start + (parts.count > 2 ? parts[1].utf16.count : 0)
        }

        func string(_ range: Range<Int>) -> String { text.substring(with: NSRange(location: range.lowerBound, length: range.count)) }

        var pairs: [String] { SelectionSteps.pairs(around: selection, in: text, within: 0..<text.length).map(string) }
        var indentation: [String] { SelectionSteps.indentation(around: selection, in: text, lines: lines).map(string) }
        var section: String? { SelectionSteps.section(around: selection, in: text, lines: lines).map(string) }
        var elements: [String] { SelectionSteps.elements(around: selection, in: text).map(string) }
    }

    // MARK: Quotes and brackets

    @Test(arguments: [
        (#"f(a, [b, "c¦) d"])"#, [#"c) d"#, #""c) d""#, #"b, "c) d""#, #"[b, "c) d"]"#, #"a, [b, "c) d"]"#, #"(a, [b, "c) d"])"#]),
        ("a { b\n  c¦\n} d", ["b\n  c", "{ b\n  c\n}"]),
        (#"a "b \" c¦" d"#, [#"b \" c"#, #""b \" c""#]),
        // What does not match is left out.
        ("[ ( x¦ ]", ["( x", "[ ( x ]"]), ("( a ] x¦ )", ["a ] x", "( a ] x )"]), ("(x¦", []), ("x¦)", []),
        // Closed before, or opened after the selection.
        ("(a) x¦ [b]", []), ("{ (a) [b] x¦ (c) }", ["(a) [b] x (c)", "{ (a) [b] x (c) }"]),
        // The quote of a word, and one without an end on its line.
        ("(don't, x¦)", ["don't, x", "(don't, x)"]), ("(a \" b, x¦\n)", ["a \" b, x", "(a \" b, x\n)"]),
        ("('a' + `b c¦`)", ["b c", "`b c`", "'a' + `b c`", "('a' + `b c`)"]),
        // Brackets in quotes, and quotes in quotes.
        ("\"a (b 'c¦ d')\"", ["c d", "'c d'", "b 'c d'", "(b 'c d')", "a (b 'c d')", "\"a (b 'c d')\""]),
        // A bracket in quotes on another line.
        ("(\n\")\"\nx¦\n\"(\"\n)", ["\")\"\nx\n\"(\"", "(\n\")\"\nx\n\"(\"\n)"]),
        // Beside a mark.
        ("x = \"a\"¦;", ["\"a\""]), ("f¦(a)", ["(a)"]), ("f(a)¦ + 1", ["(a)"]), ("(f(a)¦)", ["(a)", "f(a)", "(f(a))"]), ("(¦)", ["()"]),
        // A selection.
        ("(a, ¦b, (c¦) )", ["a, b, (c)", "(a, b, (c) )"]), ("(¦a¦)", ["a", "(a)"]), ("¦(a)¦", []), ("", []), ("¦", []),
    ] as [(String, [String])])
    func pairs(_ sample: String, _ expected: [String]) {
        #expect(Sample(sample).pairs == expected)
    }

    @Test func pairsStayInTheirBounds() {
        let sample = Sample("(a [b¦] c)")
        #expect(SelectionSteps.pairs(around: sample.selection, in: sample.text, within: 1..<8).map(sample.string) == ["b", "[b]"])
    }

    /// `[text](url)` and `code` in a paragraph.
    @Test func pairsOfMarkdown() {
        #expect(Sample("See [the te¦xt](a.md) now").pairs == ["the text", "[the text]"])
        #expect(Sample("See [the text](a.m¦d) now").pairs == ["a.md", "(a.md)"])
        #expect(Sample("It's `let a¦ = 1` here, isn't it").pairs == ["let a = 1", "`let a = 1`"])
    }

    @Test func aPairWithoutEndNearIsNone() {
        let far = String(repeating: "a, ", count: 400_000)
        let text = NSString(string: "(" + far + "[x]" + far + ")")
        let caret = 1 + far.utf16.count + 2
        #expect(SelectionSteps.pairs(around: caret..<caret, in: text, within: 0..<text.length) == [caret - 1..<caret, caret - 2..<caret + 1])
    }

    // MARK: Indentation

    @Test(arguments: [
        ("class A\n  def f\n    a¦\n\n    b\n  end\n\n  def g\n  end\nend\n", ["    a\n\n    b", "  def f\n    a\n\n    b"]),
        ("class A\n¦  def f\n    a¦\n  end\n\n  def g\n  end\nend\n",
         ["  def f\n    a\n  end\n\n  def g\n  end", "class A\n  def f\n    a\n  end\n\n  def g\n  end"]),
        ("all: a b\n\techo¦ 1\n\techo 2\n\nclean:\n\trm x\n", ["\techo 1\n\techo 2", "all: a b\n\techo 1\n\techo 2"]),
        // A tab is as wide as eight spaces.
        ("a\n        b¦\n\tc\nd", ["        b\n\tc", "a\n        b\n\tc"]),
        ("a\r\n  b¦\r\n  c\r\nd", ["  b\r\n  c", "a\r\n  b\r\n  c"]),
        // No step that is all of the text, or only its empty lines less.
        ("a¦\nb\n", []), ("  a¦\n  b\n", []), ("a\n¦\n", []), ("¦", []),
    ] as [(String, [String])])
    func indentation(_ sample: String, _ expected: [String]) {
        #expect(Sample(sample).indentation == expected)
    }

    // MARK: Sections

    @Test(arguments: [
        ("a = 1\n\n[b]\nc = ¦2\n\n[d]\ne = 3\n", "[b]\nc = 2"), ("[b]\nc = 2\n\n[d]\ne = ¦3\n", "[d]\ne = 3"),
        ("a = ¦1\n\n[b]\nc = 2\n", nil), ("[[p]]\na = 1\n\n[[p]]\na = ¦2\n[q]\n", "[[p]]\na = 2"),
        ("[¦b] # why\nc = [\n  [1, 2],\n]\nd = 1\n", "[b] # why\nc = [\n  [1, 2],\n]\nd = 1"),
        ("[a]\nb = ¦1\n\n[c]\nd = ¦2\n[e]", "[a]\nb = 1\n\n[c]\nd = 2"), ("¦", nil), ("[a]¦", "[a]"),
        ("[remote \"origin\"]\r\n\turl = ¦x\r\n[c]", "[remote \"origin\"]\r\n\turl = x"),
    ] as [(String, String?)])
    func section(_ sample: String, _ expected: String?) {
        #expect(Sample(sample).section == expected)
    }

    // MARK: Elements

    @Test(arguments: [
        ("<a><b>one ¦two</b><c/></a>", ["one two", "<b>one two</b>", "<b>one two</b><c/>", "<a><b>one two</b><c/></a>"]),
        // In a tag: the element.
        ("<a><b¦b x=\"1\">c</bb></a>", ["<bb x=\"1\">c</bb>", "<a><bb x=\"1\">c</bb></a>"]), ("<a><b x='1¦' /></a>", ["<b x='1' />", "<a><b x='1' /></a>"]),
        // What only looks like a tag.
        ("<a t=\"x > y\"><!-- </a> --><![CDATA[<b></a>]]>¦z</a>",
         ["<!-- </a> --><![CDATA[<b></a>]]>z", "<a t=\"x > y\"><!-- </a> --><![CDATA[<b></a>]]>z</a>"]),
        ("<?xml version=\"1.0\"?>\n<!DOCTYPE a>\n<a>\n  b¦\n</a>\n", ["b", "<a>\n  b\n</a>"]),
        // Without an end, or a start.
        ("<a><b>x¦</a>", ["<b>x", "<a><b>x</a>"]), ("<a>x¦", []), ("x¦</a>", []), ("<a>x</a>¦", ["<a>x</a>"]), ("¦", []), ("<a", []),
        ("<a><a>¦</a></a>", ["<a></a>", "<a><a></a></a>"]),
    ] as [(String, [String])])
    func elements(_ sample: String, _ expected: [String]) {
        #expect(Sample(sample).elements == expected)
    }

    // MARK: All rules

    /// Which rules a format has.
    @Test(arguments: [
        (Language.toml, "[a]\nb = [1, ¦2]\n\n[c]\n", ["1, 2", "[1, 2]", "[a]\nb = [1, 2]"]),
        (.ini, "[a]\nb = \"c¦ d\"\n", ["c d", "\"c d\"", "[a]\nb = \"c d\""]),
        (.ruby, "def f(a, ¦b)\n  [c]\nend\n", ["a, b", "(a, b)"]),
        (.ruby, "def f\n  g(¦a)\nend\n", ["a", "(a)", "g(a)", "def f\n  g(a)"]),
        (.xml, "<a>\n  <b c=\"d¦ e\">f</b>\n</a>\n", ["d e", "\"d e\"", "<b c=\"d e\">f</b>", "<a>\n  <b c=\"d e\">f</b>\n</a>"]),
        // A pair has no tag in it.
        (.xml, "<a>(<b>c¦</b>)</a>", ["c", "<b>c</b>", "(<b>c</b>)", "<a>(<b>c</b>)</a>"]),
        (.xml, "<a>(b<c/>¦d) (e¦) </a>", ["<a>(b<c/>d) (e) </a>", "(b<c/>d) (e)"]),
    ] as [(Language, String, [String])])
    func structure(_ language: Language, _ sample: String, _ expected: [String]) {
        let sample = Sample(sample)
        let found = SelectionSteps.structure(around: sample.selection, in: sample.text, lines: sample.lines, language: language)
        #expect(Set(found.map(sample.string)) == Set(expected))
    }

    /// No rule may cut a character, or leave out the caret, wherever it is.
    @Test func noRangeCutsACharacter() {
        let text = "[👍]\r\na = \"𝒳 (y)\"\r\n  <b c='👍'>'❤️'</b>\r\n\r\n  {👩‍👩‍👧}\r\n[z]\r\n"
        let units = NSString(string: text)
        let lines = LineIndex(text)
        var borders: Set<Int> = [units.length]
        var at = 0
        while at < units.length {
            borders.insert(at)
            at = NSMaxRange(units.rangeOfComposedCharacterSequence(at: at))
        }
        for caret in borders.sorted() {
            let selection = caret..<caret
            let ranges = SelectionSteps.pairs(around: selection, in: units, within: 0..<units.length)
                + SelectionSteps.indentation(around: selection, in: units, lines: lines)
                + [SelectionSteps.section(around: selection, in: units, lines: lines)].compactMap(\.self)
                + SelectionSteps.elements(around: selection, in: units)
            for range in ranges {
                #expect(range.lowerBound <= caret && range.upperBound >= caret && !range.isEmpty, "\(caret): \(range)")
                #expect(borders.contains(range.lowerBound) && borders.contains(range.upperBound), "\(caret): \(range)")
            }
        }
    }

    /// (In a debug build. The self-test checks the 16 ms of a press.)
    @Test(arguments: ["{\"a\": [1, 2], \"b\": \"c d\"}, ", "<a b=\"c\">d</a> ", "  - a: 1\n    b: 2\n", "'\\\"", "(((((((", ")]})]}", "\n"])
    func aLongTextTakesNoTime(_ piece: String) {
        let text = String(repeating: piece, count: 4_000_000 / piece.utf16.count)
        let units = NSString(string: text)
        let lines = LineIndex(text)
        let caret = units.length / 2..<units.length / 2
        func best(_ work: () -> Void) -> Duration { (0..<2).map { _ in ContinuousClock().measure(work) }.min() ?? .zero }
        let times = [
            best { _ = SelectionSteps.pairs(around: caret, in: units, within: 0..<units.length) },
            best { _ = SelectionSteps.indentation(around: caret, in: units, lines: lines) },
            best { _ = SelectionSteps.section(around: caret, in: units, lines: lines) },
            best { _ = SelectionSteps.elements(around: caret, in: units) },
        ]
        for time in times { #expect(time < timeLimit(.seconds(2)), "\(times)") }
    }
}
