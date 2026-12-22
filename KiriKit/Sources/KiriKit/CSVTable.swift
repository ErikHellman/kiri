import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// A CSV file as a table, for reading: where each record starts, and its
// cells on demand. Plain Foundation so it tests on Linux.

/// The records of a CSV text (RFC 4180), read once and never changed.
///
/// It keeps the text as UTF-8 and the position of each record, not a string
/// for each cell: a file of 50 MB has millions of cells, and a window shows
/// a few hundred. The cells of a record are found again when they are
/// needed, which takes less time than drawing them.
///
/// The parser accepts what files really contain: records with too few or
/// too many cells, text after a closing quote, and a quote that never
/// closes, which counts as plain text.
public struct CSVTable: Sendable {
    /// What stands between two cells.
    public enum Separator: UInt8, CaseIterable, Sendable {
        case comma = 0x2C
        case semicolon = 0x3B
        case tab = 0x09
        case pipe = 0x7C

        public var name: String {
            switch self {
            case .comma: "Comma"
            case .semicolon: "Semicolon"
            case .tab: "Tab"
            case .pipe: "Pipe"
            }
        }
    }

    /// Columns past this one don't show. (The most that Excel has.)
    public static let columnLimit = 16_384

    /// The text, as UTF-8.
    public let bytes: [UInt8]
    public let separator: Separator
    /// Where each record starts, and at the end where the next one would.
    private let starts: [UInt32]
    /// The 0-based line each record starts on, or nil while every record
    /// is one line, and so on the line of its own number.
    private let lines: [UInt32]?
    /// The most cells a record has, up to `columnLimit`.
    public let columnCount: Int
    /// A record has more than `columnLimit` cells.
    public let hasMoreColumns: Bool
    /// The byte of the quote that never closes. (There is at most one: all
    /// quotes after it come in pairs, so a cell that opens after it closes.)
    private let openQuote: Int?

    private static let quote: UInt8 = 0x22
    private static let newline: UInt8 = 0x0A
    private static let carriageReturn: UInt8 = 0x0D

