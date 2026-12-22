import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// Which records of a table show: a condition and a choice of values for
// each column (`TableColumns.records`), and the list of a column's values
// to choose from (`TableColumns.values`).

/// What the cells of a column are asked. Texts are compared without case
/// and accents.
public enum TableCondition: Equatable, Sendable {
    public enum TextTest: CaseIterable, Sendable { case contains, doesNotContain, equals, startsWith, endsWith }
    public enum NumberTest: CaseIterable, Sendable { case equal, notEqual, less, lessOrEqual, greater, greaterOrEqual }

    case text(TextTest, String)
    /// A cell that is no number is also not equal to one.
    case number(NumberTest, Double)
    /// Both ends count, in either order.
    case between(Double, Double)
    case isEmpty, isNotEmpty
}

/// A condition as a person makes it: a kind that they pick, and what they
/// type for it. It is one once that is enough (`condition(in:)`).
public struct TableConditionDraft: Equatable, Sendable {
    public enum Kind: Hashable, CaseIterable, Sendable {
        case none
        case contains, doesNotContain, equals, startsWith, endsWith
        case equal, notEqual, less, lessOrEqual, greater, greaterOrEqual, between
        case isEmpty, isNotEmpty

        public static let texts: [Kind] = [.contains, .doesNotContain, .equals, .startsWith, .endsWith]
        public static let numbers: [Kind] = [.equal, .notEqual, .less, .lessOrEqual, .greater, .greaterOrEqual, .between]
        public static let blanks: [Kind] = [.isEmpty, .isNotEmpty]

        public var title: String {
            switch self {
            case .none: "No condition"
            case .contains: "Contains"
            case .doesNotContain: "Does not contain"
            case .equals: "Is"
            case .startsWith: "Starts with"
            case .endsWith: "Ends with"
            case .equal: "= Equal to"
            case .notEqual: "≠ Not equal to"
            case .less: "< Less than"
            case .lessOrEqual: "≤ Less than or equal to"
            case .greater: "> Greater than"
            case .greaterOrEqual: "≥ Greater than or equal to"
            case .between: "Between"
            case .isEmpty: "Is empty"
            case .isNotEmpty: "Is not empty"
            }
        }

        public var isNumber: Bool { Self.numbers.contains(self) }
        /// How many fields it has to fill in.
        public var fields: Int { self == .between ? 2 : isNumber || Self.texts.contains(self) ? 1 : 0 }
    }

    public var kind: Kind
    public var first: String
    public var second: String

    public init(kind: Kind = .none, first: String = "", second: String = "") {
        self.kind = kind
        self.first = first
        self.second = second
    }

    /// Something is typed where a number belongs, and isn't one.
    public func isWrong(_ typed: String, in format: ColumnFormat) -> Bool {
        kind.isNumber && !typed.allSatisfy(\.isWhitespace) && format.number(in: typed) == nil
    }

    /// Nil while there is nothing to ask: no kind, an empty field, or no
    /// number where one belongs.
    public func condition(in format: ColumnFormat) -> TableCondition? {
        func text(_ test: TableCondition.TextTest) -> TableCondition? { first.isEmpty ? nil : .text(test, first) }
        func number(_ test: TableCondition.NumberTest) -> TableCondition? { format.number(in: first).map { .number(test, $0) } }
        return switch kind {
        case .none: nil
        case .contains: text(.contains)
        case .doesNotContain: text(.doesNotContain)
        case .equals: text(.equals)
        case .startsWith: text(.startsWith)
        case .endsWith: text(.endsWith)
        case .equal: number(.equal)
        case .notEqual: number(.notEqual)
        case .less: number(.less)
        case .lessOrEqual: number(.lessOrEqual)
        case .greater: number(.greater)
        case .greaterOrEqual: number(.greaterOrEqual)
        case .between:
            if let a = format.number(in: first), let b = format.number(in: second) { .between(a, b) } else { nil }
        case .isEmpty: .isEmpty
        case .isNotEmpty: .isNotEmpty
        }
    }
}

/// The values of a column that are ticked in its list.
public struct TableValueChoice: Equatable, Sendable {
    /// Only `values` are ticked, or all but them. (A value that is typed
    /// into the text later is ticked in the second case.)
    public private(set) var isOnly = false
    public private(set) var values: Set<TableValue> = []

    public init() {}

    public static let everything = TableValueChoice()
    public static let nothing: TableValueChoice = {
        var choice = TableValueChoice()
        choice.isOnly = true
        return choice
    }()

