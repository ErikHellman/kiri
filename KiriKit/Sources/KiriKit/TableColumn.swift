import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// The different values of one column of a table. A filter looks at each of
// them once, however many rows have it.

/// What a cell holds, without its quotes. An empty cell, one with only
/// spaces and one that its record is too short for are all `empty`.
public struct TableValue: Hashable, Sendable {
    /// (Bytes, not a String: two ways to write "é" are two values, and
    /// half a million of them compare fast.)
    let bytes: [UInt8]

    init(bytes: [UInt8]) { self.bytes = bytes }
    public init(_ text: String) { bytes = Array(text.utf8) }

    public static let empty = TableValue(bytes: [])
    public var isEmpty: Bool { bytes.isEmpty }
    public var text: String { String(decoding: bytes, as: UTF8.self) }
}

/// The values of a column, and which record has which. Read once and never
/// changed; what only some filters need is made when one asks.
public final class TableColumn: @unchecked Sendable {
    // (Unchecked: `lock` guards what is made late, the rest is constant.)
    let table: CSVTable
    let format: ColumnFormat
    /// The first record that is a row.
    let first: Int
    /// The value of each record from `first` on: a place in `places`.
    let ids: [UInt32]
    /// Where a value stands: in the table's bytes, or in `own`. The first
    /// is the empty one.
    private let places: [Place]
    /// The values that don't stand in the text as they are: a quote in a
    /// quoted cell is written twice.
    private let own: [UInt8]
    private let hashes: [UInt64]
    private let slots: [UInt32]

    private struct Place {
        var start: UInt32
        var count: UInt32
        var isOwn: Bool
    }

    /// A cell as the first pass finds it.
    private struct Found {
        var hash: UInt64 = 0
        var start: UInt32 = 0
        var count: UInt32 = 0
        var hasQuotes = false
    }

    public var valueCount: Int { places.count }

    /// Nil if cancelled.
    public init?(_ column: Int, of table: CSVTable, from first: Int, format: ColumnFormat, isCancelled: @Sendable () -> Bool = { false }) {
        self.table = table
        self.format = format
        self.first = first
        let count = max(0, table.recordCount - first)
        // The cells, on all cores.
        let found = [Found](unsafeUninitializedCapacity: count) { out, made in
            out.initialize(repeating: Found())
            made = count
            nonisolated(unsafe) let out = out
            table.bytes.withUnsafeBufferPointer { p in
                nonisolated(unsafe) let p = p
                Self.inParts(count, isCancelled: isCancelled) { row in
                    guard let cell = table.cell(column, ofRecord: first + row, in: p), !table.isBlank(cell, in: p) else { return }
                    if let inner = table.inner(cell, in: p), !table.isQuoted(cell, in: p) || !p[inner].contains(0x22) {
                        out[row] = Found(hash: Self.hash(p, inner), start: UInt32(inner.lowerBound), count: UInt32(inner.count))
                    } else {
                        out[row] = Found(start: UInt32(cell.lowerBound), count: UInt32(cell.count), hasQuotes: true)
                    }
                }
            }
        }
        guard !isCancelled() else { return nil }

        // Each different one gets a number, in the order of the file.
        var places = [Place(start: 0, count: 0, isOwn: true)], own: [UInt8] = [], hashes: [UInt64] = [0]
        var slots = [UInt32](repeating: 0, count: 1 << 10)
        var ids = [UInt32](repeating: 0, count: count)
        var cancelled = false
        table.bytes.withUnsafeBufferPointer { p in
            for (row, cell) in found.enumerated() where cell.count > 0 {
                if row & 0xFFFF == 0, isCancelled() { cancelled = true; return }
                var hash = cell.hash
                var place = Place(start: cell.start, count: cell.count, isOwn: false)
                if cell.hasQuotes {
                    let range = Int(cell.start)..<Int(cell.start) + Int(cell.count)
                    let value = Array(table.text(of: range).utf8)
                    hash = value.withUnsafeBufferPointer { Self.hash($0, 0..<$0.count) }
                    place = Place(start: UInt32(own.count), count: UInt32(value.count), isOwn: true)
                    own.append(contentsOf: value)
                }
                let known = own.withUnsafeBufferPointer { own in
                    func bytes(_ place: Place) -> UnsafeRawPointer? { Self.pointer(to: place, p, own) }
                    return Self.slot(for: hash, in: slots, hashes) { id in
                        places[id].count == place.count && Self.equal(bytes(places[id]), bytes(place), Int(place.count))
                    }
                }
                if slots[known] > 0 {
                    ids[row] = slots[known]
                    if place.isOwn { own.removeLast(Int(place.count)) }
                    continue
                }
                let id = UInt32(places.count)
                slots[known] = id
                ids[row] = id
                places.append(place)
                hashes.append(hash)
                if places.count * 2 > slots.count {
                    slots = [UInt32](repeating: 0, count: slots.count * 4)
                    for id in 1..<places.count { slots[Self.slot(for: hashes[id], in: slots, hashes) { _ in false }] = UInt32(id) }
                }
            }
        }
        guard !cancelled else { return nil }
        self.places = places
        self.own = own
        self.hashes = hashes
        self.slots = slots
        self.ids = ids
    }

