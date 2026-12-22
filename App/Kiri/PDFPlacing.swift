import AppKit
import KiriKit
import PDFKit

/// Notes, text boxes and drawings under the mouse and the arrow keys: a
/// click opens one or selects it, a drag moves it or changes a text box's
/// width, and, with a tool on, puts a new one on the page (a line is
/// `PDFDrawing`'s). Nothing leaves its page.
/// Places are those of the page as it shows (`TurnedPage`), so a turned or
/// cropped page is no different.
extension PDFViewer {
    /// How far the mouse goes before a click is a drag, in points of the screen.
    private static let slack: CGFloat = 3
    /// How far from a handle still takes it, in points of the screen.
    private static let reach: CGFloat = 8
    static let step: CGFloat = 1
    static let largeStep: CGFloat = 10

    /// It can be moved. (Not a callout: its line would stay behind. Nor one
    /// that is stretched: it would get another form in the file.)
    func canMove(_ mark: PDFFile.Mark) -> Bool {
        guard canAnnotate, Self.canChange(mark.annotation) else { return false }
        switch mark.annotation.type {
        case "Text", "Ink": return !file.details(of: mark.annotation, on: mark.page).isStretched
        case "FreeText":
            let details = file.details(of: mark.annotation, on: mark.page)
            return !details.isCallout && !details.isStretched
        default: return false
        }
    }

    /// Its text, look and width can be changed.
    func canEditBox(_ mark: PDFFile.Mark) -> Bool {
        mark.annotation.type == "FreeText" && canAnnotate && Self.canChange(mark.annotation) && file.details(of: mark.annotation, on: mark.page).editable
    }

    private static func frame(of mark: PDFFile.Mark) -> CGRect { TurnedPage(mark.page).shown(mark.annotation.bounds) }

    static func handles(of mark: PDFFile.Mark) -> [CGPoint] {
        let turned = TurnedPage(mark.page), frame = frame(of: mark)
        return [CGPoint(x: frame.minX, y: frame.midY), CGPoint(x: frame.maxX, y: frame.midY)].map(turned.page)
    }

    private func place(_ point: NSPoint, on page: PDFPage) -> CGPoint {
        TurnedPage(page).shown(pdfView.convert(pdfView.convert(point, from: nil), to: page))
    }

    /// The handle of the selected text box at a point of the window.
    private func handle(at point: NSPoint) -> (mark: PDFFile.Mark, left: Bool)? {
        guard !isWriting, let mark = selectedMark, canEditBox(mark) else { return nil }
        let here = pdfView.convert(point, from: nil)
        let far = Self.handles(of: mark).map { handle -> CGFloat in
            let there = pdfView.convert(handle, from: mark.page)
            return hypot(there.x - here.x, there.y - here.y)
        }
        guard let least = far.min(), least <= Self.reach else { return nil }
        return (mark, far[0] == least)
    }

