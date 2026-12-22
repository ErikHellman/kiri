import Foundation

// The numbers in a table's cells: which cells are one, and what it is.

/// How the numbers of a column are written, and whether it has only numbers.
public struct ColumnFormat: Equatable, Sendable {
    public enum DecimalSign: Sendable { case point, comma }
    /// "1.5" or "1,5". The other sign can then stand between thousands.
    public var decimal: DecimalSign
    /// Each cell that isn't empty is a number.
    public var isNumeric: Bool

    public init(decimal: DecimalSign = .point, isNumeric: Bool = false) {
        self.decimal = decimal
        self.isNumeric = isNumeric
    }
}

enum TableNumber {
    /// The number that the bytes `range` are, or nil if they are none:
    /// digits with an optional sign, decimals and exponent. The thousands
    /// can be apart by a space, an apostrophe or the sign that isn't the
    /// decimal one, but then in groups of three.
    static func value(_ p: UnsafeBufferPointer<UInt8>, _ range: Range<Int>, decimal: ColumnFormat.DecimalSign) -> Double? {
        let range = trimmed(p, range)
        var i = range.lowerBound
        let end = range.upperBound
        guard i < end else { return nil }
        var negative = false
        if p[i] == 0x2B || p[i] == 0x2D {
            negative = p[i] == 0x2D
            i += 1
        } else if i + 2 < end, p[i] == 0xE2, p[i + 1] == 0x88, p[i + 2] == 0x92 { // −
            negative = true
            i += 3
        }
        let point: UInt8 = decimal == .point ? 0x2E : 0x2C
        // The digits as one number and a power of ten. More than 18 of
        // them don't fit: the text itself is read then.
        var digits: UInt64 = 0
        var count = 0, power = 0
        func add(_ byte: UInt8) {
            if count < 18 { digits = digits &* 10 &+ UInt64(byte &- 0x30) }
            if digits > 0 || count > 0 { count += 1 }
        }
        var run = 0, whole = 0, group: UInt32?
        let first = i
        while i < end {
            let byte = p[i]
            if byte &- 0x30 < 10 {
                add(byte)
                run += 1
                whole += 1
                i += 1
                continue
            }
            guard byte != point, let (mark, length) = groupMark(p, i, end) else { break }
            // The first group has one to three digits, and isn't a zero.
            guard group == nil ? (1...3).contains(run) && p[first] != 0x30 : group == mark && run == 3 else { return nil }
            group = mark
            run = 0
            i += length
        }
        guard group == nil || run == 3 else { return nil }
        if i < end, p[i] == point {
            i += 1
            let start = i
            while i < end, p[i] &- 0x30 < 10 {
                add(p[i])
                i += 1
            }
            guard i > start else { return nil }
            power = start - i
        } else if whole == 0 {
            return nil
        }
        if i < end, p[i] | 0x20 == 0x65 {
            i += 1
            var minus = false
            if i < end, p[i] == 0x2B || p[i] == 0x2D {
                minus = p[i] == 0x2D
                i += 1
            }
            var exponent = 0
            let start = i
            while i < end, p[i] &- 0x30 < 10, i - start < 4 {
                exponent = exponent * 10 + Int(p[i] - 0x30)
                i += 1
            }
            guard i > start else { return nil }
            power += minus ? -exponent : exponent
        }
        guard i == end else { return nil }
        let size: Double
        if count <= 15, abs(power) < powers.count {
            // Exact: both numbers are, and one operation rounds once.
            size = power < 0 ? Double(digits) / powers[-power] : Double(digits) * powers[power]
        } else {
            size = slowValue(p, range, point: point) ?? 0
        }
        return negative ? -size : size
    }

    private static let powers: [Double] = (0...22).map { pow(10, Double($0)) }

    /// A number of many digits, read by the system.
    private static func slowValue(_ p: UnsafeBufferPointer<UInt8>, _ range: Range<Int>, point: UInt8) -> Double? {
        var out: [UInt8] = []
        var inExponent = false
        for i in range {
            let byte = p[i]
            if byte &- 0x30 < 10 { out.append(byte) }
            if byte == point { out.append(0x2E) }
            if byte | 0x20 == 0x65 { out.append(0x65); inExponent = true }
            if inExponent, byte == 0x2D { out.append(byte) }
        }
        return Double(String(decoding: out, as: UTF8.self))
    }

