import Foundation
#if canImport(zlib)
import zlib
#endif

/// What Quick Look leaves out of a Word or Excel document without saying so:
/// a sheet's rows after 4,096 and columns after IV, and charts. The viewer
/// says it (`notice`), and only when something is missing.
///
/// An `.xlsx` is looked through for a cell with something in it past those
/// limits. The file can say anything, so the reading has limits (`Limits`)
/// and nothing in it is expanded or run: past a limit the notice says "may".
/// An `.xls` isn't read: its notice always says "may".
public struct DocumentGaps: Equatable, Sendable {
    /// Something in a sheet is below or right of what shows.
    public var rows = false
    public var columns = false
    /// There are charts, and they don't show.
    public var charts = false
    /// Not everything was looked at.
    public var isUnsure = false
    /// An `.xls`, of which nothing is known.
    public var isOldExcel = false

    public init(rows: Bool = false, columns: Bool = false, charts: Bool = false, isUnsure: Bool = false, isOldExcel: Bool = false) {
        self.rows = rows
        self.columns = columns
        self.charts = charts
        self.isUnsure = isUnsure
        self.isOldExcel = isOldExcel
    }

    /// Quick Look shows this many rows and columns of a sheet (macOS 26 and 27).
    public static let rowLimit = 4096
    public static let columnLimit = 256

    /// How much is read of one document.
    public struct Limits: Sendable {
        /// Bytes of its sheets, decompressed, all together.
        public var bytes = 256 << 20
        public var time = Duration.seconds(3)
        public init(bytes: Int = 256 << 20, time: Duration = .seconds(3)) {
            self.bytes = bytes
            self.time = time
        }
    }

    /// What to tell, or nil when all of it shows.
    public var notice: String? {
        if isOldExcel { return "macOS may not show all of this file: rows after 4,096, charts and pictures can be missing." }
        let missing = [rows ? "rows after 4,096" : nil, columns ? "columns after IV" : nil, charts ? "charts" : nil].compactMap(\.self)
        let sure = missing.isEmpty ? nil : "macOS doesn’t show all of this file: \(Self.list(missing)) are missing."
        guard isUnsure else { return sure }
        let open = [rows ? nil : "rows after 4,096", columns ? nil : "columns after IV"].compactMap(\.self)
        guard !open.isEmpty else { return sure }
        return sure.map { "\($0) \(Self.list(open).prefix(1).uppercased() + Self.list(open).dropFirst()) may be missing too." }
            ?? "This file is large, and macOS may not show all of it: \(Self.list(open)) can be missing."
    }

