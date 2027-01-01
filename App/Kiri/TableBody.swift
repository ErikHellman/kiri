import AppKit
import CoreText
import KiriKit

/// The rows of a table (`TableView`): drawn, selected and copied here. One
/// line for each row; a cell with more shows its first line and an
/// ellipsis, and the whole of it in a tooltip.
final class TableBody: NSView, NSMenuItemValidation, NSViewToolTipOwner {
    weak var table: TableView?
    private var content: TableContent? { table?.content }
    private var rowHeight: CGFloat { table?.style.rowHeight ?? 1 }
    private var rowCount: Int { content?.rowCount ?? 0 }
    private var model: EditorModel? { table?.owner?.tab?.model }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
        setAccessibilityLabel("Rows")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: What it shows

    /// Another text: the rows are other ones.
    func contentChanged() {
        selection = []
        anchor = 0
        lead = 0
        cells = [:]
        lines = [:]
        rowElements = [:]
        NSAccessibility.post(element: self, notification: .rowCountChanged)
    }

    /// The same table in another order, or with other rows (`count`).
    func rowsChanged(selection new: IndexSet, count: Bool) {
        if count { NSAccessibility.post(element: self, notification: .rowCountChanged) }
        rowElements = [:]
        selection = new
        anchor = new.first ?? 0
        lead = anchor
    }

    func styleChanged() { lines = [:] }
    func widthsChanged() { lines = [:] }

    /// Where the cells of a record are, as far as they have been looked up.
    private var cells: [Int: [Range<Int>]] = [:]
    /// The cells drawn last, by their place in the text.
    private var lines: [Int: Line] = [:]

    private struct Line {
        let line: CTLine
        let width: CGFloat
        /// Not all of the cell shows.
        let isCut: Bool
        /// Its first letter is Hebrew or Arabic.
        let isRightToLeft: Bool
    }

    /// The cells of `record`, `count` of them if it has that many.
    private func cells(ofRecord record: Int, _ count: Int, in content: TableContent) -> [Range<Int>] {
        if let known = cells[record], known.count >= count || known.count < 64 { return known }
        // (All of a row that isn't very wide, else some to spare.)
        let found = content.table.cells(ofRecord: record, limit: max(64, count + 64))
        if cells.count > 2_000 { cells = [:] }
        cells[record] = found
        return found
    }

