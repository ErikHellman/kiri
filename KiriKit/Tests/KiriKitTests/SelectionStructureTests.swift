import Foundation
import Testing
@testable import KiriKit

/// The rules of Expand Selection for files without a syntax tree. In the
/// samples, `¦` is the caret, and two of them are the ends of the selection.
/// (One after the other: the long texts would slow down other tests that
/// measure time.)
@Suite(.serialized) struct SelectionStructureTests {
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

        /// What `rule` gives press after press: each time the smallest larger part.
        func steps(_ rule: (Range<Int>) -> [Range<Int>]) -> [String] {
            var selection = selection, steps: [String] = []
            while let next = rule(selection).filter({ SelectionSteps.contains($0, selection) && $0.count > selection.count })
                .min(by: { $0.count < $1.count }) {
                steps.append(string(next))
                selection = next
            }
            return steps
        }

        var pairs: [String] { steps { SelectionSteps.pairs(around: $0, in: text, within: 0..<text.length) } }
        var indentation: [String] { SelectionSteps.indentation(around: selection, in: text, lines: lines).map(string) }
        func section(_ language: Language) -> String? {
            SelectionSteps.section(around: selection, in: text, lines: lines, language: language).map(string)
        }
        var elements: [String] { steps { SelectionSteps.elements(around: $0, in: text) } }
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
        // The odd quote is the last one.
        ("say \"one ¦two\" # a 5\" pipe", ["one two", "\"one two\""]), ("f(\"a\", 'b (¦c, \"d\")", ["c, \"d\"", "(c, \"d\")"]),
        // Beside a mark.
        ("x = \"a\"¦;", ["\"a\""]), ("f¦(a)", ["(a)"]), ("f(a)¦ + 1", ["(a)"]), ("[ ( ]¦ z", ["[ ( ]"]), ("z ¦( ] )", ["( ] )"]), ("(f(a)¦)", ["(a)", "f(a)", "(f(a))"]), ("(¦)", ["()"]),
        // A selection.
        ("[f(a¦)¦]", ["(a)", "f(a)", "[f(a)]"]), ("{ ¦[b, (¦c)] }", ["[b, (c)]", "{ [b, (c)] }"]), ("(a ¦[b])¦", ["(a [b])"]),
        ("(a, ¦b, (c¦) )", ["a, b, (c)", "(a, b, (c) )"]), ("(¦a¦)", ["(a)"]), ("¦(a)¦", []), ("", []), ("¦", []),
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
        // On an empty line: the lines around it.
        ("class A\n  def f\n    a\n¦\n    b\n  end\nend\n", ["    a\n\n    b", "  def f\n    a\n\n    b"]),
        ("a\n    b\n¦\n\n  c\nd", ["    b\n\n\n  c", "a\n    b\n\n\n  c"]), ("a\n  b\n¦\nc", []),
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
        #expect(Sample(sample).section(.toml) == expected)
        #expect(Sample(sample).section(.ini) == expected)
    }

    @Test(arguments: [
        // The names of `.editorconfig`.
        (Language.ini, "[*.md]\nx = ¦1\n\n[*.{js,py}]\na = 1\n", "[*.md]\nx = 1"), (.ini, "[*.{js,py}]\nx = ¦1\n\n[*.[ch]] ; c\na = 1\n", "[*.{js,py}]\nx = 1"),
        (.ini, "[*.[ch]] ; c\na = ¦1\n[Bob's list]\n", "[*.[ch]] ; c\na = 1"), (.ini, "[a]\n[b] = ¦1\n", "[a]\n[b] = 1"),
        // Lists in a list are no sections.
        (.toml, "[a]\nm = [\n  [\"x\"],\n  [\"y\"]\n]\nz = o¦ne\n\n[b]\n", "[a]\nm = [\n  [\"x\"],\n  [\"y\"]\n]\nz = one"),
        (.toml, "[a]\nm = [\n  [1]\n  # b\n\n]\nz = ¦1\n", "[a]\nm = [\n  [1]\n  # b\n\n]\nz = 1"),
        (.toml, "[a]\nz = ¦1\n# one, two,\n[\"b, c\".d]\n", "[a]\nz = 1\n# one, two,"),
    ] as [(Language, String, String?)])
    func sectionNames(_ language: Language, _ sample: String, _ expected: String?) {
        #expect(Sample(sample).section(language) == expected)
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
        // A tag without its end quote.
        ("<a>\n  <b>x</b>\n  <c d=\"one>tw¦o</c>\n</a>\n", ["<b>x</b>\n  <c d=\"one>two</c>", "<a>\n  <b>x</b>\n  <c d=\"one>two</c>\n</a>"]),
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
        (.xml, "<a>(b<c/>¦d) (e¦) </a>", ["(b<c/>d) (e)", "<a>(b<c/>d) (e) </a>"]),
    ] as [(Language, String, [String])])
    func structure(_ language: Language, _ sample: String, _ expected: [String]) {
        let sample = Sample(sample)
        #expect(sample.steps { SelectionSteps.structure(around: $0, in: sample.text, lines: sample.lines, language: language) } == expected)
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
                + [SelectionSteps.section(around: selection, in: units, lines: lines, language: .toml)].compactMap(\.self)
                + SelectionSteps.elements(around: selection, in: units)
            for range in ranges {
                #expect(range.lowerBound <= caret && range.upperBound >= caret && !range.isEmpty, "\(caret): \(range)")
                #expect(borders.contains(range.lowerBound) && borders.contains(range.upperBound), "\(caret): \(range)")
            }
        }
    }

    /// (In a debug build. The self-test checks the 16 ms of a press.)
    @Test(arguments: ["{\"a\": [1, 2], \"b\": \"c d\"}, ", "<a b=\"c\">d</a> ", ")]})]}", "(\n", "<a>"])
    func aLongTextTakesNoTime(_ piece: String) {
        let text = String(repeating: piece, count: 2_200_000 / piece.utf16.count)
        let units = NSString(string: text)
        let lines = LineIndex(text)
        let caret = units.length / 2..<units.length / 2
        func measure(_ work: () -> Void) -> Duration { ContinuousClock().measure(work) }
        let times = [
            measure { _ = SelectionSteps.pairs(around: caret, in: units, within: 0..<units.length) },
            measure { _ = SelectionSteps.indentation(around: caret, in: units, lines: lines) },
            measure { _ = SelectionSteps.section(around: caret, in: units, lines: lines, language: .toml) },
            measure { _ = SelectionSteps.elements(around: caret, in: units) },
        ]
        for time in times { #expect(time < timeLimit(.seconds(2)), "\(times)") }
    }

    /// A press finds only the next pair, and not all levels around it.
    @Test(arguments: [(Language.xml, "(", ")"), (.xml, "<a>", "</a>"), (.ruby, "([", "])"), (.toml, "{\n", "}\n")])
    func manyLevelsTakeNoTime(_ language: Language, _ open: String, _ close: String) {
        let text = String(repeating: open, count: 100_000) + "x" + String(repeating: close, count: 100_000)
        let units = NSString(string: text), lines = LineIndex(text)
        let caret = open.utf16.count * 100_000
        var found: [Range<Int>] = []
        let time = ContinuousClock().measure {
            found = SelectionSteps.structure(around: caret..<caret + 1, in: units, lines: lines, language: language)
        }
        #expect(found.contains { $0.count > 1 } && found.count < 10)
        #expect(time < timeLimit(.milliseconds(500)))
    }

    /// The limit also counts in one line.
    @Test func aLongEmptyLineTakesNoTime() {
        let text = "[a]\n  b\n" + String(repeating: " ", count: 5_000_000) + "\nb"
        let units = NSString(string: text), lines = LineIndex(text)
        for caret in [7, 1000] {
            let time = ContinuousClock().measure {
                _ = SelectionSteps.structure(around: caret..<caret, in: units, lines: lines, language: .toml)
                _ = SelectionSteps.trimmed(lines.range(ofLine: lines.line(at: caret)), in: units, keeping: caret..<caret)
            }
            #expect(time < timeLimit(.milliseconds(50)), "\(caret)")
        }
    }
}
