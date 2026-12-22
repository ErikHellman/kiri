import AppKit
import CoreText
import KiriKit

/// What `TableView` shows: a CSV text read as a table (`CSVTable`), which
/// of its records is the header, and the order of the rest. Made off the
/// main thread, and never changed: a sort makes another one.
///
/// A record is a place in the file, a row a place on the screen. The header
/// is a record but no row.
nonisolated struct TableContent: Sendable {
    let table: CSVTable
    /// The first record is the header.
    let hasHeader: Bool
    /// How each column writes its numbers, and whether it has only numbers.
    let formats: [ColumnFormat]
    /// The header's cells, or none without a header.
    let names: [String]
    /// How wide each column wants to be, at the text size of 100%.
    let widths: [CGFloat]
    let sort: TableSort?
    /// The records in the order of the sort; nil in the order of the file.
    private let order: [UInt32]?

    /// Reads `bytes`. The sort goes on if the header is the one of
    /// `before`. Nil if cancelled.
    init?(bytes: [UInt8], separator: CSVTable.Separator?, hasHeader: Bool, sort: TableSort?, before: TableContent?,
          measure: TableMeasure, isCancelled: @Sendable () -> Bool) {
        guard let table = CSVTable(bytes: bytes, separator: separator, isCancelled: isCancelled) else { return nil }
        let first = hasHeader ? min(1, table.recordCount) : 0
        guard let formats = table.columnFormats(from: first, isCancelled: isCancelled) else { return nil }
        self.table = table
        self.hasHeader = hasHeader
        self.formats = formats
        names = first == 0 ? [] : table.cells(ofRecord: 0).map { table.firstLine(of: $0).text }
        widths = measure.widths(of: table, names: names, from: first)
        if let sort, let before, before.hasHeader == hasHeader, before.names == names, before.columnCount == table.columnCount {
            guard let order = Self.order(of: table, from: first, by: sort, formats: formats, isCancelled: isCancelled) else { return nil }
            self.order = order
            self.sort = sort
        } else {
            order = nil
            self.sort = nil
        }
    }

    private init(_ other: TableContent, sort: TableSort?, order: [UInt32]?) {
        table = other.table
        hasHeader = other.hasHeader
        formats = other.formats
        names = other.names
        widths = other.widths
        self.sort = sort
        self.order = order
    }

    /// The same table in another order. Nil if cancelled.
    func sorted(by sort: TableSort, isCancelled: @Sendable () -> Bool) -> TableContent? {
        guard let order = Self.order(of: table, from: firstRecord, by: sort, formats: formats, isCancelled: isCancelled) else { return nil }
        return TableContent(self, sort: sort, order: order)
    }

    /// The same table in the order of the file.
    var unsorted: TableContent { TableContent(self, sort: nil, order: nil) }

    private static func order(of table: CSVTable, from first: Int, by sort: TableSort, formats: [ColumnFormat],
                              isCancelled: @Sendable () -> Bool) -> [UInt32]? {
        guard formats.indices.contains(sort.column), first < table.recordCount else { return [] }
        return TableOrder.sorted((UInt32(first)..<UInt32(table.recordCount)).map { $0 }, of: table, by: sort,
                                 format: formats[sort.column], isCancelled: isCancelled)
    }

    // MARK: Rows

    private var firstRecord: Int { hasHeader ? min(1, table.recordCount) : 0 }
    var rowCount: Int { order?.count ?? table.recordCount - firstRecord }
    var columnCount: Int { table.columnCount }

    func record(ofRow row: Int) -> Int { order.map { Int($0[row]) } ?? row + firstRecord }

    /// The row that shows `record` (the first one for the header).
    func row(ofRecord record: Int) -> Int {
        guard let order else { return max(0, record - firstRecord) }
        return order.firstIndex(of: UInt32(record)) ?? 0
    }

    /// The rows that show `records`.
    func rows(ofRecords records: IndexSet) -> IndexSet {
        guard let order else { return IndexSet(records.map { $0 - firstRecord }) }
        if records.count == order.count { return IndexSet(integersIn: 0..<order.count) }
        var rows = IndexSet()
        for (row, record) in order.enumerated() where records.contains(Int(record)) { rows.insert(row) }
        return rows
    }

    /// The line of the file that `row` starts on (1-based).
    func line(ofRow row: Int) -> Int { table.line(ofRecord: record(ofRow: row)) + 1 }

    // MARK: Columns

    /// What the header shows over `column`: its cell, or the letter a
    /// spreadsheet gives it if the table has no header.
    func title(ofColumn column: Int) -> String {
        guard hasHeader else { return Self.letters(column) }
        return names.indices.contains(column) ? names[column] : ""
    }

    /// The same for VoiceOver: a column without a name is "Column C".
    func spokenTitle(ofColumn column: Int) -> String {
        let title = hasHeader ? title(ofColumn: column) : ""
        return title.isEmpty ? "Column \(Self.letters(column))" : title
    }

    /// A, B … Z, AA, AB …
    static func letters(_ column: Int) -> String {
        var n = column + 1
        var out = ""
        while n > 0 {
            out = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + out
            n = (n - 1) / 26
        }
        return out
    }
}

