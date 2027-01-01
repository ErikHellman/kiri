import AppKit
import CoreText
import KiriKit

// The read-only viewer of a large file (`KiriDocument.isLargeFile`): a log
// of many GB, for reading and searching, never for editing. It is not an
// NSTextView, which would want the whole text in memory: the lines come
// from `LargeFile` as they are drawn, and only the lines on screen are.
//
// It keeps its own scroll position, as a line number, instead of sitting in
// an NSScrollView: a file of 100 million lines would be a document view
// some 2·10⁹ points tall, more than the layer tree can place exactly. Lines
// wrap at its edge, or scroll sideways, as Wrap Lines says (`setWrap`): a
// line that wraps is several visual lines, all equally high, and only lines
// near what shows are ever laid out (`LineScroll`). A very long line shows
// only its start (`LargeFile.displayLimit`). Nothing animates.

/// A place in the text: a line, and a UTF-16 offset in what shows of it.
struct LargePosition: Comparable, Hashable {
    var line: Int
    var column: Int

    static func < (a: Self, b: Self) -> Bool { a.line != b.line ? a.line < b.line : a.column < b.column }
}

final class LargeFileView: NSView, NSMenuItemValidation {
    private(set) var file: LargeFile
    weak var model: EditorModel?

    // MARK: Looks

    private var font = EditorFont.font("", size: Honey.editorFontSize)
    /// `font` for a line with Hebrew or Arabic letters in prose, once there is one.
    private var proseFont: NSFont?
    private var gutterFont = EditorFont.gutterFont("", size: 11)
    private var lineHeight: CGFloat = 18
    private var ascent: CGFloat = 13
    /// Above the first line and to the left of the text, as in the editor.
    private let topInset: CGFloat = 14
    private let textInset: CGFloat = 6
    /// Room for the floating status bar under the last line.
    private let bottomInset: CGFloat = 44

    // MARK: State

    /// The line at the top, with how much of its height (all its visual
    /// lines) has scrolled out of sight.
    private(set) var topLine: Double = 0
    /// Lines wrap at the view's edge.
    private(set) var wraps = false
    /// How the lines run (View ▸ Text Direction).
    private(set) var direction = LineDirection.leftToRight
    /// Hebrew and Arabic letters are the system font's, as in the editor.
    private var isProse = false
    /// How far the lines are scrolled sideways, from the side where they start.
    private var scrollX: CGFloat = 0
    /// The widest line seen so far: how far the text scrolls sideways.
    private var widest: CGFloat = 0
    private(set) var anchor = LargePosition(line: 0, column: 0)
    private(set) var caret = LargePosition(line: 0, column: 0)
    /// Matches to paint (byte ranges, in order) and the current one.
    private var matches: [Range<Int>] = []
    private var currentMatch: Range<Int>?
    /// A line Go to Line is showing.
    private var markedLine: Int?

    /// Lines as last read: their bytes in the file, their text and its layout.
    private struct Line {
        let bytes: Range<Int>
        let text: String
        var layout: Layout?
    }
    private var cache: [Int: Line] = [:]

    /// A line laid out: one visual line, or as many as it wraps to.
    private struct Layout {
        /// The width it wraps at; nil: it doesn't.
        let width: CGFloat?
        let visualLines: [VisualLine]

        /// Which visual line `column` is on. Where the line wraps, that is
        /// the one the column starts.
        func visualLine(ofColumn column: Int) -> Int {
            visualLines.lastIndex { $0.start <= column } ?? 0
        }
    }

    private struct VisualLine {
        /// Its columns in the line.
        let start: Int, end: Int
        /// The line ends with it.
        let isLast: Bool
        let line: CTLine
        let width: CGFloat
        /// The whole line, with the visual lines it wraps to, runs from right to left.
        let isRightToLeft: Bool
        /// It has text that runs from right to left, whatever the line does.
        let hasRightToLeft: Bool
        /// Its left and its right edge. Core Text puts the spaces that a line
        /// from right to left ends with left of 0.
        let left: CGFloat, right: CGFloat

        init(_ line: CTLine, from start: Int, to end: Int, isLast: Bool, isRightToLeft: Bool) {
            self.line = line
            self.start = start
            self.end = end
            self.isLast = isLast
            self.isRightToLeft = isRightToLeft
            width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            left = isRightToLeft ? -CGFloat(CTLineGetTrailingWhitespaceWidth(line)) : 0
            right = left + width
            hasRightToLeft = Self.runs(of: line).contains { CTRunGetStatus($0).contains(.rightToLeft) }
        }

        private static func runs(of line: CTLine) -> [CTRun] { CTLineGetGlyphRuns(line) as? [CTRun] ?? [] }

        /// Where `column`, one of its own, is.
        func x(ofColumn column: Int) -> CGFloat { CTLineGetOffsetForStringIndex(line, column, nil) }

