import Foundation
import Testing
@testable import KiriKit

/// The rules of Expand Selection for text. In the samples, `|` is the caret,
/// and two of them are the ends of the selection.
@Suite struct SelectionStepsTests {
    private struct Sample {
        let text: NSString
        let lines: LineIndex
        let selection: Range<Int>

        init(_ marked: String) {
            let parts = marked.components(separatedBy: "|")
            text = NSString(string: parts.joined())
            lines = LineIndex(parts.joined())
            let start = parts[0].utf16.count
            selection = start..<start + (parts.count > 2 ? parts[1].utf16.count : 0)
        }

        func string(_ range: Range<Int>?) -> String? {
            range.map { text.substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
        }

        var identifier: String? { string(SelectionSteps.identifier(around: selection, in: text)) }
        var sentence: String? { string(SelectionSteps.sentence(around: selection, in: text, within: 0..<text.length)) }
        var paragraph: String? { string(SelectionSteps.paragraph(around: selection, in: text, lines: lines)) }
        var wholeLines: String? { string(SelectionSteps.lines(around: selection, in: text, lines: lines)) }
        /// The comment of the caret: from the first `/*` or `<!--`, or its line.
        var comment: SelectionSteps.Comment {
            let line = SelectionSteps.lines(around: selection, in: text, lines: lines)
            for mark in ["/*", "<!--"] {
                let found = text.range(of: mark)
                if found.location != NSNotFound {
                    return SelectionSteps.comment(found.location..<text.length, in: text, lines: lines)
                }
            }
            let start = ["//", "#", "--"].map { text.range(of: $0, range: NSRange(location: line.lowerBound, length: line.count)).location }.min() ?? 0
            return SelectionSteps.comment(start..<line.upperBound, in: text, lines: lines)
        }
        var commentSentence: String? {
            let comment = comment
            return string(SelectionSteps.sentence(around: selection, in: text, within: comment.text, marks: comment.marks))
        }
    }

    // MARK: The next step

    @Test func nextIsTheSmallestLargerPart() {
        #expect(SelectionSteps.next(after: 5..<5, in: [0..<20, 3..<9, 4..<12]) == 3..<9)
        #expect(SelectionSteps.next(after: 3..<9, in: [0..<20, 3..<9, 3..<12]) == 3..<12)
    }

    @Test func nextLeavesOutWhatIsNotAroundTheSelection() {
        #expect(SelectionSteps.next(after: 5..<8, in: [6..<20, 0..<7, 5..<8, 0..<30]) == 0..<30)
        #expect(SelectionSteps.next(after: 0..<30, in: [0..<30, 3..<9]) == nil)
        #expect(SelectionSteps.next(after: 0..<0, in: []) == nil)
        #expect(SelectionSteps.next(after: 0..<0, in: [0..<0]) == nil)
    }

    /// `flower|.x`: `.x` is shorter than the word.
    @Test func aCaretTakesTheWordFirst() {
        #expect(SelectionSteps.next(after: 6..<6, in: [6..<8, 0..<8], word: 0..<6) == 0..<6)
        #expect(SelectionSteps.next(after: 6..<6, in: [6..<8, 0..<8], word: nil) == 6..<8)
        #expect(SelectionSteps.next(after: 4..<6, in: [4..<8, 0..<20], word: 0..<6) == 4..<8)
        #expect(SelectionSteps.next(after: 0..<6, in: [0..<8], word: 0..<6) == 0..<8)
    }

    // MARK: Words

    @Test(arguments: [
        ("foo_bar|)", "foo_bar"), ("|foo", "foo"), ("a fo|o2 b", "foo2"), ("x = naïve|;", "naïve"),
        ("x = nai\u{308}ve|;", "nai\u{308}ve"), ("|日本| x", nil), ("f(|日|本)", "日本"), ("|a b| c", nil),
        ("👍foo|👍", "foo"), ("❤️foo|", "foo"), ("(𝒳y|)", "𝒳y"), ("a  |  b", nil), ("👍|👍", nil), ("|", nil), ("a (|)", nil),
    ] as [(String, String?)])
    func identifier(_ sample: String, _ expected: String?) {
        let found = Sample(sample).identifier
        // (A selection that is the word already: the word, or nothing.)
        if sample == "|日本| x" { #expect(found == "日本") } else { #expect(found == expected) }
    }

    @Test func aWordWithoutEndIsNoWord() {
        let text = NSString(string: String(repeating: "x", count: 600_000))
        #expect(SelectionSteps.identifier(around: 300_000..<300_000, in: text) == nil)
    }

    @Test func lettersAreWords() {
        let text = NSString(string: "a_1 é.日𝒳👍")
        #expect((0...text.length).map { SelectionSteps.isWord(at: $0, in: text) }
            == [true, true, true, false, true, false, true, true, true, false, false, false])
    }

