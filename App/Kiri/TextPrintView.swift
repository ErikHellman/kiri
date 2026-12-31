import AppKit
import KiriKit

/// A text with its syntax colors, read once for a print job.
nonisolated struct PrintedText: Sendable {
    let units: [UInt16]
    let lines: LineIndex
    /// All of the text, one after the other.
    let runs: [SyntaxRun]

    @concurrent static func read(_ text: String, language: Language) async -> PrintedText {
        let units = Array(text.utf16)
        let spans = units.count <= SyntaxHighlighter.treeSitterLimit
            ? MarkdownPreview.highlight(text, language) : FallbackHighlighter.spans(in: text, language: language)
        return PrintedText(units: units, lines: LineIndex(text), runs: SyntaxRun.runs(of: spans ?? [], in: 0..<units.count))
    }

    /// The runs that `range` is in.
    func runs(in range: Range<Int>) -> ArraySlice<SyntaxRun> {
        func first(where isPast: (SyntaxRun) -> Bool) -> Int {
            var low = 0, high = runs.count
            while low < high {
                let middle = (low + high) / 2
                if isPast(runs[middle]) { high = middle } else { low = middle + 1 }
            }
            return low
        }
        let from = first { $0.range.upperBound > range.lowerBound }
        return runs[from..<max(from, first { $0.range.lowerBound >= range.upperBound })]
    }
}

/// The pages of a text on paper: its colors as in a light theme, the name
/// of the file and the page's number at the top, and the line numbers if the
/// editor shows them. Long lines wrap at the edge of the paper.
///
/// The rows are cut (`PrintRow`) for the paper that the print window has,
/// and again when the person takes another one. A page is only drawn when
/// macOS asks for it, so a long file has no wait.
final class TextPrintView: NSView {
    /// Small enough for 80 letters and the line numbers on a sheet of A4.
    static let fontSize: CGFloat = 9

    private let text: PrintedText
    private let name: String
    private let tab: Int
    private let font: NSFont
    private let faces: [SyntaxKind: NSFont]
    private let colors: [SyntaxKind: NSColor]
    private let ink: NSColor, quiet: NSColor, numberColor: NSColor
    private let numberFont: NSFont
    /// The width of a letter, and of the column of the line numbers.
    private let letter: CGFloat
    private let numbersWidth: CGFloat
    private let rowHeight: CGFloat
    private let paragraph: CTParagraphStyle

    /// The room for the text on a page. At a smaller scale it is larger than
    /// the paper: `draw` makes it as large as the paper again. (macOS scales
    /// only a view that it cuts into pages itself.)
    private struct Paper: Equatable {
        let size: CGSize
        let scale: CGFloat
        var width: CGFloat { size.width }
        var height: CGFloat { size.height }
        /// A page in the view.
        var page: CGSize { CGSize(width: width * scale, height: height * scale) }
    }
    private var paper = Paper(size: .zero, scale: 1)
    private(set) var rows: [PrintRow] = []
    private var rowsPerPage = 1
    var pageCount: Int { PrintLayout.pages(rows: rows.count, perPage: rowsPerPage) }

    /// The room for the name and the page's number.
    private static let headHeight: CGFloat = 26

