#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit
import PDFKit

extension SelfTest {
    /// Notes and text boxes on PDFs (`PDFWriting`, `PDFPlacing`), a part of
    /// `-KiriPDFAnnotateTest`: made, typed in, moved, on turned and cropped
    /// pages, those of other apps, saved and recovered while they are typed.
    static var noteStages: [(String, (URL) async -> Void)] {
        [("notes", notesStage), ("boxes", boxesStage), ("turned", turnedStage), ("others", othersStage), ("looks", looksStage), ("typing", typingStage), ("around", aroundStage)]
    }

    private static let long = String(repeating: "Räksmörgås på bryggan i skärgården, sa hon. ", count: 9) + "Slut 🐝."

    /// A page that is plain, turned right, cropped, turned left and cropped,
    /// and upside down.
    static func turnedPDF(_ url: URL) -> Bool {
        makePDF(at: url, pages: 6) { document in
            let crop = CGRect(x: 30, y: 50, width: 320, height: 420)
            document.page(at: 1)!.rotation = 90
            document.page(at: 2)!.setBounds(crop, for: .cropBox)
            document.page(at: 3)!.setBounds(crop, for: .cropBox)
            document.page(at: 3)!.rotation = 270
            document.page(at: 4)!.rotation = 180
        }
    }

    static func notes(_ index: Int, _ pdf: PDFViewer) -> [PDFAnnotation] { page(index, pdf).annotations.filter { $0.type == "Text" } }
    private static func boxes(_ index: Int, _ pdf: PDFViewer) -> [PDFAnnotation] { page(index, pdf).annotations.filter { $0.type == "FreeText" } }

    private static func show(_ index: Int, _ pdf: PDFViewer, zoom: Double = 1) async {
        pdf.go(to: PagePosition(page: index, x: 0, y: 0, zoom: zoom))
        await settle(250)
    }

    /// A place of the page as it shows, in the window.
    static func spot(_ x: Double, _ y: Double, _ index: Int, _ pdf: PDFViewer) -> NSPoint {
        inWindow(TurnedPage(page(index, pdf)).page(CGPoint(x: x, y: y)), page: index, pdf)
    }

    private static func shown(_ annotation: PDFAnnotation?, _ index: Int, _ pdf: PDFViewer) -> CGRect {
        annotation.map { TurnedPage(page(index, pdf)).shown($0.bounds) } ?? .null
    }

    private static func dragShown(_ from: CGPoint, _ to: CGPoint, _ index: Int, _ pdf: PDFViewer) async {
        let turned = TurnedPage(page(index, pdf))
        await drag(from: turned.page(from), to: turned.page(to), page: index, pdf)
    }

    private static func type(_ text: String, _ view: PageTextView?) async {
        view?.insertText(text, replacementRange: view!.selectedRange())
        await settle(40)
    }

    private static func escape(_ view: PageTextView?) async {
        guard let view, let window = view.window else { return }
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        await settle(80)
    }