/// Measures cells and headers at the text size of 100%, off the main thread.
nonisolated struct TableMeasure: @unchecked Sendable {
    /// (Fonts never change once made, and Core Text measures on any thread.)
    let cellFont: NSFont
    let headerFont: NSFont
    /// The editor's fonts have one width for each letter.
    private let advance: CGFloat

    /// The room between a cell's text and the column's edges.
    static let padding: CGFloat = 10
    /// The room that the sort arrow takes beside a header's text.
    static let arrow: CGFloat = 16
    static let narrowest: CGFloat = 44
    /// The widest a column gets by itself, and by a double-click on its edge.
    static let widest: CGFloat = 360
    static let widestFit: CGFloat = 1_200
    /// The rows that the first widths are taken from.
    private static let sample = 300

    init(cellFont: NSFont, headerFont: NSFont) {
        self.cellFont = cellFont
        self.headerFont = headerFont
        advance = Self.width("0", cellFont)
    }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private func cellWidth(_ text: String) -> CGFloat {
        text.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F } ? CGFloat(text.utf8.count) * advance : Self.width(text, cellFont)
    }

    /// (A point to spare: the text is drawn at another size than measured.)
    private func column(_ text: CGFloat) -> CGFloat { ceil(text) + 2 * Self.padding + 1 }

    private func header(_ name: String) -> CGFloat {
        name.isEmpty ? 0 : column(Self.width(name, headerFont) + Self.arrow)
    }

    /// `width`, or what `cell` needs if that is more. (A cell has no more
    /// letters than bytes, so most cells need no measuring.)
    private func wider(_ width: CGFloat, _ cell: Range<Int>, of table: CSVTable) -> CGFloat {
        guard column(CGFloat(cell.count) * advance) > width else { return width }
        return max(width, column(cellWidth(table.firstLine(of: cell).text)))
    }

    /// The first width of each column, from a sample of the rows: the first
    /// ones, and some from the rest of the file.
    func widths(of table: CSVTable, names: [String], from first: Int) -> [CGFloat] {
        var out = (0..<table.columnCount).map { max(Self.narrowest, names.indices.contains($0) ? header(names[$0]) : 0) }
        let count = table.recordCount
        let head = first..<min(first + Self.sample / 3 * 2, count)
        let rest = stride(from: head.upperBound, to: count, by: max(1, (count - head.upperBound) / (Self.sample / 3)))
        for record in Array(head) + Array(rest) {
            for (i, cell) in table.cells(ofRecord: record).enumerated() where out[i] < Self.widest {
                out[i] = wider(out[i], cell, of: table)
            }
        }
        return out.map { min($0, Self.widest) }
    }

    /// The width that shows each cell of `column` whole.
    func fit(_ column: Int, of content: TableContent, isCancelled: () -> Bool) -> CGFloat? {
        var out = max(Self.narrowest, header(content.title(ofColumn: column)))
        for record in (content.hasHeader ? 1 : 0)..<max(1, content.table.recordCount) where record < content.table.recordCount {
            if record & 0xFFF == 0, isCancelled() { return nil }
            if out >= Self.widestFit { break }
            if let cell = content.table.cell(column, ofRecord: record) { out = wider(out, cell, of: content.table) }
        }
        return min(out, Self.widestFit)
    }
}
