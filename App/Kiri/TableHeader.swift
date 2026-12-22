import AppKit
import CoreText
import KiriKit

/// The header of a table (`TableView`): the name of each column. A click
/// sorts by the column, a drag on its right edge makes it wider or
/// narrower, and a double-click there makes it as wide as its widest cell.
final class TableHeader: NSView, NSViewToolTipOwner {
    weak var table: TableView?
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed: Int? { didSet { if pressed != oldValue { needsDisplay = true } } }
    /// The column whose edge is dragged, and where the drag began.
    private var resizing: (column: Int, x: CGFloat, width: CGFloat)?

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Header")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    // MARK: Places

    /// From this view to the rows' coordinates.
    private var offset: CGFloat {
        guard let table else { return 0 }
        return table.scroll.contentView.bounds.minX - table.scroll.frame.minX
    }

    private var left: CGFloat { table?.scroll.frame.minX ?? 0 }

    private var columnsInSight: Range<Int> { table?.columns(from: left + offset, to: bounds.width + offset) ?? 0..<0 }

    /// The frame of `column` in this view.
    func frame(ofColumn column: Int) -> NSRect {
        guard let table, table.edges.count > column + 1 else { return .zero }
        return NSRect(x: table.edges[column] - offset, y: 0, width: table.width(ofColumn: column), height: bounds.height)
    }

    private func column(at point: NSPoint) -> Int? {
        point.x >= left && bounds.contains(point) ? table?.column(at: point.x + offset) : nil
    }

    /// How near the edge of a column a press takes hold of it.
    private static let reach: CGFloat = 4

    /// The column whose right edge is at `point`.
    private func edge(at point: NSPoint) -> Int? {
        guard point.x >= left, bounds.contains(point) else { return nil }
        return columnsInSight.first { abs(frame(ofColumn: $0).maxX - point.x) <= Self.reach }
    }