        /// Where the text of the columns `from ..< to` is: in one piece, or
        /// in some where text of both directions is among them.
        func pieces(from: Int, to: Int) -> [ClosedRange<CGFloat>] {
            guard hasRightToLeft else {
                let left = from > start ? x(ofColumn: from) : 0
                return [left...max(left, to < end ? x(ofColumn: to) : width)]
            }
            var found: [ClosedRange<CGFloat>] = []
            var left = left
            // (From left to right, as they are drawn.)
            for run in Self.runs(of: line) {
                let right = left + CGFloat(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil))
                defer { left = right }
                let range = CTRunGetStringRange(run), last = range.location + range.length
                guard max(from, range.location) < min(to, last) else { continue }
                let goesLeft = CTRunGetStatus(run).contains(.rightToLeft)
                // (Where two runs meet, a column has a place in each.)
                let a = from <= range.location ? (goesLeft ? right : left) : x(ofColumn: from)
                let b = to >= last ? (goesLeft ? left : right) : x(ofColumn: to)
                if let before = found.last, min(a, b) - before.upperBound < 0.5 {
                    found[found.count - 1] = before.lowerBound...max(before.upperBound, a, b)
                } else {
                    found.append(min(a, b)...max(a, b))
                }
            }
            return found
        }
    }

    /// The furthest top line, and what it was worked out for (`maxTop`).
    private var lastTop: (count: Int, visible: Double, width: CGFloat?, top: Double)?
    /// The line numbers show (View ▸ Show Line Numbers).
    private(set) var showsNumbers = true
    /// The gutter's width for a number of digits.
    private var gutterCache: (digits: Int, width: CGFloat)?

    private lazy var scroller = OverlayScroller(view: self, topInset: topInset / 2, bottomInset: bottomInset)
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init(file: LargeFile) {
        self.file = file
        super.init(frame: .zero)
        setAccessibilityLabel("Read-only text")
        setAccessibilityRole(.textArea)
        registerForDraggedTypes(FileDrop.types)
        applyFont(family: "", scale: 1)
        observers.append(NotificationCenter.default.addObserver(forName: .honeyThemeDidChange, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.colorsChanged() }
        })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    /// The file was opened again (it was truncated or rotated): from the top.
    func replaceFile(_ new: LargeFile) {
        file = new
        rows = nil
        rowNumbers = [:]
        cache = [:]
        lastTop = nil
        topLine = 0
        scrollX = 0
        anchor = LargePosition(line: 0, column: 0)
        caret = anchor
        matches = []
        currentMatch = nil
        needsDisplay = true
        caretMoved()
    }

    /// More lines were counted (the count is under way, or the file grew).
    /// At the end, the view stays at the end, as `tail -f` does.
    func linesAdded(previousCount: Int, following: Bool) {
        model?.lineCount = file.lineCount
        // Only the lines that match show: find adds those it finds.
        guard rows == nil else { return }
        // (While the file as it opened is still being counted, the view
        // stays where it is. Where the end was is what was last worked out:
        // one more digit in the gutter may have made the lines narrower.)
        let end = lastTop.flatMap { $0.count == previousCount ? $0.top : nil } ?? maxTop(lineCount: previousCount)
        let wasAtEnd = following && isAt(end: end)
        // The last line may have been cut short while it was being written.
        cache.removeValue(forKey: previousCount - 1)
        if wasAtEnd { topLine = maxTop() }
        model?.lineCount = file.lineCount
        needsDisplay = true
    }

    // MARK: Only the lines that match

    /// Where each line shown starts, when only the lines with matches show
    /// (find's "Only matching lines"); nil when every line does. A row is
    /// then one of these, and `LargePosition.line` a row.
    private(set) var rows: [Int]?
    /// The line numbers of rows, as they are looked up.
    private var rowNumbers: [Int: Int] = [:]

    /// How many rows show: the lines, or only those that match.
    var rowCount: Int { rows.map { max(1, $0.count) } ?? file.lineCount }

    /// The 1-based line number of `row`.
    func number(ofRow row: Int) -> Int {
        guard let rows else { return row + 1 }
        guard rows.indices.contains(row) else { return 0 }
        if let n = rowNumbers[row] { return n }
        let n = file.line(containing: rows[row]) + 1
        rowNumbers[row] = n
        return n
    }

    /// The row byte `offset` is on: its line, or the last matching line
    /// that starts at or before it.
    private func row(ofByte offset: Int) -> Int {
        guard let rows else { return file.line(containing: offset) }
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid] <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }

    /// Shows only the lines that start at `new` (sorted), or every line
    /// (nil). The caret stays on the text it is on. Lines found later are
    /// added at the end without moving the view.
    func setRows(_ new: [Int]?) {
        if let rows, let new, new.count >= rows.count, new.starts(with: rows) {
            if new.count == rows.count { return }
            self.rows = new
            needsDisplay = true
            return
        }
        guard new != nil || rows != nil else { return }
        let anchorByte = byte(of: anchor), caretByte = byte(of: caret)
        rows = new
        rowNumbers = [:]
        cache = [:]
        lastTop = nil
        widest = 0
        scrollX = 0
        let a = row(ofByte: anchorByte), c = row(ofByte: caretByte)
        anchor = LargePosition(line: a, column: column(ofByte: anchorByte, line: a))
        caret = LargePosition(line: c, column: column(ofByte: caretByte, line: c))
        topLine = min(maxTop(), lineScroll.top(lineScroll.top(of: place(of: caret)), movedBy: -Double(visibleLineCount) / 2))
        needsDisplay = true
        caretMoved()
    }

    // MARK: Fonts and colors

    private var fontSetting: (family: String, scale: Double)?

    func applyFont(family: String, scale: Double) {
        if let fontSetting, fontSetting == (family, scale) { return }
        fontSetting = (family, scale)
        relayout {
            font = EditorFont.font(family, size: Honey.editorFontSize * scale)
            proseFont = nil
            gutterFont = EditorFont.gutterFont(family, size: max(9, 11 * scale))
            ascent = font.ascender
            lineHeight = ceil((font.ascender - font.descender + font.leading) * 1.18)
            cache = [:]
            gutterCache = nil
            lastTop = nil
            widest = 0
        }
    }

    /// Wraps long lines at the view's edge, or scrolls sideways.
    func setWrap(_ wrap: Bool) {
        guard wraps != wrap else { return }
        relayout {
            // The line at the top stays there: as far out of sight as it
            // was, or from its start when that was some visual lines down.
            let line = Int(topLine)
            let gone = (topLine - Double(line)) * Double(visualLineCount(line))
            wraps = wrap
            scrollX = 0
            widest = 0
            topLine = Double(line) + (gone < 1 ? gone / Double(visualLineCount(line)) : 0)
        }
    }

    /// View ▸ Text Direction, for the language that the file's name says.
    func setDirection(_ new: LineDirection, isProse: Bool) {
        guard direction != new || self.isProse != isProse else { return }
        relayout {
            direction = new
            self.isProse = isProse
            cache = [:]
            lastTop = nil
            scrollX = 0
            widest = 0
        }
    }

    /// Shows or hides the line numbers. (Without them, lines that wrap have
    /// more room.)
    func setLineNumbers(_ shows: Bool) {
        guard showsNumbers != shows else { return }
        relayout { showsNumbers = shows }
    }

    /// Does `change`, which gives the lines other heights (the width, the
    /// font, wrapping, the line numbers). The line at the top stays there,
    /// and a view that was at the end is at the end: it goes on following
    /// the file.
    private func relayout(_ change: () -> Void) {
        let atEnd = topLine > 0 && isAtEnd
        change()
        topLine = atEnd ? maxTop() : min(topLine, maxTop())
        needsDisplay = true
    }

    private func colorsChanged() {
        cache = [:]
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorsChanged()
    }

    // MARK: Geometry

    /// How many visual lines fit above the status bar.
    private var visibleHeight: Double { Double((bounds.height - topInset - bottomInset) / lineHeight) }
    private var visibleLineCount: Int { max(1, Int(visibleHeight)) }

    /// The arithmetic of lines that wrap: with wrapping off, each is one
    /// visual line.
    private var lineScroll: LineScroll {
        LineScroll(count: rowCount) { self.visualLineCount($0) }
    }

    private func visualLineCount(_ line: Int) -> Int { wraps ? layout(line)?.visualLines.count ?? 1 : 1 }

    /// The visual line `p` is on.
    private func place(of p: LargePosition) -> LineScroll.Place {
        .init(line: p.line, visualLine: wraps ? layout(p.line)?.visualLine(ofColumn: p.column) ?? 0 : 0)
    }

    /// The top line that shows the last line just above the status bar.
    /// (Kept: each scroll asks for it, and it lays out the last lines.)
    private func maxTop(lineCount: Int? = nil) -> Double {
        let count = lineCount ?? rowCount, visible = visibleHeight, width = wrapWidth
        if let lastTop, lastTop.count == count, lastTop.visible == visible, lastTop.width == width { return lastTop.top }
        let top = LineScroll(count: count) { self.visualLineCount($0) }.lastTop(showing: visible)
        lastTop = (count, visible, width, top)
        return top
    }

    /// The last line shows.
    var isAtEnd: Bool { isAt(end: maxTop()) }

    /// The view is at `end`, to half a visual line.
    private func isAt(end: Double) -> Bool { topLine >= lineScroll.top(end, movedBy: -0.5) }

    var gutterWidth: CGFloat {
        guard showsNumbers else { return LineNumberGutter.margin }
        let digits = max(3, String(file.lineCount).count)
        if let gutterCache, gutterCache.digits == digits { return gutterCache.width }
        let w = (String(repeating: "8", count: digits) as NSString).size(withAttributes: [.font: gutterFont]).width
        let width = ceil(w) + 22
        gutterCache = (digits, width)
        return width
    }

    private var textLeft: CGFloat { gutterWidth + textInset }

    /// The room for the text beside the line numbers. (Never so narrow that
    /// a line that wraps would be a column of single letters.)
    private var textWidth: CGFloat { max(lineHeight * 4, bounds.width - textLeft - textInset * 2) }

    /// Where lines wrap, nil when they don't.
    private var wrapWidth: CGFloat? { wraps ? textWidth : nil }

    /// Lines that don't wrap start at the left edge, also those from right to
    /// left among others, as in the editor; with Right to Left, at the right.
    private var startsAtRight: Bool { direction == .rightToLeft }

    /// Where the visual line `v` is drawn in the view: its 0.
    private func origin(of v: VisualLine) -> CGFloat {
        if wraps { return v.isRightToLeft ? textLeft + textWidth - v.right : textLeft }
        return startsAtRight ? textLeft + textWidth - v.right + scrollX : textLeft - v.left - scrollX
    }

    private func setTop(_ value: Double) {
        let clamped = min(max(0, value), maxTop())
        guard clamped != topLine else { return }
        topLine = clamped
        needsDisplay = true
        scroller.show()
    }

    /// Scrolls down by `distance` visual lines (up, when it is negative).
    private func scroll(by distance: Double) { setTop(lineScroll.top(topLine, movedBy: distance)) }

    private var scrollerPosition: OverlayScroller.Position {
        .init(top: topLine, maxTop: maxTop(), visible: Double(rowCount) - maxTop())
    }

    private func setScrollX(_ value: CGFloat) {
        let room = max(0, widest + textInset * 2 - (bounds.width - textLeft))
        let clamped = min(max(0, value), room)
        guard !wraps, clamped != scrollX else { return }
        scrollX = clamped
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard wraps, newSize.width != frame.width else {
            super.setFrameSize(newSize)
            topLine = min(topLine, maxTop())
            return
        }
        relayout { super.setFrameSize(newSize) }
    }

    // MARK: Lines

    /// The lines `range`, read now if they aren't at hand.
    private func lines(_ range: Range<Int>) -> [Int: Line] {
        let wanted = max(0, range.lowerBound)..<min(range.upperBound, rowCount)
        guard !wanted.isEmpty else { return [:] }
        if let rows, wanted.contains(where: { cache[$0] == nil }) {
            // Only the lines that match: each read where it starts.
            if cache.count > 4000 { cache = [:] }
            for i in wanted where cache[i] == nil && i < rows.count {
                let l = file.line(startingAt: rows[i])
                cache[i] = Line(bytes: l.bytes, text: l.text)
            }
        } else if wanted.contains(where: { cache[$0] == nil }) {
            // Some to spare above and below, for scrolling.
            let read = max(0, wanted.lowerBound - 64)..<min(rowCount, wanted.upperBound + 64)
            if cache.count > 4000 { cache = [:] }
            for (i, l) in file.textLines(read).enumerated() where cache[read.lowerBound + i] == nil {
                cache[read.lowerBound + i] = Line(bytes: l.bytes, text: l.text)
            }
        }
        var out: [Int: Line] = [:]
        for i in wanted { out[i] = cache[i] }
        return out
    }

    private func line(_ i: Int) -> Line? { lines(i..<(i + 1))[i] }

    private func textAttributes(for text: String, isRightToLeft: Bool) -> [NSAttributedString.Key: Any] {
        var color = CGColor(gray: 0, alpha: 1)
        effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.honey(Honey.fg).cgColor }
        var font = font
        if isProse, TextDirection.usesHebrewOrArabic(text) {
            font = proseFont ?? EditorFont.withSystemLetters(font)
            proseFont = font
        }
        return [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): isRightToLeft ? Self.rightToLeft : Self.leftToRight]
    }

    private static let leftToRight = paragraph(.leftToRight), rightToLeft = paragraph(.rightToLeft)

    private static func paragraph(_ direction: CTWritingDirection) -> CTParagraphStyle {
        withUnsafePointer(to: direction) {
            CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size, value: $0)], 1)
        }
    }

    /// The layout of line `i`, made once for each width.
    private func layout(_ i: Int) -> Layout? {
        guard var l = line(i) else { return nil }
        let width = wrapWidth
        if let layout = l.layout, layout.width == width { return layout }
        let isRightToLeft = direction.isRightToLeft(l.text)
        let layout = Self.layout(NSAttributedString(string: l.text, attributes: textAttributes(for: l.text, isRightToLeft: isRightToLeft)),
                                 width: width, isRightToLeft: isRightToLeft)
        l.layout = layout
        cache[i] = l
        return layout
    }

    /// `text` as one visual line, or wrapped at `width`: between words, or
    /// inside one that is wider than that.
    private static func layout(_ text: NSAttributedString, width: CGFloat?, isRightToLeft: Bool) -> Layout {
        func visualLine(_ line: CTLine, _ start: Int, _ end: Int) -> VisualLine {
            VisualLine(line, from: start, to: end, isLast: end == text.length, isRightToLeft: isRightToLeft)
        }
        // (Without the option Core Text may refuse a line that is a lot of
        // work; `LargeFile.displayLimit` keeps that within bounds.)
        let options = [kCTTypesetterOptionAllowUnboundedLayout: true] as CFDictionary
        guard let width, text.length > 0, let typesetter = CTTypesetterCreateWithAttributedStringAndOptions(text, options) else {
            return Layout(width: width, visualLines: [visualLine(CTLineCreateWithAttributedString(text), 0, text.length)])
        }
        var visualLines: [VisualLine] = []
        var start = 0
        while start < text.length {
            let length = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            let end = min(text.length, start + length)
            visualLines.append(visualLine(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start)), start, end))
            start = end
        }
        return Layout(width: width, visualLines: visualLines)
    }

    /// The UTF-16 column of byte `offset` (in the file) on line `i`.
    private func column(ofByte offset: Int, line i: Int) -> Int {
        guard let l = line(i) else { return 0 }
        let k = min(max(0, offset - l.bytes.lowerBound), l.text.utf8.count)
        let utf8 = l.text.utf8
        return utf8.index(utf8.startIndex, offsetBy: k).utf16Offset(in: l.text)
    }

    /// The byte offset (in the file) of `p`.
    private func byte(of p: LargePosition) -> Int {
        guard let l = line(p.line) else { return file.size }
        let utf16 = l.text.utf16
        let column = min(p.column, utf16.count)
        let index = utf16.index(utf16.startIndex, offsetBy: column)
        return l.bytes.lowerBound + l.text.utf8.distance(from: l.text.utf8.startIndex, to: index)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let first = max(0, Int(topLine))
        // (No line is lower than one visual line: read at once, all that show.)
        let shown = lines(first..<(first + Int(ceil(bounds.height / lineHeight)) + 2))
        let gutter = gutterWidth
        var numbers: [(line: Int, top: CGFloat)] = []

        // The text, clipped to the right of the gutter.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: gutter, y: 0, width: bounds.width - gutter, height: bounds.height))
        var top = topInset - CGFloat((topLine - Double(first)) * Double(visualLineCount(first))) * lineHeight
        var i = first
        while top < bounds.height, let l = shown[i], let layout = layout(i) {
            numbers.append((i, top))
            draw(l, line: i, layout: layout, top: top, dirtyRect: dirtyRect, in: ctx)
            top += CGFloat(layout.visualLines.count) * lineHeight
            i += 1
        }
        ctx.restoreGState()

        if showsNumbers { drawNumbers(numbers) }
        scroller.draw(scrollerPosition)
    }

    /// The line numbers, each at the first visual line of its line.
    private func drawNumbers(_ numbers: [(line: Int, top: CGFloat)]) {
        let gutter = gutterWidth
        let muted: [NSAttributedString.Key: Any] = [.font: gutterFont, .foregroundColor: NSColor.honey(Honey.gutter)]
        let current: [NSAttributedString.Key: Any] = [.font: gutterFont, .foregroundColor: NSColor.honey(Honey.fg)]
        for (i, top) in numbers {
            let s = String(number(ofRow: i)) as NSString
            let attrs = i == caret.line ? current : muted
            let size = s.size(withAttributes: attrs)
            let baseline = top + (lineHeight - (font.ascender - font.descender)) / 2 + ascent
            s.draw(at: NSPoint(x: gutter - size.width - LineNumberGutter.margin, y: baseline - gutterFont.ascender), withAttributes: attrs)
        }
    }

    /// Draws line `i`, its first visual line at `top`.
    private func draw(_ l: Line, line i: Int, layout: Layout, top: CGFloat, dirtyRect: NSRect, in ctx: CGContext) {
        let gutter = gutterWidth
        let selection = min(anchor, caret)..<max(anchor, caret)
        let caretLine = selection.isEmpty && i == caret.line ? layout.visualLine(ofColumn: caret.column) : nil
        let found = matchColumns(in: l, line: i)
        for (n, v) in layout.visualLines.enumerated() {
            let top = top + CGFloat(n) * lineHeight
            guard top < min(dirtyRect.maxY, bounds.height) else { break }
            guard top + lineHeight > dirtyRect.minY else { continue }
            let band = CGRect(x: gutter, y: top, width: bounds.width - gutter, height: lineHeight)
            if i == markedLine {
                NSColor.honey(Honey.accentSoft).setFill()
                band.fill()
            } else if n == caretLine {
                NSColor.honey(Honey.currentLine).setFill()
                band.fill()
            }
            if !wraps, v.width > widest { widest = v.width }
            let left = origin(of: v)
            NSColor.honey(Honey.selection).setFill()
            for part in selectedParts(selection, of: v, line: i) {
                CGRect(x: left + part.lowerBound, y: top, width: part.upperBound - part.lowerBound, height: lineHeight).fill()
            }
            drawMatches(found, in: v, left: left, top: top)
            ctx.saveGState()
            // Core Text draws upward from its baseline.
            ctx.textMatrix = .identity
            ctx.translateBy(x: left, y: top + (lineHeight - (font.ascender - font.descender)) / 2 + ascent)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(v.line, ctx)
            ctx.restoreGState()
        }
    }

    /// What is selected of the visual line `v` of line `i`; a little more at the end of a line whose "\n" is selected.
    private func selectedParts(_ selection: Range<LargePosition>, of v: VisualLine, line i: Int) -> [ClosedRange<CGFloat>] {
        guard !selection.isEmpty, i >= selection.lowerBound.line, i <= selection.upperBound.line else { return [] }
        let from = i == selection.lowerBound.line ? selection.lowerBound.column : 0
        let goesOn = i < selection.upperBound.line
        let to = goesOn ? Int.max : selection.upperBound.column
        guard to > v.start, from < v.end || (v.isLast && goesOn) else { return [] }
        let parts = from < v.end ? v.pieces(from: from, to: to) : []
        guard v.isLast, goesOn else { return parts }
        return v.isRightToLeft ? [(v.left - 6)...v.left] + parts : parts + [v.right...(v.right + 6)]
    }

    /// The matches on line `i`, as columns, the current one last.
    private func matchColumns(in l: Line, line i: Int) -> [(columns: Range<Int>, isCurrent: Bool)] {
        guard !matches.isEmpty || currentMatch != nil else { return [] }
        var lo = 0, hi = matches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if matches[mid].upperBound <= l.bytes.lowerBound { lo = mid + 1 } else { hi = mid }
        }
        var here: [Range<Int>] = []
        while lo < matches.count, matches[lo].lowerBound <= l.bytes.upperBound {
            here.append(matches[lo])
            lo += 1
        }
        if let currentMatch, currentMatch.overlaps(l.bytes) || currentMatch.lowerBound == l.bytes.lowerBound {
            here.append(currentMatch)
        }
        return here.map {
            (column(ofByte: $0.lowerBound, line: i)..<column(ofByte: $0.upperBound, line: i), $0 == currentMatch)
        }
    }

    /// Paints what is on the visual line `v` of each match.
    private func drawMatches(_ found: [(columns: Range<Int>, isCurrent: Bool)], in v: VisualLine, left: CGFloat, top: CGFloat) {
        for (columns, isCurrent) in found {
            let from = max(columns.lowerBound, v.start), to = min(columns.upperBound, v.end)
            // (One without a width shows too, at its column.)
            guard from < to || (columns.isEmpty && from == columns.lowerBound && (from < v.end || (from == v.end && v.isLast))) else { continue }
            let x = v.x(ofColumn: from)
            for part in from < to ? v.pieces(from: from, to: to) : [x...x] {
                let rect = CGRect(x: left + part.lowerBound - 1, y: top + 1, width: max(4, part.upperBound - part.lowerBound + 2), height: lineHeight - 2)
                let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
                if isCurrent {
                    NSColor.honey(Honey.selection).setFill()
                    path.fill()
                    NSColor.honey(Honey.accent).setStroke()
                    path.lineWidth = 1.5
                    path.stroke()
                } else {
                    NSColor.honey(Honey.accentSoft).setFill()
                    path.fill()
                }
            }
        }
    }

    // MARK: Scrolling

    override func scrollWheel(with event: NSEvent) {
        let precise = event.hasPreciseScrollingDeltas
        let dy = precise ? event.scrollingDeltaY : event.scrollingDeltaY * lineHeight * 3
        let dx = precise ? event.scrollingDeltaX : event.scrollingDeltaX * lineHeight * 3
        if abs(dy) >= abs(dx) {
            scroll(by: -Double(dy / lineHeight))
        } else {
            setScrollX(scrollX + (startsAtRight ? dx : -dx))
        }
        model?.statusRest.activity()
    }

    /// Brings `line`, or the visual line of it that holds `column`, into
    /// sight: in the middle when it is far off.
    func reveal(line: Int, column: Int? = nil) {
        let target = lineScroll.top(of: place(of: LargePosition(line: line, column: column ?? 0)))
        let visible = visibleHeight
        // (To a hair: a part of a line is not exact.)
        let below = lineScroll.distance(from: topLine, to: target, atMost: max(0, visible))
        if below < -0.001 || below + 1 > visible + 0.001 {
            setTop(lineScroll.top(target, movedBy: -visible / 2))
        }
        if !wraps, let column, let v = layout(line)?.visualLines.first {
            // From the side where the line starts.
            let x = startsAtRight ? v.right - v.x(ofColumn: column) : v.x(ofColumn: column) - v.left
            let width = bounds.width - textLeft - 24
            widest = max(widest, v.width)
            if x < scrollX || x > scrollX + width { setScrollX(x - width / 3) }
        }
        needsDisplay = true
    }

    // MARK: The pointer

    /// The text at `point`. Right of a visual line that isn't its line's
    /// last, that is the last character on it, or with `extending` (to
    /// select all of it) the place after that, where the next one starts.
    private func position(at point: NSPoint, extending: Bool = false) -> LargePosition {
        let place = lineScroll.place(at: lineScroll.top(topLine, movedBy: Double((point.y - topInset) / lineHeight)))
        guard let l = line(place.line), let v = layout(place.line)?.visualLines[place.visualLine] else {
            return LargePosition(line: place.line, column: 0)
        }
        let x = point.x - origin(of: v)
        var column = CTLineGetStringIndexForPosition(v.line, CGPoint(x: max(v.left, x), y: 0))
        if column == kCFNotFound { column = v.start }
        return LargePosition(line: place.line, column: extending ? column : Self.column(column, on: v, of: l.text))
    }

    /// The character under `point`, for the word it is in. (`position` is the
    /// nearest place between two: after it, in its second half.)
    private func character(at point: NSPoint) -> LargePosition {
        var p = position(at: point)
        guard let l = line(p.line), let v = layout(p.line)?.visualLines[place(of: p).visualLine], p.column > v.start else { return p }
        let before = (l.text as NSString).rangeOfComposedCharacterSequence(at: p.column - 1).location
        let x = point.x - origin(of: v)
        if before >= v.start, v.pieces(from: before, to: p.column).contains(where: { $0.contains(x) }) { p.column = before }
        return p
    }

    /// `column`, or the nearest one that is on the visual line `v` of `text`.
    private static func column(_ column: Int, on v: VisualLine, of text: String) -> Int {
        if column >= v.end, !v.isLast {
            return max(v.start, (text as NSString).rangeOfComposedCharacterSequence(at: v.end - 1).location)
        }
        return min(max(v.start, column), v.end)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let top = scroller.press(at: point, scrollerPosition) {
            // (A press beside the knob pages.)
            if !scroller.isDragging { scroll(by: Double(top < topLine ? -visibleLineCount : visibleLineCount)) }
            return
        }
        let extending = event.modifierFlags.contains(.shift)
        var p = position(at: point, extending: extending && event.clickCount == 1)
        switch event.clickCount {
        case 2:
            // The word.
            p = character(at: point)
            if let l = line(p.line) {
                let (from, to) = Self.word(in: l.text, at: p.column)
                setSelection(anchor: LargePosition(line: p.line, column: from), caret: LargePosition(line: p.line, column: to))
            }
            return
        case 3:
            let length = line(p.line)?.text.utf16.count ?? 0
            setSelection(anchor: LargePosition(line: p.line, column: 0), caret: LargePosition(line: p.line, column: length))
            return
        default: break
        }
        if extending {
            setSelection(anchor: anchor, caret: p)
        } else {
            setSelection(anchor: p, caret: p)
        }
        p = caret
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if scroller.isDragging {
            if let top = scroller.drag(to: point, scrollerPosition) { setTop(top) }
            return
        }
        // Past the top or the bottom, the text scrolls along.
        if point.y < 0 { scroll(by: -max(1, Double(-point.y / lineHeight))) }
        if point.y > bounds.height - bottomInset / 2 { scroll(by: max(1, Double((point.y - bounds.height) / lineHeight))) }
        if point.x > bounds.width { setScrollX(scrollX + (startsAtRight ? -20 : 20)) }
        if point.x < textLeft { setScrollX(scrollX + (startsAtRight ? 20 : -20)) }
        setSelection(anchor: anchor, caret: position(at: point, extending: true))
    }

    override func mouseUp(with event: NSEvent) { scroller.release() }

    override func resetCursorRects() {
        let track = scroller.track
        addCursorRect(CGRect(x: gutterWidth, y: 0, width: track.minX - gutterWidth, height: bounds.height), cursor: .iBeam)
    }

    /// The word at `column`: letters, digits and underscores, or the one
    /// character there.
    static func word(in text: String, at column: Int) -> (Int, Int) {
        let units = Array(text.utf16)
        guard column < units.count else { return (units.count, units.count) }
        func isWord(_ u: UInt16) -> Bool {
            guard let s = Unicode.Scalar(u) else { return false }
            return CharacterSet.alphanumerics.contains(s) || u == 0x5F
        }
        guard isWord(units[column]) else { return (column, column + 1) }
        var from = column, to = column
        while from > 0, isWord(units[from - 1]) { from -= 1 }
        while to < units.count, isWord(units[to]) { to += 1 }
        return (from, to)
    }

    // MARK: Selection

    func setSelection(anchor: LargePosition, caret: LargePosition) {
        self.anchor = anchor
        self.caret = caret
        needsDisplay = true
        caretMoved()
        model?.find.selectionChanged()
    }

    /// The selection as byte offsets in the file.
    var selectedBytes: Range<Int> {
        let a = byte(of: anchor), b = byte(of: caret)
        return min(a, b)..<max(a, b)
    }

    /// Selects the bytes `range` (a match) and brings it into sight.
    func select(bytes range: Range<Int>, caretOnly: Bool = false) {
        let line = row(ofByte: range.lowerBound)
        let from = LargePosition(line: line, column: column(ofByte: range.lowerBound, line: line))
        let endLine = row(ofByte: range.upperBound)
        let to = caretOnly ? from : LargePosition(line: endLine, column: column(ofByte: range.upperBound, line: endLine))
        self.anchor = from
        self.caret = to
        reveal(line: line, column: from.column)
        caretMoved()
    }

    private func caretMoved() {
        guard let model else { return }
        model.line = number(ofRow: caret.line)
        model.column = caret.column + 1
        let selected = anchor == caret ? 0 : selectedBytes.count
        model.selectedLength = selected
        model.lineCount = file.lineCount
    }

    /// The selected text, or nil (with a beep) for more than copying should take.
    private var selectedText: String? {
        let range = selectedBytes
        guard !range.isEmpty else { return nil }
        guard range.count <= Self.copyLimit else {
            NSSound.beep()
            return nil
        }
        return String(decoding: file.read(range), as: UTF8.self)
    }

    /// The most a copy takes.
    static let copyLimit = 256 << 20

    /// The caret to 0-based `line` and `column`, in sight.
    func goTo(line: Int, column: Int) {
        if rows != nil { setRows(nil) }
        let i = min(max(0, line), file.lineCount - 1)
        let p = LargePosition(line: i, column: min(max(0, column), self.line(i)?.text.utf16.count ?? 0))
        setSelection(anchor: p, caret: p)
        reveal(line: i, column: p.column)
    }

    /// Where the view is: for Go to Line to go back to.
    var place: (anchor: LargePosition, caret: LargePosition, top: Double) { (anchor, caret, topLine) }

    func restore(_ place: (anchor: LargePosition, caret: LargePosition, top: Double)) {
        setSelection(anchor: place.anchor, caret: place.caret)
        setTop(place.top)
    }

    // MARK: Lines marked by Go to Line

    func mark(line: Int?) {
        markedLine = line
        if let line { reveal(line: line, column: line == caret.line ? caret.column : nil) }
        needsDisplay = true
    }

    // MARK: Matches

    func show(matches: [Range<Int>], current: Range<Int>?) {
        self.matches = matches
        currentMatch = current
        needsDisplay = true
    }

    // MARK: Keys and commands

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    // Typing does nothing: the file is read-only.
    override func insertText(_ insertString: Any) { NSSound.beep() }
    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) }
    }

    /// The caret `steps` visual lines down (up, when negative), as far into
    /// that one as it is into its own.
    private func moveCaret(lines steps: Int, extend: Bool) {
        let from = place(of: caret), to = lineScroll.place(from, movedBy: steps)
        var column = 0
        if let l = line(to.line), let here = layout(caret.line)?.visualLines[from.visualLine],
           let there = layout(to.line)?.visualLines[to.visualLine] {
            column = Self.column(there.start + max(0, caret.column - here.start), on: there, of: l.text)
        }
        moveCaret(to: LargePosition(line: to.line, column: column), extend: extend)
    }

    /// The caret to the first line or the last; where lines wrap, to the
    /// start or the end of it.
    private func moveCaret(toEnd: Bool, extend: Bool) {
        let target = toEnd ? rowCount - 1 : 0
        let length = line(target)?.text.utf16.count ?? 0
        let column = wraps ? (toEnd ? length : 0) : min(caret.column, length)
        moveCaret(to: LargePosition(line: target, column: column), extend: extend)
    }

    private func moveCaret(to p: LargePosition, extend: Bool) {
        setSelection(anchor: extend ? anchor : p, caret: p)
        // (Up and down don't scroll sideways.)
        reveal(line: p.line, column: wraps ? p.column : nil)
    }

    private func moveCaret(columns: Int, extend: Bool) {
        let length = line(caret.line)?.text.utf16.count ?? 0
        var p = caret
        p.column += columns
        if p.column < 0 {
            if p.line > 0 { p.line -= 1; p.column = line(p.line)?.text.utf16.count ?? 0 } else { p.column = 0 }
        } else if p.column > length {
            if p.line < rowCount - 1 { p.line += 1; p.column = 0 } else { p.column = length }
        }
        setSelection(anchor: extend ? anchor : p, caret: p)
        reveal(line: p.line, column: p.column)
    }

    override func moveUp(_ sender: Any?) { moveCaret(lines: -1, extend: false) }
    override func moveDown(_ sender: Any?) { moveCaret(lines: 1, extend: false) }
    override func moveUpAndModifySelection(_ sender: Any?) { moveCaret(lines: -1, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { moveCaret(lines: 1, extend: true) }
    /// The way to the right: back in a line that runs from right to left.
    private var columnsToRight: Int { layout(caret.line)?.visualLines.first?.isRightToLeft == true ? -1 : 1 }

    override func moveLeft(_ sender: Any?) { moveCaret(columns: -columnsToRight, extend: false) }
    override func moveRight(_ sender: Any?) { moveCaret(columns: columnsToRight, extend: false) }
    override func moveLeftAndModifySelection(_ sender: Any?) { moveCaret(columns: -columnsToRight, extend: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { moveCaret(columns: columnsToRight, extend: true) }
    override func pageDown(_ sender: Any?) { moveCaret(lines: visibleLineCount - 1, extend: false) }
    override func pageUp(_ sender: Any?) { moveCaret(lines: -(visibleLineCount - 1), extend: false) }
    override func scrollPageDown(_ sender: Any?) { scroll(by: Double(visibleLineCount - 1)) }
    override func scrollPageUp(_ sender: Any?) { scroll(by: -Double(visibleLineCount - 1)) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { setTop(0) }
    override func scrollToEndOfDocument(_ sender: Any?) { setTop(maxTop()) }
    override func scrollLineUp(_ sender: Any?) { scroll(by: -1) }
    override func scrollLineDown(_ sender: Any?) { scroll(by: 1) }
    override func moveToBeginningOfDocument(_ sender: Any?) { moveCaret(toEnd: false, extend: false) }
    override func moveToEndOfDocument(_ sender: Any?) { moveCaret(toEnd: true, extend: false) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { moveCaret(toEnd: false, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { moveCaret(toEnd: true, extend: true) }
    override func moveToBeginningOfLine(_ sender: Any?) {
        let p = LargePosition(line: caret.line, column: 0)
        setSelection(anchor: p, caret: p)
        reveal(line: p.line, column: 0)
    }
    override func moveToEndOfLine(_ sender: Any?) {
        let p = LargePosition(line: caret.line, column: line(caret.line)?.text.utf16.count ?? 0)
        setSelection(anchor: p, caret: p)
        reveal(line: p.line, column: p.column)
    }
    override func moveToLeftEndOfLine(_ sender: Any?) { if columnsToRight > 0 { moveToBeginningOfLine(sender) } else { moveToEndOfLine(sender) } }
    override func moveToRightEndOfLine(_ sender: Any?) { if columnsToRight > 0 { moveToEndOfLine(sender) } else { moveToBeginningOfLine(sender) } }

    override func selectAll(_ sender: Any?) {
        let last = rowCount - 1
        setSelection(anchor: LargePosition(line: 0, column: 0),
                     caret: LargePosition(line: last, column: line(last)?.text.utf16.count ?? 0))
    }

    // periphery:ignore:parameters sender - an action
    @objc func copy(_ sender: Any?) {
        guard let text = selectedText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return anchor != caret
        case #selector(selectAll(_:)): return true
        case #selector(performFindPanelAction(_:)), #selector(performTextFinderAction(_:)): return true
        default: return responds(to: item.action)
        }
    }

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
        if let model, model.find.isOpen {
            model.find.close()
        } else if let model, model.palette.isOpen {
            model.palette.cancel()
        } else if let model, model.goToLine.isOpen {
            model.goToLine.cancel()
        } else if let model, WhatsNew.shared.shows(in: model) {
            WhatsNew.shared.close()
        }
    }

    override func becomeFirstResponder() -> Bool {
        model?.find.editorFocusChanged(hasFocus: true)
        model?.palette.editorTookKeyboard()
        return true
    }

    override func resignFirstResponder() -> Bool {
        model?.find.editorFocusChanged(hasFocus: false)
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

    // Files dropped on the text open, as anywhere else on the window.
    // (The window knows which side of the editors they are over.)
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

#if DEBUG || KIRI_SELFTEST
extension LargeFileView {
    /// The visual lines of `line`: the columns of each, and how wide its
    /// text is (without the space it ends with).
    func visualLinesForTests(_ line: Int) -> [(columns: Range<Int>, inkWidth: CGFloat)] {
        layout(line)?.visualLines.map {
            ($0.start..<$0.end, $0.width - CGFloat(CTLineGetTrailingWhitespaceWidth($0.line)))
        } ?? []
    }

    /// The middle of the left edge of the character at `p`, or a little to
    /// the right of it.
    func pointForTests(_ p: LargePosition) -> NSPoint? {
        let place = place(of: p)
        guard let v = layout(p.line)?.visualLines[place.visualLine] else { return nil }
        let below = lineScroll.distance(from: topLine, to: lineScroll.top(of: place), atMost: 10_000)
        return NSPoint(x: origin(of: v) + v.x(ofColumn: p.column) + 1, y: topInset + (CGFloat(below) + 0.5) * lineHeight)
    }

    func isInSightForTests(_ p: LargePosition) -> Bool {
        pointForTests(p).map { $0.y > topInset && $0.y < bounds.height - bottomInset } ?? false
    }

    /// The left and the right end of each visual line of `line`, and the edges of the room for them.
    func endsForTests(_ line: Int) -> [(left: CGFloat, right: CGFloat)] {
        layout(line)?.visualLines.map { (origin(of: $0) + $0.left, origin(of: $0) + $0.right) } ?? []
    }
    var edgesForTests: (left: CGFloat, right: CGFloat) { (textLeft, textLeft + textWidth) }

    /// Where the columns of `line` (one visual line) are in the view.
    func piecesForTests(_ line: Int, _ columns: Range<Int>) -> [ClosedRange<CGFloat>] {
        guard let v = layout(line)?.visualLines.first else { return [] }
        return v.pieces(from: columns.lowerBound, to: columns.upperBound).map { ($0.lowerBound + origin(of: v))...($0.upperBound + origin(of: v)) }
    }

    /// The same for what is selected of it.
    func selectedForTests(_ line: Int) -> [ClosedRange<CGFloat>] {
        guard let v = layout(line)?.visualLines.first else { return [] }
        return selectedParts(min(anchor, caret)..<max(anchor, caret), of: v, line: line).map { ($0.lowerBound + origin(of: v))...($0.upperBound + origin(of: v)) }
    }

    /// The same for the marks of find, and whether each is the current one.
    func marksForTests(_ number: Int) -> [(pieces: [ClosedRange<CGFloat>], isCurrent: Bool)] {
        guard let l = line(number) else { return [] }
        return matchColumns(in: l, line: number).map { (piecesForTests(number, $0.columns), $0.isCurrent) }
    }

    func positionForTests(at point: NSPoint) -> LargePosition { position(at: point) }
}
#endif