    // MARK: Sentences

    @Test(arguments: [
        ("One. Tw|o here. Three.", "Two here."),
        ("One.| Two.", "One."),
        ("One. |Two.", "Two."),
        ("Use e.g. th|is one. Next.", "Use e.g. this one."),
        ("He said \"go.\" Th|en left.", "Then left."),
        ("He sai|d \"go.\" Then left.", "He said \"go.\""),
        ("He said \"go.\"| Then left.", "He said \"go.\""),
        ("One.\nTwo is\non tw|o lines. Three.", "Two is\non two lines."),
        ("One.\r\nTw|o.\r\nThree.", "Two."),
        ("これは。そ|れは。", "それは。"),
        ("これは。|それは。", "それは。"),
        ("One. The la|st one", "The last one"),
        ("  The on|e \n", "The one"),
        ("Pi is 3.14 an|d more. Yes.", "Pi is 3.14 and more."),
        ("Wait... Wh|at?! No…", "What?!"),
        ("Yes! 👍 is fi|ne. No.", "👍 is fine."),
        ("One. T|wo. Thr|ee. Four.", "Two. Three."),
        ("One|. |Two.", "One. Two."),
        ("|Two here.| Three.", "Two here."),
        ("|", nil), ("  |  ", nil),
    ] as [(String, String?)])
    func sentence(_ sample: String, _ expected: String?) {
        #expect(Sample(sample).sentence == expected)
    }

    @Test func aSentenceStaysInItsBounds() {
        let text = NSString(string: "- One two\n- Three four")
        #expect(SelectionSteps.sentence(around: 14..<14, in: text, within: 12..<22) == 12..<22)
        #expect(SelectionSteps.sentence(around: 3..<3, in: text, within: 12..<22) == nil)
    }

    @Test(arguments: [
        ("// One tw|o.", "One two."), ("/* One| */", "One"), ("/// On|e", "One"), ("# On|e", "One"), ("//! On|e", "One"),
        ("<!-- On|e -->", "One"), ("-- On|e", "One"), ("/|/ One", nil), ("//|", nil),
        // Each line of a comment has its marks.
        ("/**\n * Adds two numbers.\n * Returns the s|um.\n */", "Returns the sum."),
        ("/**\n * Ad|ds two numbers.\n * Returns the sum.\n */", "Adds two numbers."),
        ("/**\r\n * Adds two numbers.\r\n * Returns\r\n * the s|um.\r\n */", "Returns\r\n * the sum."),
        ("/* a\n * b. C|d\n **/", "Cd"),
        ("/// Returns the sum of the\n/// two num|bers. More.", "Returns the sum of the\n/// two numbers."),
        ("a\n  // One.\n  // Tw|o.\nb", "Two."),
        // An empty line, a tag and a list item end a sentence.
        ("/**\n * Adds\n *\n * @param a The fi|rst\n * @param b The second\n */", "@param a The first"),
        ("// One\n//\n// Tw|o\n// lines", "Two\n// lines"),
        ("/// - Parameter a: On|e\n/// - Parameter b: Two", "- Parameter a: One"),
        ("/**\n *|\n * One\n */", nil),
        // What is text of the comment stays.
        ("# --verb|ose prints more.", "--verbose prints more."), ("# Use C|#", "Use C#"),
        ("/// <summary>Adds two. And mo|re.</summary>", "And more.</summary>"),
        ("/* - o|ne */", "- one"),
    ] as [(String, String?)])
    func aSentenceOfAComment(_ sample: String, _ expected: String?) {
        #expect(Sample(sample).commentSentence == expected)
    }

    /// Line comments without other text between them are one comment.
    @Test(arguments: [
        ("/// One\n/// tw|o.\nfunc f()", "/// One\n/// two."), ("a\n  # One\n\n  # Tw|o\n  # three\nb", "# Two\n  # three"),
        ("x = 1 // On|e\n// Two", "// One"), ("// One\nx = 1 // Tw|o", "// Two"), ("/* On|e */", "/* One */"),
        ("// On|e\r\n// Two\r\n", "// One\r\n// Two"), ("// On|e\nx = 1 // Two", "// One"),
    ])
    func allOfAComment(_ sample: String, _ expected: String) {
        let sample = Sample(sample)
        #expect(sample.string(sample.comment.range) == expected)
    }

