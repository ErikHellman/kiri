import AppKit
import CoreText
import KiriKit

// The bytes of a file (`KiriDocument.hex`): where each row starts, sixteen
// bytes in hex, and the same bytes as text. Like `LargeFileView` it keeps
// its own scroll position and reads only the rows that show, so a file of
// any size opens at once. Nothing animates.
//
// Reading and selecting always work. Typing and pasting put bytes over
// those that are there (the file never gets longer or shorter), once the
// person has let the file be edited (`KiriDocument.enableHexEditing`).

final class HexView: NSView, NSMenuItemValidation {
    private(set) var file: HexFile
    weak var model: EditorModel?
    weak var document: KiriDocument?

    // MARK: Looks

    private var font = EditorFont.font("", size: Honey.editorFontSize)
    private var gutterFont = EditorFont.gutterFont("", size: 11)
    private var lineHeight: CGFloat = 18
    /// The width of a character: everything stands in columns of it.
    private var cell: CGFloat = 8
    /// The glyphs of ASCII, and of the dot that stands for any other byte.
    private var glyphs: [CGGlyph] = []
    private static let topInset: CGFloat = 14
    private static let textInset: CGFloat = 10
    /// Room for the floating status bar under the last row.
    private static let bottomInset: CGFloat = 44

    // MARK: State

    /// The row at the top, with how far it has scrolled out of sight.
    private(set) var topRow: Double = 0
    private(set) var row = HexRow(bytes: 16)
    /// The selection goes from `anchor` to `caret`, both places between
    /// bytes. With nothing selected, `caret` is the byte that is typed over.
    private(set) var anchor = 0
    private(set) var caret = 0
    /// The keyboard is in the text column (Tab goes there and back).
    private(set) var inText = false
    /// The first digit of the byte at the caret has been typed.
    private var halfTyped = false

    private var matches: [Range<Int>] = []
    private var currentMatch: Range<Int>?
    /// The row that Go to Offset shows.
    private var markedByte: Int?

    private lazy var scroller = OverlayScroller(view: self, topInset: Self.topInset / 2, bottomInset: Self.bottomInset)
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init(file: HexFile) {
        self.file = file
        super.init(frame: .zero)
        setAccessibilityLabel("Bytes")
        setAccessibilityRole(.textArea)
        registerForDraggedTypes(FileDrop.types)
        applyFont(family: "", scale: 1)
        observers.append(NotificationCenter.default.addObserver(forName: .honeyThemeDidChange, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.needsDisplay = true }
        })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    /// The file was read again: it was saved, or something else changed it.
    func replaceFile(_ new: HexFile) {
        file = new
        halfTyped = false
        anchor = min(anchor, new.size)
        caret = min(caret, new.size)
        if anchor == caret { caret = min(caret, lastByte); anchor = caret }
        matches = []
        currentMatch = nil
        topRow = min(topRow, maxTop)
        needsDisplay = true
        caretMoved()
    }

    // MARK: Fonts and colors

    private var fontSetting: (family: String, scale: Double)?