    /// `text` as the bytes a table is made of.
    public static func bytes(of text: String) -> [UInt8] {
        if let bytes = text.utf8.withContiguousStorageIfAvailable({ Array($0) }) { return bytes }
        // The string of a text view is UTF-16 in pieces, and slow to read
        // through `String`: copied out in blocks, and made UTF-8 here.
        let string = text as NSString
        let length = string.length, block = 1 << 16
        var units = [UInt16](repeating: 0, count: min(block, length))
        var out: [UInt8] = []
        out.reserveCapacity(length + length / 8)
        // The first half of a pair whose other half is in the next block.
        var high: UInt16?
        for start in stride(from: 0, to: length, by: block) {
            let count = min(block, length - start)
            units.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                string.getCharacters(base, range: NSRange(location: start, length: count))
            }
            units.withUnsafeBufferPointer { appendUTF8(of: $0[..<count], to: &out, high: &high) }
        }
        if high != nil { out.append(contentsOf: replacement) }
        return out
    }

    /// U+FFFD, for half a surrogate pair (as `String` has it).
    private static let replacement: [UInt8] = [0xEF, 0xBF, 0xBD]

    private static func appendUTF8(of units: Slice<UnsafeBufferPointer<UInt16>>, to out: inout [UInt8], high: inout UInt16?) {
        for unit in units {
            if let first = high {
                high = nil
                if unit & 0xFC00 == 0xDC00 {
                    let scalar = 0x10000 + (UInt32(first & 0x3FF) << 10 | UInt32(unit & 0x3FF))
                    out.append(UInt8(0xF0 | scalar >> 18))
                    out.append(UInt8(0x80 | scalar >> 12 & 0x3F))
                    out.append(UInt8(0x80 | scalar >> 6 & 0x3F))
                    out.append(UInt8(0x80 | scalar & 0x3F))
                    continue
                }
                out.append(contentsOf: replacement)
            }
            switch unit {
            case ..<0x80:
                out.append(UInt8(truncatingIfNeeded: unit))
            case ..<0x800:
                out.append(UInt8(0xC0 | unit >> 6))
                out.append(UInt8(0x80 | unit & 0x3F))
            case 0xD800..<0xDC00:
                high = unit
            case 0xDC00..<0xE000:
                out.append(contentsOf: replacement)
            default:
                out.append(UInt8(0xE0 | unit >> 12))
                out.append(UInt8(0x80 | unit >> 6 & 0x3F))
                out.append(UInt8(0x80 | unit & 0x3F))
            }
        }
    }

    public init(_ text: String, separator: Separator? = nil) {
        let bytes = Self.bytes(of: text)
        // (Never cancelled. Only a text past 4 GB has no table.)
        self = CSVTable(bytes: bytes, separator: separator, isCancelled: { false }) ?? CSVTable(empty: separator ?? .comma)
    }

    private init(empty separator: Separator) {
        bytes = []
        self.separator = separator
        starts = [0]
        lines = nil
        columnCount = 0
        hasMoreColumns = false
        openQuote = nil
    }

    /// Reads `bytes`, with the separator they seem to have if none is
    /// given. Nil once `isCancelled` says so.
    public init?(bytes: [UInt8], separator: Separator? = nil, isCancelled: () -> Bool) {
        guard bytes.count < Int(UInt32.max) else { return nil }
        let separator = separator ?? Self.detectSeparator(in: bytes)
        guard let scan = bytes.withUnsafeBufferPointer({ Scan($0, separator: separator.rawValue, isCancelled: isCancelled) })
        else { return nil }
        self.bytes = bytes
        self.separator = separator
        starts = scan.starts
        lines = scan.lines
        columnCount = min(scan.columns, Self.columnLimit)
        hasMoreColumns = scan.columns > Self.columnLimit
        openQuote = scan.openQuote
    }

    // MARK: Records and lines

    /// How many records the text has, the header among them. The newline at
    /// the end of the text starts no record; an empty line is one.
    public var recordCount: Int { starts.count - 1 }

    /// The 0-based line that `record` starts on.
    public func line(ofRecord record: Int) -> Int {
        lines.map { Int($0[record]) } ?? record
    }

    /// The record that the 0-based `line` is in, or the last one.
    public func record(atLine line: Int) -> Int {
        guard recordCount > 0 else { return 0 }
        guard let lines else { return min(max(line, 0), recordCount - 1) }
        var low = 0, high = recordCount
        while low < high {
            let middle = (low + high) / 2
            if Int(lines[middle]) <= line { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    /// The 0-based line of a quote that never closes, if there is one.
    public var openQuoteLine: Int? {
        openQuote.map { at in bytes.withUnsafeBufferPointer { Self.count(Self.newline, in: $0, 0..<at) } }
    }

    // MARK: Cells

    /// Where the cells of `record` are, as they stand in the text (with
    /// their quotes), up to `limit` of them.
    public func cells(ofRecord record: Int, limit: Int = columnLimit) -> [Range<Int>] {
        var out: [Range<Int>] = []
        bytes.withUnsafeBufferPointer { p in
            forEachCell(ofRecord: record, in: p) { column, cell in
                guard column < limit else { return false }
                out.append(cell)
                return true
            }
        }
        return out
    }

    /// Where one cell is, or nil if the record is shorter.
    public func cell(_ column: Int, ofRecord record: Int) -> Range<Int>? {
        bytes.withUnsafeBufferPointer { cell(column, ofRecord: record, in: $0) }
    }

    func cell(_ column: Int, ofRecord record: Int, in p: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        var found: Range<Int>?
        forEachCell(ofRecord: record, in: p) { index, cell in
            if index == column { found = cell }
            return index < column
        }
        return found
    }

    /// Calls `body` with each cell of `record`, until it says to stop.
    @inline(__always)
    func forEachCell(ofRecord record: Int, in p: UnsafeBufferPointer<UInt8>, _ body: (Int, Range<Int>) -> Bool) {
        let separator = separator.rawValue
        var i = Int(starts[record])
        var end = Int(starts[record + 1]) - 1
        // (A text pasted with Windows line endings.)
        if end > i, p[end - 1] == Self.carriageReturn { end -= 1 }
        var column = 0
        while true {
            let start = i
            if i < end, p[i] == Self.quote, i != openQuote, let close = Self.closingQuote(of: i, in: p) { i = min(close + 1, end) }
            while i < end, p[i] != separator { i += 1 }
            guard body(column, start..<i), i < end else { return }
            column += 1
            i += 1
        }
    }

    /// The text of a cell, without its quotes.
    public func text(of cell: Range<Int>) -> String {
        bytes.withUnsafeBufferPointer { p in
            guard isQuoted(cell, in: p) else { return String(decoding: UnsafeBufferPointer(rebasing: p[cell]), as: UTF8.self) }
            return String(decoding: unquoted(cell, limit: .max, in: p).bytes, as: UTF8.self)
        }
    }

    /// What one row shows of a cell: its first line, and an ellipsis if it
    /// has more, or if it is longer than `limit` bytes.
    public func firstLine(of cell: Range<Int>, limit: Int = 1_000) -> (text: String, isWhole: Bool) {
        bytes.withUnsafeBufferPointer { p in
            var (shown, isWhole) = isQuoted(cell, in: p) ? unquoted(cell, limit: limit, in: p)
                : (Array(p[cell.lowerBound..<min(cell.upperBound, cell.lowerBound + limit)]), cell.count <= limit)
            if let newline = shown.firstIndex(of: Self.newline) {
                shown.removeSubrange(newline...)
                isWhole = false
                if shown.last == Self.carriageReturn { shown.removeLast() }
            } else if !isWhole {
                // Not in the middle of a character.
                while let last = shown.last, last & 0xC0 == 0x80 { shown.removeLast() }
                if let last = shown.last, last >= 0xC0 { shown.removeLast() }
            }
            return (String(decoding: shown, as: UTF8.self) + (isWhole ? "" : "…"), isWhole)
        }
    }

    /// The cell opens with a quote that closes.
    func isQuoted(_ cell: Range<Int>, in p: UnsafeBufferPointer<UInt8>) -> Bool {
        !cell.isEmpty && p[cell.lowerBound] == Self.quote && cell.lowerBound != openQuote
    }

    /// The bytes of a quoted cell: two quotes in it are one, and what
    /// stands after its closing quote is part of it.
    private func unquoted(_ cell: Range<Int>, limit: Int, in p: UnsafeBufferPointer<UInt8>) -> (bytes: [UInt8], isWhole: Bool) {
        var out: [UInt8] = []
        out.reserveCapacity(min(cell.count, limit))
        var i = cell.lowerBound + 1
        var open = true
        while i < cell.upperBound {
            guard out.count < limit else { return (out, false) }
            if open, p[i] == Self.quote {
                if i + 1 < cell.upperBound, p[i + 1] == Self.quote { i += 1 } else { open = false; i += 1; continue }
            }
            out.append(p[i])
            i += 1
        }
        return (out, true)
    }

    // MARK: Copying

    /// `records` as tab-separated text, as a spreadsheet takes it: a cell
    /// with a tab, a quote or a line break is in quotes.
    public func tabSeparated(records: some Sequence<Int>) -> String {
        var out: [UInt8] = []
        bytes.withUnsafeBufferPointer { p in
            for (index, record) in records.enumerated() {
                if index > 0 { out.append(Self.newline) }
                forEachCell(ofRecord: record, in: p) { column, cell in
                    if column > 0 { out.append(Separator.tab.rawValue) }
                    let quoted = isQuoted(cell, in: p)
                    let value = quoted ? unquoted(cell, limit: .max, in: p).bytes[...] : Array(p[cell])[...]
                    if value.contains(where: { $0 == Separator.tab.rawValue || $0 == Self.quote || $0 == Self.newline || $0 == Self.carriageReturn }) {
                        out.append(Self.quote)
                        for byte in value {
                            if byte == Self.quote { out.append(Self.quote) }
                            out.append(byte)
                        }
                        out.append(Self.quote)
                    } else {
                        out.append(contentsOf: value)
                    }
                    return true
                }
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: The parser

    /// One pass over the text: where the records start.
    private struct Scan {
        var starts: [UInt32] = []
        var lines: [UInt32]?
        var columns = 0
        var openQuote: Int?

        init?(_ p: UnsafeBufferPointer<UInt8>, separator: UInt8, recordLimit: Int = .max, isCancelled: () -> Bool,
              eachRecord: ((Int) -> Void)? = nil) {
            starts.reserveCapacity(min(p.count / 32, recordLimit) + 2)
            var i = 0, line = 0
            // The next quote at or after the record: a line before it is a
            // record as it stands.
            var nextQuote = CSVTable.find(CSVTable.quote, in: p, from: 0)
            while i < p.count, starts.count < recordLimit {
                if starts.count & 0x3FFF == 0, isCancelled() { return nil }
                starts.append(UInt32(i))
                lines?.append(UInt32(line))
                if nextQuote < i { nextQuote = CSVTable.find(CSVTable.quote, in: p, from: i) }
                let end = CSVTable.find(CSVTable.newline, in: p, from: i)
                var cells = 1, breaks = 0
                if nextQuote > end {
                    cells += CSVTable.count(separator, in: p, i..<end)
                    i = end
                } else {
                    while true {
                        if i < p.count, p[i] == CSVTable.quote, i != openQuote {
                            if let close = CSVTable.closingQuote(of: i, in: p) {
                                breaks += CSVTable.count(CSVTable.newline, in: p, i..<close)
                                i = close + 1
                            } else {
                                openQuote = i
                            }
                        }
                        while i < p.count, p[i] != separator, p[i] != CSVTable.newline { i += 1 }
                        guard i < p.count, p[i] == separator else { break }
                        cells += 1
                        i += 1
                    }
                }
                if breaks > 0, lines == nil { lines = (0..<UInt32(starts.count)).map { $0 } }
                columns = max(columns, cells)
                eachRecord?(cells)
                line += breaks + 1
                i += 1
            }
            starts.append(UInt32(i))
        }
    }

    /// The quote that closes the one at `open`: the first that isn't one of
    /// a pair.
    private static func closingQuote(of open: Int, in p: UnsafeBufferPointer<UInt8>) -> Int? {
        var i = open + 1
        while true {
            i = find(quote, in: p, from: i)
            guard i < p.count else { return nil }
            guard i + 1 < p.count, p[i + 1] == quote else { return i }
            i += 2
        }
    }

    /// The first `byte` at or after `from`, or the end.
    private static func find(_ byte: UInt8, in p: UnsafeBufferPointer<UInt8>, from: Int) -> Int {
        guard from < p.count, let base = p.baseAddress,
              let found = memchr(base + from, Int32(byte), p.count - from) else { return p.count }
        return UnsafeRawPointer(found) - UnsafeRawPointer(base)
    }

    private static func count(_ byte: UInt8, in p: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Int {
        var count = 0
        for i in range where p[i] == byte { count += 1 }
        return count
    }

    // MARK: The separator

    /// The separator that cuts the first records into the same number of
    /// cells most often, the header above all. A comma if none does.
    public static func detectSeparator(in bytes: [UInt8]) -> Separator {
        bytes.withUnsafeBufferPointer { all in
            let sample = UnsafeBufferPointer(rebasing: all.prefix(256 * 1024))
            // A tab or a semicolon wins a draw: with a semicolon, each
            // number can have a decimal comma.
            var best: (separator: Separator, score: Double, columns: Int) = (.comma, 0, 0)
            for separator in [Separator.tab, .semicolon, .comma, .pipe] {
                var counts: [Int] = []
                _ = Scan(sample, separator: separator.rawValue, recordLimit: 100, isCancelled: { false }, eachRecord: { counts.append($0) })
                // The last record may have been cut.
                if sample.count < all.count, counts.count > 1, counts.count < 100 { counts.removeLast() }
                guard let header = counts.first else { continue }
                var tally: [Int: Int] = [:]
                for count in counts { tally[count, default: 0] += 1 }
                guard let usual = tally.filter({ $0.key > 1 }).max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { continue }
                let score = Double(usual.value) / Double(counts.count) + (header == usual.key ? 0.5 : 0)
                let drawWins = best.separator == .comma && separator == .pipe && usual.key > best.columns
                if score > best.score || score == best.score && drawWins { best = (separator, score, usual.key) }
            }
            return best.separator
        }
    }
}