    /// The mouse went down on the pages; true when this was all there is to
    /// it, and PDFKit is to know nothing.
    func takeMouse(_ event: NSEvent) -> Bool {
        let point = event.locationInWindow
        if finishWriting(focusPages: true), annotation(at: point) == nil { return true }
        guard isReady else { return false }
        if model?.annotate.tool == .pen, canAnnotate {
            // Whatever is under it: the pen draws there too.
            if let page = pdfView.page(for: pdfView.convert(point, from: nil), nearest: false) { drawLine(from: point, on: page) }
            return true
        }
        if let tool = model?.annotate.tool, tool.isForOne, canAnnotate {
            let under = annotation(at: point)
            if let under, under.annotation.type == (tool == .note ? "Text" : "FreeText") {
                model?.annotate.toolUsed()
                open(under)
                return true
            }
            // Beside the pages, nothing is meant.
            guard let page = pdfView.page(for: pdfView.convert(point, from: nil), nearest: false) else { return true }
            if tool == .note {
                addNote(at: pdfView.convert(pdfView.convert(point, from: nil), to: page), on: page)
            } else {
                drawTextBox(from: point, on: page)
            }
            return true
        }
        if let handle = handle(at: point) {
            pull(handle.mark, left: handle.left, from: point)
            return true
        }
        guard let mark = annotation(at: point) ?? readable(at: point) else { return false }
        // A line is often drawn around the very words that are to be marked.
        if mark.annotation.type == "Ink", model?.annotate.tool != nil { return false }
        guard canMove(mark) else {
            // One that is only read, or a callout.
            guard mark.annotation.type == "Text" || mark.annotation.type == "FreeText" else { return false }
            if canAnnotate, Self.canChange(mark.annotation) { select(mark) } else { deselectAnnotation() }
            if mark.annotation.type == "Text" || event.clickCount == 2 { open(mark) }
            return true
        }
        let again = selectedMark?.annotation === mark.annotation
        select(mark)
        if drag(mark, from: point) { return true }
        // What someone wrote about a drawing.
        if mark.annotation.type == "Ink", PDFFile.isBlank(mark.annotation.contents) { return true }
        // A note opens with a click, a text box with a second one.
        if mark.annotation.type == "Text" || again || event.clickCount == 2 { open(mark) }
        return true
    }

    /// A note that can be read, though not changed: a locked one, or any in
    /// a file that can't be annotated.
    private func readable(at point: NSPoint) -> PDFFile.Mark? {
        let here = pdfView.convert(point, from: nil)
        guard let page = pdfView.page(for: here, nearest: false) else { return nil }
        let place = pdfView.convert(here, to: page)
        return page.annotations.last { $0.type == "Text" && $0.shouldDisplay && !file.details(of: $0, on: page).isReply && $0.bounds.contains(place) }
            .map { PDFFile.Mark(page: page, annotation: $0) }
    }