    func applyFont(family: String, scale: Double) {
        if let fontSetting, fontSetting == (family, scale) { return }
        fontSetting = (family, scale)
        font = EditorFont.font(family, size: Honey.editorFontSize * scale)
        gutterFont = EditorFont.gutterFont(family, size: max(9, 11 * scale))
        lineHeight = ceil((font.ascender - font.descender + font.leading) * 1.18)
        // (Byte 127 has no sign of its own: its place is the dot's.)
        var characters = (0..<127).map { UInt16($0) } + [0xB7]
        glyphs = [CGGlyph](repeating: 0, count: characters.count)
        CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
        cell = ("0" as NSString).size(withAttributes: [.font: font]).width
        fitRow()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Geometry

    private var lastByte: Int { max(0, file.size - 1) }
    private var rowCount: Int { max(1, (file.size + row.bytes - 1) / row.bytes) }
    private var visibleRows: Double { max(1, Double((bounds.height - Self.topInset - Self.bottomInset) / lineHeight)) }
    /// The top row that shows the last one just above the status bar.
    private var maxTop: Double { max(0, Double(rowCount) - visibleRows) }

    private var offsetDigits: Int { HexText.columnWidth(size: file.size) }
    private var gutterWidth: CGFloat {
        let digit = ("0" as NSString).size(withAttributes: [.font: gutterFont]).width
        return ceil(digit * CGFloat(offsetDigits)) + 28
    }
    private var left: CGFloat { gutterWidth + Self.textInset }

    private func y(ofRow i: Int) -> CGFloat { Self.topInset + CGFloat(Double(i) - topRow) * lineHeight }

    /// How many bytes a row has for the width there is; the byte at the
    /// top stays there.
    private func fitRow() {
        guard bounds.width > 0 else { return }
        let new = HexRow(fitting: Double((bounds.width - left - 14) / cell))
        guard new != row else { return }
        let top = topRow * Double(row.bytes)
        row = new
        topRow = min(maxTop, top / Double(new.bytes))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitRow()
        topRow = min(topRow, maxTop)
    }

    private var scrollerPosition: OverlayScroller.Position { .init(top: topRow, maxTop: maxTop, visible: visibleRows) }

    private func setTop(_ value: Double) {
        let clamped = min(max(0, value), maxTop)
        guard clamped != topRow else { return }
        topRow = clamped
        needsDisplay = true
        scroller.show()
    }

    /// Where byte `i` is drawn, in hex or as text.
    private func cellRect(_ i: Int, text: Bool) -> CGRect {
        let column = i % row.bytes
        let x = CGFloat(text ? row.textColumn(column) : row.hexColumn(column))
        return CGRect(x: left + x * cell, y: y(ofRow: i / row.bytes), width: cell * (text ? 1 : 2), height: lineHeight)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let first = Int(topRow)
        let last = min(rowCount, first + Int(ceil(bounds.height / lineHeight)) + 2)
        guard first < last else { return }
        let range = (first * row.bytes)..<min(file.size, last * row.bytes)
        let bytes = file.bytes(range)
        let shown = range.lowerBound..<(range.lowerBound + bytes.count)
        drawBackgrounds(shown: shown, rows: first..<last)

        let changed = file.changes(in: shown)
        // One pass for each color: the glyphs of all the rows together.
        var plain = Glyphs(), quiet = Glyphs(), new = Glyphs()
        let baseline = (lineHeight - (font.ascender - font.descender)) / 2 + font.ascender
        for (k, byte) in bytes.enumerated() {
            let i = shown.lowerBound + k, column = i % row.bytes
            let y = y(ofRow: i / row.bytes) + baseline
            let hex = left + CGFloat(row.hexColumn(column)) * cell, text = left + CGFloat(row.textColumn(column)) * cell
            let high = glyph(HexText.digit(high: byte)), low = glyph(HexText.digit(low: byte))
            let printable = (0x20...0x7E).contains(byte)
            let sign = printable ? glyphs[Int(byte)] : glyphs[127]
            if changed.contains(i) {
                new.add(high, hex, y); new.add(low, hex + cell, y); new.add(sign, text, y)
            } else {
                if byte == 0 {
                    quiet.add(high, hex, y); quiet.add(low, hex + cell, y)
                } else {
                    plain.add(high, hex, y); plain.add(low, hex + cell, y)
                }
                if printable { plain.add(sign, text, y) } else { quiet.add(sign, text, y) }
            }
        }
        plain.draw(in: ctx, font: font, color: .honey(Honey.fg))
        quiet.draw(in: ctx, font: font, color: .honey(Honey.gutter))
        new.draw(in: ctx, font: font, color: .honey(Honey.accentInk))

        // Where each row starts.
        let muted: [NSAttributedString.Key: Any] = [.font: gutterFont, .foregroundColor: NSColor.honey(Honey.gutter)]
        let current: [NSAttributedString.Key: Any] = [.font: gutterFont, .foregroundColor: NSColor.honey(Honey.fg)]
        for i in first..<last {
            let s = HexText.column(i * row.bytes, width: offsetDigits) as NSString
            s.draw(at: NSPoint(x: 14, y: y(ofRow: i) + baseline - gutterFont.ascender),
                   withAttributes: i == caret / row.bytes ? current : muted)
        }
        drawCaret(shown: shown)
        scroller.draw(scrollerPosition)
    }

    private func glyph(_ digit: UInt8) -> CGGlyph { glyphs[Int(digit)] }

    /// Glyphs of one color, and where they go (in this flipped view).
    private struct Glyphs {
        var glyphs: [CGGlyph] = []
        var places: [CGPoint] = []

        mutating func add(_ glyph: CGGlyph, _ x: CGFloat, _ y: CGFloat) {
            glyphs.append(glyph)
            places.append(CGPoint(x: x, y: -y))
        }

        func draw(in ctx: CGContext, font: NSFont, color: NSColor) {
            guard !glyphs.isEmpty else { return }
            ctx.saveGState()
            // Core Text draws upward from its baseline.
            ctx.textMatrix = .identity
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(color.cgColor)
            CTFontDrawGlyphs(font, glyphs, places, glyphs.count, ctx)
            ctx.restoreGState()
        }
    }

    /// The caret's row, the selection, the matches and the changed bytes.
    private func drawBackgrounds(shown: Range<Int>, rows: Range<Int>) {
        let marked = markedByte ?? (anchor == caret ? caret : nil)
        if let marked, rows.contains(marked / row.bytes) {
            NSColor.honey(markedByte == nil ? Honey.currentLine : Honey.accentSoft).setFill()
            CGRect(x: gutterWidth, y: y(ofRow: marked / row.bytes), width: bounds.width - gutterWidth, height: lineHeight).fill()
        }
        // (Under the selection: what was changed can be selected too.)
        for run in file.changes(in: shown).rangeView { fill(run, shown, Honey.accentSoft) }
        for match in matchesShown(in: shown) where match != currentMatch { fill(match, shown, Honey.accentSoft) }
        let selection = selectedBytes
        if !selection.isEmpty { fill(selection, shown, Honey.selection) }
        if let currentMatch { fill(currentMatch, shown, Honey.selection, outlined: true) }
    }

    private func matchesShown(in shown: Range<Int>) -> ArraySlice<Range<Int>> {
        var lo = 0, hi = matches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if matches[mid].upperBound <= shown.lowerBound { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        while end < matches.count, matches[end].lowerBound < shown.upperBound { end += 1 }
        return matches[lo..<end]
    }

    /// Fills the bytes of `range` that show, in both columns: a band in
    /// each row.
    private func fill(_ range: Range<Int>, _ shown: Range<Int>, _ token: Honey.Token, outlined: Bool = false) {
        let range = range.clamped(to: shown)
        guard !range.isEmpty else { return }
        NSColor.honey(token).setFill()
        var start = range.lowerBound
        while start < range.upperBound {
            let end = min(range.upperBound, (start / row.bytes + 1) * row.bytes)
            for text in [false, true] {
                let band = cellRect(start, text: text).union(cellRect(end - 1, text: text)).insetBy(dx: text ? 0 : -cell * 0.3, dy: 1)
                let path = NSBezierPath(roundedRect: band, xRadius: 3, yRadius: 3)
                path.fill()
                guard outlined else { continue }
                NSColor.honey(Honey.accent).setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
            start = end
        }
    }

    /// The byte that is typed over: a frame in the column with the
    /// keyboard, a line under the same byte in the other one. Half typed,
    /// the frame is around the digit that is next.
    private func drawCaret(shown: Range<Int>) {
        guard anchor == caret, shown.contains(caret) else { return }
        NSColor.honey(Honey.accent).setStroke()
        NSColor.honey(Honey.accent).setFill()
        var frame = cellRect(caret, text: inText).insetBy(dx: -1.5, dy: 1)
        if halfTyped, !inText {
            frame.origin.x += cell
            frame.size.width -= cell
        }
        let path = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
        path.lineWidth = window?.firstResponder === self ? 1.5 : 1
        path.stroke()
        let other = cellRect(caret, text: !inText)
        CGRect(x: other.minX, y: other.maxY - 2, width: other.width, height: 1.5).fill()
    }

    // MARK: Scrolling

    override func scrollWheel(with event: NSEvent) {
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * lineHeight * 3
        setTop(topRow - Double(dy / lineHeight))
        model?.statusRest.activity()
    }

    /// Brings byte `i` into sight: in the middle when it is far off.
    func reveal(_ i: Int) {
        let r = Double(i / row.bytes)
        if r < topRow || r + 1 > topRow + visibleRows {
            let near = r >= topRow - 2 && r <= topRow + visibleRows + 2
            setTop(near ? (r < topRow ? r : r + 1 - visibleRows) : r - visibleRows / 2)
        }
        needsDisplay = true
    }

    // MARK: The pointer

    private func hit(_ point: NSPoint) -> (byte: Int, inText: Bool, after: Bool) {
        let r = min(max(0, Int(floor(Double((point.y - Self.topInset) / lineHeight) + topRow))), rowCount - 1)
        let hit = row.hit(Double((point.x - left) / cell))
        let byte = r * row.bytes + hit.byte
        return byte > lastByte ? (lastByte, hit.inText, true) : (byte, hit.inText, hit.after)
    }

    /// The byte that was pressed on: a drag takes it along either way.
    private var pressed = 0

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let top = scroller.press(at: point, scrollerPosition) {
            setTop(top)
            return
        }
        let hit = hit(point)
        inText = hit.inText
        if event.modifierFlags.contains(.shift) {
            select(to: hit)
            return
        }
        pressed = hit.byte
        switch event.clickCount {
        case 1: setSelection(anchor: hit.byte, caret: hit.byte)
        // The row, as three clicks take a line.
        case 3:
            let start = hit.byte / row.bytes * row.bytes
            setSelection(anchor: start, caret: min(file.size, start + row.bytes))
        case 2: setSelection(anchor: hit.byte, caret: min(file.size, hit.byte + 1))
        default: break
        }
    }

    private func select(to hit: (byte: Int, inText: Bool, after: Bool)) {
        let end = hit.byte + (hit.after ? 1 : 0)
        if end > pressed {
            setSelection(anchor: pressed, caret: min(file.size, end))
        } else if hit.byte < pressed {
            setSelection(anchor: min(file.size, pressed + 1), caret: end)
        } else {
            setSelection(anchor: pressed, caret: pressed)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if scroller.isDragging {
            if let top = scroller.drag(to: point, scrollerPosition) { setTop(top) }
            return
        }
        // Past the top or the bottom, the bytes scroll along.
        if point.y < 0 { setTop(topRow - max(1, Double(-point.y / lineHeight))) }
        if point.y > bounds.height - Self.bottomInset / 2 { setTop(topRow + max(1, Double((point.y - bounds.height) / lineHeight))) }
        select(to: hit(point))
    }

    override func mouseUp(with event: NSEvent) { scroller.release() }

    override func resetCursorRects() {
        let track = scroller.track
        addCursorRect(CGRect(x: gutterWidth, y: 0, width: track.minX - gutterWidth, height: bounds.height), cursor: .iBeam)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy as Hex", action: #selector(copyAsHex(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy as Text", action: #selector(copyAsText(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        return menu
    }

    // MARK: Selection

    /// The selected bytes, empty at the caret when nothing is.
    var selectedBytes: Range<Int> { min(anchor, caret)..<max(anchor, caret) }

    func setSelection(anchor: Int, caret: Int) {
        halfTyped = false
        self.anchor = min(max(0, anchor), file.size)
        self.caret = min(max(0, caret), anchor == caret ? lastByte : file.size)
        if anchor == caret { self.anchor = self.caret; pressed = self.caret }
        document?.endHexTyping()
        needsDisplay = true
        caretMoved()
        model?.find.selectionChanged()
    }

    /// Selects `range` (a match, a symbol) and brings it into sight.
    func select(_ range: Range<Int>, caretOnly: Bool = false) {
        setSelection(anchor: range.lowerBound, caret: caretOnly ? range.lowerBound : range.upperBound)
        reveal(range.lowerBound)
    }

    private func caretMoved() {
        setAccessibilityValue(spokenCaret)
        document?.hexViewer?.publish()
    }

    /// "Offset 0x1F0, 48, H", or how much is selected.
    private var spokenCaret: String {
        let selection = selectedBytes
        guard selection.isEmpty else { return "\(selection.count) bytes selected, from offset \(HexText.offset(selection.lowerBound))" }
        guard let byte = file.bytes(caret..<(caret + 1)).first else { return "No bytes" }
        let sign = (0x21...0x7E).contains(byte) ? ", \(HexText.character(byte))" : ""
        return "Offset \(HexText.offset(caret)), \(HexText.string([byte]))\(sign)"
    }

    /// Where the view is: for Go to Offset to go back to.
    var place: (anchor: Int, caret: Int, top: Double) { (anchor, caret, topRow) }

    func restore(_ place: (anchor: Int, caret: Int, top: Double)) {
        setSelection(anchor: place.anchor, caret: place.caret)
        setTop(place.top)
    }

    /// The row Go to Offset is on.
    func mark(_ byte: Int?) {
        markedByte = byte
        if let byte { reveal(byte) }
        needsDisplay = true
    }

    func show(matches: [Range<Int>], current: Range<Int>?) {
        self.matches = matches
        currentMatch = current
        needsDisplay = true
    }

    // MARK: Editing

    /// The bytes `range` are others now (typed, pasted, undone).
    func bytesChanged(_ range: Range<Int>, select: Bool) {
        if select {
            setSelection(anchor: range.lowerBound, caret: range.lowerBound)
            reveal(range.lowerBound)
        }
        needsDisplay = true
        model?.find.hexEdited()
    }

    override func keyDown(with event: NSEvent) {
        // (With ⌃ or ⌘ it is a command, which the keys' own menus take.)
        interpretKeyEvents([event])
    }

    override func insertText(_ insertString: Any) {
        guard let typed = insertString as? String ?? (insertString as? NSAttributedString)?.string, !typed.isEmpty else { return }
        guard document?.canEditHex == true else { NSSound.beep(); return }
        // What is typed goes over the start of the selection.
        if anchor != caret {
            let start = selectedBytes.lowerBound
            setSelection(anchor: start, caret: start)
        }
        if inText { type(Array(typed.utf8)) } else { typed.forEach(typeDigit) }
    }

    private func type(_ bytes: [UInt8]) {
        guard document?.overwriteHex(at: caret, with: bytes, typing: true) == true else { NSSound.beep(); return }
        advance(by: bytes.count)
    }

    private func typeDigit(_ character: Character) {
        guard let digit = HexText.digit(character), let now = file.bytes(caret..<(caret + 1)).first else { NSSound.beep(); return }
        let new = halfTyped ? now & 0xF0 | digit : digit << 4 | now & 0x0F
        guard document?.overwriteHex(at: caret, with: [new], typing: true) == true else { NSSound.beep(); return }
        if halfTyped {
            halfTyped = false
            advance(by: 1)
        } else {
            halfTyped = true
            needsDisplay = true
            caretMoved()
        }
    }

    /// On past what was typed, in the same undo step.
    private func advance(by count: Int) {
        caret = min(caret + count, lastByte)
        anchor = caret
        reveal(caret)
        caretMoved()
    }

    // periphery:ignore:parameters sender - an action
    @objc func paste(_ sender: Any?) {
        guard let document, document.canEditHex, let string = Self.board.string(forType: .string) else { NSSound.beep(); return }
        guard let bytes = inText ? Array(string.utf8) : HexText.bytes(string), !bytes.isEmpty else {
            document.sayHexProblem("The clipboard has no bytes in hex.",
                                   "To paste it as text, click the text column on the right first, and paste there.")
            return
        }
        let start = selectedBytes.lowerBound
        guard bytes.count <= file.size - start else {
            document.sayHexProblem("The clipboard doesn’t fit here.", "It has \(Self.count(bytes.count)), and there are "
                + "\(Self.count(file.size - start)) from here to the end of the file. In hex, the file keeps its size.")
            return
        }
        document.endHexTyping()
        guard document.overwriteHex(at: start, with: bytes, actionName: "Paste") else { NSSound.beep(); return }
        setSelection(anchor: start, caret: start + bytes.count)
        reveal(start)
    }

    private static func count(_ n: Int) -> String { n == 1 ? "1 byte" : "\(n.formatted()) bytes" }

    #if DEBUG || KIRI_SELFTEST
    /// The pasteboard of Copy and Paste: a self-test has one of its own.
    static var board = NSPasteboard.general
    #else
    private static let board = NSPasteboard.general
    #endif

    // MARK: Copying

    /// The most a copy takes: in hex it is three times as long.
    static let copyLimit = 16 << 20

    // periphery:ignore:parameters sender - an action
    @objc func copy(_ sender: Any?) { copyBytes(asText: inText) }
    @objc func copyAsHex(_ sender: Any?) { copyBytes(asText: false) }
    @objc func copyAsText(_ sender: Any?) { copyBytes(asText: true) }

    private func copyBytes(asText: Bool) {
        let range = selectedBytes
        guard !range.isEmpty else { return }
        guard range.count <= Self.copyLimit else {
            document?.sayHexProblem("That is too much to copy.", "Up to \(Self.copyLimit >> 20) MB can be copied from hex at once.")
            return
        }
        let bytes = file.bytes(range)
        Self.board.clearContents()
        Self.board.setString(asText ? String(decoding: bytes, as: UTF8.self) : HexText.string(bytes), forType: .string)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(copyAsHex(_:)), #selector(copyAsText(_:)): return anchor != caret
        case #selector(paste(_:)): return document?.canEditHex == true
        case #selector(performFindPanelAction(_:)), #selector(performTextFinderAction(_:)): return true
        default: return responds(to: item.action)
        }
    }

    // MARK: Keys and commands

    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) } else { NSSound.beep() }
    }

    private func move(to target: Int, extend: Bool) {
        let target = min(max(0, target), extend ? file.size : lastByte)
        setSelection(anchor: extend ? anchor : target, caret: target)
        reveal(min(target, lastByte))
    }

    /// Left and right from a selection go to its ends, as in text.
    private func step(_ bytes: Int) {
        guard anchor == caret else {
            move(to: bytes < 0 ? selectedBytes.lowerBound : selectedBytes.upperBound, extend: false)
            return
        }
        move(to: caret + bytes, extend: false)
    }

    private var rowsOnPage: Int { max(1, Int(visibleRows) - 1) }

    override func moveLeft(_ sender: Any?) { step(-1) }
    override func moveRight(_ sender: Any?) { step(1) }
    override func moveUp(_ sender: Any?) { if caret >= row.bytes { move(to: caret - row.bytes, extend: false) } }
    override func moveDown(_ sender: Any?) { if caret / row.bytes < lastByte / row.bytes { move(to: caret + row.bytes, extend: false) } }
    override func moveLeftAndModifySelection(_ sender: Any?) { move(to: caret - 1, extend: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { move(to: caret + 1, extend: true) }
    override func moveUpAndModifySelection(_ sender: Any?) { move(to: caret - row.bytes, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { move(to: caret + row.bytes, extend: true) }
    override func pageDown(_ sender: Any?) { move(to: caret + rowsOnPage * row.bytes, extend: false) }
    override func pageUp(_ sender: Any?) { move(to: caret - rowsOnPage * row.bytes, extend: false) }
    override func scrollPageDown(_ sender: Any?) { setTop(topRow + Double(rowsOnPage)) }
    override func scrollPageUp(_ sender: Any?) { setTop(topRow - Double(rowsOnPage)) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { setTop(0) }
    override func scrollToEndOfDocument(_ sender: Any?) { setTop(maxTop) }
    override func scrollLineUp(_ sender: Any?) { setTop(topRow - 1) }
    override func scrollLineDown(_ sender: Any?) { setTop(topRow + 1) }
    override func moveToBeginningOfDocument(_ sender: Any?) { move(to: 0, extend: false) }
    override func moveToEndOfDocument(_ sender: Any?) { move(to: lastByte, extend: false) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { move(to: 0, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { move(to: file.size, extend: true) }
    override func moveToBeginningOfLine(_ sender: Any?) { move(to: caret / row.bytes * row.bytes, extend: false) }
    override func moveToEndOfLine(_ sender: Any?) { move(to: caret / row.bytes * row.bytes + row.bytes - 1, extend: false) }
    override func moveToLeftEndOfLine(_ sender: Any?) { moveToBeginningOfLine(sender) }
    override func moveToRightEndOfLine(_ sender: Any?) { moveToEndOfLine(sender) }
    override func selectAll(_ sender: Any?) { setSelection(anchor: 0, caret: file.size) }

    /// Tab goes between the bytes in hex and as text.
    override func insertTab(_ sender: Any?) {
        inText.toggle()
        halfTyped = false
        needsDisplay = true
    }
    override func insertBacktab(_ sender: Any?) { insertTab(sender) }
    // Nothing can be put in or taken out, only overwritten.
    override func insertNewline(_ sender: Any?) { NSSound.beep() }
    override func deleteBackward(_ sender: Any?) { NSSound.beep() }
    override func deleteForward(_ sender: Any?) { NSSound.beep() }

    // Find is Kiri's own bar, as in the editor (`KiriTextView`).
    @objc func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    override func performTextFinderAction(_ sender: Any?) {
        guard let find = model?.find, let tag = (sender as? NSValidatedUserInterfaceItem)?.tag,
              let action = NSTextFinder.Action(rawValue: tag) else { return }
        switch action {
        case .showFindInterface: find.perform(.show)
        case .nextMatch: find.perform(.next)
        case .previousMatch: find.perform(.previous)
        case .setSearchString: find.perform(.useSelection)
        case .hideFindInterface: find.perform(.close)
        default: NSSound.beep()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        guard let model else { return }
        if model.find.isOpen {
            model.find.close()
        } else if model.palette.isOpen {
            model.palette.cancel()
        } else if model.goToLine.isOpen {
            model.goToLine.cancel()
        } else if WhatsNew.shared.shows(in: model) {
            WhatsNew.shared.close()
        }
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            let responder = window.firstResponder
            if responder === window || responder == nil { window.makeFirstResponder(self) }
        }
    }

    // MARK: Drops

    // Files dropped on the bytes open, as anywhere else on the window.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (window as? DocumentNSWindow)?.draggingEntered(sender) ?? FileDrop.operation(sender)
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (window as? DocumentNSWindow)?.draggingUpdated(sender) ?? FileDrop.operation(sender)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { (window as? DocumentNSWindow)?.draggingExited(sender) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !FileDrop.operation(sender).isEmpty }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let window else { return false }
        if let window = window as? DocumentNSWindow { return window.performDragOperation(sender) }
        return FileDrop.perform(sender, in: window)
    }
}

extension HexView: ZoomTarget {
    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }
}

extension HexText {
    /// The hex digit (as ASCII) of a byte's upper and lower half.
    static func digit(high byte: UInt8) -> UInt8 { digit(low: byte >> 4) }
    static func digit(low byte: UInt8) -> UInt8 { let d = byte & 15; return d < 10 ? 0x30 + d : 0x41 + d - 10 }
}