    func scrolled() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        updateHover()
    }

    override func resetCursorRects() {
        for column in columnsInSight {
            let x = frame(ofColumn: column).maxX
            guard x >= left else { continue }
            addCursorRect(NSRect(x: x - Self.reach, y: 0, width: 2 * Self.reach, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let table, let context = NSGraphicsContext.current?.cgContext else { return }
        let style = table.style, scale = style.scale
        let pixel = 1 / max(1, window?.backingScaleFactor ?? 2)
        NSColor.honey(Honey.currentLine).setFill()
        bounds.fill()
        context.saveGState()
        context.clip(to: CGRect(x: left, y: 0, width: max(0, bounds.width - left), height: bounds.height))
        let padding = TableMeasure.padding * scale
        for column in columnsInSight {
            let frame = frame(ofColumn: column)
            if column == pressed || column == hovered, resizing == nil {
                NSColor.honey(column == pressed ? Honey.surface3 : Honey.surface2).setFill()
                frame.fill()
            }
            NSColor.honey(Honey.line).setFill()
            NSRect(x: frame.maxX - pixel, y: 0, width: pixel, height: bounds.height).fill()
            guard let content = table.content, content.formats.indices.contains(column) else { continue }
            let sort = table.sort?.column == column ? table.sort : nil
            let ink = NSColor.honey(sort != nil ? Honey.accentInk : Honey.fg)
            let arrow = sort == nil ? 0 : TableMeasure.arrow * scale
            let isNumeric = content.formats[column].isNumeric
            let (line, width) = title(content.title(ofColumn: column), room: frame.width - 2 * padding - arrow, font: style.headerFont)
            // Over the cells: the arrow is on the inner side of the title,
            // which stays where it is when the arrow comes.
            let x = isNumeric ? frame.maxX - padding - width : frame.minX + padding
            ink.setFill()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            let height = style.headerFont.ascender - style.headerFont.descender
            context.textPosition = CGPoint(x: x, y: ((bounds.height - height) / 2 + style.headerFont.ascender).rounded())
            CTLineDraw(line, context)
            if let sort {
                let center = isNumeric ? x - arrow / 2 - scale : x + width + arrow / 2 + scale
                draw(arrowUp: sort.ascending, at: NSPoint(x: center, y: bounds.midY), scale: scale, ink)
            }
        }
        context.restoreGState()
        NSColor.honey(Honey.line).setFill()
        NSRect(x: 0, y: bounds.height - pixel, width: bounds.width, height: pixel).fill()
    }

    private func title(_ text: String, room: CGFloat, font: NSFont) -> (CTLine, CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font,
                                                         NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        guard width > room else { return (line, width) }
        let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        guard let short = CTLineCreateTruncatedLine(line, Double(max(0, room)), .end, dots) else { return (dots, 0) }
        return (short, CGFloat(CTLineGetTypographicBounds(short, nil, nil, nil)))
    }

    private func draw(arrowUp up: Bool, at center: NSPoint, scale: CGFloat, _ ink: NSColor) {
        let wide = 3.5 * scale, high = (up ? 2 : -2) * scale
        let path = NSBezierPath()
        path.move(to: NSPoint(x: center.x - wide, y: center.y + high))
        path.line(to: NSPoint(x: center.x, y: center.y - high))
        path.line(to: NSPoint(x: center.x + wide, y: center.y + high))
        path.lineWidth = 1.8 * scale
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        ink.setStroke()
        path.stroke()
    }

    // MARK: The pointer

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverArea.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    private var pointerIsIn = false

    private func updateHover() {
        guard pointerIsIn, let window else { hovered = nil; return }
        hovered = column(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        pointerIsIn = true
        updateHover()
        updateToolTips()
    }
    override func mouseExited(with event: NSEvent) {
        pointerIsIn = false
        hovered = nil
    }
    override func mouseMoved(with event: NSEvent) { updateHover() }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let column = edge(at: point), let table {
            if event.clickCount == 2 {
                table.owner?.fit(column)
            } else {
                resizing = (column, point.x, table.width(ofColumn: column))
            }
            return
        }
        pressed = column(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let resizing, let table {
            table.setWidth((resizing.width + point.x - resizing.x) / table.style.scale, ofColumn: resizing.column)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressed = nil
            resizing = nil
            updateToolTips()
        }
        guard let pressed, column(at: convert(event.locationInWindow, from: nil)) == pressed else { return }
        table?.owner?.sortClicked(pressed)
    }

    override func scrollWheel(with event: NSEvent) { table?.scroll.scrollWheel(with: event) }

    /// The names that don't show whole have tooltips.
    private func updateToolTips() {
        removeAllToolTips()
        guard let table, let content = table.content else { return }
        let padding = TableMeasure.padding * table.style.scale
        for column in columnsInSight {
            let frame = frame(ofColumn: column).intersection(NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height))
            let width = (content.title(ofColumn: column) as NSString).size(withAttributes: [.font: table.style.headerFont]).width
            if !frame.isEmpty, width > table.width(ofColumn: column) - 2 * padding { addToolTip(frame, owner: self, userData: nil) }
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        column(at: point).flatMap { table?.content?.title(ofColumn: $0) } ?? ""
    }

    // MARK: Accessibility

    private var columnElements: [Int: TableColumnElement] = [:]

    override func accessibilityChildren() -> [Any]? {
        columnsInSight.map { column in
            let element = columnElements[column] ?? TableColumnElement(column: column, header: self)
            columnElements[column] = element
            return element
        }
    }

    /// "Sorted ascending", for VoiceOver.
    func spokenSort(ofColumn column: Int) -> String {
        guard let sort = table?.sort, sort.column == column else { return "Not sorted" }
        return sort.ascending ? "Sorted ascending" : "Sorted descending"
    }

    /// VoiceOver says what the rows are sorted by now.
    func sortChanged() {
        guard let table, let window else { return }
        let text = table.sort.flatMap { sort in
            table.content.map { "\(spokenSort(ofColumn: sort.column)) by \($0.spokenTitle(ofColumn: sort.column))" }
        } ?? "In the order of the file"
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// A column's header for VoiceOver: a button that sorts.
nonisolated final class TableColumnElement: NSAccessibilityElement {
    private let column: Int
    private weak var header: TableHeader?

    init(column: Int, header: TableHeader) {
        self.column = column
        self.header = header
        super.init()
        setAccessibilityRole(.button)
        setAccessibilitySubrole(.sortButton)
        setAccessibilityParent(header)
        setAccessibilityHelp("Sorts the rows by this column")
    }

    /// AppKit asks on the main thread, but doesn't say so.
    private func ask<Answer: Sendable>(_ question: @MainActor (TableHeader, Int) -> Answer) -> Answer? {
        let header = header, column = column
        return MainActor.assumeIsolated { header.map { question($0, column) } }
    }

    override func accessibilityLabel() -> String? {
        ask { header, column in header.table?.content?.spokenTitle(ofColumn: column) ?? "" }
    }
    override func accessibilityValue() -> Any? {
        let text: String? = ask { header, column in header.spokenSort(ofColumn: column) }
        return text
    }
    override func accessibilitySortDirection() -> NSAccessibilitySortDirection {
        ask { header, column in
            guard let sort = header.table?.sort, sort.column == column else { return .unknown }
            return sort.ascending ? .ascending : .descending
        } ?? .unknown
    }
    override func accessibilityPerformPress() -> Bool {
        ask { header, column in
            header.table?.owner?.sortClicked(column)
            return true
        } ?? false
    }
    override func accessibilityFrame() -> NSRect {
        ask { header, column in
            let frame = header.frame(ofColumn: column).intersection(header.bounds)
            return header.window?.convertToScreen(header.convert(frame, to: nil)) ?? .zero
        } ?? .zero
    }
}

/// The line of the file that each row starts on, to the left of the rows.
/// A click on a number selects its row.
final class TableLineNumbers: NSView {
    weak var table: TableView?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let table, let content = table.content else { return }
        let style = table.style, top = table.scroll.contentView.bounds.minY
        let first = max(0, Int(top / style.rowHeight))
        let end = min(content.rowCount, Int(ceil((top + bounds.height) / style.rowHeight)))
        let selection = table.body.selection
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // (A view draws outside its bounds unless it is told not to: the
        // first number would go up over the header.)
        context.clip(to: bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for row in first..<max(first, end) {
            let color = NSColor.honey(selection.contains(row) ? Honey.fg : Honey.gutter)
            let text = NSAttributedString(string: String(content.line(ofRow: row)), attributes: [.font: style.numberFont, .foregroundColor: color])
            let line = CTLineCreateWithAttributedString(text)
            // On the baseline of the row's cells.
            context.textPosition = CGPoint(x: bounds.width - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - 12,
                                           y: CGFloat(row) * style.rowHeight - top + style.baseline)
            CTLineDraw(line, context)
        }
    }

    override func mouseDown(with event: NSEvent) { table?.body.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { table?.body.mouseDragged(with: event) }
    override func menu(for event: NSEvent) -> NSMenu? { table?.body.menu(for: event) }
    override func scrollWheel(with event: NSEvent) { table?.scroll.scrollWheel(with: event) }
}
