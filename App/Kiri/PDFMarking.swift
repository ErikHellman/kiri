import AppKit
import KiriKit
import PDFKit

/// Marking the text of a PDF and changing its annotations: a tool on the
/// selected text, a click that selects an annotation (also one another app
/// made), its color, and Delete. Notes and text boxes are `PDFWriting` and
/// `PDFPlacing`, the pen is `PDFDrawing`. The edits themselves, and undoing them, are
/// `PDFFile`'s; the page's overlay draws them (`PageOverlay`).
extension PDFViewer {
    var canAnnotate: Bool { isReady && file.canAnnotate }

    /// Some text is selected.
    var hasTextSelection: Bool { pdfView.currentSelection?.pages.isEmpty == false && !selectedLines.isEmpty }

    /// The selection, line by line, on each page.
    private var selectedLines: [(page: PDFPage, rects: [CGRect])] {
        var found: [(page: PDFPage, rects: [CGRect])] = []
        for line in pdfView.currentSelection?.selectionsByLine() ?? [] {
            for page in line.pages {
                let rect = line.bounds(for: page)
                // (The end of a line that is empty.)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                if let i = found.firstIndex(where: { $0.page === page }) { found[i].rects.append(rect) } else { found.append((page, [rect])) }
            }
        }
        return found
    }

    /// Marks the selected text: an annotation on each page it is on, all one
    /// undo step. Text that is marked so already only takes the color.
    func mark(_ kind: MarkKind, _ color: MarkColor) -> Bool {
        let lines = selectedLines
        guard canAnnotate, !lines.isEmpty else { return false }
        pdfView.clearSelection()
        deselectAnnotation()
        if lines.count == 1, let same = marked(lines[0].rects, on: lines[0].page, kind) {
            if self.color(of: same.annotation) != color { file.recolor(same, to: color.nsColor(for: kind), named: "Change Color") }
            return true
        }
        // A smaller mark of that kind inside it goes, or its text would be
        // marked twice, and darker.
        file.remove(lines.flatMap { within($0.rects, on: $0.page, kind) }, named: kind.name)
        file.add(lines.map { page, rects in
            PDFFile.Mark(page: page, annotation: Self.annotation(kind, color, over: rects, on: page))
        }, named: kind.name)
        Telemetry.track("pdf_annotate", ["tool": kind.rawValue])
        announce("\(kind.name), \(color.name)")
        return true
    }

