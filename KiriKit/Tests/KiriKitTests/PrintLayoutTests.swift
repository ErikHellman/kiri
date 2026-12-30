import Foundation
import Testing

@testable import KiriKit

struct PrintLayoutTests {
    private let a4 = CGSize(width: 595, height: 842)
    private let letter = CGSize(width: 612, height: 792)

    @Test func aPageKeepsItsSizeWhereItCan() {
        #expect(PrintLayout.place(a4, in: a4) == CGRect(origin: .zero, size: a4))
        // Smaller than the paper: in the middle, no larger than it is.
        #expect(PrintLayout.place(CGSize(width: 95, height: 42), in: a4) == CGRect(x: 250, y: 400, width: 95, height: 42))
        // Larger: all of it shows.
        let place = PrintLayout.place(a4, in: letter)
        #expect(abs(place.height - 792) < 0.001 && place.width < 612 && abs(place.midX - 306) < 0.001)
        let poster = PrintLayout.place(CGSize(width: 5950, height: 8420), in: a4)
        #expect(abs(poster.width - 595) < 0.001 && abs(poster.height - 842) < 0.001)
    }

    @Test func theScaleGivesMoreRoom() {
        // At 50% the view has two times the room: what it draws at its size
        // is half as large on the paper, and still in the middle.
        let half = PrintLayout.place(a4, in: a4, scale: 0.5)
        #expect(half.size == a4)
        #expect(half.midX == a4.width && half.midY == a4.height)
        #expect(PrintLayout.place(a4, in: a4, scale: 0) == PrintLayout.place(a4, in: a4))
    }

    @Test func aWidePageIsTurned() {
        let slide = CGSize(width: 960, height: 540)
        #expect(PrintLayout.turns(slide, in: a4))
        #expect(!PrintLayout.turns(slide, in: CGSize(width: 842, height: 595)))
        #expect(!PrintLayout.turns(a4, in: letter))
        // A small one has room as it is.
        #expect(!PrintLayout.turns(CGSize(width: 200, height: 100), in: a4))
        #expect(!PrintLayout.turns(.zero, in: a4) && !PrintLayout.turns(slide, in: .zero))
        #expect(PrintLayout.fit(.zero, in: a4) == 1)
    }

    @Test func pagesAreCounted() {
        #expect(PrintLayout.pages(rows: 0, perPage: 50) == 1)
        #expect(PrintLayout.pages(rows: 50, perPage: 50) == 1)
        #expect(PrintLayout.pages(rows: 51, perPage: 50) == 2)
        #expect(PrintLayout.pages(rows: 3, perPage: 0) == 3)
    }

    private func rows(_ text: String, columns: Int = 10, tab: Int = 4, measure: (Range<Int>) -> Int = { $0.count }) -> [String] {
        let units = Array(text.utf16)
        return PrintRow.rows(of: units, lines: LineIndex(text), columns: columns, tab: tab, measure: measure).map {
            "\($0.isFirst ? "\($0.line + 1)" : " ")|" + String(decoding: units[$0.range], as: UTF16.self)
        }
    }

    @Test func linesWrapAtSpaces() {
        #expect(rows("") == ["1|"])
        #expect(rows("one\n\nthree\n") == ["1|one", "2|", "3|three", "4|"])
        #expect(rows("0123456789") == ["1|0123456789"])
        #expect(rows("one two three four") == ["1|one two ", " |three four"])
        // A space more than fits stays at the end of its row.
        #expect(rows("0123456789 next") == ["1|0123456789 ", " |next"])
        // A word longer than the row is cut.
        #expect(rows("0123456789ABCDEF") == ["1|0123456789", " |ABCDEF"])
        #expect(rows("a 0123456789ABCDEF") == ["1|a ", " |0123456789", " |ABCDEF"])
        #expect(rows("one\r\ntwo\r\n") == ["1|one", "2|two", "3|"])
    }

    @Test func tabsGoToTheirStops() {
        // Eight columns of tabs, and two letters.
        #expect(rows("\t\tab") == ["1|\t\tab"])
        #expect(rows("\t\tabc") == ["1|\t\t", " |abc"])
        #expect(rows("a\tb\tcd") == ["1|a\tb\tcd"])
        #expect(rows("\t\t\t\tx") == ["1|\t\t\t", " |\tx"])
    }

    @Test func otherCharactersAreMeasured() {
        var asked: [Range<Int>] = []
        let found = rows("ab\n漢字漢字漢字漢字", measure: { asked.append($0); return min($0.count, 5) })
        #expect(found == ["1|ab", "2|漢字漢字漢", " |字漢字"])
        #expect(asked == [3..<11, 8..<11])
        // At least one goes on a row, and a very long line is asked in parts.
        #expect(rows("漢字", measure: { _ in 0 }) == ["1|漢", " |字"])
        var longest = 0
        _ = rows(String(repeating: "é", count: 5000), measure: { longest = max(longest, $0.count); return 10 })
        #expect(longest <= 105)
        // Not between the two halves of an emoji.
        let emoji = "漢" + String(repeating: "x", count: 102) + "😀" + String(repeating: "x", count: 50)
        var ends: [Int] = []
        _ = rows(emoji, measure: { ends.append($0.upperBound); return $0.count })
        #expect(ends.first == 105)
    }

    @Test func aLongTextTakesNoTime() {
        let text = String(repeating: "let value = compute(first, second) // and a few words that go over the end of the row\n", count: 30_000)
        let units = Array(text.utf16), lines = LineIndex(text)
        let clock = ContinuousClock()
        var count = 0
        let took = clock.measure { count = PrintRow.rows(of: units, lines: lines, columns: 80, tab: 4) { $0.count }.count }
        #expect(count == 60_001)
        #expect(took < timeLimit(.seconds(1)), "\(took)")
    }
}
