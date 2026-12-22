import AppKit
import KiriKit

/// What the status bar says of the table that shows.
struct TableStatus: Equatable {
    /// Without the header.
    var rows: Int
    var separator: CSVTable.Separator
    var hasHeader: Bool

    var rowsText: String { "\(rows.formatted()) \(rows == 1 ? "row" : "rows")" }
}

/// A CSV tab's preview: the text as a table, read-only, in the editor's
/// place or beside it (`TextPreview`). View ▸ Table Preview (⌃⌘P) and the
/// Text / Table switch in the top bar turn it on and off.
///
/// It keeps what the person chose for the table: the separator, whether
/// the first row is the header, and the sort. These last while the tab is
/// open and are never written anywhere. The text is read, and the rows are
/// sorted, off the main thread; what a newer text or choice makes useless
/// is cancelled. `TableView` draws it.
final class TablePreview: TextPreview {
    let table = TableView()
    var view: NSView { table }
    var keyView: NSView { table.body }
    private(set) weak var tab: DocumentTab?
    private(set) var isReady = false
    var topLine: Int { table.topLine }
    private(set) var enteredLine = 1

    /// The document that the choices are for: another one in the tab (the
    /// preview tab) starts without them.
    private weak var document: KiriDocument?
    /// The separator picked in the status bar; nil finds it in the text.
    private var separator: CSVTable.Separator?
    private var hasHeader = true
    /// The sort asked for. The rows follow it when they are sorted.
    private(set) var sort: TableSort?

    private(set) var content: TableContent?
    /// The separator asked for when `content` was made.
    private var contentSeparator: CSVTable.Separator?
    /// A text that is still to be read.
    private var pendingText: String?
    /// The line to put at the top once it is.
    private var pendingLine: Int?
    private var waiting: [() -> Void] = []
    private var loading: LargeFileViewer.Token?
    private var sorting: LargeFileViewer.Token?
    private var fitting: LargeFileViewer.Token?

    init(tab: DocumentTab) {
        self.tab = tab
        table.owner = self
        restyle()
    }

    func show(text: String, file: URL?, line: Int?, ready: (() -> Void)?) {
        if document !== tab?.document {
            document = tab?.document
            separator = nil
            hasHeader = true
            sort = nil
            table.forgetWidths()
            pendingLine = 1
        }
        if let line { pendingLine = line }
        if let ready { waiting.append(ready) }
        pendingText = text
        restyle()
        // (Beside the text no status bar floats over the last rows.)
        table.setBottomRoom(tab?.previewsBeside == true ? 0 : TableView.statusRoom)
        load()
    }

    func restyle() {
        let scale = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1
        table.setStyle(family: EditorFont.shared.shown, scale: scale)
    }

    // MARK: Reading

    /// Reads the text (or the one that shows, with another choice).
    private func load() {
        loading?.cancel()
        sorting?.cancel()
        sorting = nil
        let token = LargeFileViewer.Token()
        loading = token
        let text = pendingText, old = content, oldSeparator = contentSeparator
        let separator = separator, hasHeader = hasHeader, sort = sort, measure = table.measure
        Task.detached(priority: .userInitiated) { [weak self] in
            let bytes = text.map(CSVTable.bytes(of:)) ?? old?.table.bytes ?? []
            // Switched there and back: the table is read already.
            if let old, old.hasHeader == hasHeader, oldSeparator == separator, old.table.bytes == bytes {
                await self?.loaded(nil, separator: separator, token)
                return
            }
            guard let new = TableContent(bytes: bytes, separator: separator, hasHeader: hasHeader, sort: sort, before: old,
                                         measure: measure, isCancelled: { token.isCancelled }) else { return }
            await self?.loaded(new, separator: separator, token)
        }
    }

    /// The text is read: `new`, or nil if the table that shows is still right.
    private func loaded(_ new: TableContent?, separator: CSVTable.Separator?, _ token: LargeFileViewer.Token) {
        guard loading === token else { return }
        loading = nil
        pendingText = nil
        if let new {
            let sameHeader = content.map { $0.hasHeader == new.hasHeader && $0.names == new.names && $0.columnCount == new.columnCount }
            // Another header: the column that was sorted may be gone.
            if sameHeader == false { sort = nil }
            content = new
            contentSeparator = separator
            table.show(new, sort: sort)
        }
        // (A header clicked while the text was being read.)
        if content?.sort != sort { reorder() }
        if let line = pendingLine {
            pendingLine = nil
            table.scroll(toLine: line)
            enteredLine = table.topLine
        }
        isReady = true
        tellTab()
        let waiting = waiting
        self.waiting = []
        for ready in waiting { ready() }
    }

