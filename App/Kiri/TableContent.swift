import AppKit
import CoreText
import KiriKit

/// The sort and the filters (by column) that a person asked for.
nonisolated struct TableArrangement: Equatable, Sendable {
    var sort: TableSort?
    var filters: [Int: ColumnFilter] = [:]
}

/// What `TableView` shows: a CSV text read as a table (`CSVTable`), which
/// of its records is the header, and which of the rest show in what order.
/// Made off the main thread, and never changed: a sort or a filter makes
/// another one.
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
    let arrangement: TableArrangement
    /// The columns that the filters look at.
    let columns: TableColumns
    /// All records in the order of the sort; nil in the order of the file.
    private let sorted: [UInt32]?
    /// The records that show; nil if that is all of them, in the order of
    /// the file.
    private let shown: [UInt32]?

    /// Reads `bytes`. The sort and the filters go on if the header is the
    /// one of `before`. Nil if cancelled.
    init?(bytes: [UInt8], separator: CSVTable.Separator?, hasHeader: Bool, arrangement: TableArrangement, before: TableContent?,
          measure: TableMeasure, isCancelled: @Sendable () -> Bool) {
        guard let table = CSVTable(bytes: bytes, separator: separator, isCancelled: isCancelled) else { return nil }
        let first = hasHeader ? min(1, table.recordCount) : 0
        guard let formats = table.columnFormats(from: first, isCancelled: isCancelled) else { return nil }
        self.table = table
        self.hasHeader = hasHeader
        self.formats = formats
        let names = first == 0 ? [] : table.cells(ofRecord: 0).map { table.firstLine(of: $0).text }
        self.names = names
        widths = measure.widths(of: table, names: names, from: first)
        let columns = TableColumns(of: table, from: first, formats: formats)
        self.columns = columns
        let goesOn = before.map { $0.hasHeader == hasHeader && $0.names == names && $0.columnCount == table.columnCount } ?? false
        self.arrangement = goesOn ? arrangement : TableArrangement()
        guard let rows = Self.rows(of: columns, self.arrangement, table, from: first, formats, sorted: nil, isCancelled) else { return nil }
        (sorted, shown) = rows
    }

    private init(_ other: TableContent, _ arrangement: TableArrangement, sorted: [UInt32]?, shown: [UInt32]?) {
        table = other.table
        hasHeader = other.hasHeader
        formats = other.formats
        names = other.names
        widths = other.widths
        columns = other.columns
        self.arrangement = arrangement
        self.sorted = sorted
        self.shown = shown
    }

    /// The same table with another sort or other filters. Nil if cancelled.
    func arranged(_ new: TableArrangement, isCancelled: @Sendable () -> Bool) -> TableContent? {
        Self.rows(of: columns, new, table, from: firstRecord, formats, sorted: new.sort == arrangement.sort ? sorted : nil, isCancelled)
            .map { TableContent(self, new, sorted: $0.sorted, shown: $0.shown) }
    }

    /// All rows, in the order of the file.
    var plain: TableContent { TableContent(self, TableArrangement(), sorted: nil, shown: nil) }

    /// The sort is of all records, and a filter takes some out of it: a
    /// sort of half a million texts takes a second, and must not wait for
    /// each key that is typed in a filter. `known` is the sort if it is
    /// there already.
    private static func rows(of columns: TableColumns, _ arrangement: TableArrangement, _ table: CSVTable, from first: Int,
                             _ formats: [ColumnFormat], sorted known: [UInt32]?,
                             _ isCancelled: @Sendable () -> Bool) -> (sorted: [UInt32]?, shown: [UInt32]?)? {
        var sorted = known
        if known == nil, let sort = arrangement.sort {
            guard formats.indices.contains(sort.column), first < table.recordCount else { return ([], []) }
            guard let made = TableOrder.sorted((UInt32(first)..<UInt32(table.recordCount)).map { $0 }, of: table, by: sort,
                                               format: formats[sort.column], isCancelled: isCancelled) else { return nil }
            sorted = made
        }
        guard !arrangement.filters.isEmpty else { return (sorted, sorted) }
        guard let passing = columns.records(passing: arrangement.filters, isCancelled: isCancelled) else { return nil }
        guard let sorted else { return (nil, passing) }
        var passes = [Bool](repeating: false, count: table.recordCount)
        for record in passing { passes[Int(record)] = true }
        return (sorted, sorted.filter { passes[Int($0)] })
    }

    // MARK: Rows

    /// The first record that is a row.
    var firstRecord: Int { hasHeader ? min(1, table.recordCount) : 0 }
    var rowCount: Int { shown?.count ?? totalCount }
    /// The rows with those that a filter leaves out.
    var totalCount: Int { table.recordCount - firstRecord }
    var isFiltered: Bool { !arrangement.filters.isEmpty }
    var columnCount: Int { table.columnCount }

    func record(ofRow row: Int) -> Int { shown.map { Int($0[row]) } ?? row + firstRecord }

    /// The row that shows `record` (the first one for the header). If a
    /// filter leaves it out, the next one that shows, or else the last.
    func row(ofRecord record: Int) -> Int {
        guard let shown else { return max(0, record - firstRecord) }
        guard let sorted else {
            var low = 0, high = shown.count
            while low < high {
                let middle = (low + high) / 2
                if Int(shown[middle]) < record { low = middle + 1 } else { high = middle }
            }
            return max(0, min(low, shown.count - 1))
        }
        guard let place = sorted.firstIndex(of: UInt32(record)) else { return 0 }
        guard isFiltered else { return place }
        // (What shows is in the order of the sort.)
        var row = 0
        for other in sorted[..<place] where row < shown.count && shown[row] == other { row += 1 }
        return max(0, min(row, shown.count - 1))
    }

    /// The rows that show `records`, without those that don't show.
    func rows(ofRecords records: IndexSet) -> IndexSet {
        guard let shown else { return IndexSet(records.map { $0 - firstRecord }) }
        if records.count == totalCount { return IndexSet(integersIn: 0..<shown.count) }
        var rows = IndexSet()
        for (row, record) in shown.enumerated() where records.contains(Int(record)) { rows.insert(row) }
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
    /// The filter button at the right end of a header: its side, and the
    /// room after it, where the edge of the column is taken hold of.
    static let button: CGFloat = 20
    static let buttonInset: CGFloat = 5
    /// Between a header's text and the button.
    static let buttonGap: CGFloat = 5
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
        name.isEmpty ? 0 : column(Self.width(name, headerFont) + Self.arrow + Self.buttonGap + Self.button + Self.buttonInset - Self.padding)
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
