import AppKit
import KiriKit
import PDFKit

/// What Kiri draws over one page of a PDF: find's matches, and the file's
/// own annotations (highlights, notes, shapes, form fields), which PDFKit
/// draws at the page's own size and scales up, so they are blurred on a
/// Retina display and when zoomed in.
///
/// PDFKit makes the overlay as large as the page unturned, places it and
/// turns it with the page: in here a place is the page's own, from the
/// bottom left corner of what shows of it. What must let the words through
/// (a match, a highlight) is multiplied into the page, which only a view
/// beside PDFKit's own layers can be: the overlay keeps one (`tint`) right
/// under itself.
final class PageOverlay: NSView {
    let page: PDFPage
    private let tint = NSView()
    private var tintNotes: AnnotationsView?
    private var notes: AnnotationsView?

    private var fills: [CALayer] = []
    private var currentFills: [CALayer] = []
    private var outlines: [CALayer] = []
    private var matchRects: [NSRect] = []
    private var currentRects: [NSRect] = []
    /// Around the annotation that is selected, line by line.
    private var selectedOutlines: [CALayer] = []
    private var selectedRects: [NSRect] = []
    /// Where a text box is taken to change its width.
    private var handles: [CALayer] = []
    private var handlePoints: [NSPoint] = []
    /// The text box that is typed in, which the text view shows.
    private var leftOut: PDFAnnotation?
    /// The line that is being drawn on it.
    private var line: LiveLine?
    /// How large the page shows: the outline is as thin at any size.
    private var scale: CGFloat = 1

    init(page: PDFPage) {
        self.page = page
        super.init(frame: .zero)
        wantsLayer = true
        tint.wantsLayer = true
        tint.compositingFilter = CIFilter(name: "CIMultiplyBlendMode")
        annotationsChanged()
    }

    /// The page has other annotations, or one has another color. (How they
    /// are drawn here is only `displaysAnnotations`, which isn't written to
    /// a file.)
    func annotationsChanged() {
        tintNotes?.removeFromSuperview()
        tintNotes = nil
        notes?.removeFromSuperview()
        notes = nil
        // Only on a page that has some to draw: PDFKit does links itself.
        let drawn = page.annotations.filter { $0.shouldDisplay && $0.type != "Popup" && $0 !== leftOut }
        let draws = drawn.contains { $0.type != "Link" }
        if page.displaysAnnotations == draws { page.displaysAnnotations = !draws }
        guard draws else { return }
        let highlights = drawn.filter { $0.type == "Highlight" }
        if !highlights.isEmpty { tintNotes = add(highlights, to: tint, isTint: true) }
        // (A highlight's own sign that it has a note is over the text.)
        let others = drawn.filter { $0.type != "Highlight" || !PDFFile.isBlank($0.contents) }
        if !others.isEmpty { notes = add(others, to: self) }
    }

    /// One is somewhere else: only drawn again.
    func annotationsMoved() {
        notes?.needsDisplay = true
        tintNotes?.needsDisplay = true
    }

    /// Shows a line that is being drawn, as far as it is.
    func show(_ pen: PagePen, width: Double, color: NSColor) {
        guard let layer else { return }
        if line == nil {
            let new = LiveLine(width: width, color: color, frame: layer.bounds, corner: page.bounds(for: .cropBox).origin,
                               sharpness: (window?.backingScaleFactor ?? 2) * max(1, scale))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.addSublayer(new.layer)
            CATransaction.commit()
            line = new
        }
        line?.show(pen)
    }