    // MARK: Values

    /// Calls `body` with the bytes of each value it asks for.
    private func withValues<Result>(_ body: ((Int) -> UnsafeBufferPointer<UInt8>) -> Result) -> Result {
        table.bytes.withUnsafeBufferPointer { p in
            own.withUnsafeBufferPointer { own in
                body { id in
                    let place = self.places[id]
                    let all = place.isOwn ? own : p
                    return UnsafeBufferPointer(rebasing: all[Int(place.start)..<Int(place.start) + Int(place.count)])
                }
            }
        }
    }

    func value(_ id: Int) -> TableValue { withValues { TableValue(bytes: Array($0(id))) } }

    /// The number of `value`, or nil if no cell holds it.
    func id(of value: TableValue) -> Int? {
        if value.isEmpty { return 0 }
        let hash = value.bytes.withUnsafeBufferPointer { Self.hash($0, 0..<$0.count) }
        let id = withValues { bytes in
            slots[Self.slot(for: hash, in: slots, hashes) { id in
                let other = bytes(id)
                return other.count == value.bytes.count
                    && value.bytes.withUnsafeBytes { Self.equal($0.baseAddress, UnsafeRawPointer(other.baseAddress), other.count) }
            }]
        }
        return id > 0 ? Int(id) : nil
    }

    // MARK: Made when asked for

    private let lock = NSLock()
    private var madeNumbers: [Double]?
    private var madeFolded: Folded?
    private var madeCounts: [UInt32]?

    /// The number that each value is, or NaN.
    var numbers: [Double] {
        lock.withLock {
            if let madeNumbers { return madeNumbers }
            let made = map(or: Double.nan) { TableNumber.value($0, 0..<$0.count, decimal: self.format.decimal) ?? .nan }
            madeNumbers = made
            return made
        }
    }

    /// How many records have each value.
    var counts: [UInt32] {
        lock.withLock {
            if let madeCounts { return madeCounts }
            var made = [UInt32](repeating: 0, count: places.count)
            for id in ids { made[Int(id)] += 1 }
            madeCounts = made
            return made
        }
    }

    /// The values without case and accents, one after the other, so that a
    /// search goes over bytes and folds nothing.
    struct Folded: Sendable {
        var bytes: [UInt8] = []
        /// Where each value starts, and at the end where the last one ends.
        var starts: [UInt32] = [0]
    }

    var folded: Folded {
        lock.withLock {
            if let madeFolded { return madeFolded }
            // (In as many parts as there are cores, then together.)
            let count = places.count, parts = Self.parts(count)
            var made = [Folded](repeating: Folded(), count: parts)
            made.withUnsafeMutableBufferPointer { out in
                nonisolated(unsafe) let out = out
                withValues { value in
                    nonisolated(unsafe) let value = value
                    DispatchQueue.concurrentPerform(iterations: parts) { part in
                        var folded = Folded()
                        for id in count * part / parts..<count * (part + 1) / parts {
                            Self.appendFolded(value(id), to: &folded.bytes)
                            folded.starts.append(UInt32(folded.bytes.count))
                        }
                        out[part] = folded
                    }
                }
            }
            var all = Folded()
            all.bytes.reserveCapacity(made.reduce(0) { $0 + $1.bytes.count })
            all.starts.reserveCapacity(count + 1)
            for part in made {
                let start = UInt32(all.bytes.count)
                all.bytes.append(contentsOf: part.bytes)
                all.starts.append(contentsOf: part.starts.dropFirst().lazy.map { $0 + start })
            }
            madeFolded = all
            return all
        }
    }