    public func has(_ value: TableValue) -> Bool { values.contains(value) == isOnly }

    public mutating func set(_ value: TableValue, ticked: Bool) {
        if ticked == isOnly { values.insert(value) } else { values.remove(value) }
    }

    public mutating func set(_ some: some Sequence<TableValue>, ticked: Bool) {
        if ticked == isOnly { values.formUnion(some) } else { values.subtract(some) }
    }
}

/// What a row must pass in one column.
public struct ColumnFilter: Equatable, Sendable {
    public var condition: TableCondition?
    public var choice: TableValueChoice

    public init(condition: TableCondition? = nil, choice: TableValueChoice = .everything) {
        self.condition = condition
        self.choice = choice
    }

    /// It lets each row through.
    public var isEmpty: Bool { condition == nil && choice == .everything }
}

/// The list of a column's values, as its filter shows it.
public struct TableValueList: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let value: TableValue
        /// How many rows have it.
        public let count: Int
    }

    /// The first ones: numbers, then texts as the Finder sorts them, then
    /// the empty cells.
    public let entries: [Entry]
    /// How many there are with those that the list leaves out.
    public let total: Int
}

/// The columns of a table that a filter or its list has asked for. Reading
/// one takes a moment, so it stays while it is of use.
public final class TableColumns: @unchecked Sendable {
    // (Unchecked: `lock` guards `known`, the rest is constant.)
    let table: CSVTable
    let first: Int
    private let formats: [ColumnFormat]
    private let lock = NSLock()
    private var known: [Int: TableColumn] = [:]

    /// `first` is the first record that is a row.
    public init(of table: CSVTable, from first: Int, formats: [ColumnFormat]) {
        self.table = table
        self.first = first
        self.formats = formats
    }

    /// Nil if cancelled, or if there is no such column.
    public func column(_ index: Int, isCancelled: @Sendable () -> Bool = { false }) -> TableColumn? {
        if let column = lock.withLock({ known[index] }) { return column }
        guard formats.indices.contains(index),
              let column = TableColumn(index, of: table, from: first, format: formats[index], isCancelled: isCancelled) else { return nil }
        lock.withLock { known[index] = column }
        return column
    }

    /// Forgets the columns that aren't `wanted`.
    public func keep(_ wanted: some Sequence<Int>) {
        let wanted = Set(wanted)
        lock.withLock { known = known.filter { wanted.contains($0.key) } }
    }

    /// The records that pass each of `filters` (by column), in the order of
    /// the file. Nil if cancelled.
    public func records(passing filters: [Int: ColumnFilter], isCancelled: @Sendable () -> Bool = { false }) -> [UInt32]? {
        let count = max(0, table.recordCount - first)
        var passes = [Bool](repeating: true, count: count)
        for (index, filter) in filters.sorted(by: { $0.key < $1.key }) where !filter.isEmpty {
            // (A column that is gone asks nothing.)
            guard let column = column(index, isCancelled: isCancelled) else {
                if isCancelled() { return nil }
                continue
            }
            let verdicts = column.verdicts(of: filter)
            guard !isCancelled() else { return nil }
            passes.withUnsafeMutableBufferPointer { passes in
                for (row, id) in column.ids.enumerated() where !verdicts[Int(id)] { passes[row] = false }
            }
        }
        guard !isCancelled() else { return nil }
        var out: [UInt32] = []
        for (row, passed) in passes.enumerated() where passed { out.append(UInt32(first + row)) }
        return out
    }

    /// The values of `column` that `search` finds, in the rows that pass the
    /// filters of the other columns. Nil if cancelled.
    public func values(of index: Int, filters: [Int: ColumnFilter], search: String = "", limit: Int = 1_000,
                       isCancelled: @Sendable () -> Bool = { false }) -> TableValueList? {
        guard let column = column(index, isCancelled: isCancelled) else { return nil }
        let others = filters.filter { $0.key != index && !$0.value.isEmpty }
        var counts = column.counts
        if !others.isEmpty {
            guard let records = records(passing: others, isCancelled: isCancelled) else { return nil }
            counts = [UInt32](repeating: 0, count: column.valueCount)
            for record in records { counts[Int(column.ids[Int(record) - first])] += 1 }
        }
        return column.list(counts: counts, search: search, limit: limit, isCancelled: isCancelled)
    }