    /// It is an annotation now, which shows from the same moment on.
    func endLine() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line?.layer.removeFromSuperlayer()
        CATransaction.commit()
        line = nil
    }

    /// Leaves out the text box that is typed in; nil for none.
    func leaveOut(_ annotation: PDFAnnotation?) {
        guard leftOut !== annotation else { return }
        leftOut = annotation
        annotationsChanged()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    private func add(_ annotations: [PDFAnnotation], to host: NSView, isTint: Bool = false) -> AnnotationsView {
        let view = AnnotationsView(page: page, annotations: annotations, isTint: isTint)
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)
        return view
    }

    /// Clicks are the page's.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: The tint under it

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        tint.removeFromSuperview()
        guard let superview else { return }
        superview.addSubview(tint, positioned: .below, relativeTo: self)
        follow()
    }

    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        follow()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        follow()
        place()
    }

    override var frameRotation: CGFloat {
        didSet { follow() }
    }

    private func follow() {
        guard tint.superview != nil else { return }
        if tint.frame.size != frame.size { tint.setFrameSize(frame.size) }
        if tint.frame.origin != frame.origin { tint.setFrameOrigin(frame.origin) }
        if tint.frameRotation != frameRotation { tint.frameRotation = frameRotation }
    }

    /// The pages are shown at another size: what is drawn is drawn anew,
    /// as sharp as it can be there.
    func show(at scale: CGFloat) {
        guard scale != self.scale else { return }
        self.scale = scale
        place()
        tintNotes?.needsDisplay = true
        notes?.needsDisplay = true
    }

    // MARK: Matches

    /// Marks find's matches (rects on the page), and the one it is on.
    func mark(_ rects: [NSRect], current: [NSRect]) {
        guard rects != matchRects || current != currentRects else { return }
        matchRects = rects
        currentRects = current
        place()
    }

    /// Outlines the selected annotation (rects on the page), or nothing.
    func select(_ rects: [NSRect], handles points: [NSPoint] = []) {
        guard rects != selectedRects || points != handlePoints else { return }
        selectedRects = rects
        handlePoints = points
        place()
    }

    #if DEBUG || KIRI_SELFTEST
    var selectedForTests: [NSRect] { selectedRects }
    var handlesForTests: [NSPoint] { handlePoints }
    var marksForTests: (matches: [NSRect], current: [NSRect]) { (matchRects, currentRects) }
    /// The color drawn at a point of the page, in the layer under the text
    /// or over it; nil for none.
    func colorForTests(at point: CGPoint, under: Bool) -> NSColor? {
        guard let view: NSView = under ? tintNotes : notes, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: image)
        let box = page.bounds(for: .cropBox), across = CGFloat(image.pixelsWide) / box.width, up = CGFloat(image.pixelsHigh) / box.height
        let color = image.colorAt(x: Int((point.x - box.minX) * across), y: Int((box.maxY - point.y) * up))
        return color.flatMap { $0.alphaComponent > 0.05 ? $0 : nil }
    }
    /// How many parts the line that is being drawn has.
    var lineForTests: Int { line?.layer.sublayers?.count ?? 0 }
    /// What the line being drawn looks like, and an annotation, alone and at
    /// the size they show.
    func pictureOfLineForTests() -> NSBitmapImageRep? { picture { line?.layer.render(in: $0) } }
    /// (`alone`: from its own corner, so one that moved is the same picture.)
    func pictureForTests(of annotation: PDFAnnotation, alone: Bool = false) -> NSBitmapImageRep? {
        let box = page.bounds(for: .cropBox), at = annotation.bounds
        return picture { context in
            if alone { context.translateBy(x: box.minX - at.minX + 20, y: box.minY - at.minY + 20) }
            AnnotationsView.draw(annotation, of: page, in: context)
        }
    }
    private func picture(_ draw: (CGContext) -> Void) -> NSBitmapImageRep? {
        let sharp = scale * 2, wide = Int(bounds.width * sharp), high = Int(bounds.height * sharp)
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                           isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: wide * 4, bitsPerPixel: 32),
              let context = NSGraphicsContext(bitmapImageRep: image)?.cgContext else { return nil }
        context.scaleBy(x: sharp, y: sharp)
        draw(context)
        return image
    }
    var drawsAnnotationsForTests: (highlights: Int, others: Int) { (tintNotes?.annotations.count ?? 0, notes?.annotations.count ?? 0) }
    #endif

    private func place() {
        let corner = page.bounds(for: .cropBox).origin
        func here(_ rect: NSRect) -> NSRect { rect.offsetBy(dx: -corner.x, dy: -corner.y) }
        guard let layer, let under = tint.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        put(&fills, matchRects.map { here($0).insetBy(dx: -1, dy: 0) }, in: under)
        put(&currentFills, currentRects.map { here($0).insetBy(dx: -1, dy: 0) }, in: under)
        put(&outlines, currentRects.map { here($0).insetBy(dx: -1 - 1.5 / scale, dy: -1.5 / scale) }, in: layer)
        put(&selectedOutlines, selectedRects.map { here($0).insetBy(dx: -4 / scale, dy: -4 / scale) }, in: layer)
        let radius = 4.5 / scale, out = 4 / scale
        put(&handles, handlePoints.map { point in
            // On the outline, which is a little outside the box.
            let middle = selectedRects.first.map { CGPoint(x: $0.midX, y: $0.midY) } ?? point
            let dx = abs(point.x - middle.x) > abs(point.y - middle.y) ? (point.x > middle.x ? out : -out) : 0
            let dy = dx == 0 ? (point.y > middle.y ? out : -out) : 0
            return here(NSRect(x: point.x + dx - radius, y: point.y + dy - radius, width: 2 * radius, height: 2 * radius))
        }, in: layer)
        CATransaction.commit()
        updateColors()
    }

    private func put(_ layers: inout [CALayer], _ rects: [NSRect], in host: CALayer) {
        while layers.count > rects.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < rects.count {
            let layer = CALayer()
            layer.cornerRadius = 2.5
            host.addSublayer(layer)
            layers.append(layer)
        }
        for (layer, rect) in zip(layers, rects) { layer.frame = rect }
    }

    /// The theme's colors for matches as in the editor (`EditorMarks`), its
    /// light ones: the page is white in every theme.
    func updateColors() {
        guard !fills.isEmpty || !outlines.isEmpty || !selectedOutlines.isEmpty else { return }
        var match: CGColor?, current: CGColor?, outline: CGColor?, focus: CGColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            match = NSColor.honey(Honey.accentSoft).cgColor
            current = NSColor.honey(Honey.selection).cgColor
            outline = NSColor.honey(Honey.accent).cgColor
            focus = NSColor.honey(Honey.focus).cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fills.forEach { $0.backgroundColor = match }
        currentFills.forEach { $0.backgroundColor = current }
        outlines.forEach {
            $0.borderColor = outline
            $0.borderWidth = 1.5 / scale
            $0.cornerRadius = 2.5 + 1.5 / scale
        }
        selectedOutlines.forEach {
            $0.borderColor = focus
            $0.borderWidth = 2 / scale
            $0.cornerRadius = 4 / scale
        }
        handles.forEach {
            $0.backgroundColor = .white
            $0.borderColor = focus
            $0.borderWidth = 2 / scale
            $0.cornerRadius = 4.5 / scale
        }
        CATransaction.commit()
    }
}