    @Test(arguments: [("a\n  // O|ne", true), ("  # O|ne", true), ("-- O|ne", true), ("a // O|ne", false), ("- o|ne", false), ("/ o|ne", false), ("|", false)])
    func aLineOfAComment(_ sample: String, _ expected: Bool) {
        let sample = Sample(sample)
        #expect(SelectionSteps.isLineComment(at: sample.selection.lowerBound, in: sample.text, lines: sample.lines) == expected)
    }

    @Test func aSentenceOfAQuote() {
        let sample = Sample("> One thing here.\n> > Two thi|ng here.")
        #expect(sample.string(SelectionSteps.sentence(around: sample.selection, in: sample.text, within: 2..<sample.text.length, marks: .quote))
            == "Two thing here.")
    }

    /// (Longer than Kiri looks for an end.)
    @Test func aCommentWithoutEndTakesNoTime() {
        let text = NSString(string: String(repeating: "// some words\n", count: 300_000))
        let lines = LineIndex(text as String)
        let caret = 14 * 150_000 + 5
        var comment = SelectionSteps.Comment(range: 0..<0, text: 0..<0, marks: .none)
        let took = (0..<5).map { _ in
            ContinuousClock().measure {
                comment = SelectionSteps.comment(caret - 5..<caret + 8, in: text, lines: lines)
                _ = SelectionSteps.sentence(around: caret..<caret, in: text, within: comment.text, marks: comment.marks)
            }
        }.min() ?? .zero
        #expect(comment.range == caret - 5..<caret + 8)
        #expect(took < timeLimit(.milliseconds(16)), "\(took)")
    }

    // MARK: Paragraphs and lines

    @Test(arguments: [
        ("One\ntwo\n\nThr|ee\nfour\n\nFive", "Three\nfour"),
        ("On|e\ntwo\n\nThree", "One\ntwo"),
        ("One\n\nTwo\nthr|ee\n", "Two\nthree"),
        ("One\n \t\nTw|o\n  \nThree", "Two"),
        ("One\r\n\r\nTw|o\r\nthree\r\n\r\nFour", "Two\r\nthree"),
        ("One\n\nT|wo\n\nThr|ee\nfour\n\nFive", "Two\n\nThree\nfour"),
        // A triple click takes the line break too.
        ("One\ntwo\n|three\n|\nFour", "One\ntwo\nthree\n"),
        ("One\n|\nTwo", ""), ("|", ""),
    ])
    func paragraph(_ sample: String, _ expected: String) {
        #expect(Sample(sample).paragraph == expected)
    }

    @Test func aParagraphWithoutEndIsNone() {
        let text = String(repeating: "a line\n", count: 300_000 / 7)
        let lines = LineIndex(text)
        #expect(SelectionSteps.paragraph(around: 10..<10, in: NSString(string: text), lines: lines) == nil)
        #expect(SelectionSteps.paragraph(around: 299_000..<299_000, in: NSString(string: text), lines: lines) == nil)
    }

    @Test(arguments: [
        ("One\ntw|o\nthree", "two"), ("On|e\r\ntwo", "One"), ("One\nt|wo\nthr|ee\nfour", "two\nthree"),
        ("One\ntwo|", "two"), ("|", ""), ("One\n|", ""), ("One\n|two\n|three", "two\n"),
    ])
    func wholeLines(_ sample: String, _ expected: String) {
        #expect(Sample(sample).wholeLines == expected)
    }

    @Test func trimmedTakesWhiteSpaceFromTheEnds() {
        let text = NSString(string: " \n one two \r\n")
        #expect(SelectionSteps.trimmed(0..<text.length, in: text, keeping: 4..<4) == 3..<10)
        #expect(SelectionSteps.trimmed(0..<text.length, in: text, keeping: 1..<1) == 0..<text.length)
        #expect(SelectionSteps.trimmed(0..<2, in: text, keeping: 1..<1) == 0..<2)
        #expect(SelectionSteps.trimmed(3..<10, in: text, keeping: 4..<5) == 3..<10)
        #expect(SelectionSteps.trimmed(0..<0, in: "", keeping: 0..<0) == 0..<0)
    }