    /// What can stand between thousands, and how many bytes it has.
    private static func groupMark(_ p: UnsafeBufferPointer<UInt8>, _ i: Int, _ end: Int) -> (UInt32, Int)? {
        switch p[i] {
        case 0x20, 0x27, 0x2C, 0x2E: // space ' , .
            return (UInt32(p[i]), 1)
        case 0xC2 where i + 1 < end && p[i + 1] == 0xA0: // no-break space
            return (0xC2A0, 2)
        case 0xE2 where i + 2 < end && p[i + 1] == 0x80 && (p[i + 2] == 0xAF || p[i + 2] == 0x99): // narrow no-break space ’
            return (0xE28000 | UInt32(p[i + 2]), 3)
        default:
            return nil
        }
    }

    /// `range` without the spaces around it.
    static func trimmed(_ p: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Range<Int> {
        var from = range.lowerBound, to = range.upperBound
        while from < to {
            if isSpace(p[from]) { from += 1 } else if to - from > 1, p[from] == 0xC2, p[from + 1] == 0xA0 { from += 2 } else { break }
        }
        while from < to {
            if isSpace(p[to - 1]) { to -= 1 } else if to - from > 1, p[to - 1] == 0xA0, p[to - 2] == 0xC2 { to -= 2 } else { break }
        }
        return from..<to
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte >= 0x09 && byte <= 0x0D }
}

extension CSVTable {
    /// The cell without its quotes, for reading a number in it: nil if it
    /// has quotes of its own.
    func inner(_ cell: Range<Int>, in p: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        guard isQuoted(cell, in: p) else { return cell }
        guard cell.count >= 2, p[cell.upperBound - 1] == 0x22 else { return nil }
        return (cell.lowerBound + 1)..<(cell.upperBound - 1)
    }

    /// Nothing, or only spaces.
    func isBlank(_ cell: Range<Int>, in p: UnsafeBufferPointer<UInt8>) -> Bool {
        inner(cell, in: p).map { TableNumber.trimmed(p, $0).isEmpty } ?? false
    }

    /// How the numbers of each column are written, from the records from
    /// `first` on. A column uses the sign that its cells prove ("1,5" or
    /// "1.234,5" prove a comma; "1,234" proves nothing), the one most of
    /// them do if they differ, and with no proof a comma only where
    /// semicolons stand between the cells. Nil if cancelled.
    public func columnFormats(from first: Int, isCancelled: @Sendable () -> Bool = { false }) -> [ColumnFormat]? {
        struct Tally {
            var filled = 0, point = 0, comma = 0, onlyPoint = 0, onlyComma = 0
        }
        let records = first..<max(first, recordCount)
        let columns = columnCount
        // (Few parts when there are many columns: each has a tally of all.)
        let parts = min(ProcessInfo.processInfo.activeProcessorCount, max(1, records.count / 2_000))
        var tallies = [[Tally]](repeating: [], count: parts)
        tallies.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                var tally = [Tally](repeating: Tally(), count: columns)
                let from = records.lowerBound + records.count * part / parts
                let to = records.lowerBound + records.count * (part + 1) / parts
                bytes.withUnsafeBufferPointer { p in
                    for record in from..<to {
                        if record & 0xFFF == 0, isCancelled() { return }
                        forEachCell(ofRecord: record, in: p) { column, cell in
                            guard column < columns else { return false }
                            guard let inner = inner(cell, in: p) else { tally[column].filled += 1; return true }
                            let trimmed = TableNumber.trimmed(p, inner)
                            guard !trimmed.isEmpty else { return true }
                            tally[column].filled += 1
                            // (No number starts with a letter.)
                            guard p[trimmed.lowerBound] < 0x3A || p[trimmed.lowerBound] == 0xE2 else { return true }
                            let point = TableNumber.value(p, trimmed, decimal: .point) != nil
                            let hasSign = trimmed.contains { p[$0] == 0x2C || p[$0] == 0x2E }
                            let comma = hasSign ? TableNumber.value(p, trimmed, decimal: .comma) != nil : point
                            if point { tally[column].point += 1 }
                            if comma { tally[column].comma += 1 }
                            if point, !comma { tally[column].onlyPoint += 1 }
                            if comma, !point { tally[column].onlyComma += 1 }
                            return true
                        }
                    }
                }
                out[part] = tally
            }
        }
        guard !isCancelled() else { return nil }
        return (0..<columns).map { column in
            var sum = Tally()
            for tally in tallies {
                sum.filled += tally[column].filled
                sum.point += tally[column].point
                sum.comma += tally[column].comma
                sum.onlyPoint += tally[column].onlyPoint
                sum.onlyComma += tally[column].onlyComma
            }
            let decimal: ColumnFormat.DecimalSign = sum.onlyPoint != sum.onlyComma ? (sum.onlyPoint > sum.onlyComma ? .point : .comma)
                : separator == .semicolon ? .comma : .point
            return ColumnFormat(decimal: decimal, isNumeric: sum.filled > 0 && (decimal == .point ? sum.point : sum.comma) == sum.filled)
        }
    }
}