    // MARK: Choices

    /// A click on the header of `column`.
    func sortClicked(_ column: Int) { setSort(TableSort.next(after: sort, clicked: column)) }

    private func setSort(_ new: TableSort?) {
        sort = new
        table.setSort(new)
        if loading == nil { reorder() }
    }

    /// Puts the rows in the order of `sort`.
    private func reorder() {
        sorting?.cancel()
        sorting = nil
        guard let content else { return }
        guard let sort else {
            self.content = content.unsorted
            table.reorder(content.unsorted)
            return
        }
        let token = LargeFileViewer.Token()
        sorting = token
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let new = content.sorted(by: sort, isCancelled: { token.isCancelled }) else { return }
            await self?.sorted(new, token)
        }
    }

    private func sorted(_ new: TableContent, _ token: LargeFileViewer.Token) {
        guard sorting === token else { return }
        sorting = nil
        content = new
        table.reorder(new)
    }

    /// The rows show the text, the choices and the sort as they are now.
    var isSettled: Bool { loading == nil && sorting == nil && fitting == nil }

    func setSeparator(_ new: CSVTable.Separator) {
        guard new != content?.table.separator || separator != nil && separator != new else { return }
        separator = new
        table.forgetWidths()
        load()
    }

    func setHasHeader(_ new: Bool) {
        guard new != hasHeader else { return }
        hasHeader = new
        load()
    }

    /// A double-click on the right edge of `column`: as wide as its widest cell.
    func fit(_ column: Int) {
        guard let content else { return }
        fitting?.cancel()
        let token = LargeFileViewer.Token()
        fitting = token
        let measure = table.measure
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let width = measure.fit(column, of: content, isCancelled: { token.isCancelled }) else { return }
            await self?.fitted(column, width, token)
        }
    }

    private func fitted(_ column: Int, _ width: CGFloat, _ token: LargeFileViewer.Token) {
        guard fitting === token else { return }
        fitting = nil
        table.setWidth(width, ofColumn: column)
    }

    // MARK: What the tab says of it

    /// What the reader should know: a quote that never closes, or columns
    /// that don't show.
    private var notice: String? {
        guard let table = content?.table else { return nil }
        if let line = table.openQuoteLine {
            return "The quote on line \((line + 1).formatted()) never closes. The table shows it as plain text."
        }
        return table.hasMoreColumns ? "The table shows the first \(CSVTable.columnLimit.formatted()) columns." : nil
    }

    /// The status bar and the notice follow the table (while it shows).
    func tellTab() {
        guard let tab else { return }
        let shows = tab.showsTextPreview && tab.textPreview === self && isReady
        let status = shows ? content.map {
            TableStatus(rows: $0.rowCount, separator: $0.table.separator, hasHeader: hasHeader)
        } : nil
        if tab.model.tableStatus != status { tab.model.tableStatus = status }
        if tab.tableNotice != notice { tab.tableNotice = notice }
    }

    // MARK: Copying

    func copy(_ rows: IndexSet) {
        guard let content, !rows.isEmpty else { return }
        put(content.table.tabSeparated(records: rows.lazy.map { content.record(ofRow: $0) }))
    }

    func copyCell(row: Int, column: Int) {
        guard let content else { return }
        let cell = content.table.cell(column, ofRecord: content.record(ofRow: row))
        put(cell.map { content.table.text(of: $0) } ?? "")
    }

    private func put(_ text: String) {
        let board = Self.pasteboard
        board.clearContents()
        board.setString(text, forType: .string)
    }

    private static var pasteboard: NSPasteboard {
        #if DEBUG || KIRI_SELFTEST
        if let board = pasteboardForTests { return board }
        #endif
        return .general
    }

    #if DEBUG || KIRI_SELFTEST
    /// A self-test's own pasteboard (the person's stays as it is).
    static var pasteboardForTests: NSPasteboard?
    #endif
}
