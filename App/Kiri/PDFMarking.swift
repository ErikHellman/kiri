import AppKit
import KiriKit
import PDFKit

/// Marking the text of a PDF and changing its annotations: a tool on the
/// selected text, a click that selects an annotation (also one another app
/// made), its color, and Delete. The edits themselves, and undoing them, are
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
    /// others (a stamp's picture, a squiggly line).
    private static let recolored: Set<String> = ["Highlight", "Underline", "StrikeOut", "Ink", "Square", "Circle", "Line"]

    /// The annotation at a point of the window: the one on top.
    func annotation(at point: NSPoint) -> PDFFile.Mark? {
        let here = pdfView.convert(point, from: nil)
        guard isReady, let page = pdfView.page(for: here, nearest: false) else { return nil }
        let place = pdfView.convert(here, to: page)
        return page.annotations.last { annotation in
            Self.canChange(annotation) && Self.lines(of: annotation).contains { $0.insetBy(dx: -1, dy: -1).contains(place) }
        }.map { PDFFile.Mark(page: page, annotation: $0) }
    }

    func select(_ mark: PDFFile.Mark) {
        guard canAnnotate, selectedMark?.annotation !== mark.annotation else { return }
        deselectAnnotation()
        pdfView.clearSelection()
        selectedMark = mark
        overlay(of: mark.page)?.select(Self.lines(of: mark.annotation))
        publishSelected()
        announce("\(name(of: mark.annotation)), selected")
    }

    func deselectAnnotation() {
        guard let mark = selectedMark else { return }
        selectedMark = nil
        overlay(of: mark.page)?.select([])
        publishSelected()
    }

    private func publishSelected() {
        model?.annotate.select(selectedMark.map { mark in
            AnnotateController.Selected(name: name(of: mark.annotation), kind: MarkKind(subtype: mark.annotation.type ?? ""),
                                        color: color(of: mark.annotation), takesColor: takesColor(mark.annotation))
        })
    }

    private func takesColor(_ annotation: PDFAnnotation) -> Bool {
        Self.recolored.contains(annotation.type ?? "") && annotation.value(forAnnotationKey: .color) is NSColor
    }

    private func color(of annotation: PDFAnnotation) -> MarkColor? {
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
        case "FreeText": "text"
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
        guard let mark = selectedMark, takesColor(mark.annotation), self.color(of: mark.annotation) != color else { return }
        file.recolor(mark, to: color.nsColor(for: MarkKind(subtype: mark.annotation.type ?? "") ?? .underline), named: "Change Color")
    }

    func deleteSelected() {
        guard let mark = selectedMark else { return }
        let name = name(of: mark.annotation)
        deselectAnnotation()
        file.remove([mark], named: MarkKind(subtype: mark.annotation.type ?? "").map { "Delete \($0.name)" } ?? "Delete Annotation")
        announce("\(name) deleted")
    }

    /// Annotations changed on `pages`: by a tool, or by Undo and Redo.
    func marksChanged(on pages: [PDFPage]) {
        for page in pages { overlay(of: page)?.annotationsChanged() }
        if let mark = selectedMark, pages.contains(mark.page) {
            if mark.page.annotations.contains(where: { $0 === mark.annotation }) { publishSelected() } else { deselectAnnotation() }
        }
        publishDetails()
        NSAccessibility.post(element: pdfView, notification: .layoutChanged)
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
            if let annotate = model?.annotate, let tool = annotate.tool { _ = mark(tool, annotate.color) }
        } else if let mark = annotation(at: point) {
            select(mark)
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
            if takesColor(mark.annotation) {
                let kind = MarkKind(subtype: mark.annotation.type ?? "") ?? .underline
                let colors = NSMenu()
                for color in MarkColor.allCases {
                    let item = colors.addItem(withTitle: color.name, action: #selector(recolorFromMenu(_:)), keyEquivalent: "")
                    item.representedObject = color.rawValue
                    item.target = self
                    item.state = self.color(of: mark.annotation) == color ? .on : .off
                    item.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                        color.nsColor(for: kind).setFill()
                        NSBezierPath(ovalIn: rect).fill()
                        return true
                    }
                }
                menu.addItem(withTitle: "Color", action: nil, keyEquivalent: "").submenu = colors
            }
            menu.addItem(withTitle: "Delete", action: #selector(deleteFromMenu(_:)), keyEquivalent: "").target = self
        }
    }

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
    /// them.
    var spokenMarks: [NSAccessibilityElement] {
        guard isReady else { return [] }
        return pdfView.visiblePages.flatMap { page in
            page.annotations.filter(Self.canChange).map { spoken(PDFFile.Mark(page: page, annotation: $0)) }
        }
    }

    private func spoken(_ mark: PDFFile.Mark) -> NSAccessibilityElement {
        let element = SpokenMark { [weak self] in
            self?.select(mark)
            return self?.selectedMark?.annotation === mark.annotation
        }
        element.setAccessibilityParent(pdfView)
        element.setAccessibilityRole(.button)
        let words = mark.annotation.contents ?? mark.page.selection(for: mark.annotation.bounds)?.string
        element.setAccessibilityLabel([name(of: mark.annotation), words?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200).description]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", "))
        element.setAccessibilitySelected(selectedMark?.annotation === mark.annotation)
        element.setAccessibilityHelp("Selects it, to change its color or delete it")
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
