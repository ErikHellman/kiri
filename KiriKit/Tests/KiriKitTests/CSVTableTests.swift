import Foundation
import Testing
@testable import KiriKit

@Suite struct CSVTableTests {
    private func cells(_ table: CSVTable) -> [[String]] {
        (0..<table.recordCount).map { record in table.cells(ofRecord: record).map { table.text(of: $0) } }
    }

    @Test func readsRecordsAndCells() {
        let table = CSVTable("name,age\nAnna,34\nBo,\n")
        #expect(cells(table) == [["name", "age"], ["Anna", "34"], ["Bo", ""]])
        #expect(table.columnCount == 2)
        #expect(table.separator == .comma)
    }

    #if canImport(ObjectiveC)
    /// The string of a text view keeps UTF-16, and is copied in blocks: a
    /// pair can lie across the end of one.
    @Test func bytesOfAnNSStringAreThoseOfTheText() {
        for before in [0, 1, 65_534, 65_535, 65_536] {
            let text = String(repeating: "a", count: before) + "😀é€ö,\n" + String(repeating: "å", count: 70_000) + "😀"
            let string = NSMutableString(string: text)
            #expect(CSVTable.bytes(of: string as String) == Array(text.utf8))
        }
        let halves = NSString(characters: [0x61, 0xD83D, 0x62, 0xDE00, 0xD83D], length: 5)
        #expect(CSVTable.bytes(of: halves as String) == Array("a\u{FFFD}b\u{FFFD}\u{FFFD}".utf8))
    }
    #endif

    @Test func theLastNewlineStartsNoRecord() {
        #expect(CSVTable("").recordCount == 0)
        #expect(CSVTable("a").recordCount == 1)
        #expect(CSVTable("a\n").recordCount == 1)
        #expect(cells(CSVTable("a\n\nb")) == [["a"], [""], ["b"]])
        #expect(cells(CSVTable("a,b\n,\n")) == [["a", "b"], ["", ""]])
    }

    @Test func quotesKeepSeparatorsAndLineBreaks() {
        let table = CSVTable("id,note\n1,\"a, b\"\n2,\"say \"\"hi\"\"\"\n3,\"one\ntwo\nthree\"\n4,\"\"\n")
        #expect(cells(table) == [["id", "note"], ["1", "a, b"], ["2", "say \"hi\""], ["3", "one\ntwo\nthree"], ["4", ""]])
        #expect((0..<5).map(table.line(ofRecord:)) == [0, 1, 2, 3, 6])
        #expect([0, 3, 4, 5, 6, 99].map(table.record(atLine:)) == [0, 3, 3, 3, 4, 4])
        #expect(table.openQuoteLine == nil)
    }

    @Test func keepsRecordsOfAnyLength() {
        let table = CSVTable("a,b,c\n1\n1,2,3,4\n", separator: .comma)
        #expect(cells(table) == [["a", "b", "c"], ["1"], ["1", "2", "3", "4"]])
        #expect(table.columnCount == 4)
        #expect(table.cell(2, ofRecord: 1) == nil)
        #expect(table.cell(3, ofRecord: 2).map(table.text(of:)) == "4")
    }

    @Test func acceptsTextAfterAQuoteAndQuotesInText() {
        let table = CSVTable("\"a\"b,c\n5\" pipe,x\"y\"z\n", separator: .comma)
        #expect(cells(table) == [["ab", "c"], ["5\" pipe", "x\"y\"z"]])
    }

    @Test func aQuoteThatNeverClosesIsText() {
        let table = CSVTable("a,b\n1,\"open\n2,x\n3,\"\"\n", separator: .comma)
        #expect(cells(table) == [["a", "b"], ["1", "\"open"], ["2", "x"], ["3", ""]])
        #expect(table.openQuoteLine == 1)
        #expect(cells(CSVTable("\"")) == [["\""]])
        #expect(CSVTable("\"").openQuoteLine == 0)
    }

    @Test func windowsLineEndingsAreNotInTheCells() {
        #expect(cells(CSVTable("a,b\r\n\"1\",2\r\n")) == [["a", "b"], ["1", "2"]])
    }

    @Test func showsTheFirstLineOfACell() throws {
        let table = CSVTable("\"one\ntwo\",\"å\"\"b\",ååå\n")
        let cells = table.cells(ofRecord: 0)
        #expect(table.firstLine(of: cells[0]).text == "one…")
        #expect(table.firstLine(of: cells[0]).isWhole == false)
        #expect(table.firstLine(of: cells[1]).text == "å\"b")
        #expect(table.firstLine(of: cells[1]).isWhole)
        // Not cut in the middle of a letter.
        #expect(table.firstLine(of: cells[2], limit: 3).text == "å…")
    }