    private static func list(_ items: [String]) -> String {
        guard items.count > 1, let last = items.last else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    /// Looks through the document at `url`. (Slides and iWork documents
    /// show all they have, as far as is known.)
    public static func of(_ url: URL, format: DocumentFormat, limits: Limits = Limits(),
                          isCancelled: () -> Bool = { false }) -> DocumentGaps {
        guard format.name == "Word" || format.name == "Excel" else { return DocumentGaps() }
        guard format.container == .zip else {
            // (With a password, a newer file is one of these too. What it holds can't be known.)
            let isOld = ["xls", "xlt"].contains(url.pathExtension.lowercased())
            return DocumentGaps(isOldExcel: isOld)
        }
        guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd() else { return DocumentGaps() }
        defer { try? handle.close() }
        func read(_ offset: Int64, _ count: Int) throws -> Data {
            guard let offset = UInt64(exactly: offset), count >= 0 else { throw ArchiveError.damaged("a file in it is out of place") }
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
        var gaps = DocumentGaps()
        var sheets: [ZipDirectory.Record] = []
        do {
            try ZipDirectory.forEach(size: Int64(size), read: read) { record in
                let path = record.entry.path.lowercased()
                if path.hasPrefix("xl/charts/chart") || path.hasPrefix("xl/chartsheets/sheet") || path.hasPrefix("word/charts/chart") {
                    gaps.charts = true
                } else if path.hasPrefix("xl/worksheets/"), path.hasSuffix(".xml") {
                    sheets.append(record)
                }
            }
        } catch {
            return DocumentGaps()
        }
        guard format.name == "Excel" else { return gaps }
        let end = ContinuousClock.now + limits.time
        var bytes = 0
        for sheet in sheets where !(gaps.rows && gaps.columns) {
            var scan = SheetScan()
            do {
                try sheet.contents(size: Int64(size), read: read) { part in
                    if isCancelled() { throw CancellationError() }
                    bytes += part.count
                    guard bytes <= limits.bytes, ContinuousClock.now < end else { throw ArchiveError.unsupported("a sheet this large") }
                    scan.consume(part)
                    // Its later rows are missing whatever they hold.
                    return !scan.hasMoreRows
                }
            } catch {
                gaps.isUnsure = true
            }
            gaps.rows = gaps.rows || scan.hasMoreRows
            gaps.columns = gaps.columns || scan.hasMoreColumns
            if bytes > limits.bytes || ContinuousClock.now >= end { break }
        }
        return gaps
    }
}

/// Looks through the XML of a sheet, in parts, for cells with something in
/// them past what Quick Look shows. Only the names of tags and where a row
/// and a cell are (`r="4097"`, `r="IW12"`) are read; the text between tags
/// is stepped over, and no entity is expanded.
struct SheetScan {
    private(set) var hasMoreRows = false
    private(set) var hasMoreColumns = false

    private var inTag = false
    /// The tag so far, without its brackets; of a long one, its start.
    private var tag: [UInt8] = []
    private var quote: UInt8 = 0
    private var row = 0
    private var column = 0
    private static let tagLimit = 1024

    init() { tag.reserveCapacity(Self.tagLimit) }

    mutating func consume(_ data: Data) {
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var i = 0
            while i < buffer.count {
                if !inTag {
                    // On to the next tag.
                    guard let next = memchr(base + i, 0x3C, buffer.count - i) else { return }
                    i = UnsafeRawPointer(next) - base + 1
                    inTag = true
                    quote = 0
                    tag.removeAll(keepingCapacity: true)
                    continue
                }
                let byte = buffer[i]
                i += 1
                if quote != 0 {
                    if byte == quote { quote = 0 }
                } else if byte == 0x3E {
                    inTag = false
                    endTag()
                    continue
                } else if byte == 0x22 || byte == 0x27, let first = tag.first, first != 0x21, first != 0x3F {
                    // (Not in a comment or an instruction, whose apostrophes are only text.)
                    quote = byte
                }
                if tag.count < Self.tagLimit { tag.append(byte) }
            }
        }
    }

    private mutating func endTag() {
        guard let first = tag.first, first != 0x2F, first != 0x21, first != 0x3F else { return }
        // The name, without a namespace's prefix.
        var end = 0, start = 0
        while end < tag.count, tag[end] > 0x20, tag[end] != 0x2F {
            if tag[end] == 0x3A { start = end + 1 }
            end += 1
        }
        switch tag[start..<end] {
        case [0x72, 0x6F, 0x77]: // row
            let after = row < Int.max ? row + 1 : row
            row = reference(from: end).flatMap { Self.number($0) } ?? after
            column = 0
        case [0x63]: // c
            let after = column < Int.max ? column + 1 : column
            column = reference(from: end).flatMap { Self.column($0) } ?? after
        case [0x76], [0x66], [0x69, 0x73]: // v, f, is: the cell holds something
            if row > DocumentGaps.rowLimit { hasMoreRows = true }
            if column > DocumentGaps.columnLimit { hasMoreColumns = true }
        default: break
        }
    }

    /// The value of the tag's `r` attribute.
    private func reference(from start: Int) -> ArraySlice<UInt8>? {
        var i = start
        while i + 3 < tag.count {
            if tag[i] <= 0x20, tag[i + 1] == 0x72, tag[i + 2] == 0x3D, tag[i + 3] == 0x22 || tag[i + 3] == 0x27 {
                let from = i + 4
                return tag[from...].firstIndex(of: tag[i + 3]).map { tag[from..<$0] }
            }
            // Over another attribute's value.
            if tag[i] == 0x22 || tag[i] == 0x27 {
                guard let close = tag[(i + 1)...].firstIndex(of: tag[i]) else { return nil }
                i = close
            }
            i += 1
        }
        return nil
    }

    /// "4097", within what an Int holds.
    private static func number(_ digits: ArraySlice<UInt8>) -> Int? {
        guard !digits.isEmpty, digits.count <= 9, digits.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
    }

    /// The column of "IW12": 257.
    private static func column(_ reference: ArraySlice<UInt8>) -> Int? {
        let letters = reference.prefix { (0x41...0x5A).contains($0) }
        guard (1...4).contains(letters.count) else { return nil }
        return letters.reduce(0) { $0 * 26 + Int($1 - 0x40) }
    }
}

// MARK: A file in a zip

extension ZipDirectory.Record {
    /// Reads the file's contents in parts, until `take` answers false. Only
    /// what is stored or deflated, and not encrypted, can be read.
    func contents(size: Int64, read: (Int64, Int) throws -> Data, take: (Data) throws -> Bool) throws {
        guard flags & 1 == 0, compressedSize >= 0, headerOffset >= 0, headerOffset <= size - 30 else {
            throw ArchiveError.damaged("a file in it is out of place")
        }
        let header = [UInt8](try read(headerOffset, 30))
        guard header.count == 30, header.starts(with: [0x50, 0x4B, 0x03, 0x04]) else {
            throw ArchiveError.damaged("a file in it is out of place")
        }
        let start = headerOffset + 30 + Int64(header[26]) + Int64(header[27]) << 8 + Int64(header[28]) + Int64(header[29]) << 8
        guard start <= size, compressedSize <= size - start else { throw ArchiveError.damaged("a file in it is cut short") }
        var at = start
        /// The next part as it is in the zip.
        func next() throws -> Data? {
            let left = start + compressedSize - at
            guard left > 0 else { return nil }
            let part = try read(at, Int(min(left, 1 << 18)))
            guard !part.isEmpty else { throw ArchiveError.damaged("a file in it is cut short") }
            at += Int64(part.count)
            return part
        }
        switch method {
        case 0:
            while let part = try next() {
                guard try take(part) else { return }
            }
        case 8:
            #if canImport(zlib)
            let inflater = try Inflater()
            while !inflater.isFinished, let part = try next() {
                guard try inflater.decode(part, take: take) else { return }
            }
            guard inflater.isFinished else { throw ArchiveError.damaged("a file in it is cut short") }
            #else
            throw ArchiveError.unsupported("deflate here")
            #endif
        default:
            throw ArchiveError.unsupported("this compression")
        }
    }
}

#if canImport(zlib)
/// Decompresses a deflated file of a zip, 256 KB at a time.
private final class Inflater {
    private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private var output = Data(count: 1 << 18)
    private(set) var isFinished = false

