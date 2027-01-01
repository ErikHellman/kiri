import AppKit
import CoreText
import KiriKit

/// The header of a table (`TableView`): the name of each column. A click
/// sorts by the column, a drag on its right edge makes it wider or
/// narrower, and a double-click there makes it as wide as its widest cell.
/// The button at its right end opens the column's filter
/// (`TableFilterPanel`). With the keyboard here (⌥↓ from the rows), ← and →
/// go from button to button.
final class TableHeader: NSView, NSViewToolTipOwner {
    weak var table: TableView?
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed: Int? { didSet { if pressed != oldValue { needsDisplay = true } } }
    /// The columns whose filter button the pointer is on, or presses.
    private var hoveredButton: Int? { didSet { if hoveredButton != oldValue { needsDisplay = true } } }
    private var pressedButton: Int? { didSet { if pressedButton != oldValue { needsDisplay = true } } }
    /// The column whose button has the keyboard, or had it last.
    private(set) var current = 0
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

    /// The filter button of `column`.
    func button(ofColumn column: Int) -> NSRect {
        let frame = frame(ofColumn: column), scale = table?.style.scale ?? 1, side = TableMeasure.button * scale
        return NSRect(x: frame.maxX - TableMeasure.buttonInset * scale - side, y: ((frame.height - side) / 2).rounded(), width: side, height: side)
    }

    /// The column whose filter button is at `point`: as high as the header.
    func buttonColumn(at point: NSPoint) -> Int? {
        guard let column = column(at: point) else { return nil }
        let button = button(ofColumn: column)
        return point.x >= button.minX && point.x <= button.maxX ? column : nil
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
            let name = content.title(ofColumn: column)
            let isAtRight = content.formats[column].isNumeric || TextDirection.isRightToLeft(name) == true
            let button = button(ofColumn: column), end = button.minX - TableMeasure.buttonGap * scale
            let (line, width) = title(name, room: end - frame.minX - padding - arrow, font: style.headerFont)
            // On the side of the cells: the arrow is on the inner side of
            // the title, which stays where it is when the arrow comes.
            let x = isAtRight ? end - width : frame.minX + padding
            ink.setFill()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            let height = style.headerFont.ascender - style.headerFont.descender
            context.textPosition = CGPoint(x: x, y: ((bounds.height - height) / 2 + style.headerFont.ascender).rounded())
            CTLineDraw(line, context)
            if let sort {
                let center = isAtRight ? x - arrow / 2 - scale : x + width + arrow / 2 + scale
                draw(arrowUp: sort.ascending, at: NSPoint(x: center, y: bounds.midY), scale: scale, ink)
            }
            draw(button: button, ofColumn: column, scale: scale)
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

    /// Three lines, each shorter than the one above: quiet at rest, on a
    /// fill under the pointer, and on a filled amber square while the
    /// column is filtered.
    private func draw(button: NSRect, ofColumn column: Int, scale: CGFloat) {
        let isFiltered = table?.asked.filters[column] != nil
        let isActive = column == hoveredButton || column == pressedButton || column == table?.filterPanel?.column
        let shape = NSBezierPath(roundedRect: button.insetBy(dx: scale, dy: scale), xRadius: 5 * scale, yRadius: 5 * scale)
        if isFiltered || isActive {
            NSColor.honey(isFiltered ? Honey.accent : Honey.surface3).setFill()
            shape.fill()
        }
        NSColor.honey(isFiltered ? Honey.accentFg : isActive || column == hovered ? Honey.fg : Honey.fgMuted).setStroke()
        for (i, wide) in [4.5, 2.75, 1].enumerated() {
            let path = NSBezierPath(), y = button.midY + CGFloat(i - 1) * 3.25 * scale
            path.move(to: NSPoint(x: button.midX - wide * scale, y: y))
            path.line(to: NSPoint(x: button.midX + wide * scale, y: y))
            path.lineWidth = 1.5 * scale
            path.lineCapStyle = .round
            path.stroke()
        }
        if hasKeyboard, column == current {
            NSColor.honey(Honey.focus).setStroke()
            let ring = NSBezierPath(roundedRect: button.insetBy(dx: 0.5, dy: 0.5), xRadius: 6 * scale, yRadius: 6 * scale)
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    // MARK: The keyboard

    private var hasKeyboard: Bool { window?.firstResponder === self }

    // (A click in the header leaves the keyboard where it is.)
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled && super.canBecomeKeyView }

    /// ⌥↓ in the rows: to the button that had it last, if it is in sight,
    /// or else the first one.
    func takeKeyboard() {
        guard let content = table?.content, content.columnCount > 0 else { return }
        window?.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        let whole = columnsInSight.filter { frame(ofColumn: $0).minX >= left - 0.5 }
        if !whole.contains(current) { current = whole.first ?? columnsInSight.first ?? 0 }
        needsDisplay = true
        NSAccessibility.post(element: filterElement(ofColumn: current), notification: .focusedUIElementChanged)
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let table, event.modifierFlags.isDisjoint(with: [.command, .control]) else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .leftArrow: go(to: current - 1)
        case .rightArrow: go(to: current + 1)
        case .downArrow, .carriageReturn, .enter: table.toggleFilterPanel(ofColumn: current)
        case .upArrow, .tab, .backTab: window?.makeFirstResponder(table.body)
        default:
            switch event.charactersIgnoringModifiers {
            case " ": table.toggleFilterPanel(ofColumn: current)
            case "\u{1B}": cancelOperation(nil)
            default: super.keyDown(with: event)
            }
        }
    }

    // (The window can send this for Escape without a key press.)
    override func cancelOperation(_ sender: Any?) {
        guard let table else { return }
        window?.makeFirstResponder(table.body)
    }

    private func go(to column: Int) {
        guard let table, let content = table.content, (0..<content.columnCount).contains(column) else { return }
        current = column
        table.reveal(column: column)
        needsDisplay = true
        NSAccessibility.post(element: filterElement(ofColumn: column), notification: .focusedUIElementChanged)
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
        guard pointerIsIn, let window else {
            hovered = nil
            hoveredButton = nil
            return
        }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hovered = column(at: point)
        hoveredButton = buttonColumn(at: point)
    }

    override func mouseEntered(with event: NSEvent) {
        pointerIsIn = true
        updateHover()
        updateToolTips()
    }
    override func mouseExited(with event: NSEvent) {
        pointerIsIn = false
        updateHover()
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
        pressedButton = buttonColumn(at: point)
        guard pressedButton == nil else { return }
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
            pressedButton = nil
            resizing = nil
            updateToolTips()
        }
        if let pressedButton {
            if buttonColumn(at: convert(event.locationInWindow, from: nil)) == pressedButton { table?.toggleFilterPanel(ofColumn: pressedButton) }
            return
        }
        guard let pressed, column(at: convert(event.locationInWindow, from: nil)) == pressed else { return }
        table?.owner?.sortClicked(pressed)
    }