    @Test func findsTheSeparator() {
        func separator(_ text: String) -> CSVTable.Separator { CSVTable(text).separator }
        #expect(separator("a,b,c\n1,2,3\n") == .comma)
        #expect(separator("a;b;c\n1;2;3\n") == .semicolon)
        #expect(separator("a\tb\n1\t2\n") == .tab)
        #expect(separator("a|b\n1|2\n") == .pipe)
        #expect(separator("only\none\ncolumn\n") == .comma)
        #expect(separator("") == .comma)
        // Decimal commas, with and without a header.
        #expect(separator("x;y\n1,5;2,5\n3,5;4,5\n") == .semicolon)
        #expect(separator("1,5;2,5\n3,5;4,5\n") == .semicolon)
        // Another separator in the text of a cell.
        #expect(separator("name,note\nA,one; two\nB,three\n") == .comma)
        #expect(separator("name,note\nA,\"1;2;3\"\nB,\"4;5;6\"\n") == .comma)
    }

    @Test func copiesAsTabSeparatedText() {
        let table = CSVTable("a,b\n1,\"x\ty\"\n2,\"say \"\"hi\"\"\"\n3,\"one\ntwo\"\n4,\"plain\"\n")
        #expect(table.tabSeparated(records: [4, 1]) == "4\tplain\n1\t\"x\ty\"")
        #expect(table.tabSeparated(records: [2, 3]) == "2\t\"say \"\"hi\"\"\"\n3\t\"one\ntwo\"")
    }

    @Test func limitsTheColumns() {
        let table = CSVTable(String(repeating: ",", count: CSVTable.columnLimit + 5))
        #expect(table.columnCount == CSVTable.columnLimit)
        #expect(table.hasMoreColumns)
        #expect(table.cells(ofRecord: 0).count == CSVTable.columnLimit)
    }

    @Test func stopsWhenCancelled() {
        #expect(CSVTable(bytes: Array("a,b\n".utf8), isCancelled: { true }) == nil)
        #expect(CSVTable("a\n1\n").columnFormats(from: 0, isCancelled: { true }) == nil)
        #expect(TableOrder.sorted([0, 1], of: CSVTable("a\nb\n"), by: TableSort(column: 0), format: ColumnFormat(),
                                  isCancelled: { true }) == nil)
    }

    /// The parse of any text gives the cells that a plain reading of the
    /// rules gives, one character at a time.
    @Test func agreesWithASimpleParser() {
        var random = SeededRandom(seed: 7)
        let alphabet = Array("ab,\"\"\n\n,1å".unicodeScalars)
        for _ in 0..<3_000 {
            var text = String.UnicodeScalarView()
            for _ in 0..<Int.random(in: 0...24, using: &random) { text.append(alphabet.randomElement(using: &random)!) }
            let string = String(text)
            let table = CSVTable(string, separator: .comma)
            let expected = Self.simpleParse(string)
            #expect(cells(table) == expected.map(\.cells), "\(string.debugDescription)")
            #expect((0..<table.recordCount).map(table.line(ofRecord:)) == expected.map(\.line), "\(string.debugDescription)")
        }
    }

    private static func simpleParse(_ string: String) -> [(cells: [String], line: Int)] {
        let text = Array(string.unicodeScalars)
        var out: [(cells: [String], line: Int)] = []
        var i = 0, line = 0
        while i < text.count {
            var cells: [String] = [], breaks = 0
            while true {
                var cell = String.UnicodeScalarView()
                if i < text.count, text[i] == "\"" {
                    // To its closing quote, if it has one.
                    var j = i + 1, inside = String.UnicodeScalarView(), closed = false
                    while j < text.count {
                        if text[j] == "\"" {
                            if j + 1 < text.count, text[j + 1] == "\"" { inside.append("\""); j += 2; continue }
                            closed = true
                            break
                        }
                        inside.append(text[j])
                        j += 1
                    }
                    if closed {
                        cell = inside
                        breaks += inside.count { $0 == "\n" }
                        i = j + 1
                    }
                }
                while i < text.count, text[i] != ",", text[i] != "\n" { cell.append(text[i]); i += 1 }
                cells.append(String(cell))
                guard i < text.count, text[i] == "," else { break }
                i += 1
            }
            out.append((cells, line))
            line += breaks + 1
            i += 1
        }
        return out
    }

    /// Quotes that never close, one in each cell, don't make it read the
    /// rest of the text once for each.
    @Test func quotesTakeLinearTime() {
        let text = "a,b\n" + String(repeating: "x,\"\"\"\"\n", count: 100_000) + "1,\"open\n" + String(repeating: "y,\"\"\n", count: 100_000)
        let clock = ContinuousClock()
        var table = CSVTable("")
        let time = clock.measure { table = CSVTable(text, separator: .comma) }
        #expect(table.recordCount == 200_002)
        #expect(table.openQuoteLine == 100_001)
        #expect(time < timeLimit(.seconds(2)))
    }
}

/// The same numbers in each run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
