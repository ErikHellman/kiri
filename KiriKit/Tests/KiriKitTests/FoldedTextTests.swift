import Foundation
import Testing
@testable import KiriKit

struct FoldedTextTests {
    // Lines start at 0, 2, 5, 9, 12, 14.
    private static let text = "{\n a\n {b\n c\n }\n}"
    private let lines = LineIndex(text)
    private let outer = FoldRegion(line: 0, last: 4), inner = FoldRegion(line: 2, last: 3)

    private func folded(_ regions: FoldRegion...) -> FoldedText {
        var folded = FoldedText()
        folded.fold(regions, in: lines)
        return folded
    }

    @Test func hidesWholeLines() {
        let folded = folded(inner)
        #expect(folded.hidden == [9..<12])
        #expect(folded.fold(under: lines.range(ofLine: 2))?.hidden == 9..<12)
        #expect(folded.fold(under: lines.range(ofLine: 1)) == nil)
        #expect(folded.hiddenPart(at: 8) == nil)
        #expect(folded.hiddenPart(at: 9) == 9..<12)
        #expect(folded.hiddenPart(at: 11) == 9..<12)
        #expect(folded.hiddenPart(at: 12) == nil)
        #expect(folded.nextHiddenPart(from: 0) == 9..<12)
        #expect(folded.nextHiddenPart(from: 12) == nil)
        #expect(folded.previousHiddenPart(from: 9) == nil)
        #expect(folded.previousHiddenPart(from: 15) == 9..<12)
        #expect(folded.visibleParts(of: 0..<15) == [0..<9, 12..<15])
        #expect(folded.visibleParts(of: 9..<12) == [])
        #expect(folded.visibleParts(of: 10..<14) == [12..<14])
        #expect(folded.visibleParts(of: 0..<9) == [0..<9])
    }

    @Test func aFoldInAFoldStaysFolded() throws {
        var folded = folded(inner, outer)
        #expect(folded.folds.count == 2)
        #expect(folded.hidden == [2..<14 + 1])
        folded.unfold(try #require(folded.fold(under: lines.range(ofLine: 0))))
        #expect(folded.hidden == [9..<12])
        // The same again changes nothing.
        folded.fold(inner, in: lines)
        #expect(folded.folds.count == 1)
    }

    @Test func revealOpensAllAroundAPlace() {
        var folded = folded(inner, outer)
        #expect(folded.hides(9..<9))
        let all = folded.reveal(10..<10)
        #expect(all)
        #expect(folded.isEmpty)
        folded = self.folded(inner, outer)
        let one = folded.reveal(3..<4)
        #expect(one)
        #expect(folded.hidden == [9..<12])
        // The caret before and after it.
        let before = folded.reveal(8..<8)
        #expect(!before)
        let after = folded.reveal(12..<12)
        #expect(!after)
        #expect(!folded.hides(0..<9))
        #expect(folded.hides(0..<10))
    }

    @Test func editsAroundAFoldMoveIt() {
        var folded = folded(inner)
        let above = folded.textEdited(old: 0..<0, newLength: 2, addsLine: true)
        #expect(!above)
        #expect(folded.hidden == [11..<14])
        // At the end of the header, and right after the fold.
        let header = folded.textEdited(old: 10..<10, newLength: 1, addsLine: false)
        #expect(!header)
        #expect(folded.hidden == [12..<15])
        let below = folded.textEdited(old: 15..<15, newLength: 4, addsLine: true)
        #expect(!below)
        #expect(folded.hidden == [12..<15])
        let removed = folded.textEdited(old: 1..<3, newLength: 0, addsLine: false)
        #expect(!removed)
        #expect(folded.hidden == [10..<13])
    }

    @Test func editsInAFoldOpenIt() {
        for (old, length, addsLine) in [(9..<10, 0, false), (11..<12, 0, false), (10..<10, 1, false), (8..<9, 0, false), (0..<15, 3, true), (8..<8, 1, true)] {
            var folded = folded(inner)
            let opened = folded.textEdited(old: old, newLength: length, addsLine: addsLine)
            #expect(opened, "\(old)")
            #expect(folded.isEmpty)
        }
        // In the outer one only.
        var folded = folded(inner, outer)
        let outerOpened = folded.textEdited(old: 3..<3, newLength: 1, addsLine: false)
        #expect(outerOpened)
        #expect(folded.hidden == [10..<13])
    }

    @Test func aFoldAtTheEndOfTheText() {
        let open = LineIndex("a:\n  b"), closed = LineIndex("a:\n  b\n")
        var folded = FoldedText()
        folded.fold(FoldRegion(line: 0, last: 1), in: open)
        #expect(folded.hidden == [3..<6])
        // Typed at the end, it would be on the hidden line.
        let opened = folded.textEdited(old: 6..<6, newLength: 1, addsLine: false)
        #expect(opened)
        folded = FoldedText()
        folded.fold(FoldRegion(line: 0, last: 1), in: closed)
        #expect(folded.hidden == [3..<7])
        let stays = folded.textEdited(old: 7..<7, newLength: 1, addsLine: false)
        #expect(!stays)
        #expect(folded.hidden == [3..<7])
        // Not in the text.
        folded.fold(FoldRegion(line: 5, last: 9), in: closed)
        #expect(folded.folds.count == 1)
    }
}