    /// The text of `cell`, as much as `room` holds.
    private func line(_ cell: Range<Int>, room: CGFloat, in content: TableContent, _ style: TableView.Style) -> Line {
        if let known = lines[cell.lowerBound] { return known }
        // (A letter takes up to four bytes.)
        let limit = min(1_000, Int(room / style.advance) * 4 + 16)
        let (text, isWhole) = content.table.firstLine(of: cell, limit: limit)
        // The color is the context's: the line stays when the theme changes.
        let attributes: [NSAttributedString.Key: Any] = [.font: style.cellFont,
                                                         NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        var isCut = !isWhole
        if width > room {
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            if let short = CTLineCreateTruncatedLine(line, Double(room), .end, dots) { line = short }
            width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            isCut = true
        }
        let isRightToLeft = TextDirection.isRightToLeft(text) == true
        // (Core Text puts the spaces that it ends with left of 0.)
        if isRightToLeft { width -= CGFloat(CTLineGetTrailingWhitespaceWidth(line)) }
        let made = Line(line: line, width: width, isCut: isCut, isRightToLeft: isRightToLeft)
        if lines.count > 8_000 { lines = [:] }
        lines[cell.lowerBound] = made
        return made
    }

    // MARK: Drawing

    /// The rows between two places from the top.
    private func rows(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        let first = max(0, Int(top / rowHeight)), end = min(rowCount, Int(ceil(bottom / rowHeight)))
        return first < end ? first..<end : 0..<0
    }

    func frame(ofRow row: Int) -> NSRect { NSRect(x: 0, y: CGFloat(row) * rowHeight, width: bounds.width, height: rowHeight) }

    /// The rows are what the keyboard acts on: they show their selection in
    /// the editor's color, else in a paler one.
    var hasKeyboard: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    override func draw(_ dirtyRect: NSRect) {
        guard let table, let content, let context = NSGraphicsContext.current?.cgContext else { return }
        let style = table.style
        let rows = rows(from: dirtyRect.minY, to: dirtyRect.maxY)
        let columns = table.columns(from: dirtyRect.minX, to: dirtyRect.maxX)
        NSColor.honey(hasKeyboard ? Honey.selection : Honey.accentSoft).setFill()
        for range in selection.intersection(IndexSet(integersIn: rows)).rangeView {
            NSRect(x: dirtyRect.minX, y: CGFloat(range.lowerBound) * rowHeight, width: dirtyRect.width,
                   height: CGFloat(range.count) * rowHeight).fill()
        }
        // The lines of the grid, one pixel wide.
        let pixel = 1 / max(1, window?.backingScaleFactor ?? 2)
        NSColor.honey(Honey.line).setFill()
        for row in rows {
            NSRect(x: dirtyRect.minX, y: CGFloat(row + 1) * rowHeight - pixel, width: dirtyRect.width, height: pixel).fill()
        }
        let bottom = min(dirtyRect.maxY, CGFloat(rowCount) * rowHeight)
        for column in columns {
            NSRect(x: table.edges[column + 1] - pixel, y: dirtyRect.minY, width: pixel, height: max(0, bottom - dirtyRect.minY)).fill()
        }

        NSColor.honey(Honey.fg).setFill()
        context.saveGState()
        // Core Text draws upward from its baseline.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let padding = TableMeasure.padding * style.scale
        for row in rows {
            let cells = cells(ofRecord: content.record(ofRow: row), columns.upperBound, in: content)
            let baseline = CGFloat(row) * rowHeight + style.baseline
            for column in columns where column < cells.count && !cells[column].isEmpty {
                let room = table.width(ofColumn: column) - 2 * padding
                let line = line(cells[column], room: room, in: content, style)
                let x = content.formats[column].isNumeric || line.isRightToLeft ? table.edges[column + 1] - padding - line.width : table.edges[column] + padding
                context.textPosition = CGPoint(x: x, y: baseline)
                CTLineDraw(line.line, context)
            }
        }
        context.restoreGState()
    }

    // MARK: Tooltips

    private var toolTipTimer: Timer?

    /// The cells in sight that don't show whole get their tooltips once
    /// scrolling stops.
    func updateToolTipsSoon() {
        toolTipTimer?.invalidate()
        guard window != nil else { return }
        toolTipTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateToolTips() }
        }
    }

    private func updateToolTips() {
        removeAllToolTips()
        guard let table, let content else { return }
        let seen = visibleRect, padding = TableMeasure.padding * table.style.scale
        let columns = table.columns(from: seen.minX, to: seen.maxX)
        for row in rows(from: seen.minY, to: seen.maxY) {
            let cells = cells(ofRecord: content.record(ofRow: row), columns.upperBound, in: content)
            for column in columns where column < cells.count && !cells[column].isEmpty {
                let room = table.width(ofColumn: column) - 2 * padding
                guard line(cells[column], room: room, in: content, table.style).isCut else { continue }
                let rect = NSRect(x: table.edges[column], y: CGFloat(row) * rowHeight, width: table.width(ofColumn: column), height: rowHeight)
                addToolTip(rect.intersection(seen), owner: self, userData: nil)
            }
        }
    }

    /// The most of a cell that a tooltip shows.
    private static let toolTipLimit = 2_000

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        toolTip(at: point) ?? ""
    }

    func toolTip(at point: NSPoint) -> String? {
        guard let content, let (row, column) = place(at: point), let column,
              let cell = content.table.cell(column, ofRecord: content.record(ofRow: row)) else { return nil }
        let text = content.table.text(of: cell)
        return text.count > Self.toolTipLimit ? text.prefix(Self.toolTipLimit) + "…" : text
    }

    // MARK: Selection

    private(set) var selection = IndexSet()
    /// Where the selection starts, and its other end, which moves.
    private var anchor = 0
    private var lead = 0

    func select(_ new: IndexSet) {
        guard new != selection else { return }
        selection = new
        needsDisplay = true
        table?.numbers.needsDisplay = true
        NSAccessibility.post(element: self, notification: .selectedRowsChanged)
    }

    /// Selects from the anchor to `row`, or `row` alone.
    private func select(to row: Int, extend: Bool) {
        guard rowCount > 0 else { return }
        lead = min(max(0, row), rowCount - 1)
        if !extend || selection.isEmpty { anchor = lead }
        select(IndexSet(integersIn: min(anchor, lead)...max(anchor, lead)))
    }

    /// The row and the column at `point`: no column past the last one, and
    /// nothing under the last row.
    private func place(at point: NSPoint) -> (row: Int, column: Int?)? {
        let row = Int(floor(point.y / rowHeight))
        guard row >= 0, row < rowCount else { return nil }
        return (row, table?.column(at: point.x))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let row = place(at: convert(event.locationInWindow, from: nil))?.row else {
            if event.modifierFlags.isDisjoint(with: [.command, .shift]) { select([]) }
            return
        }
        if event.modifierFlags.contains(.command) {
            var new = selection
            if new.contains(row) { new.remove(row) } else { new.insert(row) }
            anchor = row
            lead = row
            select(new)
        } else {
            select(to: row, extend: event.modifierFlags.contains(.shift))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command), !selection.isEmpty else { return }
        autoscroll(with: event)
        select(to: Int(floor(convert(event.locationInWindow, from: nil).y / rowHeight)), extend: true)
    }

    override func becomeFirstResponder() -> Bool {
        model?.find.editorFocusChanged(hasFocus: true)
        model?.palette.editorTookKeyboard()
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        model?.find.editorFocusChanged(hasFocus: false)
        needsDisplay = true
        return true
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let new { center.addObserver(self, selector: #selector(keyWindowChanged), name: name, object: new) }
        }
        if new == nil { toolTipTimer?.invalidate() } else { updateToolTipsSoon() }
    }

    @objc private func keyWindowChanged() { if !selection.isEmpty { needsDisplay = true } }

    // MARK: Keys

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

    // Typing does nothing: the table is read-only.
    override func insertText(_ insertString: Any) { NSSound.beep() }
    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) }
    }

    /// The rows that fit in sight, less one that stays.
    private var page: Int {
        guard let scroll = table?.scroll else { return 1 }
        return max(1, Int((scroll.contentView.bounds.height - scroll.contentInsets.bottom) / rowHeight) - 1)
    }

    /// ↑ and ↓ and the like. With nothing selected they start in sight.
    private func move(_ by: Int, extend: Bool = false) {
        guard rowCount > 0 else { return }
        if selection.isEmpty, abs(by) == 1 { select(to: table?.topRow ?? 0, extend: false) } else { select(to: lead + by, extend: extend) }
        reveal(row: lead)
    }

    func reveal(row: Int) {
        guard let scroll = table?.scroll else { return }
        let clip = scroll.contentView.bounds, frame = frame(ofRow: row)
        let room = clip.height - scroll.contentInsets.bottom
        if frame.minY < clip.minY {
            table?.scrollTo(row: row, x: clip.minX)
        } else if frame.maxY > clip.minY + room {
            scrollTo(NSPoint(x: clip.minX, y: frame.maxY - room))
        }
    }

    private func scrollTo(_ point: NSPoint) {
        guard let scroll = table?.scroll else { return }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: point, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func scrollRows(_ by: Int) {
        guard let clip = table?.scroll.contentView.bounds else { return }
        scrollTo(NSPoint(x: clip.minX, y: clip.minY + CGFloat(by) * rowHeight))
    }

    /// ← and →: the column before or after the one at the left edge.
    private func scrollColumn(_ by: Int) {
        guard let table else { return }
        let clip = table.scroll.contentView.bounds
        guard let column = table.column(at: clip.minX + 0.5) else { return }
        let inside = clip.minX > table.edges[column] + 0.5
        let target = by > 0 ? column + 1 : inside ? column : column - 1
        scrollTo(NSPoint(x: table.edges[min(max(0, target), table.edges.count - 1)], y: clip.minY))
    }

    /// ⌥↓: to the filter buttons in the header.
    override func moveToEndOfParagraph(_ sender: Any?) { table?.header.takeKeyboard() }

    override func moveUp(_ sender: Any?) { move(-1) }
    override func moveDown(_ sender: Any?) { move(1) }
    override func moveUpAndModifySelection(_ sender: Any?) { move(-1, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { move(1, extend: true) }
    override func moveLeft(_ sender: Any?) { scrollColumn(-1) }
    override func moveRight(_ sender: Any?) { scrollColumn(1) }
    override func moveToLeftEndOfLine(_ sender: Any?) { scrollTo(NSPoint(x: 0, y: visibleRect.minY)) }
    override func moveToRightEndOfLine(_ sender: Any?) { scrollTo(NSPoint(x: bounds.width, y: visibleRect.minY)) }
    override func pageUp(_ sender: Any?) { move(-page) }
    override func pageDown(_ sender: Any?) { move(page) }
    override func pageUpAndModifySelection(_ sender: Any?) { move(-page, extend: true) }
    override func pageDownAndModifySelection(_ sender: Any?) { move(page, extend: true) }
    override func moveToBeginningOfDocument(_ sender: Any?) { move(-rowCount) }
    override func moveToEndOfDocument(_ sender: Any?) { move(rowCount) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { move(-rowCount, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { move(rowCount, extend: true) }
    override func scrollPageUp(_ sender: Any?) { scrollRows(-page) }
    override func scrollPageDown(_ sender: Any?) { scrollRows(page) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { scrollRows(-rowCount) }
    override func scrollToEndOfDocument(_ sender: Any?) { scrollRows(rowCount) }

    override func selectAll(_ sender: Any?) {
        guard rowCount > 0 else { return }
        anchor = 0
        lead = rowCount - 1
        select(IndexSet(integersIn: 0..<rowCount))
    }

    override func cancelOperation(_ sender: Any?) {
        if let model, model.find.isOpen {
            model.find.close()
        } else if let model, model.palette.isOpen {
            model.palette.cancel()
        } else if let model, WhatsNew.shared.shows(in: model) {
            WhatsNew.shared.close()
        } else {
            select([])
        }
    }

    // MARK: Copying, the menu and find

    // periphery:ignore:parameters sender - an action
    @objc func copy(_ sender: Any?) { table?.owner?.copy(selection) }

    // periphery:ignore:parameters sender - an action
    @objc private func copyCell(_ sender: NSMenuItem) {
        guard let cell = sender.representedObject as? [Int], cell.count == 2 else { return }
        table?.owner?.copyCell(row: cell[0], column: cell[1])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let (row, column) = place(at: convert(event.locationInWindow, from: nil)) else { return nil }
        window?.makeFirstResponder(self)
        // The rows selected if the click is on one of them, else its row.
        if !selection.contains(row) { select(to: row, extend: false) }
        let menu = NSMenu()
        menu.addItem(withTitle: selection.count == 1 ? "Copy Row" : "Copy Rows", action: #selector(copy(_:)), keyEquivalent: "").target = self
        if let column {
            let item = menu.addItem(withTitle: "Copy Cell", action: #selector(copyCell(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [row, column]
        }
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): !selection.isEmpty
        case #selector(selectAll(_:)): rowCount > 0
        default: responds(to: item.action)
        }
    }

    // Find works on the text, and shows it.
    @objc func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    override func performTextFinderAction(_ sender: Any?) {
        guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag, let action = NSTextFinder.Action(rawValue: tag) else { return }
        switch action {
        case .showFindInterface: EditAction.find(.show)
        case .nextMatch: EditAction.find(.next)
        case .previousMatch: EditAction.find(.previous)
        default: NSSound.beep()
        }
    }

    // MARK: Accessibility

    /// The rows that VoiceOver has seen, so that it finds them again.
    private var rowElements: [Int: TableRowElement] = [:]

    private func element(ofRow row: Int) -> TableRowElement {
        if let known = rowElements[row] { return known }
        let made = TableRowElement(row: row, body: self)
        rowElements[row] = made
        return made
    }

    private var rowsInSight: Range<Int> {
        let seen = visibleRect
        return rows(from: seen.minY, to: seen.maxY)
    }

    override func accessibilityRowCount() -> Int { rowCount }
    override func accessibilityColumnCount() -> Int { content?.columnCount ?? 0 }
    // (Those in sight: a table can have millions.)
    override func accessibilityRows() -> [Any]? { rowsInSight.map { element(ofRow: $0) } }
    override func accessibilityVisibleRows() -> [Any]? { accessibilityRows() }
    override func accessibilityChildren() -> [Any]? { accessibilityRows() }
    override func accessibilitySelectedRows() -> [Any]? {
        selection.intersection(IndexSet(integersIn: rowsInSight)).map { element(ofRow: $0) }
    }

    /// "Line 12. Name: Anna. City: Oslo." The first cells of `row`.
    func spoken(row: Int) -> String {
        guard let content, row < content.rowCount else { return "" }
        let cells = content.table.cells(ofRecord: content.record(ofRow: row), limit: 30)
        let parts = cells.enumerated().compactMap { column, cell -> String? in
            guard !cell.isEmpty else { return nil }
            return "\(content.spokenTitle(ofColumn: column)): \(content.table.firstLine(of: cell, limit: 200).text)"
        }
        return (["Line \(content.line(ofRow: row))"] + parts).joined(separator: ". ")
    }
}

/// A row for VoiceOver.
nonisolated final class TableRowElement: NSAccessibilityElement {
    private let row: Int
    private weak var body: TableBody?

    init(row: Int, body: TableBody) {
        self.row = row
        self.body = body
        super.init()
        setAccessibilityRole(.row)
        setAccessibilitySubrole(.tableRow)
        setAccessibilityParent(body)
    }

    /// AppKit asks on the main thread, but doesn't say so.
    private func ask<Answer: Sendable>(_ question: @MainActor (TableBody, Int) -> Answer) -> Answer? {
        let body = body, row = row
        return MainActor.assumeIsolated { body.map { question($0, row) } }
    }

    override func accessibilityIndex() -> Int { row }
    override func accessibilityLabel() -> String? { ask { body, row in body.spoken(row: row) } }
    override func isAccessibilitySelected() -> Bool { ask { body, row in body.selection.contains(row) } ?? false }
    override func setAccessibilitySelected(_ selected: Bool) {
        _ = ask { body, row in if selected { body.select([row]) } }
    }
    override func accessibilityFrame() -> NSRect {
        ask { body, row in
            let frame = body.frame(ofRow: row).intersection(body.visibleRect)
            return body.window?.convertToScreen(body.convert(frame, to: nil)) ?? .zero
        } ?? .zero
    }
}