    private static func appendFolded(_ value: UnsafeBufferPointer<UInt8>, to out: inout [UInt8]) {
        if value.allSatisfy({ $0 < 0x80 }) {
            for byte in value { out.append(byte &- 0x41 < 26 ? byte | 0x20 : byte) }
        } else {
            out.append(contentsOf: String(decoding: value, as: UTF8.self)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
        }
    }

    static func folded(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        Array(text.utf8).withUnsafeBufferPointer { appendFolded($0, to: &out) }
        return out
    }

    /// `body` of each value, on all cores.
    private func map<Element: Sendable>(or empty: Element, _ body: @Sendable (UnsafeBufferPointer<UInt8>) -> Element) -> [Element] {
        [Element](unsafeUninitializedCapacity: places.count) { out, made in
            out.initialize(repeating: empty)
            made = places.count
            nonisolated(unsafe) let out = out
            withValues { value in
                nonisolated(unsafe) let value = value
                Self.inParts(places.count, isCancelled: { false }) { out[$0] = body(value($0)) }
            }
        }
    }

    // MARK: On all cores

    static func parts(_ count: Int) -> Int { max(1, min(ProcessInfo.processInfo.activeProcessorCount, count / 4_000)) }

    /// Calls `body` with each number below `count`, in no order.
    static func inParts(_ count: Int, isCancelled: @Sendable () -> Bool, _ body: @Sendable (Int) -> Void) {
        let parts = parts(count)
        DispatchQueue.concurrentPerform(iterations: parts) { part in
            for i in count * part / parts..<count * (part + 1) / parts {
                if i & 0xFFF == 0, isCancelled() { return }
                body(i)
            }
        }
    }

    // MARK: Hashing

    private static func hash(_ p: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> UInt64 {
        let raw = UnsafeRawBufferPointer(p)
        var hash = UInt64(range.count) &* 0x9E37_79B9_7F4A_7C15
        func mix(_ word: UInt64) {
            hash = (hash ^ word) &* 0xFF51_AFD7_ED55_8CCD
            hash ^= hash >> 32
        }
        var i = range.lowerBound
        while i + 8 <= range.upperBound {
            mix(raw.loadUnaligned(fromByteOffset: i, as: UInt64.self))
            i += 8
        }
        var rest: UInt64 = 0
        while i < range.upperBound {
            rest = rest << 8 | UInt64(p[i])
            i += 1
        }
        mix(rest)
        return hash
    }

    /// The slot of the value with `hash` that `matches`, or the free one
    /// where it belongs.
    private static func slot(for hash: UInt64, in slots: [UInt32], _ hashes: [UInt64], matches: (Int) -> Bool) -> Int {
        let mask = slots.count - 1
        var slot = Int(truncatingIfNeeded: hash) & mask
        while slots[slot] > 0 {
            let id = Int(slots[slot])
            if hashes[id] == hash, matches(id) { return slot }
            slot = (slot + 1) & mask
        }
        return slot
    }

    private static func pointer(to place: Place, _ p: UnsafeBufferPointer<UInt8>, _ own: UnsafeBufferPointer<UInt8>) -> UnsafeRawPointer? {
        (place.isOwn ? own : p).baseAddress.map { UnsafeRawPointer($0 + Int(place.start)) }
    }

    private static func equal(_ a: UnsafeRawPointer?, _ b: UnsafeRawPointer?, _ count: Int) -> Bool {
        guard let a, let b else { return count == 0 }
        return memcmp(a, b, count) == 0
    }
}
