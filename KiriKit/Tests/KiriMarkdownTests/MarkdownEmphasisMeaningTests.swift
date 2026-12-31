import Foundation
import Markdown
import Testing
@testable import KiriKit

/// Bold and Italic (`MarkdownEmphasis`) read and write the marks as the
/// parser of the preview does, for texts made at random.
@Suite struct MarkdownEmphasisMeaningTests {
    /// The same numbers in every run.
    private struct Numbers: RandomNumberGenerator {
        var state: UInt64 = 20_261_231
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    /// Every character that shows, with "b" and "i" for its marks.
    private struct Looks: MarkupWalker {
        var out: [String] = []
        private var marks: [String] = []

        mutating func visitStrong(_ strong: Strong) { inside("b", strong) }
        mutating func visitEmphasis(_ emphasis: Markdown.Emphasis) { inside("i", emphasis) }
        mutating func visitText(_ text: Text) { add(text.string) }
        mutating func visitInlineCode(_ code: InlineCode) { add(code.code) }
        mutating func visitSoftBreak(_ softBreak: SoftBreak) { add("\n") }
        private mutating func add(_ text: String) { out += text.map { "\($0)\(Set(marks).sorted().joined())" } }
        private mutating func inside(_ mark: String, _ markup: Markup) {
            marks.append(mark)
            descendInto(markup)
            marks.removeLast()
        }
    }

    private func looks(_ text: String) -> [String] {
        var walker = Looks()
        walker.visit(Document(parsing: text))
        return walker.out
    }

    /// The same from the marks that Kiri finds.
    private func found(_ text: String) -> [String] {
        let string = NSString(string: text), lines = LineIndex(text)
        let marks = MarkdownMarks(string, (0..<lines.lineCount).map { lines.range(ofLine: $0) })
        return (0..<string.length).compactMap { at in
            guard !marks.spans.contains(where: { $0.open.contains(at) || $0.close.contains(at) }) else { return nil }
            let around = Set(marks.spans.filter { $0.text.contains(at) }.map { $0.emphasis == .bold ? "b" : "i" })
            return string.substring(with: NSRange(location: at, length: 1)) + around.sorted().joined()
        }
    }

    @Test func theMarksAreThoseOfThePreview() {
        var numbers = Numbers()
        for _ in 0..<4000 {
            let middle = (0..<Int.random(in: 1...14, using: &numbers)).map { _ in ["a", "b", " ", "*", "*", "**", "_", "__", "(", ",", "é"].randomElement(using: &numbers)! }
            let text = "x" + middle.joined() + "y"
            #expect(found(text) == looks(text), "\(text)")
        }
    }

    @Test func aWordGetsItsLookAndNoOtherChanges() {
        var numbers = Numbers(), tried = 0
        for _ in 0..<4000 {
            var words = (0..<Int.random(in: 2...6, using: &numbers)).map { "w\($0)" }
            for _ in 0..<Int.random(in: 0...3, using: &numbers) {
                let mark = ["*", "**", "_", "__", "***", "`"].randomElement(using: &numbers)!
                let from = Int.random(in: 0..<words.count, using: &numbers), to = Int.random(in: from..<words.count, using: &numbers)
                words[from] = mark + words[from]
                words[to] += mark
            }
            let text = words.joined(separator: Bool.random(using: &numbers) ? " " : "\n"), string = NSString(string: text)
            let word = "w\(Int.random(in: 0..<words.count, using: &numbers))", emphasis: MarkdownEditing.Emphasis = Bool.random(using: &numbers) ? .bold : .italic
            let caret = string.range(of: word).location + 1, mark = emphasis == .bold ? "b" : "i"
            guard let change = MultiCaret(anchor: caret, head: caret).emphasizing(emphasis, in: MarkdownEditing(text: string, lines: LineIndex(text))) else { continue }
            let after = change.edits.applied(to: string)
            func isMarked(_ text: String) -> Bool? {
                let looks = looks(text)
                return looks.indices.dropLast().first { looks[$0].first == "w" && looks[$0 + 1].first == word.last }.map { looks[$0].dropFirst().contains(mark) }
            }
            // (Marks that cross others are text, and can get a meaning when
            // those go.)
            guard let was = isMarked(text), !looks(text).contains(where: { "*_`".contains($0.prefix(1)) }) else { continue }
            tried += 1
            #expect(isMarked(after) == !was, "\(emphasis) at \(word): \(text) → \(after)")
            // The caret is still in its word.
            let head = change.carets.main.head
            #expect((after as NSString).substring(with: NSRange(location: head - 1, length: 2)) == word, "\(text) → \(after)")
            // What was not marked is again as it was after a second press.
            if !was {
                let string = NSString(string: after)
                let back = change.carets.emphasizing(emphasis, in: MarkdownEditing(text: string, lines: LineIndex(after)))
                #expect(back.map { looks($0.edits.applied(to: string)) }.map { $0.count == looks(text).count } == true, "\(text) → \(after)")
            }
        }
        #expect(tried > 1000)
    }
}
