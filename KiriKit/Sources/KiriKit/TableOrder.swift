import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// Which records of a table show, and in which order.

/// The column a table is sorted by.
public struct TableSort: Equatable, Sendable {
    public var column: Int
    public var ascending: Bool

    public init(column: Int, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }

    /// What a click on the header of `column` makes of `sort`: ascending,
    /// then descending, then the order of the file.
    public static func next(after sort: TableSort?, clicked column: Int) -> TableSort? {
        guard let sort, sort.column == column else { return TableSort(column: column) }
        return sort.ascending ? TableSort(column: column, ascending: false) : nil
    }
}

/// Orders the records of a table. Each step takes a list of records and
/// gives one, so what leaves records out can come before the sort.
public enum TableOrder {
    /// `records` sorted by one column: the numbers, then the other texts
    /// as the Finder sorts them (`localizedStandardCompare`), the other way
    /// round if descending, and the empty cells at the end in both.
    /// Records that are equal keep the order they come in. Nil if cancelled.
    public static func sorted(_ records: [UInt32], of table: CSVTable, by sort: TableSort, format: ColumnFormat,
                              isCancelled: @Sendable () -> Bool = { false }) -> [UInt32]? {
        var numbers: [(value: Double, place: UInt32)] = []
        var texts: [(id: UInt32, place: UInt32)] = []
        var blank: [UInt32] = []
        // Each different text once: many columns have few.
        var ids: [String: UInt32] = [:]
        var different: [String] = []
        var cancelled = false
        table.bytes.withUnsafeBufferPointer { p in
            for (place, record) in records.enumerated() {
                if place & 0xFFF == 0, isCancelled() { cancelled = true; return }
                guard let cell = table.cell(sort.column, ofRecord: Int(record), in: p), !table.isBlank(cell, in: p) else {
                    blank.append(record)
                    continue
                }
                if let inner = table.inner(cell, in: p), let value = TableNumber.value(p, inner, decimal: format.decimal) {
                    numbers.append((value, UInt32(place)))
                    continue
                }
                let text = table.text(of: cell)
                if let id = ids[text] {
                    texts.append((id, UInt32(place)))
                } else {
                    let id = UInt32(different.count)
                    ids[text] = id
                    different.append(text)
                    texts.append((id, UInt32(place)))
                }
            }
        }
        guard !cancelled, let ranks = TextRanks.ranks(of: different, isCancelled: isCancelled) else { return nil }
        // (Never equal, thanks to the place: the sort is stable both ways.)
        let up = sort.ascending
        numbers.sort { a, b in a.value != b.value ? (a.value < b.value) == up : a.place < b.place }
        texts.sort { a, b in
            let (x, y) = (ranks[Int(a.id)], ranks[Int(b.id)])
            return x != y ? (x < y) == up : a.place < b.place
        }
        guard !isCancelled() else { return nil }
        var out: [UInt32] = []
        out.reserveCapacity(records.count)
        if up { out.append(contentsOf: numbers.lazy.map { records[Int($0.place)] }) }
        out.append(contentsOf: texts.lazy.map { records[Int($0.place)] })
        if !up { out.append(contentsOf: numbers.lazy.map { records[Int($0.place)] }) }
        out.append(contentsOf: blank)
        return out
    }
}

/// The places of texts in the order of `localizedStandardCompare`.
///
/// That comparison is slow, and it holds a lock, so more cores don't help:
/// half a million texts take almost three seconds. So the texts are first
/// sorted by keys that can be compared as bytes, and the real comparison
/// goes over the result, which takes one comparison for each text when the
/// order is right. The keys come from the comparison itself (`Alphabet`).
/// Where they are wrong (a language that sorts two letters as one), the
/// result is still exact, only slower.
enum TextRanks {
    private struct Cancelled: Error {}

    static func compare(_ a: String, _ b: String) -> ComparisonResult { (a as NSString).localizedStandardCompare(b) }

    /// The rank of each of `texts`: the same for texts that are equal. Nil if cancelled.
    static func ranks(of texts: [String], isCancelled: () -> Bool) -> [UInt32]? {
        guard !texts.isEmpty else { return [] }
        do {
            var ids = texts.count > 200 ? try presorted(texts, isCancelled: isCancelled) : (0..<UInt32(texts.count)).map { $0 }
            if let ranks = try ranks(of: texts, in: ids, isCancelled: isCancelled) { return ranks }
            var calls = 0
            try ids.sort { a, b in
                calls += 1
                if calls & 0xFFF == 0, isCancelled() { throw Cancelled() }
                return compare(texts[Int(a)], texts[Int(b)]) == .orderedAscending
            }
            return try ranks(of: texts, in: ids, isCancelled: isCancelled)
        } catch {
            return nil
        }
    }