    private static func annotation(_ kind: MarkKind, _ color: MarkColor, over rects: [CGRect], on page: PDFPage) -> PDFAnnotation {
        let bounds = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        let annotation = PDFAnnotation(bounds: bounds, forType: PDFAnnotationSubtype(rawValue: "/" + kind.subtype), withProperties: nil)
        annotation.color = color.nsColor(for: kind)
        annotation.quadrilateralPoints = rects.flatMap { MarkCorners.points($0, turn: turn(of: $0, on: page)) }.map {
            NSValue(point: NSPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY))
        }
        // PDFKit signs a new annotation with the Mac's user name. A file that
        // is passed on says nothing of who marked it.
        annotation.userName = nil
        return annotation
    }

    /// How the text at `rect` lies, by the whole line it is in.
    private static func turn(of rect: CGRect, on page: PDFPage) -> Int {
        func middle(_ index: Int) -> CGPoint? {
            page.selection(for: NSRange(location: index, length: 1))?.bounds(for: page).middle
        }
        let line = page.selectionForLine(at: rect.middle)
        guard let range = line.flatMap({ $0.numberOfTextRanges(on: page) > 0 ? $0.range(at: 0, on: page) : nil }), range.length > 1,
              let first = middle(range.location), let last = middle(range.location + range.length - 1) else {
            return MarkCorners.turn(from: .zero, to: .zero, rotation: page.rotation)
        }
        return MarkCorners.turn(from: first, to: last, rotation: page.rotation)
    }

    /// The mark of that kind over exactly these lines.
    private func marked(_ rects: [CGRect], on page: PDFPage, _ kind: MarkKind) -> PDFFile.Mark? {
        page.annotations.first { annotation in
            guard annotation.type == kind.subtype, Self.canChange(annotation) else { return false }
            let theirs = Self.lines(of: annotation)
            return theirs.count == rects.count && zip(theirs, rects).allSatisfy { a, b in
                abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.maxX - b.maxX) < 1 && abs(a.maxY - b.maxY) < 1
            }
        }.map { PDFFile.Mark(page: page, annotation: $0) }
    }

    /// The marks of that kind with nothing outside these lines, and with no
    /// note of someone's in them.
    private func within(_ rects: [CGRect], on page: PDFPage, _ kind: MarkKind) -> [PDFFile.Mark] {
        page.annotations.filter { annotation in
            annotation.type == kind.subtype && Self.canChange(annotation) && annotation.contents?.isEmpty != false && annotation.popup == nil
                && Self.lines(of: annotation).allSatisfy { line in rects.contains { $0.insetBy(dx: -1, dy: -1).contains(line) } }
        }.map { PDFFile.Mark(page: page, annotation: $0) }
    }

    // MARK: Selecting an annotation

    /// The lines a mark on text is over, or an annotation's own bounds.
    static func lines(of annotation: PDFAnnotation) -> [CGRect] {
        let points = (annotation.quadrilateralPoints ?? []).map(\.pointValue)
        guard points.count >= 4 else { return [annotation.bounds] }
        return stride(from: 0, to: points.count - 3, by: 4).map { i in
            let corners = points[i..<(i + 4)]
            let x = corners.map(\.x), y = corners.map(\.y)
            let left = x.min() ?? 0, bottom = y.min() ?? 0
            return CGRect(x: annotation.bounds.minX + left, y: annotation.bounds.minY + bottom,
                          width: (x.max() ?? 0) - left, height: (y.max() ?? 0) - bottom)
        }
    }

    /// It is the person's to change: it shows, and isn't locked (ISO
    /// 32000-1, 12.5.3: Hidden, ReadOnly, Locked).
    static func canChange(_ annotation: PDFAnnotation) -> Bool {
        let flags = (annotation.value(forAnnotationKey: .flags) as? NSNumber)?.intValue ?? 0
        return PDFFile.isMark(annotation) && annotation.shouldDisplay && flags & (2 | 64 | 128) == 0
    }

    /// The kinds PDFKit draws again right in another color. It would lose
    /// others (a stamp's picture, a squiggly line, how hard a pen was
    /// pressed), and not even Undo brings that back.
    nonisolated static let recolored: Set<String> = ["Highlight", "Underline", "StrikeOut", "Square", "Circle", "Line"]

    /// How far beside a drawing's line a click still takes it, in points of
    /// the screen.
    private static let lineReach: CGFloat = 4

    /// The annotation at a point of the window: the one on top.
    func annotation(at point: NSPoint) -> PDFFile.Mark? {
        let here = pdfView.convert(point, from: nil)
        guard isReady, let page = pdfView.page(for: here, nearest: false) else { return nil }
        let place = pdfView.convert(here, to: page)
        let reach = Double(Self.lineReach / pdfView.scaleFactor)
        /// (Not all of the rectangle a drawing is in: there may be much in it.)
        func isOver(_ annotation: PDFAnnotation) -> Bool {
            if let ink = annotation as? InkAnnotation { return ink.isNear(place, reach: reach) }
            return Self.lines(of: annotation).contains { $0.insetBy(dx: -1, dy: -1).contains(place) }
        }
        return page.annotations.last { annotation in
            Self.canChange(annotation) && isOver(annotation)
                // (An answer to a note lies under it, and shows in its card.)
                && !(annotation.type == "Text" && file.details(of: annotation, on: page).isReply)
        }.map { PDFFile.Mark(page: page, annotation: $0) }
    }

    func select(_ mark: PDFFile.Mark) {
        guard canAnnotate, selectedMark?.annotation !== mark.annotation else { return }
        deselectAnnotation()
        pdfView.clearSelection()
        selectedMark = mark
        showSelection(of: mark)
        publishSelected()
        announce("\(name(of: mark.annotation)), selected")
    }

    /// The outline, and the handles of a text box whose width can change.
    func showSelection(of mark: PDFFile.Mark) {
        let handles = isWriting || !canEditBox(mark) ? [] : Self.handles(of: mark)
        overlay(of: mark.page)?.select(Self.lines(of: mark.annotation), handles: handles)
    }

    func refreshSelection() {
        guard let mark = selectedMark else { return }
        showSelection(of: mark)
        publishSelected()
    }

    func deselectAnnotation() {
        guard let mark = selectedMark else { return }
        selectedMark = nil
        overlay(of: mark.page)?.select([])
        publishSelected()
    }

    func publishSelected() {
        model?.annotate.select(selectedMark.map { mark in
            AnnotateController.Selected(name: name(of: mark.annotation), tool: tool(for: mark.annotation), color: color(of: mark.annotation),
                                        takesColor: takesColor(mark), size: selectedStyle?.size, width: inkState(of: mark)?.look.width)
        })
    }

    private func takesColor(_ mark: PDFFile.Mark) -> Bool {
        let annotation = mark.annotation
        // (A note is Kiri's to draw, a text box one to make again. The look of
        // a stretched one could not be brought back by Undo.)
        if annotation.type == "Text" { return !file.details(of: annotation, on: mark.page).isStretched }
        if annotation.type == "FreeText" { return canEditBox(mark) }
        if annotation.type == "Ink" { return inkState(of: mark) != nil }
        return Self.recolored.contains(annotation.type ?? "") && annotation.value(forAnnotationKey: .color) is NSColor
            && file.details(of: annotation, on: mark.page).takesColor
    }

    /// The tool that makes this kind of annotation, if one does.
    private func tool(for annotation: PDFAnnotation) -> AnnotationTool? {
        switch annotation.type {
        case "Text": .note
        case "FreeText": .text
        case "Ink": .pen
        case let type: MarkKind(subtype: type ?? "").map(AnnotationTool.init)
        }
    }

    func color(of annotation: PDFAnnotation) -> MarkColor? {
        if annotation.type == "FreeText" {
            let style = (annotation as? TextBoxAnnotation)?.style ?? annotation.page.flatMap { file.details(of: annotation, on: $0).style }
            return style.flatMap { MarkColor(red: $0.color[0], green: $0.color[1], blue: $0.color[2]) }
        }
        // (`color` crashes on an annotation that has none.)
        guard let color = annotation.value(forAnnotationKey: .color) as? NSColor, color.colorSpace.colorSpaceModel == .rgb else { return nil }
        return MarkColor(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }

    /// "Yellow highlight", "Note", as VoiceOver and Delete say it.
    func name(of annotation: PDFAnnotation) -> String {
        let type = annotation.type ?? ""
        let what = switch type {
        case "Highlight": "highlight"
        case "Underline", "Squiggly": "underline"
        case "StrikeOut": "strikethrough"
        case "Text": "note"
        case "FreeText": "text box"
        case "Ink": "drawing"
        case "Square", "Circle", "Line", "Polygon", "PolyLine": "shape"
        case "Stamp": "stamp"
        case "FileAttachment": "attached file"
        default: "annotation"
        }
        guard let color = color(of: annotation) else { return what.prefix(1).uppercased() + what.dropFirst() }
        return "\(color.name) \(what)"
    }

    // MARK: Changing it

    func recolorSelected(_ color: MarkColor) {
        if var style = selectedStyle {
            style.color = color.parts(with: .text)
            restyleSelected(style, named: "Change Color")
            return
        }
        guard let mark = selectedMark, takesColor(mark), self.color(of: mark.annotation) != color else { return }
        if mark.annotation.type == "Text" {
            file.recolorNote(mark, to: NSColor(honeyRGB: color.value(with: .note)))
            return
        }
        if mark.annotation.type == "Ink" {
            recolorDrawing(mark, to: color)
            return
        }
        file.recolor(mark, to: color.nsColor(for: MarkKind(subtype: mark.annotation.type ?? "") ?? .underline), named: "Change Color")
    }

    func deleteSelected() {
        finishWriting()
        guard let mark = selectedMark else { return }
        let name = name(of: mark.annotation), what = tool(for: mark.annotation)?.item
        deselectAnnotation()
        file.remove([mark] + file.replies(to: mark), named: "Delete \(what ?? "Annotation")")
        announce("\(name) deleted")
    }

    /// Annotations changed on `pages`: by a tool, or by Undo and Redo.
    func marksChanged(on pages: [PDFPage]) {
        for page in pages { overlay(of: page)?.annotationsChanged() }
        if let mark = selectedMark, pages.contains(mark.page) {
            if mark.page.annotations.contains(where: { $0 === mark.annotation }) { refreshSelection() } else { deselectAnnotation() }
        }
        placeWriting()
        publishDetails()
        NSAccessibility.post(element: pdfView, notification: .layoutChanged)
    }

    /// An annotation took another's place: a text box that changed.
    func replaced(_ old: PDFFile.Mark, with new: PDFFile.Mark) {
        if selectedMark?.annotation === old.annotation { selectedMark = new }
        if cardMark?.annotation === old.annotation { cardMark = new }
        if boxText != nil { overlay(of: new.page)?.leaveOut(new.annotation) }
    }

    private func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let window = pdfView.window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    // MARK: Clicks

    /// The mouse was let go on the pages: with a tool on, the text it went
    /// over is marked; a click that selected no text selects the annotation
    /// under it.
    func clicked(at point: NSPoint) {
        guard canAnnotate else { return }
        if hasTextSelection {
            deselectAnnotation()
            if let annotate = model?.annotate, let tool = annotate.tool?.mark { _ = mark(tool, annotate.color) }
        } else if let mark = annotation(at: point) {
            select(mark)
            // The note on a mark, when it has one.
            if !PDFFile.isBlank(mark.annotation.contents) { open(mark) }
        } else {
            deselectAnnotation()
        }
    }

    /// What the menu of a right click has for annotating.
    func addItems(to menu: NSMenu, at point: NSPoint) {
        guard canAnnotate else { return }
        if hasTextSelection {
            menu.addItem(.separator())
            for kind in MarkKind.allCases {
                let item = menu.addItem(withTitle: kind.name, action: #selector(markFromMenu(_:)), keyEquivalent: "")
                item.representedObject = kind.rawValue
                item.target = self
            }
        } else if let mark = annotation(at: point) {
            select(mark)
            menu.addItem(.separator())
            if let title = openTitle(mark) { menu.addItem(withTitle: title, action: #selector(openFromMenu(_:)), keyEquivalent: "").target = self }
            if takesColor(mark) {
                let tool = tool(for: mark.annotation) ?? .underline
                let colors = NSMenu()
                for color in MarkColor.allCases {
                    let item = colors.addItem(withTitle: color.name, action: #selector(recolorFromMenu(_:)), keyEquivalent: "")
                    item.representedObject = color.rawValue
                    item.target = self
                    item.state = self.color(of: mark.annotation) == color ? .on : .off
                    item.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                        color.nsColor(with: tool).setFill()
                        NSBezierPath(ovalIn: rect).fill()
                        return true
                    }
                }
                menu.addItem(withTitle: "Color", action: nil, keyEquivalent: "").submenu = colors
            }
            menu.addItem(withTitle: "Delete", action: #selector(deleteFromMenu(_:)), keyEquivalent: "").target = self
        }
    }

    /// What there is to type or read in it.
    private func openTitle(_ mark: PDFFile.Mark) -> String? {
        if mark.annotation.type == "FreeText" { return canEditBox(mark) ? "Edit Text" : nil }
        if mark.annotation.type == "Text" { return "Open Note" }
        if !PDFFile.isBlank(mark.annotation.contents) { return "Open Note" }
        return MarkKind(subtype: mark.annotation.type ?? "") == nil ? nil : "Add Note"
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) { if let selectedMark { open(selectedMark) } }

    @objc private func markFromMenu(_ sender: NSMenuItem) {
        guard let kind = (sender.representedObject as? String).flatMap(MarkKind.init(rawValue:)) else { return }
        _ = mark(kind, model?.annotate.color ?? .yellow)
    }

    @objc private func recolorFromMenu(_ sender: NSMenuItem) {
        guard let color = (sender.representedObject as? String).flatMap(MarkColor.init(rawValue:)) else { return }
        recolorSelected(color)
    }

    @objc private func deleteFromMenu(_ sender: NSMenuItem) { deleteSelected() }

    // MARK: VoiceOver

    /// The annotations of the pages near what shows, as buttons that select
    /// them, or open a note. What a note or a text box says is its value.
    var spokenMarks: [NSAccessibilityElement] {
        guard isReady else { return [] }
        return pdfView.visiblePages.flatMap { page in
            page.annotations.filter { annotation in
                Self.canChange(annotation) && !(annotation.type == "Text" && file.details(of: annotation, on: page).isReply)
            }.map { spoken(PDFFile.Mark(page: page, annotation: $0)) }
        }
    }

    private func spoken(_ mark: PDFFile.Mark) -> NSAccessibilityElement {
        let annotation = mark.annotation, isNote = annotation.type == "Text", isBox = annotation.type == "FreeText", isLine = annotation.type == "Ink"
        let element = SpokenMark { [weak self] in
            guard let self else { return false }
            if isNote { return self.open(mark) }
            self.select(mark)
            return self.selectedMark?.annotation === annotation
        }
        element.setAccessibilityParent(pdfView)
        element.setAccessibilityRole(.button)
        let words = isNote || isBox ? nil : mark.page.selection(for: annotation.bounds)?.string
        if let text = annotation.contents, !PDFFile.isBlank(text) { element.setAccessibilityValue(text) }
        element.setAccessibilityLabel([name(of: mark.annotation), words?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200).description]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", "))
        element.setAccessibilitySelected(selectedMark?.annotation === mark.annotation)
        element.setAccessibilityHelp(isNote ? "Opens it" : isBox ? "Selects it: Return changes the text, the arrow keys move it"
                                     : isLine ? "Selects it: the arrow keys move it"
                                     : "Selects it, to change its color or delete it")
        if openTitle(mark) != nil {
            element.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: openTitle(mark) ?? "") { [weak self] in
                MainActor.assumeIsolated { self?.open(mark) ?? false }
            }])
        }
        if let window = pdfView.window {
            let frame = pdfView.convert(mark.annotation.bounds, from: mark.page)
            element.setAccessibilityFrame(window.convertToScreen(pdfView.convert(frame, to: nil)))
        }
        return element
    }
}

extension CGRect {
    fileprivate var middle: CGPoint { CGPoint(x: midX, y: midY) }
}

/// An annotation, as VoiceOver finds it on the page. (AppKit's elements
/// aren't the main actor's, though it only asks them there.)
nonisolated private final class SpokenMark: NSAccessibilityElement {
    private let press: @MainActor () -> Bool

    init(press: @escaping @MainActor () -> Bool) {
        self.press = press
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        return MainActor.assumeIsolated { press() }
    }
}
