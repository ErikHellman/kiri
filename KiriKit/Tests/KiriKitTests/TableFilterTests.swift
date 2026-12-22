import Foundation
import Testing
@testable import KiriKit

@Suite struct TableFilterTests {
    private func columns(_ text: String, _ separator: CSVTable.Separator = .comma, first: Int = 1) -> TableColumns {
        let table = CSVTable(text, separator: separator)
        return TableColumns(of: table, from: first, formats: table.columnFormats(from: first)!)
    }

    /// The numbers of the records that pass.
    private func passing(_ columns: TableColumns, _ filters: [Int: ColumnFilter]) -> [Int] {
        columns.records(passing: filters)!.map { Int($0) }
    }

    private func passing(_ cells: [String], _ condition: TableCondition) -> [String] {
        let columns = columns(cells.map { "\"\($0)\"\n" }.joined(), first: 0)
        return passing(columns, [0: ColumnFilter(condition: condition)]).map { cells[$0] }
    }

    @Test func textConditionsLeaveOutCaseAndAccents() {
        let cells = ["Örjan", "orjan b", "ANNA", "Bo", "", " anna "]
        #expect(passing(cells, .text(.contains, "ORJ")) == ["Örjan", "orjan b"])
        #expect(passing(cells, .text(.contains, "Ö")) == ["Örjan", "orjan b", "Bo"])
        #expect(passing(cells, .text(.doesNotContain, "n")) == ["Bo", ""])
        #expect(passing(cells, .text(.equals, "anna")) == ["ANNA", " anna "])
        #expect(passing(cells, .text(.startsWith, "an")) == ["ANNA", " anna "])
        #expect(passing(cells, .text(.endsWith, "Ån")) == ["Örjan"])
        #expect(passing(["12", "3"], .text(.contains, "1")) == ["12"])
        #expect(passing(["😀 a", "b"], .text(.contains, "😀")) == ["😀 a"])
    }

    @Test func numberConditions() {
        let cells = ["1", "2.0", "x", "", "3", "1,000"]
        #expect(passing(cells, .number(.equal, 2)) == ["2.0"])
        #expect(passing(cells, .number(.notEqual, 2)) == ["1", "x", "", "3", "1,000"])
        #expect(passing(cells, .number(.less, 2)) == ["1"])
        #expect(passing(cells, .number(.lessOrEqual, 2)) == ["1", "2.0"])
        #expect(passing(cells, .number(.greater, 2)) == ["3", "1,000"])
        #expect(passing(cells, .number(.greaterOrEqual, 2)) == ["2.0", "3", "1,000"])
        #expect(passing(cells, .between(3, 2)) == ["2.0", "3"])
        #expect(passing(cells, .isEmpty) == [""])
        #expect(passing(cells, .isNotEmpty) == ["1", "2.0", "x", "3", "1,000"])
    }

    @Test func aTypedNumberFollowsTheColumn() {
        let point = ColumnFormat(decimal: .point), comma = ColumnFormat(decimal: .comma)
        #expect(point.number(in: "1.5") == 1.5)
        #expect(comma.number(in: "1,5") == 1.5)
        #expect(point.number(in: "1,234") == 1234)
        #expect(comma.number(in: "1,234") == 1.234)
        // The other sign, where it can't stand between thousands.
        #expect(point.number(in: "1,5") == 1.5)
        #expect(point.number(in: "a") == nil)
        #expect(point.number(in: "") == nil)
    }

    @Test func aDraftIsAConditionOnceItIsWhole() {
        let format = ColumnFormat(decimal: .comma)
        #expect(TableConditionDraft(kind: .contains).condition(in: format) == nil)
        #expect(TableConditionDraft(kind: .contains, first: "a").condition(in: format) == .text(.contains, "a"))
        #expect(TableConditionDraft(kind: .greater, first: "1,5").condition(in: format) == .number(.greater, 1.5))
        let half = TableConditionDraft(kind: .between, first: "1", second: "x")
        #expect(half.condition(in: format) == nil && half.isWrong("x", in: format) && !half.isWrong("1", in: format) && !half.isWrong("", in: format))
        #expect(TableConditionDraft(kind: .between, first: "1", second: "2").condition(in: format) == .between(1, 2))
        #expect(TableConditionDraft(kind: .isEmpty, first: "left over").condition(in: format) == .isEmpty)
        // Each kind has its place in the menu, and its own name.
        let kinds = TableConditionDraft.Kind.self
        #expect(Set([.none] + kinds.texts + kinds.numbers + kinds.blanks) == Set(kinds.allCases))
        #expect(Set(kinds.allCases.map(\.title)).count == kinds.allCases.count)
    }

