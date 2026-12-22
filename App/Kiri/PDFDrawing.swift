import AppKit
import KiriKit
import PDFKit

/// The pen: a line on the page for as long as the mouse button is down,
/// smoothed as it grows (`PagePen`). While it is drawn it is a layer of its
/// own over the page (`LiveLine`), so what it costs doesn't depend on how
/// long it is or on what else is there; let go of, it is an annotation, drawn
/// as the others are, and one undo step. How hard a pen is pressed is not
/// used.
extension PDFViewer {
    /// A line on its way.
    final class LineBeingDrawn {
        let page: PDFPage
        let width: PenWidth
        let color: MarkColor
        var pen: PagePen

        init(page: PDFPage, width: PenWidth, color: MarkColor, pen: PagePen) {
            self.page = page
            self.width = width
            self.color = color
            self.pen = pen
        }
    }

    /// Draws from `start` (in the window) until the mouse is let go. Keys,
    /// ⌘S among them, wait until then, as in every such drag.
    func drawLine(from start: NSPoint, on page: PDFPage) {
        guard let window = pdfView.window, let annotate = model?.annotate else { return }
        window.makeFirstResponder(pdfView)
        deselectAnnotation()
        pdfView.clearSelection()
        let width = annotate.penWidth, color = annotate.color
        let pen = PagePen(at: pagePlace(start, on: page), width: width.rawValue, scale: Double(pdfView.scaleFactor), page: page.bounds(for: .cropBox))
        line = LineBeingDrawn(page: page, width: width, color: color, pen: pen)
        file.finishDrawing = { [weak self] in self?.finishLine() }
        showLine()
        // Every place the mouse was, not only the last one before each
        // event is taken: a quick curve stays round.
        let coalesces = NSEvent.isMouseCoalescingEnabled
        NSEvent.isMouseCoalescingEnabled = false
        defer { NSEvent.isMouseCoalescingEnabled = coalesces }
        let kinds: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
        while let event = window.nextEvent(matching: kinds) {
            #if DEBUG || KIRI_SELFTEST
            let began = CACurrentMediaTime()
            #endif
            var last = event
            line?.pen.move(to: pagePlace(event.locationInWindow, on: page))
            // All that came meanwhile, and only then is it shown.
            while last.type != .leftMouseUp, let next = window.nextEvent(matching: kinds, until: .distantPast, inMode: .eventTracking, dequeue: true) {
                last = next
                line?.pen.move(to: pagePlace(next.locationInWindow, on: page))
            }
            showLine()
            #if DEBUG || KIRI_SELFTEST
            Self.lineTimesForTests.append(CACurrentMediaTime() - began)
            #endif
            if last.type == .leftMouseUp { break }
        }
        finishLine()
    }

    #if DEBUG || KIRI_SELFTEST
    /// How long each showing of a line being drawn took.
    static var lineTimesForTests: [Double] = []
    #endif

    private func pagePlace(_ point: NSPoint, on page: PDFPage) -> CGPoint { pdfView.convert(pdfView.convert(point, from: nil), to: page) }

    private func showLine() {
        guard let line else { return }
        overlay(of: line.page)?.show(line.pen, width: line.width.rawValue, color: line.color.nsColor(with: .pen))
    }

    /// The line so far is on the page for good: the mouse was let go, or
    /// the document is about to be saved. (What the mouse does after that,
    /// until it is let go, is nothing.)
    func finishLine() {
        guard let line else { return }
        self.line = nil
        file.finishDrawing = nil
        // (Off when the file was read again meanwhile: the page is no longer shown.)
        if line.page.document === file.document, canAnnotate,
           let ink = InkAnnotation.new(line.pen.strokes, width: line.width.rawValue, color: line.color.nsColor(with: .pen), on: line.page) {
            file.add([PDFFile.Mark(page: line.page, annotation: ink)], named: "Add Drawing")
            model?.annotate.drew()
        }
        overlay(of: line.page)?.endLine()
    }

    /// The color and width of the selected drawing, if they can be changed.
    func inkState(of mark: PDFFile.Mark) -> InkAnnotation.State? {
        guard let ink = mark.annotation as? InkAnnotation, Self.canChange(ink), let color = ink.value(forAnnotationKey: .color) as? NSColor,
              let look = ink.look ?? file.details(of: ink, on: mark.page).ink else { return nil }
        return InkAnnotation.State(look: look, bounds: ink.bounds, color: color)
    }

    func recolorDrawing(_ mark: PDFFile.Mark, to color: MarkColor) {
        guard let old = inkState(of: mark) else { return }
        var new = old
        new.color = color.nsColor(with: .pen)
        file.restyle(mark, from: old, to: new, named: "Change Color")
    }

    func setWidthOfSelected(_ width: PenWidth) {
        guard let mark = selectedMark, let old = inkState(of: mark), PenWidth(near: old.look.width) != width else { return }
        file.restyle(mark, from: old, to: InkAnnotation.state(old, width: width.rawValue, on: mark.page), named: "Change Line Width")
    }
}

/// A line while it is drawn, over its page: some layers with a part of it
/// each. Only the last one changes as the line grows, so that costs the same
/// however long it is. They are drawn anew by macOS at any size, and the color
/// is solid, so where two parts meet doesn't show.
final class LiveLine {
    let layer = CALayer()
    private let width: Double
    private let color: CGColor
    private let corner: CGPoint
    private let sharpness: CGFloat
    /// The part that grows.
    private var part: CAShapeLayer?
    private var path = CGMutablePath()
    /// How many steps are in it, and how many of the pen's in all.
    private var steps = 0
    private var taken = 0
    /// Which of the page's pens it is on: one that left the page is done.
    private var stroke = 0
    /// Steps in a part, before there is another.
    private static let most = 120

    /// `corner`: the page's, at the bottom left of what shows of it.
    init(width: Double, color: NSColor, frame: CGRect, corner: CGPoint, sharpness: CGFloat) {
        self.width = width
        self.color = color.cgColor
        self.corner = corner
        self.sharpness = sharpness
        layer.frame = frame
        // Nothing beside the page.
        layer.masksToBounds = true
    }

    func show(_ pen: PagePen) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while stroke < pen.done.count {
            grow(pen.done[stroke])
            stroke += 1
            part = nil
            taken = 0
        }
        if let current = pen.current { grow(current) }
    }

    private func grow(_ pen: InkPen) {
        if part == nil { begin(at: pen.start) }
        for step in pen.settled[taken...] {
            path.add(step)
            steps += 1
            if steps == Self.most {
                part?.path = path.copy()
                begin(at: step.end)
            }
        }
        taken = pen.settled.count
        let all = CGMutablePath()
        all.addPath(path)
        for step in pen.tail { all.add(step) }
        part?.path = all
    }

    private func begin(at start: CGPoint) {
        let part = CAShapeLayer()
        part.fillColor = nil
        part.strokeColor = color
        part.lineWidth = width
        part.lineCap = .round
        part.lineJoin = .round
        part.contentsScale = sharpness
        part.setAffineTransform(CGAffineTransform(translationX: -corner.x, y: -corner.y))
        layer.addSublayer(part)
        path = CGMutablePath()
        path.move(to: start)
        // (A click alone is a dot.)
        path.addLine(to: start)
        steps = 0
        self.part = part
    }
}
