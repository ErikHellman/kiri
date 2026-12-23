import Testing
@testable import KiriKit

@Suite struct StatusTextTests {
    @Test func multiLineSaysHowManyLines() {
        #expect(StatusText.multiLine(lines: 1) == "Multi-line · 1 line")
        #expect(StatusText.multiLine(lines: 4) == "Multi-line · 4 lines")
        #expect(StatusText.spokenMultiLine(lines: 2) == "Multi-line editing, carets on 2 lines")
    }

    @Test func positionShowsLineAndColumn() {
        #expect(StatusText.position(line: 12, column: 5) == "Ln 12, Col 5")
        #expect(StatusText.position(line: 1, column: 1, selected: 0) == "Ln 1, Col 1")
    }

    @Test func aSelectionTakesTheColumnsPlace() {
        #expect(StatusText.position(line: 12, column: 5, selected: 5) == "Ln 12, Sel 5")
        #expect(StatusText.position(line: 3, column: 1, selected: 1234) == "Ln 3, Sel 1234")
    }

    @Test func spokenPositionSaysItInWords() {
        #expect(StatusText.spokenPosition(line: 12, lineCount: 340, column: 5) == "Line 12 of 340, column 5")
        #expect(StatusText.spokenPosition(line: 12, lineCount: 340, column: 5, selected: 1) == "Line 12 of 340, 1 character selected")
        #expect(StatusText.spokenPosition(line: 12, lineCount: 340, column: 5, selected: 7) == "Line 12 of 340, 7 characters selected")
    }

    @Test func aNewDocumentReservesTwoDigitsAndThreeForASelection() {
        let reserve = StatusText.Reserve()
        #expect(reserve.texts == ["Ln 88, Col 88", "Ln 88, Sel 888"])
        #expect(reserve == StatusText.Reserve(lineCount: 99, longestLine: 98, length: 999))
    }

    @Test func theReserveGrowsOnlyAtPowersOfTen() {
        #expect(StatusText.Reserve(lineCount: 99, longestLine: 20, length: 500) == StatusText.Reserve(lineCount: 10, longestLine: 5, length: 100))
        #expect(StatusText.Reserve(lineCount: 100).lineDigits == 3)
        #expect(StatusText.Reserve(lineCount: 999).lineDigits == 3)
        #expect(StatusText.Reserve(lineCount: 1000).lineDigits == 4)
        // The caret can stand after the last character of the longest line.
        #expect(StatusText.Reserve(longestLine: 98).columnDigits == 2)
        #expect(StatusText.Reserve(longestLine: 99).columnDigits == 3)
        #expect(StatusText.Reserve(length: 999).selectionDigits == 3)
        #expect(StatusText.Reserve(length: 1000).selectionDigits == 4)
    }

    @Test func theReserveHoldsEveryPositionTheDocumentHas() {
        // 340 lines, the longest 120 characters, 9,800 characters in all.
        let reserve = StatusText.Reserve(lineCount: 340, longestLine: 120, length: 9800)
        #expect(reserve.texts == ["Ln 888, Col 888", "Ln 888, Sel 8888"])
        let widest = reserve.texts.map(\.count).max()!
        for (line, column, selected) in [(1, 1, 0), (9, 1, 0), (10, 80, 0), (340, 121, 0), (1, 1, 9800), (340, 1, 1)] {
            #expect(StatusText.position(line: line, column: column, selected: selected).count <= widest)
        }
    }
}