    init() throws {
        stream.initialize(to: z_stream())
        // Below zero: no header, as in a zip.
        guard inflateInit2_(stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            stream.deallocate()
            throw ArchiveError.damaged("it can’t be decompressed")
        }
    }

    deinit {
        inflateEnd(stream)
        stream.deallocate()
    }

    /// False when `take` wants no more.
    func decode(_ data: Data, take: (Data) throws -> Bool) throws -> Bool {
        var input = [UInt8](data)
        return try input.withUnsafeMutableBufferPointer { buffer in
            stream.pointee.next_in = buffer.baseAddress
            stream.pointee.avail_in = UInt32(buffer.count)
            while !isFinished {
                let size = output.count
                let status = output.withUnsafeMutableBytes { bytes in
                    stream.pointee.next_out = bytes.bindMemory(to: UInt8.self).baseAddress
                    stream.pointee.avail_out = UInt32(size)
                    return inflate(stream, Z_NO_FLUSH)
                }
                let produced = size - Int(stream.pointee.avail_out)
                if produced > 0, try !take(output.prefix(produced)) { return false }
                switch status {
                case Z_STREAM_END: isFinished = true
                case Z_OK: if stream.pointee.avail_in == 0, stream.pointee.avail_out > 0 { return true }
                case Z_BUF_ERROR where stream.pointee.avail_in == 0: return true
                default: throw ArchiveError.damaged("it can’t be decompressed")
                }
            }
            return true
        }
    }
}
#endif
