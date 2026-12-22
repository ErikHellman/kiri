#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit
import PDFKit

extension SelfTest {
    /// The pen on PDFs (`PDFDrawing`, `PDFInk`), a part of
    /// `-KiriPDFAnnotateTest`: drawn, changed, on turned and cropped pages,
    /// drawings of other apps, saved while one is drawn, and how fast it is.
    static var penStages: [(String, (URL) async -> Void)] {
        [("pen", penStage), ("lines", linesStage), ("penturned", penTurnedStage), ("ink", inkStage), ("pensave", penSaveStage),
         ("penaround", penAroundStage), ("penspeed", penSpeedStage)]
    }

    static func drawings(_ index: Int, _ pdf: PDFViewer) -> [InkAnnotation] { page(index, pdf).annotations.compactMap { $0 as? InkAnnotation } }

    private static func mouse(_ type: NSEvent.EventType, _ point: NSPoint, _ window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    /// Draws through places of a page, as it shows. `during` is called with
    /// the button still down, when all of it is drawn.
    private static func draw(_ points: [CGPoint], _ index: Int, _ pdf: PDFViewer, during: (@MainActor () -> Void)? = nil) async {
        guard let window = pdf.view.window, let first = points.first else { return }
        let places = points.map { spot($0.x, $0.y, index, pdf) }
        guard let hit = window.contentView?.superview?.hitTest(spot(first.x, first.y, index, pdf)) else { return }
        for place in places.dropFirst() { NSApp.postEvent(mouse(.leftMouseDragged, place, window), atStart: false) }
        let end = places[places.count - 1]
        if let during {
            // (Not the main queue: this runs in it, so it waits for this.)
            let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
                MainActor.assumeIsolated {
                    during()
                    NSApp.postEvent(mouse(.leftMouseUp, end, window), atStart: false)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        } else {
            NSApp.postEvent(mouse(.leftMouseUp, end, window), atStart: false)
        }
        hit.mouseDown(with: mouse(.leftMouseDown, places[0], window))
        await settle(80)
    }

    private static func show(_ index: Int, _ pdf: PDFViewer, zoom: Double = 1) async {
        pdf.go(to: PagePosition(page: index, x: 0, y: 0, zoom: zoom))
        await settle(250)
    }

    private static func action(_ document: KiriDocument) -> String { document.undoManager?.undoActionName ?? "none" }

    /// An arch, from left to right.
    private static func arch(_ left: Double, _ bottom: Double, width: Double = 100, height: Double = 60, count: Int = 40) -> [CGPoint] {
        (0...count).map { i in
            let t = Double(i) / Double(count)
            return CGPoint(x: left + width * t, y: bottom + height * 4 * t * (1 - t))
        }
    }

    /// The color drawn at a place of the page as it shows, over the text.
    private static func ink(_ x: Double, _ y: Double, _ index: Int, _ pdf: PDFViewer) -> NSColor? {
        pdf.overlay(of: page(index, pdf))?.colorForTests(at: TurnedPage(page(index, pdf)).page(CGPoint(x: x, y: y)), under: false)
    }

    private static func near(_ a: CGRect, _ b: CGRect, _ by: CGFloat = 0.6) -> Bool {
        abs(a.minX - b.minX) < by && abs(a.minY - b.minY) < by && abs(a.maxX - b.maxX) < by && abs(a.maxY - b.maxY) < by
    }

    private static func shown(_ annotation: PDFAnnotation?, _ index: Int, _ pdf: PDFViewer) -> CGRect {
        annotation.map { TurnedPage(page(index, pdf)).shown($0.bounds) } ?? .null
    }

    /// The points a drawing has in the file, on the page.
    private static func points(of annotation: PDFAnnotation?) -> [CGPoint] {
        guard let annotation else { return [] }
        return (annotation.paths ?? []).flatMap { InkStroke.strokes(of: $0.cgPath) }.flatMap { [$0.start] + $0.steps.map(\.end) }
            .map { CGPoint(x: $0.x + annotation.bounds.minX, y: $0.y + annotation.bounds.minY) }
    }

    // MARK: Drawing

    private static func penStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("pen.pdf")
        guard makePDF(at: url, pages: 3), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens to draw on"); return }
        FrontEditor.shared.selfTestMain(window)
        let annotate = tab.model.annotate
        await waitFor(1000) { menuItem("Pen")?.isEnabled == true }
        report(menuItem("Pen")?.keyEquivalent == "i" && menuItem("Pen")?.keyEquivalentModifierMask == [.control, .command], "Format has Pen, with ⌃⌘I")
        let taken = ShortcutCommand.allCases.filter { $0 != .drawOnPage && ShortcutStore.shared.shortcut($0) == ShortcutStore.shared.shortcut(.drawOnPage) }
        report(taken.isEmpty, "which nothing else has (\(taken))")
        await show(0, pdf)
        annotate.press(.pen)
        await settle(300)
        annotate.pick(.blue)
        report(annotate.isOpen && annotate.tool == .pen && annotate.penWidth == .medium, "Pen opens the bar, and draws a medium line at first")

        var live: Int?, during: Int?
        await draw(arch(60, 200), 0, pdf) {
            live = pdf.overlay(of: page(0, pdf))?.lineForTests
            during = drawings(0, pdf).count
        }
        let first = drawings(0, pdf).first
        report((live ?? 0) > 0 && during == 0, "the line shows while the button is down (\(live ?? 0) parts)")
        report(drawings(0, pdf).count == 1 && pdf.overlay(of: page(0, pdf))?.lineForTests == 0 && pdf.line == nil, "let go, it is an annotation")
        report(annotate.tool == .pen && annotate.selected == nil, "and the pen stays on")
        report(first?.userName == nil && first?.border?.lineWidth == 3 && pdf.color(of: first!) == .blue && first?.look?.strokes.count == 1, "with nobody's name, the width and the color")
        report(near(shown(first, 0, pdf), CGRect(x: 58, y: 198, width: 104, height: 64), 1.5), "where it was drawn (\(shown(first, 0, pdf)))")
        report(ink(110, 260, 0, pdf) != nil && ink(110, 220, 0, pdf) == nil, "drawn along the line and nowhere else")
        report(action(document) == "Add Drawing" && document.isDocumentEdited && status(tab).contains("1 annotation"), "one step, Add Drawing (\(action(document)), \(status(tab)))")
        await draw(arch(60, 120), 0, pdf)
        await draw([CGPoint(x: 250, y: 150)], 0, pdf)
        let dot = drawings(0, pdf).last
        report(drawings(0, pdf).count == 3 && dot?.look?.strokes.first?.steps.isEmpty == true && ink(250, 150, 0, pdf) != nil, "a click is a dot (\(dot?.bounds ?? .null))")
        for left in [2, 1, 0] {
            await undo(document)
            report(drawings(0, pdf).count == left, "Undo takes one line at a time (\(drawings(0, pdf).count))")
        }
        report(!document.isDocumentEdited, "back to no change")
        for _ in 0..<3 { await redo(document) }
        report(drawings(0, pdf).count == 3, "and Redo brings them back")

        // It looks the same drawn and done, at any size.
        for zoom in [0.5, 1, 3] {
            await show(1, pdf, zoom: zoom)
            var before: NSBitmapImageRep?
            let far = min(200, 250 / zoom)
            let size = TurnedPage(page(1, pdf)).size
            let points = (0...60).map { i -> CGPoint in
                let t = Double(i) / 60
                return CGPoint(x: 40 + far * t, y: size.height - 40 - far * 0.4 * (1 + sin(t * 14) * t))
            }
            let count = drawings(1, pdf).count
            await draw(points, 1, pdf) { before = pdf.overlay(of: page(1, pdf))?.pictureOfLineForTests() }
            let new = drawings(1, pdf).last
            let after = pdf.overlay(of: page(1, pdf))?.pictureForTests(of: new!)
            let off = before.flatMap { b in after.map { difference(b, $0) } } ?? 1
            // (0.03 is a line three pixels wide a twentieth of a pixel to the side.)
            report(drawings(1, pdf).count == count + 1 && off < 0.03, "the look doesn't change when the mouse is let go, at \(zoom) (\(off))")
        }

        // Nothing is meant beside the page, and it is cut at the edge.
        await show(0, pdf, zoom: 0.8)
        let box = TurnedPage(page(0, pdf)).size, count = drawings(0, pdf).count
        await draw([CGPoint(x: box.width - 20, y: 300), CGPoint(x: box.width - 5, y: 300), CGPoint(x: box.width + 8, y: 300), CGPoint(x: box.width + 8, y: 330), CGPoint(x: box.width - 20, y: 330)], 0, pdf)
        let cut = drawings(0, pdf).last
        report(drawings(0, pdf).count == count + 1 && cut?.look?.strokes.count == 2 && abs(shown(cut, 0, pdf).maxX - box.width) < 0.01,
               "a line that leaves the page and comes back is one drawing, cut at the edge (\(shown(cut, 0, pdf)), \(cut?.look?.strokes.count ?? 0) lines)")
        let onSecond = drawings(1, pdf).count
        await draw([CGPoint(x: 100, y: 30), CGPoint(x: 100, y: 5), CGPoint(x: 100, y: -40), CGPoint(x: 110, y: -80)], 0, pdf)
        report(drawings(0, pdf).count == count + 2 && drawings(1, pdf).count == onSecond && shown(drawings(0, pdf).last, 0, pdf).minY > -0.01, "over to the next page it stays on the first")

        // The bar.
        annotate.pick(.thick)
        annotate.pick(.pink)
        await draw(arch(200, 60, width: 40, height: 20), 0, pdf)
        report(drawings(0, pdf).last?.border?.lineWidth == 6 && pdf.color(of: drawings(0, pdf).last!) == .pink, "another width and color are the next line's")
        annotate.press(.pen)
        report(annotate.tool == nil && annotate.isOpen, "its button turns it off")
        annotate.press(.pen)
        await key(53, "\u{1b}", pdf)
        report(annotate.tool == nil && !annotate.isOpen, "and so does Escape, with the bar")
        annotate.open()
        report(annotate.penWidth == .thick && annotate.color == .pink, "the width and color are remembered")
        annotate.pick(.medium)
        await draw(arch(60, 330), 0, pdf)
        report(drawings(0, pdf).count == count + 3, "with the pen off nothing is drawn")
        let error = await save(document)
        report(error == nil && written(url).filter { $0.type == "Ink" }.count == count + 3, "it saves (\(error.map { "\($0)" } ?? "no error"))")
        keep(url, as: "pen.pdf")
        document.close()
        await settle(150)
    }

    /// How much of what is drawn in either picture isn't in the other.
    private static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let one = a.bitmapData, let other = b.bitmapData else { return 1 }
        var drawn = 0.0, off = 0.0
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                let first = Double(one[y * a.bytesPerRow + x * 4 + 3]), second = Double(other[y * b.bytesPerRow + x * 4 + 3])
                drawn += max(first, second)
                off += abs(first - second)
            }
        }
        return drawn > 0 ? off / drawn : 1
    }

    // MARK: Selecting and changing a line

    private static func linesStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("lines.pdf")
        guard makePDF(at: url, pages: 2), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF opens to change lines"); return }
        let annotate = tab.model.annotate
        await show(0, pdf)
        annotate.press(.pen)
        annotate.pick(.blue)
        annotate.pick(.medium)
        await draw(arch(60, 200, width: 160, height: 100), 0, pdf)
        annotate.press(.pen)
        await click(spot(140, 220, 0, pdf), pdf)
        report(pdf.selectedMark == nil, "a click under the arch, in its rectangle, selects nothing")
        await click(spot(140, 304.5, 0, pdf), pdf)
        report(pdf.selectedMark?.annotation === drawings(0, pdf).first && annotate.selected?.name == "Blue drawing" && annotate.selected?.width == 3 && annotate.selected?.tool == .pen,
               "one near the line selects it (\(String(describing: annotate.selected)))")
        annotate.pick(.green)
        await settle(60)
        report(annotate.selected?.color == .green && action(document) == "Change Color", "another color (\(action(document)))")
        let old = drawings(0, pdf)[0].bounds
        annotate.pick(.thick)
        await settle(60)
        let wide = drawings(0, pdf)[0]
        report(wide.look?.width == 6 && wide.border?.lineWidth == 6 && near(wide.bounds, old.insetBy(dx: -1.5, dy: -1.5), 0.01) && action(document) == "Change Line Width",
               "and another width (\(old) → \(wide.bounds))")
        report(annotate.selected?.width == 6, "which the bar shows")
        let points = points(of: wide)
        await drag(from: TurnedPage(page(0, pdf)).page(CGPoint(x: 140, y: 300)), to: TurnedPage(page(0, pdf)).page(CGPoint(x: 170, y: 280)), page: 0, pdf)
        let there = self.points(of: wide)
        report(action(document) == "Move Drawing" && zip(points, there).allSatisfy { abs($1.x - $0.x - 30) < 1.5 && abs($0.y - $1.y - 20) < 1.5 } && !there.isEmpty,
               "a drag moves it, with its points (\(points.first ?? .zero) → \(there.first ?? .zero))")
        let moved = shown(wide, 0, pdf)
        for _ in 0..<3 { await key(124, "\u{F703}", pdf) }
        report(near(shown(wide, 0, pdf), moved.offsetBy(dx: 3, dy: 0), 0.01), "an arrow key moves it a little")
        await undo(document)
        report(near(shown(wide, 0, pdf), moved, 0.01), "three presses are one step")
        await undo(document)
        report(near(wide.bounds, old.insetBy(dx: -1.5, dy: -1.5), 0.01) && zip(points, self.points(of: wide)).allSatisfy { abs($0.x - $1.x) < 0.01 && abs($0.y - $1.y) < 0.01 }, "Undo moves it back")
        await undo(document)
        report(wide.look?.width == 3 && near(wide.bounds, old, 0.01), "then the width")
        await undo(document)
        report(pdf.color(of: wide) == .blue, "then the color")
        for _ in 0..<3 { await redo(document) }
        report(pdf.color(of: wide) == .green && wide.look?.width == 6 && near(shown(wide, 0, pdf), moved, 0.01), "and Redo does them again")
        await key(51, "\u{7f}", pdf)
        report(drawings(0, pdf).isEmpty && action(document) == "Delete Drawing", "⌫ deletes it (\(action(document)))")
        await undo(document)
        report(drawings(0, pdf).count == 1, "Undo brings it back")

        // With a tool for text on, the text under a line can still be marked.
        annotate.press(.pen)
        select("apple", page: 0, pdf)
        let word = pdf.pagesForTests.currentSelection!.bounds(for: page(0, pdf))
        pdf.pagesForTests.clearSelection()
        let turned = TurnedPage(page(0, pdf)), shownWord = turned.shown(word)
        await draw([CGPoint(x: shownWord.minX, y: shownWord.midY), CGPoint(x: shownWord.maxX, y: shownWord.midY)], 0, pdf)
        annotate.press(.highlight)
        await drag(from: CGPoint(x: word.minX + 2, y: word.midY), to: CGPoint(x: word.maxX - 1, y: word.midY), page: 0, pdf)
        report(marks(0, pdf, .highlight).count == 1 && drawings(0, pdf).count == 2, "a highlight is made under a line")
        annotate.press(.highlight)

        // Opened again.
        let error = await save(document)
        report(error == nil && !document.isDocumentEdited, "saved")
        keep(url, as: "lines.pdf")
        document.close()
        await settle(150)
        guard let (again, tab2, pdf2) = await openPDF(url) else { report(false, "it opens again"); return }
        await show(0, pdf2)
        let same = drawings(0, pdf2).first
        report(same != nil && same?.look == nil && near(shown(same, 0, pdf2), moved, 0.02), "opened again it is where it was, drawn as the file has it")
        let middle = CGPoint(x: moved.midX, y: moved.maxY - 3)
        report(ink(middle.x, middle.y, 0, pdf2) != nil, "and shows")
        await click(spot(middle.x, middle.y, 0, pdf2), pdf2)
        report(PenWidth(near: tab2.model.annotate.selected?.width ?? 0) == .thick && tab2.model.annotate.selected?.color == .green && tab2.model.annotate.selected?.takesColor == true,
               "its color and width can still be changed (\(String(describing: tab2.model.annotate.selected)))")
        let before = pdf2.overlay(of: page(0, pdf2))?.pictureForTests(of: same!)
        tab2.model.annotate.pick(.pink)
        await settle(60)
        let after = pdf2.overlay(of: page(0, pdf2))?.pictureForTests(of: same!)
        report(before.flatMap { b in after.map { difference(b, $0) } } ?? 1 < 0.02 && pdf2.color(of: same!) == .pink, "which leaves its form as it was")
        tab2.model.annotate.pick(.thin)
        await settle(60)
        await undo(again)
        await undo(again)
        report(pdf2.color(of: same!) == .green && !again.isDocumentEdited, "and undone, there is nothing to save")
        await redo(again)
        await redo(again)
        await drag(from: turned.page(middle), to: turned.page(CGPoint(x: middle.x + 20, y: middle.y)), page: 0, pdf2)
        let error2 = await save(again)
        let last = written(url).first { $0.type == "Ink" }
        report(error2 == nil && last?.border?.lineWidth == 1.5, "changed and saved again (\(error2.map { "\($0)" } ?? "no error"), \(last?.border?.lineWidth ?? 0))")
        keep(url, as: "lines-again.pdf")
        again.close()
        await settle(150)
    }

    // MARK: Turned and cropped pages

    private static func penTurnedStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("penturned.pdf")
        guard turnedPDF(url), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF with turned pages opens"); return }
        let annotate = tab.model.annotate
        annotate.press(.pen)
        annotate.pick(.purple)
        annotate.pick(.medium)
        var places: [CGRect] = []
        for (index, name) in [(1, "turned right"), (2, "cropped"), (3, "turned left and cropped"), (4, "upside down")] {
            await show(index, pdf, zoom: 1.2)
            if annotate.tool != .pen { annotate.press(.pen) }
            await draw(arch(80, 150, width: 120, height: 60), index, pdf)
            let line = drawings(index, pdf).first
            report(near(shown(line, index, pdf), CGRect(x: 78, y: 148, width: 124, height: 64), 1.5), "\(name): the line is where it was drawn (\(shown(line, index, pdf)))")
            report(ink(140, 210, index, pdf) != nil && ink(140, 170, index, pdf) == nil, "and shows there")
            // Down and out at the left edge of what shows.
            await draw([CGPoint(x: 30, y: 250), CGPoint(x: 10, y: 250), CGPoint(x: -6, y: 250)], index, pdf)
            let cut = drawings(index, pdf).last
            report(abs(shown(cut, index, pdf).minX) < 0.01 && TurnedPage(page(index, pdf)).box.contains(cut?.bounds ?? .null), "one that leaves the page is cut at its edge (\(shown(cut, index, pdf)))")
            annotate.press(.pen)
            await click(spot(140, 208, index, pdf), pdf)
            report(pdf.selectedMark?.annotation === line, "a click on the line selects it")
            let was = shown(line, index, pdf)
            await key(126, "\u{F700}", pdf)
            report(near(shown(line, index, pdf), was.offsetBy(dx: 0, dy: 1), 0.01), "the up arrow moves it up")
            places.append(shown(line, index, pdf))
        }
        let error = await save(document)
        report(error == nil, "it saves (\(error.map { "\($0)" } ?? "no error"))")
        keep(url, as: "penturned.pdf")
        document.close()
        await settle(150)
        guard let (again, _, pdf2) = await openPDF(url) else { report(false, "it opens again"); return }
        report(zip(places, 1...4).allSatisfy { near($0, shown(drawings($1, pdf2).first, $1, pdf2), 0.05) }, "and every line is where it was")
        await show(3, pdf2, zoom: 1.2)
        report(ink(140, 211, 3, pdf2) != nil && ink(140, 171, 3, pdf2) == nil, "and shows there")
        again.close()
        await settle(150)
    }

    // MARK: Other apps' drawings

    /// One page of drawings as Acrobat, Preview, tablets and others write them.
    private static func inkPDF() -> Data {
        var data = Data("%PDF-1.7\n".utf8), offsets: [Int] = [], annotations: [Int] = [], bodies: [String] = []
        func object(_ text: String) { bodies.append(text) }
        let content = "BT /F1 16 Tf 40 470 Td (Drawn elsewhere.) Tj ET"
        object("<< /Type /Catalog /Pages 2 0 R >>")
        object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        object("")
        object("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
        object("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        /// A drawing in a box of 100 × 60, `look` in its own space.
        func ink(_ name: String, _ x: Int, _ y: Int, _ keys: String, look: String?, form: String = "", resources: String = "") {
            let box = "\(x) \(y) \(x + 100) \(y + 60)"
            let list = "/InkList [[\(x + 5) \(y + 15) \(x + 35) \(y + 50) \(x + 65) \(y + 15) \(x + 95) \(y + 50)]]"
            annotations.append(bodies.count + 1)
            let points = keys.contains("/InkList") ? "" : list
            object("<< /Type /Annot /Subtype /Ink /Rect [\(box)] \(points) /F 4 /NM (\(name)) /T (Someone) \(keys) \(look == nil ? "" : "/AP << /N \(bodies.count + 2) 0 R >>") >>")
            guard let look else { return }
            let frame = form.contains("/BBox") ? "" : "/BBox [\(box)]"
            object("<< /Type /XObject /Subtype /Form \(frame) \(form) /Resources << \(resources) >> /Length \(look.utf8.count) >>\nstream\n\(look)\nendstream")
        }
        // As Acrobat does: a harmless setting by name, curves, round ends.
        ink("plain", 40, 380, "/C [0.9 0.1 0.2] /BS << /W 3 >> /CreationDate (D:20200101) /Subj (Pencil)",
            look: "0.9 0.1 0.2 RG 3 w 1 J 1 j [] 0 d /G gs 45 395 m 60 440 70 440 75 430 c 90 400 105 395 105 395 c 135 430 l S", resources: "/ExtGState << /G << /CA 1 /BM /Normal >> >>")
        ink("strokes", 160, 380, "/C [0 0 1] /BS << /W 2 >> /InkList [[165 395 255 430] [165 430 255 395] [200 385 210 385]]",
            look: "0 0 1 RG 2 w 1 J 1 j 165 395 m 255 430 l S 165 430 m 255 395 l S 200 385 m 210 385 l S")
        ink("bare", 280, 380, "/C [0 0.5 0] /BS << /W 4 >>", look: nil)
        // Half the size, turned a quarter, in its own space.
        ink("fitted", 40, 300, "/C [0 0 0] /BS << /W 2 >>", look: "0 G 1 w 1 J 1 j 5 5 m 25 45 l S", form: "/BBox [0 0 30 50] /Matrix [0 1 -1 0 0 0]")
        // Those whose look would be lost.
        ink("pressure", 160, 300, "/C [0 0 1] /BS << /W 3 >> /Pressures [0.1 0.9 0.4 0.2]", look: "0 0 1 rg 165 315 m 195 352 l 225 318 l 255 352 l 256 345 l 226 311 l 196 345 l 166 314 l h f")
        ink("alpha", 280, 300, "/C [1 0.9 0] /CA 0.4 /BS << /W 10 >>", look: "/G gs 1 0.9 0 RG 10 w 285 315 m 375 350 l S", resources: "/ExtGState << /G << /CA 0.4 /BM /Multiply >> >>")
        ink("dash", 40, 220, "/C [1 0 0] /BS << /W 2 /S /D /D [6 3] >>", look: nil)
        ink("dashed look", 160, 220, "/C [1 0 0] /BS << /W 2 >>", look: "1 0 0 RG 2 w [6 3] 0 d 165 235 m 195 270 l 225 235 l 255 270 l S")
        ink("two widths", 280, 220, "/C [1 0 0] /BS << /W 2 >>", look: "1 0 0 RG 2 w 285 235 m 315 270 l S 5 w 315 270 m 345 235 l S")
        ink("two colors", 40, 140, "/C [1 0 0] /BS << /W 2 >>", look: "1 0 0 RG 2 w 45 155 m 75 190 l S 0 0 1 RG 75 190 m 105 155 l S")
        ink("other color", 160, 140, "/C [1 0 0] /BS << /W 2 >>", look: "0 0 1 RG 2 w 165 155 m 195 190 l S")
        ink("squashed", 280, 140, "/C [1 0 0] /BS << /W 2 >>", look: "1 0 0 RG 2 w 5 5 m 95 110 l S", form: "/BBox [0 0 100 120]")
        ink("marker", 40, 60, "/C [0 1 0] /BS << /W 12 >>", look: "/G gs 0 1 0 RG 12 w 50 75 m 130 100 l S", resources: "/ExtGState << /G << /BM /Multiply >> >>")
        ink("locked", 160, 60, "/F 196 /C [1 0 0] /BS << /W 2 >>".replacingOccurrences(of: "/F 196 ", with: ""), look: nil)
        ink("note", 280, 60, "/C [1 0 0] /BS << /W 2 >> /Contents (Why this?)", look: nil)
        bodies[2] = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 500] /Contents 4 0 R /Annots [\(annotations.map { "\($0) 0 R" }.joined(separator: " "))] /Resources << /Font << /F1 5 0 R >> >> >>"
        bodies = bodies.map { $0.contains("(locked)") ? $0.replacingOccurrences(of: "/F 4 ", with: "/F 196 ") : $0 }
        for (i, body) in bodies.enumerated() {
            offsets.append(data.count)
            data.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }

    private static func inkStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("ink.pdf")
        try? inkPDF().write(to: url)
        keep(url, as: "ink-before.pdf")
        guard let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF with another app's drawings opens"); return }
        let annotate = tab.model.annotate
        annotate.open()
        await show(0, pdf)
        func named(_ name: String) -> InkAnnotation? { drawings(0, pdf).first { $0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NM")) as? String == name } }
        report(drawings(0, pdf).count == 15, "15 drawings (\(drawings(0, pdf).count))")
        func picture(_ name: String) -> NSBitmapImageRep? { named(name).flatMap { pdf.overlay(of: page(0, pdf))?.pictureForTests(of: $0, alone: true) } }
        for (name, can) in [("plain", true), ("strokes", true), ("bare", true), ("fitted", true), ("note", true), ("pressure", false), ("alpha", false), ("dash", false),
                            ("dashed look", false), ("two widths", false), ("two colors", false), ("other color", false), ("squashed", false), ("marker", false)] {
            guard let one = named(name) else { report(false, "\(name) is there"); continue }
            // The first of its points, which is on the line.
            let place = points(of: one)[0], before = picture(name), old = one.bounds
            await click(inWindow(place, page: 0, pdf), pdf)
            await escape(pdf)
            report(pdf.selectedMark?.annotation === one && annotate.selected?.takesColor == can && (annotate.selected?.width != nil) == can,
                   "\(name): selected, and \(can ? "can" : "can't") get another color and width (\(annotate.selected?.name ?? "none"))")
            // It moves, all of it, with its points.
            await key(124, "\u{F703}", pdf)
            await key(124, "\u{F703}", pdf)
            let moved = points(of: one)[0]
            // (Not one that is stretched: macOS would write it in other proportions.)
            let by = name == "squashed" ? 0.0 : 2.0
            report(abs(one.bounds.minX - old.minX - by) < 0.01 && abs(moved.x - place.x - by) < 0.01, "\(name) \(by == 0 ? "stays" : "moves") (\(old) → \(one.bounds))")
            let same = before.flatMap { b in picture(name).map { difference(b, $0) } } ?? 1
            report(same < 0.03, "and looks as it did (\(same))")
            guard can else {
                annotate.pick(.purple)
                await settle(40)
                report(pdf.color(of: one) != .purple, "its color stays")
                continue
            }
            annotate.pick(.purple)
            await settle(40)
            let recolored = before.flatMap { b in picture(name).map { difference(b, $0) } } ?? 1
            report(pdf.color(of: one) == .purple && recolored < 0.03 && one.userName == "Someone", "another color changes nothing else (\(recolored))")
        }
        let strokes = named("strokes")
        report(strokes?.look?.strokes.count == 3 && strokes?.paths?.count == 3, "all the lines of one with several are kept")
        await click(inWindow(CGPoint(x: 210, y: 100), page: 0, pdf), pdf)
        report(pdf.selectedMark?.annotation !== named("locked"), "a locked one isn't selected")
        // The note on a drawing opens with it.
        let error = await save(document)
        report(error == nil, "it saves (\(error.map { "\($0)" } ?? "no error"))")
        keep(url, as: "ink.pdf")
        let count = document.pdf?.annotationCount ?? 0
        await click(inWindow(points(of: named("pressure"))[0], page: 0, pdf), pdf)
        annotate.deleteSelected()
        await settle(60)
        report(named("pressure") == nil && document.pdf?.annotationCount == count - 1, "one is deleted")
        await undo(document)
        report(named("pressure") != nil, "and comes back")
        _ = await save(document)
        // All of it undone, each looks in the file as it did.
        while document.undoManager?.canUndo == true { await undo(document) }
        _ = await save(document)
        keep(url, as: "ink-undone.pdf")
        let first = folder.appendingPathComponent("ink-first.pdf")
        try? inkPDF().write(to: first)
        let off = drawings(0, pdf).map { ($0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NM")) as? String ?? "?", apart(filed(first, $0.bounds), filed(url, $0.bounds))) }
        report(off.count == 15 && off.allSatisfy { $0.1 < 0.03 }, "undone, all look in the file as they did (\(off.filter { $0.1 >= 0.005 }))")
        document.close()
        await settle(150)
    }

    private static func escape(_ pdf: PDFViewer) async {
        // (A card is open: only that closes.)
        guard pdf.card != nil else { return }
        pdf.finishWriting(focusPages: true)
        await settle(60)
    }

    // MARK: Saving

    private static func penSaveStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("pensave.pdf")
        guard makePDF(at: url, pages: 2), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF opens to save while drawing"); return }
        let annotate = tab.model.annotate, original = try? Data(contentsOf: url)
        await show(0, pdf)
        annotate.press(.pen)
        annotate.pick(.blue)
        var error: Error?, done = false, open = true
        await draw(arch(60, 200), 0, pdf) {
            document.save(to: url, ofType: document.fileType!, for: .saveOperation) { error = $0; done = true }
            open = pdf.line != nil
        }
        await waitFor { done }
        report(error == nil && !open && written(url).count == 1 && drawings(0, pdf).count == 1, "a save with the button down ends the line, and has it (\(written(url).count) in the file)")
        report(!document.isDocumentEdited && pdf.overlay(of: page(0, pdf))?.lineForTests == 0, "and nothing is left unsaved (\(document.isDocumentEdited))")
        await undo(document)
        report(drawings(0, pdf).isEmpty && document.isDocumentEdited, "Undo takes it away after the save")
        await redo(document)
        report(drawings(0, pdf).count == 1 && !document.isDocumentEdited, "and Redo is as saved")

        // A recovery copy that is written while a line is drawn leaves it alone.
        done = false
        var still = false
        await draw(arch(60, 120), 0, pdf) {
            document.updateChangeCount(.changeDone)
            document.autosave(withImplicitCancellability: false) { _ in done = true }
            still = pdf.line != nil
        }
        await waitFor { done }
        report(still && drawings(0, pdf).count == 2, "a recovery copy doesn't end a line")
        let copy = await recoveryCopy(document)
        report(copy.map { written($0).count } == 2 && written(url).count == 1, "the next one has it, and the file doesn't")

        // Spoilt on the way: the points are compared too.
        let before = try? Data(contentsOf: url)
        PDFFile.spoilsNextForTests = true
        let spoilt = await save(document)
        report(spoilt != nil && (try? Data(contentsOf: url)) == before && document.isDocumentEdited, "a file without a line isn't put in place (\(spoilt?.localizedDescription ?? "no error"))")
        await press("OK", on: tab.window!)
        if let window = tab.window, let sheet = window.attachedSheet { window.endSheet(sheet) }
        await settle(100)
        let again = await save(document)
        report(again == nil && written(url).count == 2 && original != before, "and the next save is right (\(again.map { "\($0)" } ?? "no error"))")
        // The file changes while a line is drawn: either the line is an
        // unsaved change and stays, or it went with the pages it was on.
        var other = false
        await draw(arch(60, 60), 0, pdf) {
            other = PDFDocument(url: url).map { document in
                document.page(at: 0)!.annotations.forEach(document.page(at: 0)!.removeAnnotation)
                return document.write(to: url)
            } ?? false
            document.presentedItemDidChange()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        await settle(1500)
        report(other && pdf.line == nil && pdf.isReady && (drawings(0, pdf).count == 3 && document.isDocumentEdited || drawings(0, pdf).isEmpty && !document.isDocumentEdited), "a file that changes meanwhile does no harm (\(drawings(0, pdf).count))")
        document.updateChangeCount(.changeCleared)
        document.close()
        await settle(150)
    }

    // MARK: Around it

    private static func penAroundStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("penaround.pdf")
        guard makePDF(at: url, pages: 12), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens for the pen and the rest"); return }
        let annotate = tab.model.annotate, view = pdf.pagesForTests
        await show(0, pdf)
        annotate.press(.pen)
        await settle(200)
        report(pdf.cursor(at: spot(100, 100, 0, pdf)) == .crosshair, "the pointer is a cross")
        // Scrolling, a pinch, the page keys.
        let clip = view.scroll!.contentView
        let top = clip.bounds.minY
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -120, wheel2: 0, wheel3: 0)
        if let event = wheel.flatMap(NSEvent.init(cgEvent:)) { view.scroll!.scrollWheel(with: event) }
        await settle(400)
        report(clip.bounds.minY != top && annotate.tool == .pen, "it scrolls with the pen on (\(top) → \(clip.bounds.minY))")
        let scale = view.scaleFactor
        _ = pdf.zoom(.bigger)
        await settle(300)
        report(view.scaleFactor > scale && annotate.tool == .pen, "and zooms (\(scale) → \(view.scaleFactor))")
        let at = pdf.position.page
        await key(121, "\u{F72D}", pdf)
        await key(121, "\u{F72D}", pdf)
        await settle(400)
        report(pdf.position.page > at || clip.bounds.minY != top, "Page Down goes on (page \(at) → \(pdf.position.page))")
        report(annotate.tool == .pen, "and the pen stays on")
        await show(2, pdf)
        await draw(arch(60, 200), 2, pdf)
        report(drawings(2, pdf).count == 1, "a line is drawn after all that")
        tab.model.goToLine.open()
        await settle(200)
        report(tab.model.goToLine.isOpen, "⌘L opens")
        tab.model.goToLine.cancel()
        if annotate.tool != .pen { annotate.press(.pen) }
        FrontEditor.shared.selfTestMain(window)
        EditAction.find(.show)
        await settle(200)
        report(tab.model.find.isOpen && !annotate.isOpen && annotate.tool == nil, "Find takes the bar's place, and the pen is off")
        tab.model.find.close()

        // Where the file can't be annotated, it says so.
        annotate.press(.pen)
        await settle(200)
        // A narrow panel.
        let frame = window.frame
        window.setContentSize(NSSize(width: 420, height: 600))
        await settle(400)
        report(annotate.height > AnnotateBar.rowHeight + 10, "in a narrow panel the bar has two rows (\(annotate.height))")
        await show(2, pdf)
        let count = drawings(2, pdf).count
        await draw(arch(60, 120, width: 60), 2, pdf)
        report(drawings(2, pdf).count == count + 1, "and the pen draws there")
        await wakeAccessibility()
        let buttons = accessibilityElements(of: window).filter { $0.name.contains("line") || $0.name == "Pen" }
        report(["Pen", "Thin line", "Medium line", "Thick line"].allSatisfy { name in buttons.contains { $0.name == name } } && buttons.contains { $0.name.hasSuffix(" line") && $0.selected },
               "its buttons have names, and the width that is on is selected (\(buttons.map(\.name)))")
        window.setFrame(frame, display: true)
        await settle(300)
        annotate.press(.pen)
        let spoken = pdf.spokenMarks.filter { ($0.accessibilityLabel() ?? "").contains("drawing") }
        report(spoken.count == 2, "VoiceOver finds the drawings (\(spoken.map { $0.accessibilityLabel() ?? "" }))")
        report(spoken.first?.accessibilityPerformPress() == true && annotate.selected?.tool == .pen, "and can select one")
        document.updateChangeCount(.changeCleared)
        document.close()
        await settle(150)
    }

    // MARK: Speed

    /// A line as a hand draws it, `count` places in points of the page.
    private static func scribble(_ count: Int, in box: CGRect) -> [CGPoint] {
        (0..<count).map { i in
            let t = Double(i) / 25
            return CGPoint(x: box.midX + box.width * 0.45 * cos(t * 0.71) * cos(t * 0.05), y: box.midY + box.height * 0.45 * sin(t) * cos(t * 0.03))
        }
    }

    private static func say(_ times: [Double]) -> String {
        let sorted = times.sorted()
        guard !sorted.isEmpty else { return "none" }
        func ms(_ i: Int) -> String { String(format: "%.2f", sorted[min(sorted.count - 1, i)] * 1000) }
        return "median \(ms(sorted.count / 2)) ms, 99th of 100 \(ms(sorted.count * 99 / 100)) ms, longest \(ms(sorted.count - 1)) ms, \(sorted.count) times"
    }

    /// Draws as a mouse does, a place each `every` seconds, sent from
    /// another thread, and says how long each took and how frames came.
    private static func drawTimed(_ points: [CGPoint], _ index: Int, _ pdf: PDFViewer, every: Double) async -> (events: [Double], frames: [Double], up: Double) {
        guard let window = pdf.view.window else { return ([], [], 0) }
        let places = points.map { spot($0.x, $0.y, index, pdf) }
        guard let hit = window.contentView?.superview?.hitTest(places[0]) else { return ([], [], 0) }
        PDFViewer.lineTimesForTests = []
        let frames = FrameTimes()
        let link = window.displayLink(target: frames, selector: #selector(FrameTimes.tick(_:)))
        link.add(to: .main, forMode: .common)
        nonisolated(unsafe) var ended = 0.0
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.05)
            let start = CACurrentMediaTime()
            for (i, place) in places.dropFirst().enumerated() {
                let wait = start + Double(i) * every - CACurrentMediaTime()
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                onMain { NSApp.postEvent(mouse(.leftMouseDragged, place, window), atStart: false) }
            }
            Thread.sleep(forTimeInterval: 0.05)
            onMain {
                ended = CACurrentMediaTime()
                NSApp.postEvent(mouse(.leftMouseUp, places[places.count - 1], window), atStart: false)
            }
        }
        hit.mouseDown(with: mouse(.leftMouseDown, places[0], window))
        // (Until what shows is the annotation.)
        window.displayIfNeeded()
        CATransaction.flush()
        let took = CACurrentMediaTime() - ended
        link.invalidate()
        await settle(100)
        return (PDFViewer.lineTimesForTests, frames.gaps, took)
    }

    /// On the main thread, also while the mouse is followed.
    nonisolated private static func onMain(_ body: @escaping @MainActor () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { body() } }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private static func penSpeedStage(_ folder: URL) async {
        // A long document, whose pages are large (A1).
        let url = folder.appendingPathComponent("penspeed.pdf")
        let made = makePDF(at: url, pages: 600) { document in
            for i in 0..<document.pageCount { document.page(at: i)!.setBounds(CGRect(x: 0, y: 0, width: 1684, height: 2384), for: .mediaBox) }
            for i in 0..<document.pageCount { document.page(at: i)!.setBounds(CGRect(x: 0, y: 0, width: 1684, height: 2384), for: .cropBox) }
        }
        guard made, let (document, tab, pdf) = await openPDF(url) else { report(false, "a long PDF opens to draw on"); return }
        let annotate = tab.model.annotate
        annotate.press(.pen)
        annotate.pick(.blue)
        for (zoom, count) in [(1.0, 2000), (6.0, 2000), (6.0, 10_000)] {
            await show(300, pdf, zoom: zoom)
            // (The page itself is drawn first.)
            await settle(1200)
            let view = pdf.pagesForTests, shows = view.convert(view.bounds, to: page(300, pdf)).intersection(page(300, pdf).bounds(for: .cropBox))
            let box = TurnedPage(page(300, pdf)).shown(shows).insetBy(dx: shows.width * 0.05, dy: shows.height * 0.15)
            let times = await drawTimed(scribble(count, in: box), 300, pdf, every: 0.001)
            let line = drawings(300, pdf).last
            print("SELFTEST info \(count) places at \(zoom): events \(say(times.events)); frames \(say(times.frames)); let go to shown \(String(format: "%.1f", times.up * 1000)) ms; \(line?.look?.strokes.first?.steps.count ?? 0) steps, \(points(of: line).count) points in the file")
            let sorted = times.events.sorted()
            report(!sorted.isEmpty && sorted[sorted.count * 99 / 100] < 0.0083, "a line of \(count) places on a large page at \(zoom) is shown in less than a frame at each step")
            let frames = times.frames.sorted()
            report(!frames.isEmpty && frames[frames.count * 95 / 100] < 0.02, "with no frames left out")
            report((line?.look?.strokes.first?.steps.count ?? .max) < count / 3, "and has few steps (\(line?.look?.strokes.first?.steps.count ?? 0))")
        }
        // Many lines on a page.
        await show(302, pdf, zoom: 1)
        let size = TurnedPage(page(302, pdf)).size, start = CACurrentMediaTime()
        for i in 0..<500 {
            let pen = arch(40 + Double(i % 25) * 60, size.height - 100 - Double(i / 25) * 90, width: 50, height: 40, count: 30)
            var strokes = PagePen(at: pen[0], width: 3, scale: 1, page: page(302, pdf).bounds(for: .cropBox))
            for point in pen.dropFirst() { strokes.move(to: point) }
            document.pdf?.add([.init(page: page(302, pdf), annotation: InkAnnotation.new(strokes.strokes, width: 3, color: .blue, on: page(302, pdf))!)], named: "Add Drawing")
        }
        await settle(200)
        report(drawings(302, pdf).count == 500, "500 lines on a page (\(Int((CACurrentMediaTime() - start) * 1000)) ms)")
        for zoom in [1.0, 4.0] {
            await show(302, pdf, zoom: zoom)
            let view = pdf.pagesForTests, shows = view.convert(view.bounds, to: page(302, pdf)).intersection(page(302, pdf).bounds(for: .cropBox))
            let box = TurnedPage(page(302, pdf)).shown(shows).insetBy(dx: shows.width * 0.1, dy: shows.height * 0.2)
            let times = await drawTimed(scribble(400, in: box), 302, pdf, every: 0.002)
            print("SELFTEST info over 500 lines at \(zoom): events \(say(times.events)); frames \(say(times.frames)); let go to shown \(String(format: "%.1f", times.up * 1000)) ms")
            report(times.up < 0.1, "with 500 lines there a new one is done at once at \(zoom) (\(Int(times.up * 1000)) ms)")
        }
        let began = CACurrentMediaTime()
        for i in 0..<50 { _ = pdf.annotation(at: spot(60 + Double(i) * 10, size.height - 200, 302, pdf)) }
        let each = (CACurrentMediaTime() - began) / 50
        report(each < 0.004, "and the one under the pointer is found quickly (\(String(format: "%.2f", each * 1000)) ms)")
        let speaking = CACurrentMediaTime()
        let spoken = pdf.spokenMarks.count
        print("SELFTEST info VoiceOver's list of \(spoken): \(Int((CACurrentMediaTime() - speaking) * 1000)) ms")
        let saving = CACurrentMediaTime()
        let error = await save(document)
        report(error == nil && written(url, page: 302).count == 502 && written(url, page: 300).count == 3,
               "all of it is saved (\(error.map { "\($0)" } ?? "no error"), \(Int((CACurrentMediaTime() - saving) * 1000)) ms, \((document.pdf?.size ?? 0) / 1024) KB)")
        keep(url, as: "penspeed.pdf")
        let opening = CACurrentMediaTime()
        document.close()
        await settle(150)
        guard let (again, _, pdf2) = await openPDF(url) else { report(false, "it opens again"); return }
        await show(302, pdf2)
        report(drawings(302, pdf2).count == 502 && drawings(300, pdf2).count == 3, "and is there when it opens again (\(Int((CACurrentMediaTime() - opening) * 1000)) ms)")
        again.close()
        await settle(150)
    }
}

/// How long there was from one frame of the screen to the next.
private final class FrameTimes: NSObject {
    private(set) var gaps: [Double] = []
    private var last: Double?

    @objc func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let last { gaps.append(now - last) }
        last = now
    }
}
#endif
