import AppKit
import KiriKit
import PDFKit

/// The pages of a PDF, or a picture, each on a sheet of paper of its own:
/// at its own size in the middle, or smaller if it is too large for the
/// paper (`PrintLayout`). A page of a PDF that is wide on tall paper is
/// turned.
final class SheetPrintView: NSView {
    private let count: Int
    private let turns: Bool
    private let size: (Int) -> CGSize
    /// Draws one, from its bottom left corner.
    private let drawing: (Int, CGContext) -> Void
    /// The paper inside its margins, which is a page of the view.
    private var room = CGSize.zero
    /// Where that begins, from the bottom left corner of the paper.
    private var corner = NSPoint.zero
    private var scale: CGFloat = 1
    /// The same at the scale of the print window: `draw` makes it as large as
    /// the paper. (macOS scales only a view that it cuts into pages itself.)
    private var sheet: CGSize { CGSize(width: room.width / scale, height: room.height / scale) }

    init(_ image: CGImage, size: CGSize) {
        count = 1
        turns = false
        self.size = { _ in size }
        drawing = { _, context in
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(origin: .zero, size: size))
        }
        super.init(frame: .zero)
    }

    init(_ document: PDFDocument) {
        count = document.pageCount
        turns = true
        size = { document.page(at: $0).map { TurnedPage($0).size } ?? .zero }
        drawing = { index, context in
            if let page = document.page(at: index) { Self.draw(page, in: context) }
        }
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo {
            room = info.room
            corner = NSPoint(x: info.leftMargin, y: info.bottomMargin)
            scale = info.scalingFactor > 0 ? info.scalingFactor : 1
            setFrameSize(NSSize(width: room.width, height: room.height * CGFloat(count)))
        }
        range.pointee = NSRange(location: 1, length: count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(page - 1) * room.height, width: room.width, height: room.height)
    }

    /// (By itself macOS moves a page off the edge that the printer can't
    /// reach, and cuts as much from its other side.)
    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { corner }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, room.height > 0 else { return }
        let first = max(0, Int((dirtyRect.minY + 0.5) / room.height)), last = min(count - 1, Int((dirtyRect.maxY - 0.5) / room.height))
        guard first <= last else { return }
        for index in first...last { draw(index, in: context) }
    }

    private func draw(_ index: Int, in context: CGContext) {
        let own = size(index)
        guard own.width > 0, own.height > 0 else { return }
        let turned = turns && PrintLayout.turns(own, in: room)
        let shown = turned ? CGSize(width: own.height, height: own.width) : own
        let place = PrintLayout.place(shown, in: room, scale: scale)
        context.saveGState()
        defer { context.restoreGState() }
        // From the bottom left corner of the page, up.
        context.translateBy(x: 0, y: CGFloat(index + 1) * room.height)
        context.scaleBy(x: scale, y: -scale)
        context.clip(to: CGRect(origin: .zero, size: sheet))
        context.translateBy(x: place.minX, y: place.minY)
        if turned {
            context.translateBy(x: place.width, y: 0)
            context.rotate(by: .pi / 2)
        }
        let fit = place.width / shown.width
        context.scaleBy(x: fit, y: fit)
        drawing(index, context)
    }

    /// A page of a PDF, with its annotations as Kiri shows them
    /// (`PageOverlay`) and not as PDFKit does.
    private static func draw(_ page: PDFPage, in context: CGContext) {
        let turned = TurnedPage(page)
        context.clip(to: CGRect(origin: .zero, size: turned.size))
        let displays = page.displaysAnnotations
        page.displaysAnnotations = false
        context.saveGState()
        page.draw(with: .cropBox, to: context)
        context.restoreGState()
        page.displaysAnnotations = displays

        let annotations = page.annotations.filter(prints)
        guard !annotations.isEmpty else { return }
        // To the page unturned, from the corner of what shows of it.
        context.concatenate(CGAffineTransform(translationX: turned.box.minX, y: turned.box.minY).concatenating(turned.transform.inverted()))
        let highlights = annotations.filter { $0.type == "Highlight" }
        if !highlights.isEmpty {
            // The words show through a highlight.
            context.saveGState()
            context.setBlendMode(.multiply)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setBlendMode(.normal)
            for highlight in highlights { AnnotationsView.draw(highlight, of: page, isTint: true, in: context) }
            context.endTransparencyLayer()
            context.restoreGState()
        }
        for annotation in annotations where annotation.type != "Highlight" || !PDFFile.isBlank(annotation.contents) {
            AnnotationsView.draw(annotation, of: page, in: context)
        }
    }

    /// A PDF says of each annotation whether it goes on paper.
    private static func prints(_ annotation: PDFAnnotation) -> Bool {
        annotation.shouldPrint && annotation.type != "Popup" && annotation.type != "Link"
    }
}
