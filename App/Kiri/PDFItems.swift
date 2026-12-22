import AppKit
import KiriKit
import PDFKit

// The notes and text boxes Kiri puts on a page. Each draws itself, on the
// page's overlay (`PageOverlay`) and, when PDFKit writes the file, into the
// annotation's appearance: what other apps show is what showed here, line
// for line, and as lines and text, not a picture. PDFKit draws in the
// page's own space; a turned page's item turns itself the other way, so it
// is upright. (A note doesn't in the file: the standard has readers keep it
// upright themselves.)

nonisolated extension TurnedPage {
    init(_ page: PDFPage) { self.init(box: page.bounds(for: .cropBox), rotation: page.rotation) }

    /// From places as shown (from the bottom left corner) to the page's.
    var transform: CGAffineTransform {
        let origin = page(CGPoint.zero), x = page(CGPoint(x: 1, y: 0)), y = page(CGPoint(x: 0, y: 1))
        return CGAffineTransform(a: x.x - origin.x, b: x.y - origin.y, c: y.x - origin.x, d: y.y - origin.y, tx: origin.x, ty: origin.y)
    }
}

/// A note: a small sheet of paper on the page, whose text is in a card
/// (`NoteCard`). Notes of other apps are read as this class too
/// (`PDFItemClasses`), so all of them look the same here; in the file one
/// keeps the look it had until it gets another color.
nonisolated final class NoteAnnotation: PDFAnnotation, @unchecked Sendable {
    /// PDFKit gives every note this size, and Acrobat's are close to it.
    static let side: CGFloat = 24

    /// Kiri draws it into the file. (Set on the main thread, where files
    /// are written.)
    var drawsItself = false
    /// It as it was before it got another color, which drew it anew: with
    /// that undone, this draws what it looked like, into the file.
    private var kept: PDFAnnotation?

    func keepLook() {
        if !drawsItself, kept == nil { kept = copy() as? PDFAnnotation }
    }

    /// A new one around `middle` (as shown), kept on the page.
    static func new(at middle: CGPoint, color: NSColor, on page: PDFPage) -> NoteAnnotation {
        let turned = TurnedPage(page)
        let frame = turned.kept(CGRect(x: middle.x - side / 2, y: middle.y - side / 2, width: side, height: side))
        let note = NoteAnnotation(bounds: turned.page(frame), forType: .text, withProperties: nil)
        note.iconType = .note
        note.color = color
        // PDFKit signs what is new with the Mac's user name.
        note.userName = nil
        note.contents = ""
        note.drawsItself = true
        return note
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        if drawsItself {
            drawIcon(turn: 0, in: context)
        } else if let kept {
            // (It may have been moved since.)
            if kept.bounds != bounds { kept.bounds = bounds }
            kept.draw(with: box, in: context)
        } else {
            super.draw(with: box, in: context)
        }
    }

    /// In the page's space; `turn` is the page's, clockwise.
    func drawIcon(turn: Int, in context: CGContext) {
        Self.drawIcon(in: bounds, turn: turn, color: value(forAnnotationKey: .color) as? NSColor, context)
    }

    /// A sheet with a folded corner and three lines on it, in `color` and a
    /// darker shade of it.
    static func drawIcon(in bounds: CGRect, turn: Int, color: NSColor?, _ context: CGContext) {
        let color = color?.usingColorSpace(.sRGB) ?? NSColor(honeyRGB: Honey.markYellow.fill)
        let known = MarkColor(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
        let ink = known.map { NSColor(honeyRGB: $0.value(with: .text)) } ?? color.blended(withFraction: 0.6, of: .black) ?? .black
        let place = TurnedPage(box: bounds, rotation: turn)
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(place.transform)
        context.scaleBy(x: place.size.width / 24, y: place.size.height / 24)
        let sheet = CGMutablePath()
        sheet.move(to: CGPoint(x: 6, y: 2))
        sheet.addArc(tangent1End: CGPoint(x: 3, y: 2), tangent2End: CGPoint(x: 3, y: 5), radius: 3)
        sheet.addArc(tangent1End: CGPoint(x: 3, y: 22), tangent2End: CGPoint(x: 6, y: 22), radius: 3)
        sheet.addArc(tangent1End: CGPoint(x: 21, y: 22), tangent2End: CGPoint(x: 21, y: 19), radius: 3)
        sheet.addLine(to: CGPoint(x: 21, y: 8))
        sheet.addLine(to: CGPoint(x: 15, y: 2))
        sheet.closeSubpath()
        context.setLineWidth(1.4)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.setFillColor(color.cgColor)
        context.setStrokeColor(ink.cgColor)
        context.addPath(sheet)
        context.drawPath(using: .fillStroke)
        context.addLines(between: [CGPoint(x: 21, y: 8), CGPoint(x: 15, y: 8), CGPoint(x: 15, y: 2)])
        for (y, end) in [(17.5, 17.0), (13.5, 17.0), (9.5, 11.5)] {
            context.move(to: CGPoint(x: 7, y: y))
            context.addLine(to: CGPoint(x: end, y: y))
        }
        context.strokePath()
    }
}

/// How a text box's text is laid out: the one way for the page, the file
/// and the text being typed (`BoxTextView`), so its lines break the same in
/// all three. Its own fonts, and points of the page.
nonisolated struct TextBoxLayout {
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    let container: NSTextContainer

    /// `width`: the box's.
    init(_ text: String, _ style: TextBoxStyle, alignment: NSTextAlignment, width: CGFloat) {
        storage = NSTextStorage(string: text, attributes: Self.attributes(style, alignment))
        container = NSTextContainer(size: NSSize(width: max(1, width - 2 * TextBoxPlace.padding), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.usesFontLeading = true
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    static func font(_ style: TextBoxStyle) -> NSFont {
        NSFont(name: style.font, size: style.size) ?? NSFont(name: TextBoxStyle.plainFont, size: style.size) ?? .systemFont(ofSize: style.size)
    }

    static func attributes(_ style: TextBoxStyle, _ alignment: NSTextAlignment) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        return [.font: font(style), .paragraphStyle: paragraph,
                .foregroundColor: NSColor(srgbRed: style.color[0], green: style.color[1], blue: style.color[2], alpha: 1)]
    }

    static func lineHeight(_ style: TextBoxStyle) -> CGFloat { NSLayoutManager().defaultLineHeight(for: font(style)) }

    /// The box's height around its text: at least a line's.
    var height: CGFloat {
        manager.ensureLayout(for: container)
        let used = max(manager.usedRect(for: container).height, manager.extraLineFragmentRect.maxY)
        let line = (storage.length > 0 ? storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil).map(manager.defaultLineHeight) ?? 0
        return max(used, line).rounded(.up) + 2 * TextBoxPlace.padding
    }

    /// Where each line begins, for the self-test.
    var lineStarts: [Int] {
        manager.ensureLayout(for: container)
        var starts: [Int] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            starts.append(manager.characterIndexForGlyph(at: glyphs.location))
        }
        return starts
    }
}

/// A text box that Kiri made, or made again from another app's to change
/// it. One that was read from a file is PDFKit's own, with the look it has
/// there; changing its text, size, color or width puts one of these in its
/// place (`PDFFile.replace`), so undoing brings the very same back.
nonisolated final class TextBoxAnnotation: PDFAnnotation, @unchecked Sendable {
    private(set) var style = TextBoxStyle(color: [0, 0, 0])
    private(set) var textAlignment = NSTextAlignment.left
    private var background: NSColor?
    /// The page's, clockwise.
    private var turn = 0

    static func new(frame: CGRect, style: TextBoxStyle, on page: PDFPage) -> TextBoxAnnotation {
        make(bounds: TurnedPage(page).page(frame), text: "", style: style, alignment: .left, background: nil, turn: page.rotation)
    }

    /// The same as `other` (as `details` has it), to be changed.
    static func copy(of other: PDFAnnotation, _ details: PDFDetails, on page: PDFPage) -> TextBoxAnnotation? {
        if let own = other as? TextBoxAnnotation {
            let new = make(bounds: own.bounds, text: own.contents ?? "", style: own.style, alignment: own.textAlignment, background: own.background, turn: own.turn)
            new.takeIdentity(of: own)
            return new
        }
        guard let style = details.style else { return nil }
        let background = other.value(forAnnotationKey: .color) as? NSColor
        let new = make(bounds: other.bounds, text: other.contents ?? "", style: style,
                       alignment: details.alignment, background: background, turn: page.rotation)
        new.takeIdentity(of: other)
        return new
    }

    private static func make(bounds: CGRect, text: String, style: TextBoxStyle, alignment: NSTextAlignment, background: NSColor?, turn: Int) -> TextBoxAnnotation {
        let box = TextBoxAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        box.userName = nil
        // (`color` of a text box is its paper.)
        box.color = background ?? .clear
        box.background = background
        box.textAlignment = alignment
        box.setValue(alignment == .center ? 1 : alignment == .right ? 2 : 0, forAnnotationKey: PDFAnnotationKey(rawValue: "/Q"))
        box.turn = turn
        if turn != 0 { box.setValue(turn, forAnnotationKey: PDFAnnotationKey(rawValue: "/Rotate")) }
        box.contents = text
        box.set(style)
        return box
    }

    /// Its name in the file and who made it, which stay when it changes.
    private func takeIdentity(of other: PDFAnnotation) {
        userName = other.userName
        let name = PDFAnnotationKey(rawValue: "/NM")
        if let id = other.value(forAnnotationKey: name) { setValue(id, forAnnotationKey: name) }
    }

    func set(_ style: TextBoxStyle) {
        self.style = style
        setValue(style.appearance, forAnnotationKey: .defaultAppearance)
    }

    func layout(width: CGFloat) -> TextBoxLayout { TextBoxLayout(contents ?? "", style, alignment: textAlignment, width: width) }

    /// Makes it as high as its text at `width`, from the top left corner it
    /// has (as shown), and keeps it on the page.
    func fit(width: CGFloat? = nil, on page: PDFPage) {
        let turned = TurnedPage(page), frame = turned.shown(bounds)
        let width = width ?? frame.width
        let new = TextBoxPlace.frame(corner: CGPoint(x: frame.minX, y: frame.maxY), width: width, height: layout(width: width).height, on: turned)
        bounds = turned.page(new)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let place = TurnedPage(box: bounds, rotation: turn), size = place.size
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(place.transform)
        if let background {
            context.setFillColor(background.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
        }
        let layout = layout(width: size.width)
        // From the top, as text is laid out.
        context.translateBy(x: TextBoxPlace.padding, y: size.height - TextBoxPlace.padding)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        layout.manager.drawGlyphs(forGlyphRange: layout.manager.glyphRange(for: layout.container), at: .zero)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Has PDFKit read notes and drawings as Kiri's classes, so they can be
/// changed.
nonisolated final class PDFItemClasses: NSObject, PDFDocumentDelegate, Sendable {
    static let shared = PDFItemClasses()

    func `class`(forAnnotationType annotationType: String) -> AnyClass {
        switch annotationType {
        case "Text": NoteAnnotation.self
        case "Ink": InkAnnotation.self
        default: PDFAnnotation.self
        }
    }
}