    init(_ text: PrintedText, name: String, tab: Int, numbers: Bool) {
        self.text = text
        self.name = name
        self.tab = tab
        let family = EditorFont.shared.shown
        let font = EditorFont.font(family, size: Self.fontSize)
        let bold = EditorFont.font(family, size: Self.fontSize, weight: .bold)
        self.font = font
        faces = [.heading: bold, .strong: bold, .emphasis: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)]
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        func color(_ token: Honey.Token) -> NSColor {
            NSColor(honeyRGB: Honey.theme[token].value(dark: false, highContrast: contrast))
        }
        colors = Dictionary(uniqueKeysWithValues: SyntaxKind.allCases.map { ($0, color($0.token)) })
        ink = color(Honey.fg)
        quiet = color(Honey.fgMuted)
        numberColor = color(Honey.gutter)
        numberFont = EditorFont.gutterFont(family, size: Self.fontSize - 1)
        letter = max(1, ("0" as NSString).size(withAttributes: [.font: font]).width)
        let digits = CGFloat(max(2, String(text.lines.lineCount).count))
        numbersWidth = numbers ? ceil(digits * ("0" as NSString).size(withAttributes: [.font: numberFont]).width) + 12 : 0
        rowHeight = ceil((font.ascender - font.descender + font.leading) * 1.15)
        paragraph = Self.paragraph(tab: letter * CGFloat(tab))
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    // MARK: Pages

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo { layOut(for: info) }
        range.pointee = NSRange(location: 1, length: pageCount)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(page - 1) * paper.page.height, width: paper.page.width, height: paper.page.height)
    }

    /// Cuts the text for the paper of `info`. At a smaller scale more goes
    /// on a page.
    func layOut(for info: NSPrintInfo) {
        let room = info.room, scale = info.scalingFactor > 0 ? info.scalingFactor : 1
        let new = Paper(size: CGSize(width: floor(room.width / scale), height: floor(room.height / scale)), scale: scale)
        if new != paper {
            paper = new
            let width = max(letter, paper.width - numbersWidth)
            rowsPerPage = max(1, Int((paper.height - Self.headHeight) / rowHeight))
            // (A little more: the widths add up to not quite the whole.)
            rows = PrintRow.rows(of: text.units, lines: text.lines, columns: Int((width + 0.01) / letter), tab: tab) { range in
                CTTypesetterSuggestLineBreak(CTTypesetterCreateWithAttributedString(attributed(range)), 0, Double(width))
            }
        }
        setFrameSize(NSSize(width: paper.page.width, height: paper.page.height * CGFloat(pageCount)))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, paper.height > 0 else { return }
        let height = paper.page.height
        let first = max(0, Int((dirtyRect.minY + 0.5) / height)), last = min(pageCount - 1, Int((dirtyRect.maxY - 0.5) / height))
        guard first <= last else { return }
        for page in first...last {
            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(page) * height)
            context.scaleBy(x: paper.scale, y: paper.scale)
            draw(page: page, in: context)
            context.restoreGState()
        }
    }

    /// Draws one from the top of the paper.
    private func draw(page: Int, in context: CGContext) {
        drawHead(page: page)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let start = page * rowsPerPage
        for index in start..<max(start, min(rows.count, start + rowsPerPage)) {
            let row = rows[index]
            let baseline = Self.headHeight + CGFloat(index - start) * rowHeight + ceil(font.ascender)
            if numbersWidth > 0, row.isFirst {
                let number = NSAttributedString(string: String(row.line + 1), attributes: [.font: numberFont, .foregroundColor: numberColor])
                let line = CTLineCreateWithAttributedString(number)
                context.textPosition = CGPoint(x: numbersWidth - 12 - CTLineGetTypographicBounds(line, nil, nil, nil), y: baseline)
                CTLineDraw(line, context)
            }
            guard !row.range.isEmpty else { continue }
            context.textPosition = CGPoint(x: numbersWidth, y: baseline)
            CTLineDraw(CTLineCreateWithAttributedString(attributed(row.range)), context)
        }
    }

    private func drawHead(page: Int) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let font = NSFont.systemFont(ofSize: 8.5)
        let number = NSAttributedString(string: "Page \(page + 1) of \(pageCount)", attributes: [.font: font, .foregroundColor: quiet])
        let size = number.size()
        number.draw(at: NSPoint(x: paper.width - ceil(size.width), y: 0))
        NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: quiet, .paragraphStyle: style])
            .draw(in: NSRect(x: 0, y: 0, width: max(0, paper.width - ceil(size.width) - 20), height: ceil(size.height)))
    }

    /// A part of the text, with its colors.
    private func attributed(_ range: Range<Int>) -> NSAttributedString {
        let string = NSMutableAttributedString(string: String(decoding: text.units[range], as: UTF16.self),
                                               attributes: [.font: font, .foregroundColor: ink, Self.paragraphKey: paragraph])
        for run in text.runs(in: range) {
            let part = run.range.clamped(to: range)
            let place = NSRange(location: part.lowerBound - range.lowerBound, length: part.count)
            if let color = run.color.flatMap({ colors[$0] }) { string.addAttribute(.foregroundColor, value: color, range: place) }
            if let face = run.face.flatMap({ faces[$0] }) { string.addAttribute(.font, value: face, range: place) }
        }
        return string
    }

    private static let paragraphKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)

    /// Tabs stop each `tab` points, as `PrintRow` counts them.
    private static func paragraph(tab: CGFloat) -> CTParagraphStyle {
        let none = [] as CFArray
        return withUnsafePointer(to: tab) { tab in
            withUnsafePointer(to: none) { none in
                CTParagraphStyleCreate([
                    CTParagraphStyleSetting(spec: .defaultTabInterval, valueSize: MemoryLayout<CGFloat>.size, value: tab),
                    CTParagraphStyleSetting(spec: .tabStops, valueSize: MemoryLayout<CFArray>.size, value: none),
                ], 2)
            }
        }
    }
}