    /// The ranks, if `ids` is the right order: nil if it isn't.
    private static func ranks(of texts: [String], in ids: [UInt32], isCancelled: () -> Bool) throws -> [UInt32]? {
        var ranks = [UInt32](repeating: 0, count: texts.count)
        var rank: UInt32 = 0
        for i in ids.indices.dropFirst() {
            if i & 0xFFF == 0, isCancelled() { throw Cancelled() }
            switch compare(texts[Int(ids[i - 1])], texts[Int(ids[i])]) {
            case .orderedAscending: rank += 1
            case .orderedSame: break
            case .orderedDescending: return nil
            }
            ranks[Int(ids[i])] = rank
        }
        return ranks
    }

    private struct Key {
        /// The first bytes of the key, which decide most comparisons.
        var head: UInt64
        var range: Range<Int>
        var id: UInt32
    }

    private static func presorted(_ texts: [String], isCancelled: () -> Bool) throws -> [UInt32] {
        let alphabet = Alphabet(of: texts)
        var bytes: [UInt8] = []
        var keys: [Key] = []
        keys.reserveCapacity(texts.count)
        for (id, text) in texts.enumerated() {
            if id & 0xFFF == 0, isCancelled() { throw Cancelled() }
            let start = bytes.count
            alphabet.appendKey(of: text, to: &bytes)
            var head: UInt64 = 0
            for i in 0..<8 { head = head << 8 | (start + i < bytes.count ? UInt64(bytes[start + i]) : 0) }
            keys.append(Key(head: head, range: start..<bytes.count, id: UInt32(id)))
        }
        var calls = 0
        try bytes.withUnsafeBufferPointer { p in
            try keys.sort { a, b in
                calls += 1
                if calls & 0xFFFF == 0, isCancelled() { throw Cancelled() }
                if a.head != b.head { return a.head < b.head }
                let shared = min(a.range.count, b.range.count)
                if shared > 8, let base = p.baseAddress {
                    let order = memcmp(base + a.range.lowerBound, base + b.range.lowerBound, shared)
                    if order != 0 { return order < 0 }
                }
                return a.range.count < b.range.count
            }
        }
        return keys.map(\.id)
    }

    /// The characters of some texts in the order that the comparison has
    /// for them, here and in the user's language: asked of the comparison,
    /// one character against another.
    private struct Alphabet {
        /// The place of each character. Characters that differ only in
        /// their case or an accent have the same: such a difference counts
        /// only between texts that are the same without it.
        private var places: [UInt32: UInt16] = [:]
        private var ascii = [UInt16](repeating: 0, count: 128)

        init(of texts: [String]) {
            var seen = Set<UInt32>()
            var seenASCII = [Bool](repeating: false, count: 128)
            for text in texts {
                for scalar in text.unicodeScalars {
                    if scalar.value < 128 { seenASCII[Int(scalar.value)] = true } else { seen.insert(scalar.value) }
                }
            }
            // The digits are one character: a run of them is a number.
            for digit in 0x30...0x39 { seenASCII[digit] = false }
            seenASCII[0x30] = true
            for (value, isSeen) in seenASCII.enumerated() where isSeen { seen.insert(UInt32(value)) }
            // (Past this many, what is left over sorts in the exact pass.)
            let characters = seen.sorted().prefix(20_000).compactMap { value in Unicode.Scalar(value).map { (value, String(Character($0))) } }
                .sorted { compare($0.1, $1.1) == .orderedAscending }
            var place: UInt16 = 1
            for (i, character) in characters.enumerated() {
                // A true difference decides whatever follows it.
                if i > 0, compare(characters[i - 1].1 + "b", character.1 + "a") == .orderedAscending { place += 1 }
                places[character.0] = place
                if character.0 < 128 { ascii[Int(character.0)] = place }
            }
        }

        /// The places of the characters of `text`. A run of digits is the
        /// place of a digit, how many it has and the digits, so that 9
        /// comes before 10.
        func appendKey(of text: String, to key: inout [UInt8]) {
            func add(_ place: UInt16) {
                key.append(UInt8(place >> 8))
                key.append(UInt8(place & 0xFF))
            }
            var digits: [UInt8] = []
            func endNumber() {
                guard !digits.isEmpty else { return }
                let value = digits.drop { $0 == 0x30 }
                add(ascii[0x30])
                add(UInt16(min(value.count, Int(UInt16.max))))
                key.append(contentsOf: value)
                digits.removeAll(keepingCapacity: true)
            }
            for scalar in text.unicodeScalars {
                let value = scalar.value
                if value &- 0x30 < 10 {
                    digits.append(UInt8(value))
                    continue
                }
                endNumber()
                add(value < 128 ? ascii[Int(value)] : places[value] ?? .max)
            }
            endNumber()
        }
    }
}
