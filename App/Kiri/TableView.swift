import AppKit
import CoreText
import KiriKit
import SwiftUI

/// The table of a CSV tab (`TablePreview`): the rows in a scroll view, with
/// the header over them (`TableHeader`) and the line numbers to their left
/// (`TableLineNumbers`), which stay in view.
///
/// The cells are drawn, not views: only those in sight, so a table of any
/// size opens and scrolls at the same speed. (An NSTableView with 1,000
/// columns doesn't open in minutes.) Nothing of it animates.
final class TableView: NSView, ZoomTarget {
    let scroll = TableScrollView()
    let body = TableBody()
    let header = TableHeader()
    let numbers = TableLineNumbers()
    weak var owner: TablePreview?

    private(set) var content: TableContent?
    /// The sort and the filters asked for: the header shows them at once,
    /// the rows once that is done (`content.arrangement`).
    private(set) var asked = TableArrangement()
    var sort: TableSort? { asked.sort }

    /// Room for the status bar that floats over the last rows.
    static let statusRoom: CGFloat = 44

    init() {
        super.init(frame: .zero)
        body.table = self
        header.table = self
        numbers.table = self
        scroll.documentView = body
        scroll.onScroll = { [weak self] in self?.owner?.tab?.model.statusRest.activity() }
        setBottomRoom(Self.statusRoom)
        addSubview(scroll)
        addSubview(numbers)
        addSubview(header)
        scroll.contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        center.addObserver(self, selector: #selector(colorsChanged), name: .honeyThemeDidChange, object: nil)
        center.addObserver(self, selector: #selector(typefaceChanged), name: .honeyTypefaceDidChange, object: nil)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Table")
        registerForDraggedTypes(FileDrop.types)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    // MARK: Content

    /// Another text, or the same one read another way. The place stays.
    func show(_ new: TableContent, asked: TableArrangement) {
        content = new
        self.asked = asked
        place = nil
        updateEdges()
        needsLayout = true
        layoutSubtreeIfNeeded()
        body.contentChanged()
        showNoRows()
        filterPanel?.contentChanged()
        redraw()
    }

    /// The same table with another sort or other filters. What is selected
    /// and still shows stays selected. After a sort the place stays as far
    /// from the top; after a filter its row stays, or the nearest one.
    func rearrange(_ new: TableContent) {
        guard let old = content else { return }
        let selected = IndexSet(body.selection.map { old.record(ofRow: $0) })
        let filters = old.arrangement.filters != new.arrangement.filters
        let kept = filters ? placeToKeep(in: old) : nil
        content = new
        if filters {
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        body.rowsChanged(selection: selected.isEmpty ? [] : new.rows(ofRecords: selected), count: filters)
        if let kept {
            let clip = scroll.contentView.bounds
            scrollTo(y: CGFloat(new.row(ofRecord: kept.record)) * style.rowHeight + kept.offset, x: clip.minX)
            place = Place(record: kept.record, offset: kept.offset, y: scroll.contentView.bounds.minY)
        } else {
            place = nil
        }
        showNoRows()
        redraw()
    }

    /// The record at the top before the first filter of a row of them, and
    /// where the rows came to rest for it. Until the person scrolls, each
    /// filter starts from there, and without a filter it is back at the top.
    private struct Place {
        var record: Int
        var offset: CGFloat
        var y: CGFloat
    }
    private var place: Place?

    private func placeToKeep(in old: TableContent) -> Place {
        let y = scroll.contentView.bounds.minY
        if let place, old.rowCount == 0 || abs(place.y - y) < 0.5 { return place }
        let row = topRow
        return Place(record: old.rowCount == 0 ? 0 : old.record(ofRow: row), offset: y - CGFloat(row) * style.rowHeight, y: y)
    }

    func setAsked(_ new: TableArrangement) {
        let old = asked
        asked = new
        header.needsDisplay = true
        if old.sort != new.sort { header.sortChanged() }
    }

    /// Said by VoiceOver, once the changes stop for a moment.
    func announceSoon(_ text: String) {
        announcing?.invalidate()
        announcing = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.announce(text) }
        }
    }
    private var announcing: Timer?

    func announce(_ text: String) {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Filters

    /// Made the first time that it opens.
    private(set) var filterPanel: TableFilterPanel?

    /// Opens the filter panel of `column`, or closes it if it is that one.
    func toggleFilterPanel(ofColumn column: Int) {
        let panel = filterPanel ?? TableFilterPanel(table: self)
        filterPanel = panel
        if panel.column == column { panel.close() } else { panel.open(column) }
    }

    func closeFilterPanel() { filterPanel?.close() }

    /// Says why the table is empty when no row passes the filters.
    private var noRows: NSHostingView<TableNoRows>?

    private func showNoRows() {
        guard let content, content.isFiltered, content.rowCount == 0 else {
            noRows?.removeFromSuperview()
            noRows = nil
            return
        }
        guard noRows == nil else { return }
        let view = NSHostingView(rootView: TableNoRows { [weak self] in self?.owner?.clearFilters() })
        addSubview(view, positioned: .below, relativeTo: header)
        noRows = view
        needsLayout = true
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if new == nil { closeFilterPanel() }
    }

    private func redraw() {
        body.needsDisplay = true
        header.needsDisplay = true
        numbers.needsDisplay = true
        body.updateToolTipsSoon()
    }

    @objc private func colorsChanged() { redraw() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    // MARK: Size and font

    /// The fonts and sizes at the editor's text size.
    struct Style {
        let family: String
        let scale: CGFloat
        let cellFont: NSFont
        let headerFont: NSFont
        let numberFont: NSFont
        let rowHeight: CGFloat
        let headerHeight: CGFloat
        /// From the top of a row to the baseline of its text.
        let baseline: CGFloat
        let advance: CGFloat

        init(family: String, scale: CGFloat) {
            self.family = family
            self.scale = scale
            cellFont = EditorFont.font(family, size: Honey.editorFontSize * scale)
            headerFont = .honey(size: Honey.editorFontSize * scale, weight: .bold)
            numberFont = EditorFont.gutterFont(family, size: max(9, 11 * scale))
            let text = cellFont.ascender - cellFont.descender
            rowHeight = ceil(text * 1.18 + 7 * scale)
            headerHeight = ceil((headerFont.ascender - headerFont.descender) + 12 * scale)
            baseline = ((rowHeight - text) / 2 + cellFont.ascender).rounded()
            advance = ("0" as NSString).size(withAttributes: [.font: cellFont]).width
        }
    }

    private(set) var style = Style(family: "", scale: 1)

    /// Measures at the text size of 100%, in the font that shows.
    var measure: TableMeasure {
        TableMeasure(cellFont: EditorFont.font(style.family, size: Honey.editorFontSize),
                     headerFont: .honey(size: Honey.editorFontSize, weight: .bold))
    }

    func setStyle(family: String, scale: CGFloat) {
        guard family != style.family || scale != style.scale else { return }
        makeStyle(family: family, scale: scale)
    }

    /// The header is in the interface's font.
    @objc private func typefaceChanged() { makeStyle(family: style.family, scale: style.scale) }

    /// The top row and the left column stay where they are.
    private func makeStyle(family: String, scale: CGFloat) {
        let top = topRow, x = scroll.contentView.bounds.minX / style.scale
        style = Style(family: family, scale: scale)
        updateEdges()
        needsLayout = true
        layoutSubtreeIfNeeded()
        body.styleChanged()
        scrollTo(row: top, x: x * scale)
        redraw()
    }

    /// The widths that the person gave columns, at the text size of 100%.
    private var ownWidths: [Int: CGFloat] = [:]
    /// Where each column starts, and at the end where the last one ends.
    private(set) var edges: [CGFloat] = [0]

    private func updateEdges() {
        var x: CGFloat = 0
        var out: [CGFloat] = [0]
        for (i, width) in (content?.widths ?? []).enumerated() {
            x += ceil((ownWidths[i] ?? width) * style.scale)
            out.append(x)
        }
        edges = out
    }

    /// `width` is at the text size of 100%.
    func setWidth(_ width: CGFloat, ofColumn column: Int) {
        ownWidths[column] = max(TableMeasure.narrowest, width)
        updateEdges()
        body.widthsChanged()
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.invalidateCursorRects(for: header)
        redraw()
    }

    func forgetWidths() { ownWidths = [:] }

    func width(ofColumn column: Int) -> CGFloat { edges[column + 1] - edges[column] }

    /// The column at `x` of the rows, or nil past the last one.
    func column(at x: CGFloat) -> Int? {
        guard x >= 0, let last = edges.last, x < last else { return nil }
        var low = 0, high = edges.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if edges[middle] <= x { low = middle } else { high = middle }
        }
        return low
    }

    /// The columns between two places of the rows.
    func columns(from left: CGFloat, to right: CGFloat) -> Range<Int> {
        guard let first = column(at: max(0, left)) else { return 0..<0 }
        return first..<((column(at: max(0, right)) ?? edges.count - 2) + 1)
    }

    // MARK: Layout

    var numbersWidth: CGFloat {
        let last = content.map { $0.table.recordCount > 0 ? $0.table.line(ofRecord: $0.table.recordCount - 1) + 1 : 1 } ?? 1
        let digits = max(3, String(last).count)
        return ceil((String(repeating: "8", count: digits) as NSString).size(withAttributes: [.font: style.numberFont]).width) + 22
    }

    override func layout() {
        super.layout()
        let top = style.headerHeight, left = numbersWidth
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        numbers.frame = NSRect(x: 0, y: top, width: left, height: max(0, bounds.height - top))
        let frame = NSRect(x: left, y: top, width: max(0, bounds.width - left), height: max(0, bounds.height - top))
        if scroll.frame != frame { scroll.frame = frame }
        // The rows' view fills the room under them: a click there is on it.
        let clip = scroll.contentView.bounds.size, insets = scroll.contentInsets
        let size = NSSize(width: max(edges.last ?? 0, clip.width),
                          height: max(CGFloat(content?.rowCount ?? 0) * style.rowHeight, clip.height - insets.bottom))
        if body.frame.size != size { body.setFrameSize(size) }
        if let noRows {
            let size = noRows.fittingSize
            noRows.frame = NSRect(x: bounds.midX - size.width / 2, y: frame.minY + max(16, (frame.height - insets.bottom - size.height) / 2),
                                  width: size.width, height: size.height)
        }
        scrolled()
    }

    func setBottomRoom(_ room: CGFloat) {
        guard scroll.contentInsets.bottom != room else { return }
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: room, right: 0)
        needsLayout = true
    }

    // MARK: The place

    @objc private func scrolled() {
        header.scrolled()
        filterPanel?.place()
        numbers.needsDisplay = true
        body.updateToolTipsSoon()
    }

    /// The row at the top.
    var topRow: Int {
        guard let content, content.rowCount > 0 else { return 0 }
        return min(max(0, Int((scroll.contentView.bounds.minY / style.rowHeight).rounded())), content.rowCount - 1)
    }

    /// The line of the file at the top (1-based). At the very top of a
    /// table in the order of the file that is the header's.
    var topLine: Int {
        guard let content else { return 1 }
        // (No row passes the filters: where the table was before them.)
        guard content.rowCount > 0 else { return place.map { content.table.line(ofRecord: $0.record) + 1 } ?? 1 }
        let row = topRow
        return row == 0 && content.record(ofRow: 0) == content.firstRecord && content.arrangement.sort == nil ? 1 : content.line(ofRow: row)
    }

    /// Puts the row that has `line` of the file (1-based) at the top.
    func scroll(toLine line: Int) {
        guard let content, content.rowCount > 0 else { return }
        layoutSubtreeIfNeeded()
        scrollTo(row: content.row(ofRecord: content.table.record(atLine: line - 1)), x: scroll.contentView.bounds.minX)
    }

    func scrollTo(row: Int, x: CGFloat) { scrollTo(y: CGFloat(row) * style.rowHeight, x: x) }

    /// Brings `column` in sight.
    func reveal(column: Int) {
        let clip = scroll.contentView.bounds
        guard edges.indices.contains(column + 1) else { return }
        if edges[column] < clip.minX || width(ofColumn: column) > clip.width {
            scrollTo(y: clip.minY, x: edges[column])
        } else if edges[column + 1] > clip.maxX {
            scrollTo(y: clip.minY, x: edges[column + 1] - clip.width)
        }
    }

    private func scrollTo(y: CGFloat, x: CGFloat) {
        let clip = scroll.contentView
        let wanted = NSRect(origin: NSPoint(x: x, y: y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: The pointer, and files that are dropped

    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }

    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerArea.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        owner?.tab?.model.statusRest.pointerMoved(to: NSPoint(x: point.x, y: bounds.height - point.y), in: bounds.size)
    }

    // The window knows which side of the editors files are over.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (window as? DocumentNSWindow)?.draggingEntered(sender) ?? FileDrop.operation(sender)
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (window as? DocumentNSWindow)?.draggingUpdated(sender) ?? FileDrop.operation(sender)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { (window as? DocumentNSWindow)?.draggingExited(sender) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !FileDrop.operation(sender).isEmpty }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        (window as? DocumentNSWindow)?.performDragOperation(sender) ?? false
    }
}

/// The scroll view of the rows: it says when the person scrolls.
final class TableScrollView: NSScrollView {
    var onScroll: (() -> Void)?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrolled), name: NSScrollView.didLiveScrollNotification,
                                               object: self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    @objc private func liveScrolled() { onScroll?() }

    // (With this override the scroll view scrolls on the main thread, and
    // the header and the line numbers move in the same frame as the rows.)
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        onScroll?()
    }
}