    /// Follows the mouse until it is let go: `body` gets where it is once it
    /// has gone far enough, and nothing more. False for a click.
    private func follow(from start: NSPoint, _ body: (NSPoint) -> Void) -> Bool {
        guard let window = pdfView.window else { return false }
        var dragged = false
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = event.locationInWindow
            if !dragged, hypot(point.x - start.x, point.y - start.y) >= Self.slack { dragged = true }
            if dragged { body(point) }
            if event.type == .leftMouseUp { break }
        }
        return dragged
    }

    private func drag(_ mark: PDFFile.Mark, from start: NSPoint) -> Bool {
        let turned = TurnedPage(mark.page), old = mark.annotation.bounds, frame = turned.shown(old), from = place(start, on: mark.page)
        let dragged = follow(from: start) { point in
            let to = place(point, on: mark.page)
            mark.annotation.bounds = turned.page(turned.kept(frame.offsetBy(dx: to.x - from.x, dy: to.y - from.y)))
            moved(mark)
        }
        let new = mark.annotation.bounds
        if dragged, new != old { file.move(mark, from: old, to: new, named: "Move \(Self.what(mark))") }
        return dragged
    }

    private func pull(_ mark: PDFFile.Mark, left: Bool, from start: NSPoint) {
        guard let copy = editableCopy(of: mark) else { return }
        let turned = TurnedPage(mark.page), frame = Self.frame(of: mark), new = PDFFile.Mark(page: mark.page, annotation: copy)
        let off = place(start, on: mark.page).x - (left ? frame.minX : frame.maxX)
        file.swap(mark, for: new)
        overlay(of: mark.page)?.annotationsChanged()
        let dragged = follow(from: start) { point in
            let wide = TextBoxPlace.pulled(frame, leftSide: left, to: place(point, on: mark.page).x - off, on: turned)
            setWidth(of: copy, to: wide, on: turned)
            moved(new)
        }
        file.swap(new, for: mark)
        if dragged, abs(Self.frame(of: new).width - frame.width) > 0.01 {
            file.replace(mark, with: new, named: "Change Width")
        } else {
            overlay(of: mark.page)?.annotationsChanged()
            refreshSelection()
        }
    }

    private func setWidth(of box: TextBoxAnnotation, to frame: CGRect, on turned: TurnedPage) {
        let height = box.layout(width: frame.width).height
        box.bounds = turned.page(TextBoxPlace.frame(corner: CGPoint(x: frame.minX, y: frame.maxY), width: frame.width, height: height, on: turned))
    }

    /// The Text Box tool: a click, or a drag for the width.
    private func drawTextBox(from start: NSPoint, on page: PDFPage) {
        deselectAnnotation()
        pdfView.clearSelection()
        guard let annotate = model?.annotate else { return }
        let turned = TurnedPage(page), from = turned.kept(CGRect(origin: place(start, on: page), size: .zero)).origin
        var to = from
        let line = TextBoxLayout.lineHeight(annotate.textStyle)
        let dragged = follow(from: start) { point in
            to = place(point, on: page)
            let new = TextBoxPlace.new(from: from, to: to, lineHeight: line, on: turned)
            let height = line.rounded(.up) + 2 * TextBoxPlace.padding
            overlay(of: page)?.select([turned.page(TextBoxPlace.frame(corner: new.corner, width: new.width, height: height, on: turned))])
        }
        addTextBox(from: from, to: dragged ? to : from, on: page)
    }

    /// It is somewhere else, for now: only what is drawn follows.
    private func moved(_ mark: PDFFile.Mark) {
        overlay(of: mark.page)?.annotationsMoved()
        showSelection(of: mark)
    }

    static func what(_ mark: PDFFile.Mark) -> String {
        switch mark.annotation.type {
        case "Text": "Note"
        case "Ink": "Drawing"
        default: "Text Box"
        }
    }

    /// An arrow key: `x` and `y` as the page shows. False when nothing that
    /// can move is selected.
    func nudge(x: CGFloat, y: CGFloat) -> Bool {
        guard !isWriting, let mark = selectedMark, canMove(mark) else { return false }
        let turned = TurnedPage(mark.page), frame = Self.frame(of: mark)
        let new = turned.kept(frame.offsetBy(dx: x, dy: y))
        if new != frame { file.nudge(mark, to: turned.page(new), named: "Move \(Self.what(mark))") }
        return true
    }

    // MARK: Size and color of a text box

    /// The size of the text box that is selected or typed in; nil for
    /// anything else.
    var selectedStyle: TextBoxStyle? {
        if let box = file.typing?.mark.annotation as? TextBoxAnnotation { return box.style }
        guard let mark = selectedMark, canEditBox(mark) else { return nil }
        return (mark.annotation as? TextBoxAnnotation)?.style ?? file.details(of: mark.annotation, on: mark.page).style
    }

    func restyleSelected(_ style: TextBoxStyle, named name: String) {
        guard let old = selectedStyle, old != style else { return }
        if let box = file.typing?.mark.annotation as? TextBoxAnnotation {
            file.restyleTyped(style)
            boxText?.restyle(box)
            placeWriting()
            publishSelected()
            return
        }
        guard let mark = selectedMark, let copy = editableCopy(of: mark) else { return }
        copy.set(style)
        copy.fit(on: mark.page)
        file.replace(mark, with: PDFFile.Mark(page: mark.page, annotation: copy), named: name)
    }

    // MARK: The pointer

    /// What the pointer is at a point of the window, when it isn't PDFKit's
    /// to say.
    func cursor(at point: NSPoint) -> NSCursor? {
        guard isReady else { return nil }
        if let tool = model?.annotate.tool, tool.mark == nil, canAnnotate { return .crosshair }
        if model?.annotate.tool != nil, annotation(at: point)?.annotation.type == "Ink" { return nil }
        if handle(at: point) != nil { return .resizeLeftRight }
        guard let type = annotation(at: point)?.annotation.type ?? readable(at: point)?.annotation.type else { return nil }
        return ["Text", "FreeText", "Ink"].contains(type) ? .arrow : nil
    }
}