    private let people = columns0(#"""
        Name,City,Age
        Anna,Oslo,7
        Bo,Rome,9
        Cia,Oslo,
        Dan, ,9
        Eva,"Oslo",10
        "Fi ""F""",Rome
        """#)

    private static func columns0(_ text: String) -> TableColumns {
        let table = CSVTable(text, separator: .comma)
        return TableColumns(of: table, from: 1, formats: table.columnFormats(from: 1)!)
    }

    @Test func aRowPassesEachColumn() {
        var oslo = TableValueChoice.nothing
        oslo.set(TableValue("Oslo"), ticked: true)
        #expect(passing(people, [1: ColumnFilter(choice: oslo)]) == [1, 3, 5])
        #expect(passing(people, [1: ColumnFilter(choice: oslo), 2: ColumnFilter(condition: .number(.greater, 8))]) == [5])
        #expect(passing(people, [1: ColumnFilter(condition: .text(.contains, "o"), choice: oslo)]) == [1, 3, 5])
        #expect(passing(people, [:]) == [1, 2, 3, 4, 5, 6])
        #expect(passing(people, [1: ColumnFilter(choice: .nothing)]) == [])
        // A column that the table doesn't have.
        #expect(passing(people, [9: ColumnFilter(choice: .nothing)]) == [1, 2, 3, 4, 5, 6])
    }

    private func list(_ column: Int, _ filters: [Int: ColumnFilter] = [:], search: String = "", limit: Int = 1_000) -> [String] {
        people.values(of: column, filters: filters, search: search, limit: limit)!.entries.map { "\($0.value.text):\($0.count)" }
    }

    @Test func theListHasEachValueOnceWithItsCount() {
        // Quoted or not is the same value; an empty cell, one with a space
        // and a missing one are one entry, at the end.
        #expect(list(1) == ["Oslo:3", "Rome:2", ":1"])
        #expect(list(2) == ["7:1", "9:2", "10:1", ":2"])
        #expect(list(0).last == "Fi \"F\":1")
    }

    @Test func theListFollowsTheOtherColumns() {
        var noOslo = TableValueChoice.everything
        noOslo.set(TableValue("Oslo"), ticked: false)
        let filters = [1: ColumnFilter(choice: noOslo)]
        #expect(list(2, filters) == ["9:2", ":1"])
        // Its own filter leaves nothing out.
        #expect(list(1, filters) == ["Oslo:3", "Rome:2", ":1"])
    }

    @Test func theSearchReachesWhatTheListLeavesOut() {
        let first = people.values(of: 1, filters: [:], limit: 1)!
        #expect(first.entries.map(\.value.text) == ["Oslo"])
        #expect(first.total == 3)
        #expect(list(1, search: "ROM", limit: 1) == ["Rome:2"])
        #expect(list(1, search: "empty") == [":1"])
        #expect(list(1, search: "x") == [])
    }

    @Test func allAndNoneActOnWhatTheSearchFinds() {
        let none = people.choice(.everything, of: 1, filters: [:], search: "o", ticked: false)!
        #expect(!none.has(TableValue("Oslo")) && !none.has(TableValue("Rome")) && none.has(.empty))
        let one = people.choice(none, of: 1, filters: [:], search: "rome", ticked: true)!
        #expect(one.has(TableValue("Rome")) && !one.has(TableValue("Oslo")))
        #expect(people.choice(one, of: 1, filters: [:], search: "", ticked: true) == .everything)
        #expect(people.choice(one, of: 1, filters: [:], search: "", ticked: false) == TableValueChoice.nothing)
        // Ticked back by hand is no filter either.
        var byHand = one
        byHand.set(TableValue("Oslo"), ticked: true)
        #expect(ColumnFilter(choice: byHand).isEmpty)
    }

    @Test func aNewValueShowsUnlessOnlySomeAreTicked() {
        var except = TableValueChoice.everything, only = TableValueChoice.nothing
        except.set(TableValue("a"), ticked: false)
        only.set(TableValue("a"), ticked: true)
        #expect(except.has(TableValue("new")) && !only.has(TableValue("new")))
    }

    @Test func theSmallestAreTheFirstOfTheSorted() {
        for all in [Array(0..<5_000), Array((0..<5_000).reversed()), (0..<5_000).map { $0 * 7_919 % 5_003 }] {
            #expect(Smallest.of(all, 100, isCancelled: { false }, <) == Array(all.sorted().prefix(100)))
        }
        #expect(Smallest.of([3, 1, 2], 5, isCancelled: { false }, <) == [1, 2, 3])
        #expect(Smallest.of([3, 1, 2], 0, isCancelled: { false }, <) == [])
    }

    @Test func manyValuesKeepTheirRecords() {
        let cells = (0..<30_000).map { "v\($0 * 7 % 20_011)" }
        let columns = columns(cells.joined(separator: "\n"), first: 0)
        let column = columns.column(0)!
        #expect(column.ids.enumerated().allSatisfy { column.value(Int($1)).text == cells[$0] })
        #expect(column.valueCount == Set(cells).count + 1)
        #expect(column.counts.reduce(0, +) == 30_000)
    }

    @Test func stopsWhenCancelled() {
        #expect(people.records(passing: [1: ColumnFilter(condition: .isEmpty)], isCancelled: { true }) == nil)
        #expect(people.values(of: 0, filters: [:], isCancelled: { true }) == nil)
    }

    @Test func aFilterOfManyRowsIsFast() {
        let text = (0..<200_000).map { "Name \($0),user\($0 * 7_919 % 200_003)@example.com" }.joined(separator: "\n")
        let columns = columns(text, first: 0)
        let start = ContinuousClock.now
        #expect(columns.records(passing: [1: ColumnFilter(condition: .text(.contains, "99"))])!.count > 1_000)
        #expect(columns.values(of: 1, filters: [:])!.total == 200_000)
        #expect(ContinuousClock.now - start < timeLimit(.seconds(3)))
    }
}