    private static func arrow(_ code: UInt16, shift: Bool = false, _ pdf: PDFViewer) async {
        guard let window = pdf.view.window else { return }
        window.makeFirstResponder(pdf.pagesForTests)
        pdf.pagesForTests.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, characters: "\u{F702}",
                                                         charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: code)!)
        await settle(40)
    }

    private static func near(_ a: CGRect, _ b: CGRect, _ by: CGFloat = 0.6) -> Bool {
        abs(a.minX - b.minX) < by && abs(a.minY - b.minY) < by && abs(a.maxX - b.maxX) < by && abs(a.maxY - b.maxY) < by
    }

    private static func action(_ document: KiriDocument) -> String { document.undoManager?.undoActionName ?? "none" }

    /// A part of the first page of a file, as it shows, drawn by a reader
    /// that knows nothing of Kiri's classes.
    static func filed(_ url: URL, _ part: CGRect) -> NSBitmapImageRep? {
        guard let data = try? Data(contentsOf: url), let page = PDFDocument(data: data)?.page(at: 0), part.width > 0, part.height > 0,
              let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(part.width * 4), pixelsHigh: Int(part.height * 4), bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: image)?.cgContext else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: image.pixelsWide, height: image.pixelsHigh))
        context.scaleBy(x: 4, y: 4)
        context.translateBy(x: -part.minX, y: -part.minY)
        page.draw(with: .cropBox, to: context)
        return image
    }

    /// How far apart the colors of two pictures are, 0 to 1; 1 without one,
    /// or with nothing on them.
    static func apart(_ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?) -> Double {
        guard let a, let b, a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let one = a.bitmapData, let other = b.bitmapData else { return 1 }
        var off = 0, drawn = 0
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                for part in 0..<3 {
                    let first = Int(one[y * a.bytesPerRow + x * 4 + part]), second = Int(other[y * b.bytesPerRow + x * 4 + part])
                    off += abs(first - second)
                    drawn += 255 - min(first, second)
                }
            }
        }
        return drawn > 0 ? Double(off) / Double(drawn) : 1
    }

    /// Another color and its Undo leave the look in the file as it was: of a
    /// note that Kiri made and saved, and of another app's.
    private static func looksStage(_ folder: URL) async {
        for (name, turn) in [("own", 0), ("theirs", 0), ("own turned", 90), ("theirs turned", 90)] {
            let url = folder.appendingPathComponent("looks-\(name).pdf"), own = name.hasPrefix("own")
            if own {
                guard makePDF(at: url, pages: 1), let plain = PDFDocument(url: url) else { report(false, "a PDF is made for the looks"); return }
                plain.page(at: 0)?.rotation = turn
                plain.write(to: url)
                guard let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF opens for the looks"); return }
                await show(0, pdf)
                tab.model.annotate.pick(.green)
                tab.model.annotate.press(.note)
                await click(spot(200, 200, 0, pdf), pdf)
                await type("Mine", pdf.card?.text)
                await escape(pdf.card?.text)
                _ = await save(document)
                document.close()
                await settle(150)
            } else {
                try? othersPDF(turn: turn).write(to: url)
            }
            guard let (document, tab, pdf) = await openPDF(url) else { report(false, "\(name): it opens"); return }
            let annotate = tab.model.annotate
            annotate.open()
            await show(0, pdf)
            guard let note = notes(0, pdf).first(where: { ["Mine", "Own look"].contains($0.contents) }) else { report(false, "\(name): its note is there"); return }
            func press() async {
                await click(inWindow(CGPoint(x: note.bounds.midX, y: note.bounds.midY), page: 0, pdf), pdf)
                await escape(pdf.card?.text)
            }
            func place() -> CGRect { TurnedPage(page(0, pdf)).shown(note.bounds) }
            let part = place(), was = filed(url, part), count = written(url).count
            await press()
            annotate.pick(.purple)
            await settle(60)
            let midway = await recoveryCopy(document)
            let purple = midway.flatMap { filed($0, part) }
            report(pdf.color(of: note) == .purple && apart(was, purple) > 0.1 && midway.map { written($0).count } == count && apart(was, filed(url, part)) == 0,
                   "\(name): a recovery copy has the note in purple, once, and the file is as it was (\(apart(was, purple)))")
            await undo(document)
            let after = await recoveryCopy(document)
            report(apart(was, after.flatMap { filed($0, part) }) < 0.02 && after.map { written($0).count } == count,
                   "\(name): one after Undo has the look it had (\(apart(was, after.flatMap { filed($0, part) })))")
            await redo(document)
            var error = await save(document)
            report(error == nil && apart(purple, filed(url, part)) < 0.02 && written(url).count == count, "\(name): Redo makes it purple in the file (\(apart(purple, filed(url, part))))")
            keep(url, as: "looks-\(name)-purple.pdf")
            await undo(document)
            error = await save(document)
            report(error == nil && pdf.color(of: note) != .purple && apart(was, filed(url, part)) < 0.02 && written(url).count == count,
                   "\(name): a second Undo brings its look back in the file (\(apart(was, filed(url, part))))")
            keep(url, as: "looks-\(name).pdf")
            // Moved after that.
            await arrow(124, shift: true, pdf)
            error = await save(document)
            report(error == nil && abs(place().minX - part.minX - 10) < 0.01 && apart(was, filed(url, place())) < 0.02 && written(url).count == count,
                   "\(name): and it moves with it (\(place().minX - part.minX), \(apart(was, filed(url, place()))))")
            document.close()
            await settle(150)
            // Read again, it is still what it was.
            guard let (again, _, pdf2) = await openPDF(url) else { report(false, "\(name): it opens again"); return }
            report(notes(0, pdf2).filter { ["Mine", "Own look"].contains($0.contents) }.count == 1, "\(name): there is one of it")
            again.close()
            await settle(150)
        }
    }

    // MARK: Notes

    private static func notesStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("notes.pdf")
        guard makePDF(at: url, pages: 3), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens for notes"); return }
        FrontEditor.shared.selfTestMain(window)
        let annotate = tab.model.annotate
        await waitFor(1000) { menuItem("Note")?.isEnabled == true }
        report(menuItem("Note")?.keyEquivalent == "n" && menuItem("Note")?.keyEquivalentModifierMask == [.control, .command]
               && menuItem("Text Box")?.keyEquivalent == "t" && menuItem("Text Box")?.keyEquivalentModifierMask == [.control, .command],
               "Format has Note and Text Box, with ⌃⌘N and ⌃⌘T")
        await show(0, pdf)
        annotate.press(.note)
        await settle(300)
        report(annotate.isOpen && annotate.tool == .note, "Note opens the bar and waits for a click")
        await click(spot(200, 300, 0, pdf), pdf)
        let note = notes(0, pdf).first
        report(notes(0, pdf).count == 1 && near(note?.bounds ?? .null, CGRect(x: 188, y: 288, width: 24, height: 24), 2) && annotate.tool == nil,
               "a click puts one there, and the tool is off again (\(note?.bounds ?? .null))")
        report(note?.userName == nil && note is NoteAnnotation, "with nobody's name")
        report(pdf.overlay(of: page(0, pdf))?.colorForTests(at: CGPoint(x: note?.bounds.midX ?? 0, y: (note?.bounds.minY ?? 0) + 4), under: false) != nil, "and its icon is drawn")
        report(pdf.card != nil && window.firstResponder === pdf.card?.text, "its card is open and has the keyboard")
        report(!document.isDocumentEdited && !(document.undoManager?.canUndo ?? true), "an empty one is no change yet")
        await escape(pdf.card?.text)
        report(pdf.card == nil && notes(0, pdf).isEmpty && !document.isDocumentEdited && document.undoManager?.canUndo == false && window.firstResponder === pdf.pagesForTests,
               "Escape closes it, and an empty note is gone, with nothing to undo or save")

        annotate.press(.note)
        let again = spot(200, 300, 0, pdf), under = window.contentView?.superview?.hitTest(again)
        let ready = pdf.isReady, tool = annotate.tool
        await click(again, pdf)
        report(pdf.card != nil, "a second one opens its card too (at \(again) on \(under.map { String(describing: Swift.type(of: $0)) } ?? "nothing"), ready \(ready), then \(pdf.isReady), tool \(String(describing: tool)), then \(String(describing: annotate.tool)))")
        await type("Blåbär", pdf.card?.text)
        await type(" och 🐝\nen rad till", pdf.card?.text)
        report(document.isDocumentEdited && notes(0, pdf).first?.contents == "Blåbär och 🐝\nen rad till" && document.undoManager?.canUndo == false,
               "what is typed is in the note at once, and unsaved")
        pdf.card?.text.undoManager?.undo()
        await settle(60)
        report(pdf.card?.text.string != "Blåbär och 🐝\nen rad till" && notes(0, pdf).first?.contents == pdf.card?.text.string, "⌘Z in the card is the typing's own (\(pdf.card?.text.string ?? "no card"))")
        pdf.card?.text.undoManager?.redo()
        await settle(60)
        await click(spot(330, 60, 0, pdf), pdf)
        report(pdf.card == nil && notes(0, pdf).count == 1 && action(document) == "Add Note" && status(tab).contains("1 annotation"),
               "a click beside it closes the card: one step, Add Note (\(action(document)), \(status(tab)))")
        await undo(document)
        report(notes(0, pdf).isEmpty && !document.isDocumentEdited, "Undo takes the note away at once")
        await redo(document)
        report(notes(0, pdf).first?.contents == "Blåbär och 🐝\nen rad till" && document.isDocumentEdited, "and Redo brings it back with its text")

        // Opened again, and changed.
        await click(spot(200, 300, 0, pdf), pdf)
        report(pdf.card?.text.string == "Blåbär och 🐝\nen rad till" && pdf.selectedMark?.annotation === notes(0, pdf).first, "a click on it opens it again")
        pdf.card?.text.selectAll(nil)
        await type(long, pdf.card?.text)
        let frame = pdf.card?.frame ?? .zero, room = pdf.container.bounds
        report(frame.height < 320 && room.contains(frame), "a long text makes the card higher, to a limit (\(frame) in \(room))")
        await escape(pdf.card?.text)
        report(notes(0, pdf).first?.contents == long && action(document) == "Edit Note", "an edit is one step (\(action(document)))")
        await undo(document)
        report(notes(0, pdf).first?.contents == "Blåbär och 🐝\nen rad till", "undone as one")
        await redo(document)
        await click(spot(200, 300, 0, pdf), pdf)
        await escape(pdf.card?.text)
        report(action(document) == "Edit Note" && pdf.selectedMark != nil, "opened and closed again it is no new step, and stays selected")

        // Emptied it goes, and comes back with its text.
        await click(spot(200, 300, 0, pdf), pdf)
        pdf.card?.text.selectAll(nil)
        pdf.card?.text.delete(nil)
        await settle(40)
        await escape(pdf.card?.text)
        report(notes(0, pdf).isEmpty && action(document) == "Delete Note", "emptied, it is deleted (\(action(document)))")
        await undo(document)
        report(notes(0, pdf).first?.contents == long, "and Undo brings it back with its text")

        // Its color, and moving it.
        await click(spot(200, 300, 0, pdf), pdf)
        await escape(pdf.card?.text)
        annotate.pick(.blue)
        await settle(60)
        report(annotate.selected?.name == "Blue note" && action(document) == "Change Color", "a color's button colors it (\(annotate.selected?.name ?? "none"))")
        await dragShown(CGPoint(x: 200, y: 300), CGPoint(x: 260, y: 250), 0, pdf)
        report(near(notes(0, pdf).first?.bounds ?? .null, CGRect(x: 248, y: 238, width: 24, height: 24), 2) && action(document) == "Move Note" && pdf.card == nil,
               "a drag moves it, and opens nothing (\(notes(0, pdf).first?.bounds ?? .null))")
        await undo(document)
        report(near(notes(0, pdf).first?.bounds ?? .null, CGRect(x: 188, y: 288, width: 24, height: 24), 2), "one Undo puts it back")
        await redo(document)
        await dragShown(CGPoint(x: 260, y: 250), CGPoint(x: 900, y: 700), 0, pdf)
        report(near(notes(0, pdf).first?.bounds ?? .null, CGRect(x: 376, y: 476, width: 24, height: 24)), "it stays on its page (\(notes(0, pdf).first?.bounds ?? .null))")
        await undo(document)

        // Near the panel's edges the card is all there.
        await show(1, pdf, zoom: 0.8)
        for (x, y) in [(20.0, 480.0), (385, 480), (385, 20), (20, 20)] {
            annotate.press(.note)
            await click(spot(x, y, 1, pdf), pdf)
            await settle(60)
            let card = pdf.card?.frame ?? .zero
            report(!card.isEmpty && pdf.container.bounds.contains(card), "at \(Int(x)), \(Int(y)) the card is in the panel (\(card))")
            await escape(pdf.card?.text)
        }

        // The note on a mark.
        await show(0, pdf)
        select("apple", page: 0, pdf)
        annotate.press(.highlight)
        await settle(60)
        let apple = page(0, pdf).annotations.first { $0.type == "Highlight" }!
        let onApple = inWindow(CGPoint(x: apple.bounds.midX, y: apple.bounds.midY), page: 0, pdf)
        await click(onApple, pdf)
        report(pdf.card == nil && pdf.selectedMark?.annotation === apple, "a mark without a note opens no card")
        annotate.press(.note)
        await settle(60)
        report(pdf.card != nil && annotate.tool == nil, "Note with a mark selected opens a card for it")
        await type("Vilken sort?", pdf.card?.text)
        await escape(pdf.card?.text)
        let sign = pdf.overlay(of: page(0, pdf))?.colorForTests(at: CGPoint(x: apple.bounds.maxX, y: apple.bounds.maxY), under: false)
        report(sign != nil, "which has a small sign of its note")
        report(apple.contents == "Vilken sort?" && action(document) == "Add Note" && notes(0, pdf).count == 1, "the note is on the mark (\(action(document)))")
        await click(spot(330, 60, 0, pdf), pdf)
        await click(onApple, pdf)
        report(pdf.card?.text.string == "Vilken sort?", "a click on the mark opens its note")
        pdf.card?.text.selectAll(nil)
        pdf.card?.text.delete(nil)
        await escape(pdf.card?.text)
        report(PDFFile.isBlank(apple.contents) && page(0, pdf).annotations.contains(apple) && action(document) == "Delete Note", "emptied, the note goes and the mark stays")
        await undo(document)
        report(apple.contents == "Vilken sort?", "and is undone")

        let error = await save(document)
        let there = written(url)
        report(error == nil && there.first { $0.type == "Text" }?.contents == long && there.first { $0.type == "Highlight" }?.contents == "Vilken sort?" && !document.isDocumentEdited,
               "saved, the file has the text of both (\(error.map { "\($0)" } ?? "no error"))")
        keep(url, as: "notes.pdf")
        document.close()
        await settle(150)
        guard let (again, _, pdf2) = await openPDF(url) else { report(false, "the notes open again"); return }
        await show(0, pdf2)
        let saved = notes(0, pdf2).first
        await click(inWindow(CGPoint(x: saved?.bounds.midX ?? 0, y: saved?.bounds.midY ?? 0), page: 0, pdf2), pdf2)
        report(pdf2.card?.text.string == long && pdf2.card?.text.isEditable == true, "opened again, its text can be read and changed")
        await type(" Mer.", pdf2.card?.text)
        await escape(pdf2.card?.text)
        report(saved?.contents == long + " Mer." && again.isDocumentEdited, "and is")
        again.updateChangeCount(.changeCleared)
        again.close()
        await settle(150)
    }

    // MARK: Text boxes

    private static func boxesStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("boxes.pdf")
        guard makePDF(at: url, pages: 3), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens for text boxes"); return }
        let annotate = tab.model.annotate
        await show(0, pdf)
        annotate.press(.text)
        annotate.pick(.blue)
        await settle(300)
        await click(spot(60, 250, 0, pdf), pdf)
        report(boxes(0, pdf).count == 1 && window.firstResponder === pdf.boxText && annotate.tool == nil, "a click with the tool makes a text box, to type in at once")
        await escape(pdf.boxText)
        report(boxes(0, pdf).isEmpty && !document.isDocumentEdited && document.undoManager?.canUndo == false, "left empty it is gone")

        annotate.press(.text)
        await dragShown(CGPoint(x: 60, y: 250), CGPoint(x: 210, y: 240), 0, pdf)
        report(abs(shown(boxes(0, pdf).first, 0, pdf).width - 150) < 2, "a drag gives it its width (\(shown(boxes(0, pdf).first, 0, pdf)))")
        let text = "Hej på dig, en ganska lång rad som bryts 🐝 flera gånger.\nOch en till."
        await type(text, pdf.boxText)
        let typed = pdf.boxText.flatMap(lineStarts) ?? []
        let box = boxes(0, pdf).first as? TextBoxAnnotation
        let frame = pdf.boxText.map { $0.convert($0.bounds, to: nil) } ?? .zero, place = box.map { pdf.pagesForTests.convert(pdf.pagesForTests.convert($0.bounds, from: page(0, pdf)), to: nil) } ?? .null
        report(typed.count > 3 && near(frame, place, 1), "it grows down as lines are typed, over its place on the page (\(typed.count) lines, \(frame) for \(place))")
        report(document.isDocumentEdited && box?.contents == text, "what is typed is in the document")
        annotate.changeSize(larger: true)
        await settle(60)
        report(box?.style.size == 18 && pdf.boxText?.font?.pointSize == 18 && pdf.boxText != nil, "the size changes while it is typed (\(box?.style.size ?? 0))")
        annotate.changeSize(larger: false)
        annotate.pick(.pink)
        await settle(60)
        let after = pdf.boxText.flatMap(lineStarts) ?? []
        await escape(pdf.boxText)
        let laid = box.map { $0.layout(width: shown($0, 0, pdf).width).lineStarts } ?? []
        report(typed == after && laid == typed, "the lines break the same typed and drawn (\(typed), \(laid))")
        report(action(document) == "Add Text Box" && annotate.selected?.name == "Pink text box" && pdf.selectedMark?.annotation === box,
               "one step, Add Text Box, and it is selected (\(action(document)), \(annotate.selected?.name ?? "none"))")
        report(window.tabs.items.contains { $0.title == "boxes.pdf" && $0.dirty }, "its tab has the dot of unsaved changes")
        await undo(document)
        await settle(60)
        report(boxes(0, pdf).isEmpty && !document.isDocumentEdited, "which one Undo takes away")
        report(!window.tabs.items.contains(where: \.dirty), "with the dot")
        await redo(document)
        report(boxes(0, pdf).first?.contents == text, "and Redo brings back")

        // Selected, edited, restyled, wider.
        let inside = shown(boxes(0, pdf).first, 0, pdf), middle = CGPoint(x: inside.midX, y: inside.midY)
        await click(spot(330, 60, 0, pdf), pdf)
        await click(spot(middle.x, middle.y, 0, pdf), pdf)
        report(pdf.boxText == nil && pdf.selectedMark?.annotation === boxes(0, pdf).first && annotate.selected?.size == 14, "a click selects it")
        let overlay = pdf.overlay(of: page(0, pdf))
        report(overlay?.handlesForTests.count == 2, "with a handle on each side")
        await click(spot(middle.x, middle.y, 0, pdf), pdf)
        report(pdf.boxText?.string == text, "and a second click is for its text")
        await type(" Mer.", pdf.boxText)
        await click(spot(330, 60, 0, pdf), pdf)
        report(pdf.boxText == nil && boxes(0, pdf).count == 1 && boxes(0, pdf).first?.contents == text + " Mer." && action(document) == "Edit Text Box",
               "a click beside it ends the typing (\(action(document)))")
        await undo(document)
        report(boxes(0, pdf).first?.contents == text && boxes(0, pdf).first === box, "Undo brings the very same one back")
        report(pdf.selectedMark?.annotation === box && pdf.boxText == nil, "and it is still selected")
        annotate.changeSize(larger: true)
        await settle(60)
        let larger = shown(boxes(0, pdf).first, 0, pdf)
        report(larger.height > inside.height && abs(larger.maxY - inside.maxY) < 0.1 && abs(larger.width - inside.width) < 0.1 && action(document) == "Change Text Size",
               "larger text makes it higher, from the same top (\(inside) → \(larger))")
        annotate.pick(.green)
        await settle(60)
        report(annotate.selected?.name == "Green text box" && action(document) == "Change Color", "a color's button colors it")
        await dragShown(CGPoint(x: larger.maxX + 3, y: larger.midY), CGPoint(x: larger.maxX + 83, y: larger.midY), 0, pdf)
        let wide = shown(boxes(0, pdf).first, 0, pdf)
        report(abs(wide.width - larger.width - 80) < 3 && wide.height < larger.height && action(document) == "Change Width", "a handle makes it wider, and lower (\(wide))")
        await undo(document)
        report(near(shown(boxes(0, pdf).first, 0, pdf), larger), "undone")
        await dragShown(CGPoint(x: larger.minX - 3, y: larger.midY), CGPoint(x: -500, y: larger.midY), 0, pdf)
        report(abs(shown(boxes(0, pdf).first, 0, pdf).minX) < 0.1, "but not off the page (\(shown(boxes(0, pdf).first, 0, pdf)))")
        await undo(document)

        // The keys.
        let start = shown(boxes(0, pdf).first, 0, pdf), steps = action(document)
        await arrow(124, pdf)
        await arrow(124, pdf)
        await arrow(126, shift: true, pdf)
        report(near(shown(boxes(0, pdf).first, 0, pdf), start.offsetBy(dx: 2, dy: 10), 0.01) && action(document) == "Move Text Box", "the arrow keys move it, ten times as far with Shift")
        await undo(document)
        report(near(shown(boxes(0, pdf).first, 0, pdf), start, 0.01) && action(document) == steps, "in one step (\(action(document)))")
        await key(36, "\r", pdf)
        report(pdf.boxText != nil, "Return edits it")
        pdf.boxText?.selectAll(nil)
        pdf.boxText?.delete(nil)
        await escape(pdf.boxText)
        report(boxes(0, pdf).isEmpty && action(document) == "Delete Text Box", "emptied, it is deleted (\(action(document)))")
        await undo(document)
        report(boxes(0, pdf).first?.contents == text, "and comes back with its text")
        await click(spot(start.midX, start.midY, 0, pdf), pdf)
        await key(51, "\u{7f}", pdf)
        report(boxes(0, pdf).isEmpty, "Delete removes it")
        await undo(document)

        // A long one at the foot of the page grows up.
        await show(1, pdf)
        annotate.press(.text)
        await click(spot(150, 20, 1, pdf), pdf)
        await type(long, pdf.boxText)
        let foot = shown(boxes(1, pdf).first, 1, pdf)
        report(foot.minY >= 0 && foot.maxY <= 500 && foot.height > 100, "at the foot of the page it grows up (\(foot))")
        await escape(pdf.boxText)
        let error = await save(document)
        report(error == nil && written(url).first?.contents == text && written(url, page: 1).first?.contents == long, "saved with its text (\(error.map { "\($0)" } ?? "no error"))")
        report(written(url).allSatisfy { ($0.userName ?? "").isEmpty }, "and nobody's name")
        let bytes = (try? Data(contentsOf: url)) ?? Data()
        report(bytes.range(of: Data("<< /Length ".utf8)) != nil && bytes.range(of: Data("<< /Length1 ".utf8)) == nil && PDFFontLengths.repaired(bytes) == nil,
               "and the length of its font, which macOS leaves out")
        keep(url, as: "boxes.pdf")
        let before = shown(boxes(1, pdf).first, 1, pdf)
        document.close()
        await settle(150)

        // Read again: the same font, size, color and lines.
        guard let (again, tab2, pdf2) = await openPDF(url) else { report(false, "the text boxes open again"); return }
        await show(1, pdf2)
        await click(spot(before.midX, before.midY, 1, pdf2), pdf2)
        report(tab2.model.annotate.selected?.name == "Green text box" && tab2.model.annotate.selected?.size == 18, "read again, its color and size are known (\(String(describing: tab2.model.annotate.selected)))")
        await click(spot(before.midX, before.midY, 1, pdf2), pdf2)
        let lines = pdf2.boxText.flatMap(lineStarts) ?? []
        await type("!", pdf2.boxText)
        await escape(pdf2.boxText)
        let edited = shown(boxes(1, pdf2).first, 1, pdf2)
        report(lines == TextBoxLayout(long, TextBoxStyle(size: 18, color: [0, 0, 0]), alignment: .left, width: before.width).lineStarts && boxes(1, pdf2).first?.contents == long + "!" && near(edited, before, 1),
               "and its text can be changed, with the same lines (\(before) → \(edited))")
        await undo(again)
        report(boxes(1, pdf2).first?.contents == long && !again.isDocumentEdited, "and undone")
        again.updateChangeCount(.changeCleared)
        again.close()
        await settle(150)
    }

    /// Where the lines of the text being typed begin.
    private static func lineStarts(_ view: PageTextView) -> [Int]? {
        guard let manager = view.layoutManager, let container = view.textContainer else { return nil }
        var starts: [Int] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            starts.append(manager.characterIndexForGlyph(at: glyphs.location))
        }
        return starts
    }

    // MARK: Turned and cropped pages

    private static func turnedStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("turned.pdf")
        guard turnedPDF(url), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF with turned pages opens"); return }
        let annotate = tab.model.annotate
        annotate.open()
        for (index, name) in [(1, "turned right"), (2, "cropped"), (3, "turned left and cropped"), (4, "upside down")] {
            await show(index, pdf, zoom: 1.2)
            let turned = TurnedPage(page(index, pdf))
            annotate.press(.note)
            await click(spot(100, 150, index, pdf), pdf)
            await type("Note \(index) åäö", pdf.card?.text)
            await escape(pdf.card?.text)
            let note = shown(notes(index, pdf).first, index, pdf)
            report(near(note, CGRect(x: 88, y: 138, width: 24, height: 24), 2), "\(name): a note is where the click was (\(note))")
            await dragShown(CGPoint(x: note.midX, y: note.midY), CGPoint(x: note.midX + 40, y: note.midY + 30), index, pdf)
            report(near(shown(notes(index, pdf).first, index, pdf), note.offsetBy(dx: 40, dy: 30), 2), "and follows the mouse (\(shown(notes(index, pdf).first, index, pdf)))")

            annotate.press(.text)
            await dragShown(CGPoint(x: 60, y: 260), CGPoint(x: 180, y: 250), index, pdf)
            await type("Box \(index): åäö, long enough for two or three lines 🐝", pdf.boxText)
            let view = pdf.boxText.map { $0.convert($0.bounds, to: nil) } ?? .zero
            let box = shown(boxes(index, pdf).first, index, pdf)
            let place = pdf.pagesForTests.convert(pdf.pagesForTests.convert(boxes(index, pdf).first?.bounds ?? .null, from: page(index, pdf)), to: nil)
            report(near(view, place, 1.5) && abs(box.minX - 60) < 2 && abs(box.width - 120) < 2 && box.height > 30, "\(name): a text box is typed upright in its place (\(box))")
            await escape(pdf.boxText)
            await arrow(124, shift: true, pdf)
            report(near(shown(boxes(index, pdf).first, index, pdf), box.offsetBy(dx: 10, dy: 0), 0.1), "the right arrow moves it right")
            await arrow(125, shift: true, pdf)
            report(near(shown(boxes(index, pdf).first, index, pdf), box.offsetBy(dx: 10, dy: -10), 0.1), "and the down arrow down")
            for _ in 0..<60 { await arrow(123, shift: true, pdf) }
            report(abs(shown(boxes(index, pdf).first, index, pdf).minX) < 0.1, "to the page's edge and no further")
            let now = shown(boxes(index, pdf).first, index, pdf)
            await dragShown(CGPoint(x: now.maxX + 2, y: now.midY), CGPoint(x: now.maxX + 62, y: now.midY), index, pdf)
            let wide = shown(boxes(index, pdf).first, index, pdf)
            report(abs(wide.width - now.width - 60) < 3 && abs(wide.maxY - now.maxY) < 0.1, "a handle makes it wider (\(now) → \(wide))")
            report(turned.box.contains(boxes(index, pdf).first?.bounds ?? .null) && turned.box.contains(notes(index, pdf).first?.bounds ?? .null), "both are on what shows of the page")
        }
        let places = (1...4).map { [shown(notes($0, pdf).first, $0, pdf), shown(boxes($0, pdf).first, $0, pdf)] }
        let error = await save(document)
        report(error == nil, "it saves (\(error.map { "\($0)" } ?? "no error"))")
        keep(url, as: "turned.pdf")
        document.close()
        await settle(150)
        guard let (again, _, pdf2) = await openPDF(url) else { report(false, "it opens again"); return }
        let now = (1...4).map { [shown(notes($0, pdf2).first, $0, pdf2), shown(boxes($0, pdf2).first, $0, pdf2)] }
        report(zip(places.joined(), now.joined()).allSatisfy { near($0, $1, 0.1) }, "and everything is where it was")
        again.close()
        await settle(150)
    }

    // MARK: Other apps' notes and text boxes

    /// One page with notes and text boxes as Acrobat, MuPDF and others
    /// write them.
    private static func othersPDF(turn: Int = 0) -> Data {
        var data = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        func object(_ text: String) {
            offsets.append(data.count)
            data.append(Data("\(offsets.count) 0 obj\n\(text)\nendobj\n".utf8))
        }
        func body(_ inner: String) -> String { "(<?xml version=\"1.0\"?><body xmlns=\"http://www.w3.org/1999/xhtml\">\(inner)</body>)" }
        let content = "BT /F1 16 Tf 40 460 Td (Another app was here.) Tj ET"
        object("<< /Type /Catalog /Pages 2 0 R >>")
        object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 500] /Rotate \(turn) /Contents 4 0 R /Annots [6 0 R 7 0 R 8 0 R 9 0 R 10 0 R 11 0 R 12 0 R 13 0 R 14 0 R 15 0 R 17 0 R 18 0 R 20 0 R 22 0 R 23 0 R 25 0 R 27 0 R 29 0 R] /Resources << /Font << /F1 5 0 R >> >> >>")
        object("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
        object("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        // 6: a note with an answer, a state and a window. 7: its window.
        object("<< /Type /Annot /Subtype /Text /Rect [300 400 320 420] /C [1 0.8 0] /F 28 /Name /Comment /NM (n1) /T (Someone) /Popup 7 0 R /Contents (Is this right?) /RC \(body("<p>Is this right?</p>")) >>")
        object("<< /Type /Annot /Subtype /Popup /Rect [400 300 600 420] /Parent 6 0 R /Open false >>")
        object("<< /Type /Annot /Subtype /Text /Rect [300 400 320 420] /C [1 0.8 0] /F 28 /NM (n2) /T (Other) /IRT 6 0 R /Contents (Yes, it is.) >>")
        object("<< /Type /Annot /Subtype /Text /Rect [300 400 320 420] /F 30 /NM (n3) /T (Other) /IRT 6 0 R /StateModel (Review) /State (Accepted) /Contents (Accepted set by Other) >>")
        // 10: a plain text box. 11: one with a bold word. 12: a callout.
        object("<< /Type /Annot /Subtype /FreeText /Rect [40 380 200 420] /F 4 /NM (b1) /T (Someone) /DA (0.1 0.2 0.8 rg /Helv 12 Tf) /Contents (Plain box) >>")
        object("<< /Type /Annot /Subtype /FreeText /Rect [40 320 200 350] /F 4 /NM (b2) /DA (0 g /Helv 12 Tf) /Contents (Some bold here) /RC \(body("<p>Some <span style=\"font-weight:bold\">bold</span> here</p>")) >>")
        object("<< /Type /Annot /Subtype /FreeText /IT /FreeTextCallout /CL [60 200 90 230 100 240] /Rect [50 190 220 260] /RD [50 30 0 0] /F 4 /NM (b3) /DA (0 g /Helv 12 Tf) /Contents (Callout) >>")
        // 13: a note with bold text. 14: a locked note. 15: a highlight with a note.
        object("<< /Type /Annot /Subtype /Text /Rect [300 300 320 320] /C [0 1 0] /F 28 /NM (n4) /T (Someone) /Contents (Very bold) /RC \(body("<p>Very <b>bold</b></p>")) >>")
        object("<< /Type /Annot /Subtype /Text /Rect [300 200 320 220] /F 92 /NM (n5) /T (Someone) /Contents (Locked) >>")
        object("<< /Type /Annot /Subtype /Highlight /Rect [38 455 120 476] /QuadPoints [40 474 118 474 40 457 118 457] /C [1 1 0] /F 4 /NM (h1) /T (Someone) /Popup 16 0 R /Contents (On a mark) >>")
        object("<< /Type /Annot /Subtype /Popup /Rect [400 100 600 200] /Parent 15 0 R /Open false >>")
        // 17: a text box with a border.
        object("<< /Type /Annot /Subtype /FreeText /Rect [40 120 200 150] /F 4 /NM (b4) /BS << /W 1 /S /S >> /DA (1 0 0 rg /Helv 12 Tf) /Contents (Bordered) >>")
        // 18: a drawing with a look of its own (its look is 19). 20: a square
        // that can be seen through. 22: a plain one.
        func look(_ box: String, _ content: String, _ resources: String = "") {
            object("<< /Type /XObject /Subtype /Form /BBox [\(box)] /Resources << \(resources) >> /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
        }
        object("<< /Type /Annot /Subtype /Ink /Rect [250 120 350 150] /InkList [[255 125 300 145 345 125]] /BS << /W 3 >> /C [0 0 1] /F 4 /NM (i1) /AP << /N 19 0 R >> >>")
        look("250 120 350 150", "0 0 1 rg 255 125 m 280 150 320 150 345 125 c 320 140 280 140 255 125 c f")
        object("<< /Type /Annot /Subtype /Square /Rect [250 80 350 110] /BS << /W 2 >> /C [0 0 1] /CA 0.4 /F 4 /NM (s1) /AP << /N 21 0 R >> >>")
        look("250 80 350 110", "/G gs 0 0 1 RG 2 w 251 81 98 28 re S", "/ExtGState << /G << /CA 0.4 >> >>")
        object("<< /Type /Annot /Subtype /Square /Rect [250 40 350 70] /BS << /W 2 >> /C [0 0 1] /F 4 /NM (s2) >>")
        // 23: a text box whose look is stretched to fit. 25: one whose look is
        // only larger. 27: a note that is stretched.
        object("<< /Type /Annot /Subtype /FreeText /Rect [40 60 140 110] /F 4 /NM (b5) /DA (0 g /Helv 12 Tf) /Contents (Stretched) /AP << /N 24 0 R >> >>")
        look("0 0 100 25", "0.8 0.9 1 rg 0 0 100 25 re f")
        object("<< /Type /Annot /Subtype /FreeText /Rect [40 20 140 50] /F 4 /NM (b6) /DA (0 g /Helv 12 Tf) /Contents (Larger) /AP << /N 26 0 R >> >>")
        look("0 0 200 60", "0.8 0.9 1 rg 0 0 200 60 re f")
        object("<< /Type /Annot /Subtype /Text /Rect [200 20 220 40] /C [0 1 0] /F 28 /NM (n6) /Contents (Tall) /AP << /N 28 0 R >> >>")
        look("0 0 20 30", "0 1 0 rg 0 0 20 30 re f")
        // 29: a note with a look of its own.
        object("<< /Type /Annot /Subtype /Text /Rect [150 30 174 54] /C [1 0.8 0] /F 28 /NM (n7) /Contents (Own look) /AP << /N 30 0 R >> >>")
        look("0 0 24 24", "1 0 0 rg 0 0 24 24 re f 0 0 1 rg 4 4 16 8 re f")
        let xref = data.count
        data.append(Data("xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }

    private static func othersStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("others.pdf")
        try? othersPDF().write(to: url)
        keep(url, as: "others-before.pdf")
        guard let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF of another app's opens"); return }
        let annotate = tab.model.annotate, original = try? Data(contentsOf: url)
        func named(_ name: String) -> PDFAnnotation? { page(0, pdf).annotations.first { $0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NM")) as? String == name } }
        func point(_ name: String) -> NSPoint { inWindow(CGPoint(x: named(name)?.bounds.midX ?? 0, y: named(name)?.bounds.midY ?? 0), page: 0, pdf) }
        await show(0, pdf)
        await click(point("n1"), pdf)
        let said = texts(in: pdf.card)
        report(pdf.selectedMark?.annotation === named("n1") && pdf.card?.text.string == "Is this right?" && said.contains("Someone"), "another app's note opens, with who wrote it (\(said))")
        let answers = accessibilityTexts(pdf.card)
        report(answers.contains { $0.contains("Other") && $0.contains("Yes, it is.") } && !answers.contains { $0.contains("Accepted") }, "and the answer to it, and no state (\(answers))")
        pdf.card?.text.selectAll(nil)
        await type("It is right.", pdf.card?.text)
        await escape(pdf.card?.text)
        report(named("n1")?.contents == "It is right." && named("n1")?.userName == "Someone", "its text can be changed; whose it is stays")
        annotate.pick(.purple)
        await settle(60)
        report(annotate.selected?.name == "Purple note", "and its color")
        await click(point("n4"), pdf)
        report(pdf.card?.text.isEditable == false && accessibilityTexts(pdf.card).contains { $0.contains("formatting") }, "one with bold text is only read, and says why")
        await escape(pdf.card?.text)
        await dragShown(CGPoint(x: 312, y: 308), CGPoint(x: 332, y: 308), 0, pdf)
        report(abs((named("n4")?.bounds.minX ?? 0) - 320) < 2 && action(document) == "Move Note", "but moves (\(named("n4")?.bounds ?? .null))")
        await click(point("n5"), pdf)
        report(pdf.card?.text.string == "Locked" && pdf.card?.text.isEditable == false && pdf.selectedMark == nil, "a locked one is only read")
        await escape(pdf.card?.text)
        await click(inWindow(CGPoint(x: 80, y: 465), page: 0, pdf), pdf)
        report(pdf.card?.text.string == "On a mark" && annotate.selected?.tool == .highlight, "so is the note on a highlight opened")
        await type("!", pdf.card?.text)
        await escape(pdf.card?.text)
        report(named("h1")?.contents == "On a mark!", "and changed (\(named("h1")?.contents ?? "none"))")

        await click(point("b1"), pdf)
        report(annotate.selected?.size == 12 && pdf.overlay(of: page(0, pdf))?.handlesForTests.count == 2, "a plain text box can be changed (\(String(describing: annotate.selected)))")
        await click(point("b1"), pdf)
        await type(", longer", pdf.boxText)
        await escape(pdf.boxText)
        report(named("b1")?.contents == "Plain box, longer" && named("b1")?.userName == "Someone", "and keeps whose it is and its name in the file")
        for (name, what) in [("b2", "one with a bold word"), ("b4", "one with a border"), ("b3", "a callout")] {
            await click(point(name), pdf)
            report(annotate.selected?.size == nil && annotate.selected?.takesColor == false && pdf.overlay(of: page(0, pdf))?.handlesForTests.isEmpty == true, "\(what) isn't changed")
            await key(36, "\r", pdf)
            report(pdf.boxText == nil && accessibilityTexts(pdf.card).contains { $0.contains("can’t keep") }, "which a card says")
            await escape(pdf.card?.text)
            let before = named(name)?.bounds ?? .null
            await arrow(126, shift: true, pdf)
            let up = (named(name)?.bounds.minY ?? 0) - before.minY
            report(name == "b3" ? up == 0 : up == 10, name == "b3" ? "nor moved: its line would stay" : "but moves (\(up))")
        }
        // A color is only for what stays the same but for it.
        let callout = pdf.selectedMark
        // macOS would write a stretched look anew, in other proportions.
        for (name, by) in [("b5", 0.0), ("b6", 10.0), ("n6", 0.0)] {
            await click(point(name), pdf)
            if name == "n6" { await escape(pdf.card?.text) }
            let before = named(name)?.bounds ?? .null, selected = pdf.selectedMark?.annotation === named(name)
            await arrow(124, shift: true, pdf)
            let across = (named(name)?.bounds.minX ?? 0) - before.minX
            report(selected && across == by, "\(name): selected, and \(by == 0 ? "not moved: its look is stretched" : "moved: its look is only smaller") (\(across))")
        }
        // Nor another text, color or width: no Undo would bring the look back.
        await click(point("b5"), pdf)
        await key(36, "\r", pdf)
        report(pdf.boxText == nil && accessibilityTexts(pdf.card).contains { $0.contains("can’t keep") } && annotate.selected?.takesColor == false, "b5: its text and color stay")
        await escape(pdf.card?.text)
        await click(point("n6"), pdf)
        report(annotate.selected?.takesColor == false && pdf.card?.text.isEditable == true, "n6: its color stays, and its text can change")
        await escape(pdf.card?.text)
        annotate.pick(.purple)
        await settle(60)
        report(named("n6").flatMap(pdf.color(of:)) != .purple, "also when asked")
        for (name, what, can) in [("i1", "a drawing with a look of its own", false), ("s1", "a square that can be seen through", false), ("s2", "a plain square", true)] {
            // (A drawing is clicked on its line: beside it is not on it.)
            await click(name == "i1" ? inWindow(CGPoint(x: 277.5, y: 135), page: 0, pdf) : point(name), pdf)
            annotate.pick(.green)
            await settle(60)
            report(pdf.selectedMark?.annotation === named(name) && annotate.selected?.takesColor == can && (annotate.selected?.color == .green) == can,
                   "\(what) \(can ? "takes another color" : "keeps its color") (\(String(describing: annotate.selected)))")
        }
        await undo(document)
        if let callout { pdf.select(callout) }
        await key(51, "\u{7f}", pdf)
        report(named("b3") == nil && action(document) == "Delete Text Box", "and is deleted")
        let count = document.pdf?.annotationCount ?? 0
        await click(point("n1"), pdf)
        await escape(pdf.card?.text)
        annotate.deleteSelected()
        await settle(60)
        report(named("n1") == nil && named("n2") == nil && document.pdf?.annotationCount == count - 3, "a deleted note takes its answers along (\(count) → \(document.pdf?.annotationCount ?? 0))")
        await undo(document)
        report(named("n1") != nil && named("n2") != nil, "and brings them back")
        let error = await save(document)
        report(error == nil && Set(written(url).compactMap(\.contents)).isSuperset(of: ["It is right.", "Yes, it is.", "Plain box, longer", "Some bold here", "Bordered", "Very bold", "Locked", "On a mark!"]),
               "all of it is saved (\(error.map { "\($0)" } ?? "no error"), \(written(url).compactMap(\.contents)))")
        keep(url, as: "others.pdf")
        while document.undoManager?.canUndo == true { await undo(document) }
        let undone = await save(document)
        report(undone == nil && original != nil && named("n1")?.contents == "Is this right?" && named("b1")?.contents == "Plain box", "everything can be undone, and saved again (\(undone.map { "\($0)" } ?? "no error"))")
        keep(url, as: "others-undone.pdf")
        // The looks in the file are those it had. (Those that had none, each
        // reader draws as it likes, and macOS writes one with a change.)
        let first = folder.appendingPathComponent("others-first.pdf")
        try? original?.write(to: first)
        for name in ["b5", "b6", "n6", "n7"] {
            let part = named(name)?.bounds ?? .zero
            let off = apart(filed(first, part), filed(url, part))
            report(off < 0.02, "\(name) looks as it did in the file (\(off))")
        }
        document.close()
        await settle(150)

        // In a file that may not be changed they can still be read.
        let closed = folder.appendingPathComponent("restricted.pdf")
        PDFDocument(url: url)?.write(to: closed, withOptions: [.ownerPasswordOption: "test", .accessPermissionsOption: PDFAccessPermissions.allowsContentCopying.rawValue])
        guard let (limited, tab2, pdf2) = await openPDF(closed) else { report(false, "a restricted PDF opens"); return }
        await show(0, pdf2)
        let note = notes(0, pdf2).first { $0.contents == "Is this right?" }
        await click(inWindow(CGPoint(x: note?.bounds.midX ?? 0, y: note?.bounds.midY ?? 0), page: 0, pdf2), pdf2)
        report(pdf2.file.limit != nil && pdf2.card?.text.string == "Is this right?" && pdf2.card?.text.isEditable == false && pdf2.selectedMark == nil,
               "a note in a file that can't be annotated is only read (\(String(describing: pdf2.file.limit)))")
        await escape(pdf2.card?.text)
        let before = notes(0, pdf2).count
        tab2.model.annotate.press(.note)
        await click(spot(200, 100, 0, pdf2), pdf2)
        report(before == 7 && notes(0, pdf2).count == before && !limited.isDocumentEdited && pdf2.card == nil, "and none can be added (\(notes(0, pdf2).count))")
        limited.close()
        await settle(150)
    }

    /// The words of a view's labels and texts.
    private static func accessibilityTexts(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        let own = (view as? NSTextField)?.stringValue ?? (view as? NSTextView)?.string
        return [own].compactMap(\.self) + view.subviews.flatMap(accessibilityTexts)
    }

    // MARK: Saving while it is typed

    private static func typingStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("typing.pdf")
        guard makePDF(at: url, pages: 2), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens to save while typing"); return }
        let annotate = tab.model.annotate
        await show(0, pdf)
        annotate.press(.text)
        await click(spot(60, 250, 0, pdf), pdf)
        let empty = await save(document)
        report(empty == nil && written(url).isEmpty && pdf.boxText != nil, "an empty box isn't saved, and stays open (\(written(url).count))")
        await type("First", pdf.boxText)
        let first = await save(document)
        await settle(100)
        report(first == nil && written(url).first?.contents == "First" && !document.isDocumentEdited && window.firstResponder === pdf.boxText,
               "⌘S saves what is typed so far, and the typing goes on (edited \(document.isDocumentEdited))")
        await type(" second", pdf.boxText)
        report(document.isDocumentEdited && boxes(0, pdf).count == 1 && boxes(0, pdf).first?.contents == "First second", "what comes after is unsaved again")
        let copy = await recoveryCopy(document)
        report(copy.map { written($0).first?.contents } == "First second" && written(url).first?.contents == "First", "a recovery copy has it; the file doesn't")
        await type(" third", pdf.boxText)
        report(document.hasUnautosavedChanges, "and more typing asks for another copy")
        let copy2 = await recoveryCopy(document)
        report(copy2.map { written($0).first?.contents } == "First second third" && !document.hasUnautosavedChanges, "which has that too")
        await escape(pdf.boxText)
        report(action(document) == "Edit Text Box" && boxes(0, pdf).count == 1, "the typing after the save is one step (\(action(document)))")
        await undo(document)
        report(boxes(0, pdf).first?.contents == "First" && !document.isDocumentEdited, "Undo goes back to what was saved, which is no change (\(boxes(0, pdf).first?.contents ?? "none"))")
        await undo(document)
        report(boxes(0, pdf).isEmpty && document.isDocumentEdited, "and then before it")
        await redo(document)
        await redo(document)
        report(boxes(0, pdf).first?.contents == "First second third", "and forward")

        // A note, the same way.
        annotate.press(.note)
        await click(spot(250, 150, 0, pdf), pdf)
        await type("Ett", pdf.card?.text)
        let second = await save(document)
        await type(" två", pdf.card?.text)
        report(second == nil && written(url).first { $0.type == "Text" }?.contents == "Ett" && document.isDocumentEdited && pdf.card != nil, "a note is saved while it is typed too")
        // Another app changes the file meanwhile: what is typed stays.
        document.presentedItemDidChange()
        await settle(200)
        report(pdf.card?.text.string == "Ett två" && notes(0, pdf).first?.contents == "Ett två", "and stays open when the file is touched")

        // Closing asks, and saves all of it.
        closeTab(of: document)
        let asked = await sheet(on: window)
        report(buttons(in: asked?.contentView).map(\.title).contains("Save"), "closing the tab while typing asks")
        await press("Save", on: window)
        await waitFor { !NSDocumentController.shared.documents.contains(document) }
        report(written(url).first { $0.type == "Text" }?.contents == "Ett två", "and saves what was typed (\(written(url).compactMap(\.contents)))")
        keep(url, as: "typing.pdf")
    }

    // MARK: Around them

    private static func aroundStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("around.pdf")
        guard makePDF(at: url, pages: 3), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens for the rest"); return }
        let annotate = tab.model.annotate
        FrontEditor.shared.selfTestMain(window)
        await show(0, pdf)
        annotate.press(.note)
        annotate.pick(.yellow)
        await click(spot(200, 300, 0, pdf), pdf)
        await type("Hör på", pdf.card?.text)
        // VoiceOver.
        report(pdf.card?.accessibilityLabel() == "Note" && pdf.card?.text.accessibilityLabel() == "Note" && pdf.card?.text.accessibilityHelp() == "Escape closes it", "VoiceOver knows the card and its text")
        // Zoom and scroll: the card follows.
        let at = pdf.card?.frame.origin ?? .zero
        pdf.go(to: PagePosition(page: 0, x: 0, y: 60, zoom: 1))
        await settle(150)
        report(pdf.card != nil && pdf.card?.frame.origin != at && pdf.container.bounds.contains(pdf.card?.frame ?? .null), "the card goes along as the pages scroll (\(at) → \(pdf.card?.frame.origin ?? .zero))")
        _ = EditAction.zoomMedia(.bigger)
        await settle(100)
        report(pdf.container.bounds.contains(pdf.card?.frame ?? .null) && pdf.card?.text.string == "Hör på", "and as they get larger")
        // The find bar takes the keyboard.
        EditAction.find(.show)
        await settle(200)
        report(pdf.card == nil && notes(0, pdf).first?.contents == "Hör på" && tab.model.find.isOpen, "find closes it, and keeps the text")
        tab.model.find.close()
        await settle()
        let element = pdf.spokenMarks.first { $0.accessibilityLabel() == "Yellow note" }
        report(element?.accessibilityValue() as? String == "Hör på" && element?.accessibilityRole() == .button, "VoiceOver finds the note on the page, with its text (\(pdf.spokenMarks.map { "\($0.accessibilityLabel() ?? "")=\($0.accessibilityValue() ?? "")" }))")
        _ = element?.accessibilityPerformPress()
        await settle(80)
        report(pdf.card?.text.string == "Hör på", "and opens it")

        // Side by side, narrow.
        window.tabs.openToSide(tab, source: .tab)
        await settle(300)
        let frame = window.frame
        window.setFrame(NSRect(origin: frame.origin, size: NSSize(width: 480, height: frame.height)), display: true)
        await settle(400)
        report(window.tabs.isSplit && tab.mediaViewer?.pdf === pdf && (pdf.card.map { pdf.container.bounds.contains($0.frame) } ?? true), "to the side the card is in the panel, or closed")
        annotate.press(.text)
        await settle(300)
        report(annotate.height > 60, "in a narrow panel the bar has more than one row, with the text size (\(annotate.height))")
        await show(1, pdf, zoom: 0.8)
        await click(spot(100, 250, 1, pdf), pdf)
        await type("Smalt", pdf.boxText)
        report(boxes(1, pdf).first?.contents == "Smalt", "and a text box is typed there")
        await escape(pdf.boxText)
        annotate.close()
        window.tabs.closeSplit()
        window.setFrame(frame, display: true)
        await settle(300)
        await undo(document)
        await show(0, pdf)
        await click(spot(200, 300, 0, pdf), pdf)

        // The tab goes to another window while it is open.
        await type(" nu", pdf.card?.text)
        DocumentWindow.moveToNewWindow(tab)
        await settle(400)
        guard let moved = tab.mediaViewer?.pdf, let other = tab.window else { report(false, "the PDF shows in another window"); return }
        report(notes(0, moved).first?.contents == "Hör på nu" && document.isDocumentEdited && moved.card == nil && document.pdf?.typing == nil && other !== window,
               "the tab goes to another window with what was typed")
        report(action(document) == "Edit Note", "as one step (\(action(document)))")
        await undo(document)
        report(notes(0, moved).first?.contents == "Hör på", "which is undone there")
        document.updateChangeCount(.changeCleared)
        document.close()
        await settle(200)
    }
}
#endif