/// Draws some of a page's annotations as large as they show. (On paper,
/// `SheetPrintView` draws them with the same code.)
final class AnnotationsView: NSView {
    private let page: PDFPage
    let annotations: [PDFAnnotation]
    /// Under the text, where the highlights' color is. (Over it, a
    /// highlight only has the sign of its note.)
    private let isTint: Bool

    init(page: PDFPage, annotations: [PDFAnnotation], isTint: Bool) {
        self.page = page
        self.isTint = isTint
        self.annotations = annotations
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for annotation in annotations { Self.draw(annotation, of: page, isTint: isTint, in: context) }
    }

    static func draw(_ annotation: PDFAnnotation, of page: PDFPage, isTint: Bool = false, in context: CGContext) {
        let box = page.bounds(for: .cropBox)
        let own = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        context.saveGState()
        defer { context.restoreGState() }
        switch annotation {
        case let note as NoteAnnotation:
            context.concatenate(own)
            note.drawIcon(turn: page.rotation, in: context)
        case let box as TextBoxAnnotation:
            context.concatenate(own)
            box.draw(with: .cropBox, in: context)
        case let ink as InkAnnotation where ink.look != nil:
            context.concatenate(own)
            ink.draw(with: .cropBox, in: context)
        case _ where annotation.type == "Highlight" && !isTint:
            context.concatenate(own)
            drawSign(of: annotation, on: page, in: context)
        default:
            // An annotation draws itself on the page as it is turned; this
            // view is turned already. (Kiri's own draw in the page's space.)
            context.concatenate(page.transform(for: .cropBox).inverted().concatenating(own))
            annotation.draw(with: .cropBox, in: context)
            guard !isTint else { break }
            context.restoreGState()
            context.saveGState()
            context.concatenate(own)
            drawSign(of: annotation, on: page, in: context)
        }
    }

    /// A small sheet at the end of a mark that has a note.
    private static func drawSign(of annotation: PDFAnnotation, on page: PDFPage, in context: CGContext) {
        guard MarkKind(subtype: annotation.type ?? "") != nil, !PDFFile.isBlank(annotation.contents), let line = PDFViewer.lines(of: annotation).last else { return }
        let turned = TurnedPage(page), shown = turned.shown(line)
        let place = turned.kept(CGRect(x: shown.maxX - 4, y: shown.maxY - 4, width: 10, height: 10))
        NoteAnnotation.drawIcon(in: turned.page(place), turn: page.rotation, color: annotation.value(forAnnotationKey: .color) as? NSColor, context)
    }
}