    /// `choice` with all the values that `search` finds ticked, or none of
    /// them: also those that the list has no room for. Values that only
    /// rows left out by other columns have stay as they are.
    public func choice(_ choice: TableValueChoice, of index: Int, filters: [Int: ColumnFilter], search: String, ticked: Bool,
                       isCancelled: @Sendable () -> Bool = { false }) -> TableValueChoice? {
        let others = filters.filter { $0.key != index && !$0.value.isEmpty }
        if search.isEmpty, others.isEmpty { return ticked ? .everything : .nothing }
        guard let list = values(of: index, filters: filters, search: search, limit: .max, isCancelled: isCancelled) else { return nil }
        var new = choice
        new.set(list.entries.lazy.map(\.value), ticked: ticked)
        return new
    }
}

extension TableColumn {
    /// What the list calls the empty cells.
    public static let emptyName = "(Empty)"

    /// Whether each value passes `filter`.
    func verdicts(of filter: ColumnFilter) -> [Bool] {
        var out = filter.condition.map(verdicts) ?? [Bool](repeating: true, count: valueCount)
        let choice = filter.choice
        if choice.isOnly {
            var ticked = [Bool](repeating: false, count: valueCount)
            for value in choice.values { if let id = id(of: value) { ticked[id] = true } }
            for id in out.indices where !ticked[id] { out[id] = false }
        } else {
            for value in choice.values { if let id = id(of: value) { out[id] = false } }
        }
        return out
    }

    private func verdicts(of condition: TableCondition) -> [Bool] {
        switch condition {
        case .isEmpty: return (0..<valueCount).map { $0 == 0 }
        case .isNotEmpty: return (0..<valueCount).map { $0 != 0 }
        case .text(let test, let text): return verdicts(of: test, text)
        case .number(let test, let number):
            // (Without a number, the value is NaN: only `!=` is true.)
            return switch test {
            case .equal: numbers.map { $0 == number }
            case .notEqual: numbers.map { $0 != number }
            case .less: numbers.map { $0 < number }
            case .lessOrEqual: numbers.map { $0 <= number }
            case .greater: numbers.map { $0 > number }
            case .greaterOrEqual: numbers.map { $0 >= number }
            }
        case .between(let a, let b):
            let range = min(a, b)...max(a, b)
            return numbers.map { range.contains($0) }
        }
    }

    /// Spaces around a value count only for `contains`.
    private func verdicts(of test: TableCondition.TextTest, _ text: String) -> [Bool] {
        let isPart = test == .contains || test == .doesNotContain
        let asked = Self.folded(isPart ? text : text.trimmingCharacters(in: .whitespacesAndNewlines))
        let folded = folded, count = valueCount
        return [Bool](unsafeUninitializedCapacity: count) { out, made in
            out.initialize(repeating: false)
            made = count
            nonisolated(unsafe) let out = out
            folded.bytes.withUnsafeBufferPointer { p in
                nonisolated(unsafe) let p = p
                asked.withUnsafeBufferPointer { asked in
                    nonisolated(unsafe) let asked = asked
                    Self.inParts(count, isCancelled: { false }) { id in
                        let whole = Int(folded.starts[id])..<Int(folded.starts[id + 1])
                        let value = isPart ? whole : TableNumber.trimmed(p, whole)
                        switch test {
                        case .contains: out[id] = Self.find(asked, in: p, value)
                        case .doesNotContain: out[id] = !Self.find(asked, in: p, value)
                        case .equals: out[id] = value.count == asked.count && Self.matches(asked, p, value.lowerBound)
                        case .startsWith: out[id] = value.count >= asked.count && Self.matches(asked, p, value.lowerBound)
                        case .endsWith: out[id] = value.count >= asked.count && Self.matches(asked, p, value.upperBound - asked.count)
                        }
                    }
                }
            }
        }
    }

    private static func matches(_ asked: UnsafeBufferPointer<UInt8>, _ p: UnsafeBufferPointer<UInt8>, _ at: Int) -> Bool {
        guard let a = asked.baseAddress, let b = p.baseAddress, !asked.isEmpty else { return true }
        return memcmp(a, b + at, asked.count) == 0
    }