    override func scrollWheel(with event: NSEvent) { table?.scroll.scrollWheel(with: event) }

    /// The filter buttons, and the names that don't show whole, have tooltips.
    private func updateToolTips() {
        removeAllToolTips()
        guard let table, let content = table.content else { return }
        let padding = TableMeasure.padding * table.style.scale, seen = NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height)
        for column in columnsInSight {
            let button = button(ofColumn: column), whole = frame(ofColumn: column)
            var name = whole
            name.size.width = max(0, button.minX - whole.minX)
            let width = (content.title(ofColumn: column) as NSString).size(withAttributes: [.font: table.style.headerFont]).width
            if width > name.width - padding, name.intersects(seen) { addToolTip(name.intersection(seen), owner: self, userData: nil) }
            if button.intersects(seen) { addToolTip(button.intersection(seen), owner: self, userData: nil) }
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        if let column = buttonColumn(at: point) { return spokenFilter(ofColumn: column) }
        return column(at: point).flatMap { table?.content?.title(ofColumn: $0) } ?? ""
    }

    // MARK: Accessibility

    private var columnElements: [Int: TableColumnElement] = [:]

    private var filterElements: [Int: TableFilterElement] = [:]

    /// The header of each column and its filter button, from left to right.
    override func accessibilityChildren() -> [Any]? {
        columnsInSight.flatMap { column -> [Any] in
            let element = columnElements[column] ?? TableColumnElement(column: column, header: self)
            columnElements[column] = element
            return [element, filterElement(ofColumn: column)]
        }
    }

    private func filterElement(ofColumn column: Int) -> TableFilterElement {
        let element = filterElements[column] ?? TableFilterElement(column: column, header: self)
        filterElements[column] = element
        return element
    }

    // (AppKit asks on the main thread, but doesn't say so.)
    nonisolated override var accessibilityFocusedUIElement: Any? {
        nonisolated(unsafe) var focused: Any?
        MainActor.assumeIsolated { focused = hasKeyboard ? filterElement(ofColumn: current) : self }
        return focused
    }

    func isFiltered(_ column: Int) -> Bool { table?.asked.filters[column] != nil }

    /// "Sorted ascending, filtered", for VoiceOver.
    func spokenState(ofColumn column: Int) -> String {
        spokenSort(ofColumn: column) + (isFiltered(column) ? ", filtered" : "")
    }

    /// "Filter by City".
    func spokenFilter(ofColumn column: Int) -> String { "Filter by \(table?.content?.spokenTitle(ofColumn: column) ?? "")" }

    private func spokenSort(ofColumn column: Int) -> String {
        guard let sort = table?.sort, sort.column == column else { return "Not sorted" }
        return sort.ascending ? "Sorted ascending" : "Sorted descending"
    }

    /// VoiceOver says what the rows are sorted by now.
    func sortChanged() {
        guard let table else { return }
        let text = table.sort.flatMap { sort in
            table.content.map { "\(spokenSort(ofColumn: sort.column)) by \($0.spokenTitle(ofColumn: sort.column))" }
        } ?? "In the order of the file"
        table.announce(text)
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
        let text: String? = ask { header, column in header.spokenState(ofColumn: column) }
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

/// A column's filter button for VoiceOver.
nonisolated final class TableFilterElement: NSAccessibilityElement {
    private let column: Int
    private weak var header: TableHeader?

    init(column: Int, header: TableHeader) {
        self.column = column
        self.header = header
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(header)
        setAccessibilityHelp("Chooses the rows that show by what this column has")
    }

    /// AppKit asks on the main thread, but doesn't say so.
    private func ask<Answer: Sendable>(_ question: @MainActor (TableHeader, Int) -> Answer) -> Answer? {
        let header = header, column = column
        return MainActor.assumeIsolated { header.map { question($0, column) } }
    }

    override func accessibilityLabel() -> String? { ask { header, column in header.spokenFilter(ofColumn: column) } }
    override func accessibilityValue() -> Any? {
        let text: String? = ask { header, column in header.isFiltered(column) ? "Filtered" : "Not filtered" }
        return text
    }
    override func accessibilityPerformPress() -> Bool {
        ask { header, column in
            header.table?.toggleFilterPanel(ofColumn: column)
            return true
        } ?? false
    }
    override func accessibilityFrame() -> NSRect {
        ask { header, column in
            let frame = header.button(ofColumn: column).intersection(header.bounds)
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
