import Foundation
import Testing
@testable import KiriKit

@Suite struct TableNumberTests {
    private func number(_ text: String, _ decimal: ColumnFormat.DecimalSign = .point) -> Double? {
        Array(text.utf8).withUnsafeBufferPointer { TableNumber.value($0, 0..<$0.count, decimal: decimal) }
    }

    @Test func readsNumbers() {
        let expected: [(String, Double)] = [
            ("0", 0), ("12", 12), ("-3", -3), ("+4", 4), ("\u{2212}5", -5), ("00123", 123), (" 7 ", 7), ("1.5", 1.5), (".5", 0.5),
            ("-0.25", -0.25), ("1e3", 1000), ("2.5E-2", 0.025), ("1,234", 1234), ("1,234,567.89", 1_234_567.89),
            ("1 234", 1234), ("1\u{A0}234", 1234), ("1'234.5", 1234.5), ("1\u{202F}234", 1234), ("0.1", 0.1),
            ("123456789012345678901234567890", 1.2345678901234568e29), ("0.30000000000000004", 0.30000000000000004),
        ]
        for (text, value) in expected { #expect(number(text) == value, "\(text)") }
        #expect(number("1.234,5", .comma) == 1234.5)
        #expect(number("1 234,5", .comma) == 1234.5)
        #expect(number("0,5", .comma) == 0.5)
        #expect(number("1.234", .comma) == 1234)
    }

    @Test func leavesOtherTextsAlone() {
        for text in ["", " ", "-", ".", "a", "1a", "1.2.3", "2024-01-02", "12:30", "1,23", "1,2345", "0,123", "1234,567", "1,234 567",
                     "5.", "1e", "e5", "0x10", "nan", "inf", "1 2", "--1", "10%"] {
            #expect(number(text) == nil, "\(text)")
        }
    }

    private func formats(_ text: String, _ separator: CSVTable.Separator = .semicolon) -> [ColumnFormat] {
        CSVTable(text, separator: separator).columnFormats(from: 1) ?? []
    }

    @Test func decidesTheDecimalSignOfEachColumn() {
        let table = formats("a;b;c;d\n1,5;1.5;1,234;1.234\n1.234,5;12;;1.234.567\n")
        #expect(table.map(\.decimal) == [.comma, .point, .comma, .comma])
        #expect(table.map(\.isNumeric) == [true, true, true, true])
        // With a comma between the cells, "1,234" is a thousand.
        #expect(formats("a,b\n\"1,234\",x\n", .comma) == [ColumnFormat(decimal: .point, isNumeric: true), ColumnFormat()])
        #expect(formats("a,b\n\"1,5\",x\n", .comma)[0].decimal == .comma)
    }

    @Test func aColumnOfNumbersHasNothingElse() {
        let table = formats("a;b;c;d;e\n1;1;;00123;\"5\"\n2;x;;\"\";6\n;3; ;7\n", .semicolon)
        #expect(table.map(\.isNumeric) == [true, false, false, true, true])
    }
}

@Suite struct TableOrderTests {
    /// The first cells of the records in their new order.
    private func sorted(_ cells: [String], ascending: Bool = true) -> [String] {
        let table = CSVTable(cells.map { "\"\($0)\"\n" }.joined(), separator: .comma)
        let format = table.columnFormats(from: 0)![0]
        let order = TableOrder.sorted((0..<UInt32(cells.count)).map { $0 }, of: table, by: TableSort(column: 0, ascending: ascending),
                                      format: format)!
        return order.map { cells[Int($0)] }
    }

    @Test func aClickGoesRoundThreeStates() {
        let up = TableSort.next(after: nil, clicked: 2)
        #expect(up == TableSort(column: 2, ascending: true))
        let down = TableSort.next(after: up, clicked: 2)
        #expect(down == TableSort(column: 2, ascending: false))
        #expect(TableSort.next(after: down, clicked: 2) == nil)
        #expect(TableSort.next(after: down, clicked: 1) == TableSort(column: 1, ascending: true))
    }

    @Test func numbersComeBeforeTextAndEmptyCellsLast() {
        let cells = ["b", "10", "", "9", "a", "-1", " "]
        #expect(sorted(cells) == ["-1", "9", "10", "a", "b", "", " "])
        #expect(sorted(cells, ascending: false) == ["b", "a", "10", "9", "-1", "", " "])
    }

    @Test func sortsTextAsTheFinderDoes() {
        #expect(sorted(["item 10", "Item 2", "item 1"]) == ["item 1", "Item 2", "item 10"])
    }

    @Test func aRecordWithoutTheCellIsLast() {
        let table = CSVTable("1,b\n2\n3,a\n", separator: .comma)
        #expect(TableOrder.sorted([0, 1, 2], of: table, by: TableSort(column: 1), format: ColumnFormat()) == [2, 0, 1])
        #expect(TableOrder.sorted([0, 1, 2], of: table, by: TableSort(column: 1, ascending: false), format: ColumnFormat()) == [0, 2, 1])
    }

    @Test func equalCellsKeepTheirOrderBothWays() {
        let table = CSVTable("x,1\ny,1\nx,2\n1,3\ny,2\n1.0,4\n", separator: .comma)
        let all: [UInt32] = [0, 1, 2, 3, 4, 5]
        #expect(TableOrder.sorted(all, of: table, by: TableSort(column: 0), format: ColumnFormat()) == [3, 5, 0, 2, 1, 4])
        #expect(TableOrder.sorted(all, of: table, by: TableSort(column: 0, ascending: false), format: ColumnFormat()) == [1, 4, 0, 2, 3, 5])
    }

    @Test func sortsOnlyTheRecordsItIsGiven() {
        let table = CSVTable("c\nb\na\nd\n")
        #expect(TableOrder.sorted([3, 1, 0], of: table, by: TableSort(column: 0), format: ColumnFormat()) == [1, 0, 3])
    }

    /// The fast way (keys first) gives exactly the order of
    /// `localizedStandardCompare`, whatever is in the texts.
    @Test func manyTextsSortExactly() {
        var random = SeededRandom(seed: 11)
        let words = ["Anna", "björn", "Åsa", "delta", "Order-", "(west)", "item_", "Zoë", "ångström", " x", "co-op", "coop", "résumé",
                     "Resume", "v", "w", "W", "é", "e", "日本", "🙂", "007", "7", "a\u{301}", "ß", "ss", "aa", "ch", "'", "."]
        let texts = (0..<4_000).map { _ in
            (0..<Int.random(in: 1...4, using: &random)).map { _ in words.randomElement(using: &random)! }
                .joined(separator: ["", " ", ", ", "9"].randomElement(using: &random)!)
        }
        let different = Array(Set(texts)).sorted()
        let ranks = TextRanks.ranks(of: different, isCancelled: { false })!
        let fast = different.indices.sorted { ranks[$0] < ranks[$1] }.map { different[$0] }
        for (a, b) in zip(fast, fast.dropFirst()) { #expect(TextRanks.compare(a, b) != .orderedDescending, "\(a) | \(b)") }
        // Texts that are equal have the same rank.
        let steps = zip(fast, fast.dropFirst()).count { TextRanks.compare($0, $1) != .orderedSame }
        #expect(Set(ranks).count == steps + 1)
    }
}