    private static func find(_ asked: UnsafeBufferPointer<UInt8>, in p: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Bool {
        guard let head = asked.first else { return true }
        var i = range.lowerBound
        let last = range.upperBound - asked.count
        while i <= last {
            if p[i] == head, matches(asked, p, i) { return true }
            i += 1
        }
        return false
    }

    // MARK: The list

    /// The values with a count, that `search` finds.
    func list(counts: [UInt32], search: String, limit: Int, isCancelled: @Sendable () -> Bool) -> TableValueList? {
        let found = search.isEmpty ? nil : verdicts(of: .contains, search)
        let numbers = numbers
        var withNumber: [Int] = [], withText: [Int] = []
        for id in counts.indices.dropFirst() where counts[id] > 0 && found?[id] != false {
            if numbers[id].isNaN { withText.append(id) } else { withNumber.append(id) }
        }
        guard !isCancelled() else { return nil }
        let hasEmpty = (counts.first ?? 0) > 0 && (search.isEmpty || Self.contains(Self.folded(Self.emptyName), Self.folded(search)))
        let total = withNumber.count + withText.count + (hasEmpty ? 1 : 0)
        // (Without a limit nobody looks at the order.)
        if limit < .max {
            // (With its types spelled out: the compiler on Linux gives up otherwise.)
            let numbered: [(Double, Int)] = withNumber.map { (numbers[$0], $0) }
            withNumber = Smallest.of(numbered, limit, isCancelled: isCancelled) { (a: (Double, Int), b: (Double, Int)) -> Bool in
                a.0 != b.0 ? a.0 < b.0 : a.1 < b.1
            }.map(\.1)
            withText = Smallest.of(withText, limit - withNumber.count, isCancelled: isCancelled, made: { (self.value($0).text, $0) }) { a, b in
                switch TextRanks.compare(a.0, b.0) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: a.1 < b.1
                }
            }.map(\.1)
        }
        guard !isCancelled() else { return nil }
        var entries = (withNumber + withText).map { TableValueList.Entry(value: value($0), count: Int(counts[$0])) }
        if hasEmpty, entries.count < limit { entries.append(.init(value: .empty, count: Int(counts[0]))) }
        return TableValueList(entries: entries, total: total)
    }

    private static func contains(_ value: [UInt8], _ asked: [UInt8]) -> Bool {
        value.withUnsafeBufferPointer { p in asked.withUnsafeBufferPointer { find($0, in: p, 0..<p.count) } }
    }
}

extension TableNumber {
    /// The number that a person typed for a column: with the column's
    /// decimal sign, or with the other one where that can't be meant.
    static func typed(_ text: String, decimal: ColumnFormat.DecimalSign) -> Double? {
        Array(text.utf8).withUnsafeBufferPointer { p in
            value(p, 0..<p.count, decimal: decimal) ?? value(p, 0..<p.count, decimal: decimal == .point ? .comma : .point)
        }
    }
}

extension ColumnFormat {
    /// The number in `text`, as a person types it for this column.
    public func number(in text: String) -> Double? { TableNumber.typed(text, decimal: decimal) }
}

/// The smallest of many, in order: sorting half a million texts to show a
/// thousand would take a second.
enum Smallest {
    static func of<Element>(_ all: [Element], _ limit: Int, isCancelled: () -> Bool, _ less: (Element, Element) -> Bool) -> [Element] {
        of(all, limit, isCancelled: isCancelled, made: { $0 }, less)
    }

    /// The smallest `limit` of what `made` makes of `all`.
    static func of<Source, Element>(_ all: [Source], _ limit: Int, isCancelled: () -> Bool, made: (Source) -> Element,
                                    _ less: (Element, Element) -> Bool) -> [Element] {
        guard limit > 0 else { return [] }
        guard all.count > limit else { return all.map(made).sorted(by: less) }
        // A heap of the smallest so far, the largest of them on top.
        var heap = all[..<limit].map(made).sorted { less($1, $0) }
        // Not in the order of the file: in a file sorted the other way
        // round, each one would be the smallest so far.
        let rest = all.count - limit
        var step = Int(Double(rest) * 0.618) | 1
        while gcd(step, rest) != 1 { step += 2 }
        var at = 0
        for turn in 0..<rest {
            if turn & 0x3FF == 0, isCancelled() { return [] }
            at += step
            if at >= rest { at %= rest }
            let new = made(all[limit + at])
            guard less(new, heap[0]) else { continue }
            var i = 0
            while true {
                var child = 2 * i + 1
                guard child < limit else { break }
                if child + 1 < limit, less(heap[child], heap[child + 1]) { child += 1 }
                guard less(new, heap[child]) else { break }
                heap[i] = heap[child]
                i = child
            }
            heap[i] = new
        }
        return heap.sorted(by: less)
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
}