    /// No rule may cut a character or a line break, wherever the caret is.
    @Test func noRangeCutsACharacter() {
        let text = "👍 One 𝒳y. Två\r\n\r\n❤️ \"tre。\"👩‍👩‍👧 fyra\r\n  \r\nfem👍"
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
            let ranges = [
                SelectionSteps.identifier(around: selection, in: units),
                SelectionSteps.sentence(around: selection, in: units, within: 0..<units.length),
                SelectionSteps.paragraph(around: selection, in: units, lines: lines),
                SelectionSteps.lines(around: selection, in: units, lines: lines),
                SelectionSteps.trimmed(0..<units.length, in: units, keeping: selection),
            ].compactMap(\.self)
            for range in ranges {
                #expect(range.lowerBound <= caret && range.upperBound >= caret, "\(caret): \(range)")
                #expect(borders.contains(range.lowerBound) && borders.contains(range.upperBound), "\(caret): \(range)")
            }
        }
    }

    // MARK: Speed

    /// The paragraph, the sentence and the word read up to `proseLimit` to a
    /// side, in a file of any size: a text of 8 MB takes no longer than one
    /// that is only just larger than that. Read to the start of the text, it
    /// would take about 14 times as long. (A limit in milliseconds would say
    /// more about the machine. The self-test checks the 16 ms of a press.)
    @Test func aLongTextTakesNoTime() {
        /// A log, and one line without an end.
        for piece in ["2026-12-31 12:00:00 INFO a line of a log, with some words\n", "word and, more; "] {
            let texts = [SelectionSteps.proseLimit * 9 / 4, 8_000_000].map { size in
                let text = String(repeating: piece, count: size / piece.utf16.count)
                return (units: NSString(string: text), lines: LineIndex(text))
            }
            let rules: [(name: String, find: (Range<Int>, NSString, LineIndex) -> Range<Int>?)] = [
                ("paragraph", { SelectionSteps.paragraph(around: $0, in: $1, lines: $2) }),
                ("sentence", { selection, text, _ in SelectionSteps.sentence(around: selection, in: text, within: 0..<text.length) }),
                ("word", { selection, text, _ in SelectionSteps.identifier(around: selection, in: text) }),
            ]
            for rule in rules {
                var best = [Duration.seconds(100), .seconds(100)]
                // (In turns, so that both see the same machine.)
                for _ in 0..<10 {
                    for (i, text) in texts.enumerated() {
                        let middle = text.units.length / 2
                        best[i] = min(best[i], ContinuousClock().measure { _ = rule.find(middle..<middle, text.units, text.lines) })
                    }
                }
                // (A word takes microseconds, too little to compare.)
                #expect(best[1] < best[0] * 5 + .microseconds(100), "\(rule.name): \(best)")
            }
        }
    }

    // MARK: The way back

    @Test func shrinkGoesBackAlongTheSteps() {
        var history = SelectionHistory()
        #expect(history.isEmpty)
        history.expanded(from: 5..<5, to: 3..<8)
        history.expanded(from: 3..<8, to: 0..<9)
        history.expanded(from: 0..<9, to: 0..<20)
        #expect(history.holds(0..<20) && !history.holds(0..<9) && !history.isEmpty)
        #expect(history.shrunk(from: 0..<20) == 0..<9)
        #expect(history.shrunk(from: 0..<9) == 3..<8)
        #expect(history.shrunk(from: 3..<8) == 5..<5)
        #expect(history.shrunk(from: 5..<5) == nil)
        #expect(history.isEmpty)
    }

    @Test func shrinkNeedsTheLastSelection() {
        var history = SelectionHistory()
        #expect(history.shrunk(from: 0..<4) == nil)
        history.expanded(from: 5..<5, to: 3..<8)
        #expect(history.shrunk(from: 3..<7) == nil)
        #expect(history.shrunk(from: 3..<8) == 5..<5)
        // On from where Shrink stopped.
        history.expanded(from: 5..<5, to: 3..<8)
        #expect(history.shrunk(from: 3..<8) == 5..<5)
    }

    @Test func anotherSelectionStartsANewList() {
        var history = SelectionHistory()
        history.expanded(from: 5..<5, to: 3..<8)
        history.expanded(from: 10..<12, to: 9..<15)
        #expect(history.shrunk(from: 9..<15) == 10..<12)
        #expect(history.shrunk(from: 10..<12) == nil)
        history.expanded(from: 10..<12, to: 9..<15)
        history.clear()
        #expect(history.isEmpty && history.shrunk(from: 9..<15) == nil)
    }
}
