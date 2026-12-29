#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit
import PDFKit

extension SelfTest {
    /// Marking PDFs and saving them (`PDFMarking`, `PDFSaving`): marks by
    /// selection and by drag, their colors, Delete, undo and redo, the bar
    /// and its keys, saving and what a save leaves alone, a save that goes
    /// wrong, files that can't be annotated, recovery copies, changes on
    /// disk, another window, Save As and Revert; and notes and text boxes
    /// (`PDFNotesSelfTest.swift`). `-KiriPDFAnnotateTest YES`
    /// runs these, in a launch with any small file. The files are made in
    /// the temporary folder; with `-KiriPDFKeep <folder>` what was saved is
    /// copied there, for another program to check, and `-KiriPDFStage
    /// <name>` runs one part.
    static func pdfAnnotateStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-pdf-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let domain = Bundle.main.bundleIdentifier ?? ""
        func saved() -> Set<String> { Set((UserDefaults.standard.persistentDomain(forName: domain) ?? [:]).keys) }
        let before = saved()
        defer { try? FileManager.default.removeItem(at: folder) }

        let only = UserDefaults.standard.string(forKey: "KiriPDFStage")
        let stages: [(String, (URL) async -> Void)] = [
            ("mark", markStage), ("bar", barStage), ("kept", keptStage), ("failed", failedSaveStage), ("limit", limitStage),
            ("recovery", recoveryStage), ("disk", diskStage), ("places", placesStage)
        ]
        for (name, stage) in stages + noteStages + penStages where only == nil || only == name { await stage(folder) }

        for document in NSDocumentController.shared.documents where (document.fileURL?.path ?? "").hasPrefix(folder.path) {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        await settle(200)
        report(saved() == before, "no preference was added")
    }

    static func keep(_ url: URL, as name: String) {
        guard let folder = UserDefaults.standard.string(forKey: "KiriPDFKeep") else { return }
        let to = URL(fileURLWithPath: folder).appendingPathComponent(name)
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.copyItem(at: url, to: to)
    }

    // MARK: Helpers

    static func page(_ index: Int, _ pdf: PDFViewer) -> PDFPage { pdf.pagesForTests.document!.page(at: index)! }

    static func marks(_ index: Int, _ pdf: PDFViewer, _ kind: MarkKind) -> [PDFAnnotation] {
        page(index, pdf).annotations.filter { $0.type == kind.subtype }
    }

    /// The marks in a file, read by PDFKit from the disk.
    static func written(_ url: URL, page: Int = 0) -> [PDFAnnotation] {
        PDFDocument(url: url)?.page(at: page)?.annotations.filter(PDFFile.isMark) ?? []
    }

    /// Selects `text`, first of its page.
    static func select(_ text: String, page index: Int, _ pdf: PDFViewer) {
        let page = page(index, pdf)
        let range = (page.string! as NSString).range(of: text)
        pdf.pagesForTests.setCurrentSelection(page.selection(for: range), animate: false)
    }

    static func undo(_ document: KiriDocument) async {
        document.undoManager?.undo()
        await settle(60)
    }

    static func redo(_ document: KiriDocument) async {
        document.undoManager?.redo()
        await settle(60)
    }

    /// Drags over a line of a page, as the mouse does.
    static func drag(from: CGPoint, to: CGPoint, page: Int, _ pdf: PDFViewer) async {
        guard let window = pdf.view.window else { return }
        let start = inWindow(from, page: page, pdf), end = inWindow(to, page: page, pdf)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        guard let hit = window.contentView?.superview?.hitTest(start) else { return }
        for i in 1...5 {
            let t = CGFloat(i) / 5
            NSApp.postEvent(event(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)), atStart: false)
        }
        NSApp.postEvent(event(.leftMouseUp, end), atStart: false)
        hit.mouseDown(with: event(.leftMouseDown, start))
        // What PDFKit didn't take while it followed the mouse.
        while let left = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: nil, inMode: .default, dequeue: true) {
            if left.type == .leftMouseDragged { hit.mouseDragged(with: left) } else { hit.mouseUp(with: left) }
        }
        await settle(80)
    }

    @discardableResult
    static func save(_ document: KiriDocument, to url: URL? = nil, for operation: NSDocument.SaveOperationType = .saveOperation) async -> Error? {
        await withCheckedContinuation { (done: CheckedContinuation<Error?, Never>) in
            document.save(to: url ?? document.fileURL!, ofType: document.fileType!, for: operation) { done.resume(returning: $0) }
        }
    }

    static func recoveryCopy(_ document: KiriDocument) async -> URL? {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            document.autosave(withImplicitCancellability: false) { _ in done.resume() }
        }
        return document.autosavedContentsFileURL
    }

    static func key(_ code: UInt16, _ characters: String, _ pdf: PDFViewer) async {
        guard let window = pdf.view.window else { return }
        window.makeFirstResponder(pdf.pagesForTests)
        pdf.pagesForTests.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        await settle(60)
    }

    // MARK: Marks

    private static func markStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("marks.pdf")
        guard makePDF(at: url, pages: 6), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF to mark opens"); return }
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
        let annotate = tab.model.annotate, original = try? Data(contentsOf: url)
        report(!document.isReadOnly && !document.holdsText && !document.isDocumentEdited && annotate.available && annotate.limit == nil,
               "a PDF can be annotated, and holds no text")
        report(!status(tab).contains("annotation"), "the status bar says nothing of annotations while there are none (\(status(tab)))")

        // By selection.
        select("apple", page: 0, pdf)
        annotate.press(.highlight)
        await settle(60)
        let mark = marks(0, pdf, .highlight).first
        let expected = page(0, pdf).selection(for: (page(0, pdf).string! as NSString).range(of: "apple"))!.bounds(for: page(0, pdf))
        report(marks(0, pdf, .highlight).count == 1 && mark.map { abs($0.bounds.midX - expected.midX) < 1 && abs($0.bounds.width - expected.width) < 1 } == true,
               "a tool marks the text that is selected (\(String(describing: mark?.bounds)) for \(expected))")
        report(mark?.quadrilateralPoints?.count == 4 && mark?.userName == nil && MarkColor(annotation: mark) == .yellow,
               "with a line's corners, a color, and nobody's name")
        report(!pdf.hasTextSelection && !annotate.isOpen && annotate.tool == nil, "the selection is gone, and no tool stays on")
        report(document.isDocumentEdited && document.undoManager?.undoActionName == "Highlight" && status(tab).contains("1 annotation"),
               "it is an edit, with its name in Undo, and in the status bar (\(status(tab)))")
        let overlay = pdf.overlaysForTests.first { $0.page === page(0, pdf) }?.drawsAnnotationsForTests
        report(overlay?.highlights == 1 && !page(0, pdf).displaysAnnotations, "it is drawn over the page (\(String(describing: overlay)))")
        let paint = pdf.overlay(of: page(0, pdf))?.colorForTests(at: CGPoint(x: expected.midX, y: expected.midY), under: true)
        report(MarkColor(annotation: mark) == .yellow && paint.map { $0.redComponent > 0.8 && $0.blueComponent < 0.7 } == true, "in its color, under the text (\(String(describing: paint)))")
        report((try? Data(contentsOf: url)) == original, "and the file is untouched until it is saved")
        await undo(document)
        report(marks(0, pdf, .highlight).isEmpty && !document.isDocumentEdited && !status(tab).contains("annotation"),
               "Undo takes it away, and there is nothing to save")
        await redo(document)
        report(marks(0, pdf, .highlight).count == 1 && document.isDocumentEdited, "Redo puts it back")

        // The same again, and more around it.
        select("apple", page: 0, pdf)
        annotate.pick(.green)
        annotate.press(.highlight)
        await settle(60)
        report(marks(0, pdf, .highlight).count == 1 && MarkColor(annotation: marks(0, pdf, .highlight).first) == .green
               && document.undoManager?.undoActionName == "Change Color", "marked again in another color, it only takes the color")
        select("An apple and", page: 0, pdf)
        annotate.press(.highlight)
        await settle(60)
        report(marks(0, pdf, .highlight).count == 1 && (marks(0, pdf, .highlight).first?.bounds.width ?? 0) > expected.width + 5,
               "a longer mark over it takes its place")
        await undo(document)
        report(marks(0, pdf, .highlight).count == 1 && abs((marks(0, pdf, .highlight).first?.bounds.width ?? 0) - expected.width) < 1,
               "and one Undo brings the first back")

        // Over lines and pages.
        let from = page(1, pdf), to = page(2, pdf), length = (from.string! as NSString).length
        let start = (from.string! as NSString).range(of: "Then").location
        let both = from.selection(for: NSRange(location: start, length: length - start))!
        both.add(to.selection(for: NSRange(location: 0, length: 11))!)
        pdf.pagesForTests.setCurrentSelection(both, animate: false)
        annotate.press(.underline)
        await settle(60)
        let first = marks(1, pdf, .underline), second = marks(2, pdf, .underline)
        report(first.count == 1 && first.first?.quadrilateralPoints?.count == 8 && second.count == 1 && second.first?.quadrilateralPoints?.count == 4,
               "text on two pages is underlined line by line, on each page")
        await undo(document)
        report(marks(1, pdf, .underline).isEmpty && marks(2, pdf, .underline).isEmpty, "and one Undo takes both away")
        await redo(document)

        // By drag.
        await key(53, "\u{1b}", pdf)
        annotate.press(.strikethrough)
        await settle(60)
        report(annotate.isOpen && annotate.tool == .strikethrough, "with nothing selected a tool opens the bar and stays on")
        await drag(from: CGPoint(x: 42, y: 434), to: CGPoint(x: 160, y: 434), page: 0, pdf)
        report(marks(0, pdf, .strikethrough).count == 1 && annotate.tool == .strikethrough && !pdf.hasTextSelection,
               "what is dragged over is marked, and the tool stays on (\(marks(0, pdf, .strikethrough).map(\.bounds)))")
        await click(inWindow(CGPoint(x: 300, y: 60), page: 0, pdf), pdf)
        report(marks(0, pdf, .strikethrough).count == 1, "a click beside the text marks nothing")
        annotate.press(.strikethrough)
        report(annotate.tool == nil && annotate.isOpen, "pressed again the tool is off")
        await drag(from: CGPoint(x: 42, y: 386), to: CGPoint(x: 160, y: 386), page: 0, pdf)
        report(pdf.hasTextSelection && marks(0, pdf, .strikethrough).count == 1, "and a drag only selects")

        // Clicking one.
        let spot = inWindow(CGPoint(x: expected.midX, y: expected.midY), page: 0, pdf)
        await click(spot, pdf)
        let outlined = pdf.overlaysForTests.first { $0.page === page(0, pdf) }?.selectedForTests.count
        report(pdf.selectedMark?.annotation === marks(0, pdf, .highlight).first && outlined == 1 && annotate.selected?.name == "Green highlight",
               "a click selects an annotation, with an outline (\(String(describing: annotate.selected?.name)))")
        annotate.pick(.pink)
        await settle(60)
        report(MarkColor(annotation: pdf.selectedMark?.annotation) == .pink && annotate.selected?.color == .pink, "a color's button colors it")
        await undo(document)
        report(MarkColor(annotation: pdf.selectedMark?.annotation) == .green && annotate.selected?.color == .green, "Undo gives the old color back")
        report(pdf.spokenMarks.contains { $0.accessibilityLabel() == "Green highlight, apple" && $0.isAccessibilitySelected() },
               "VoiceOver hears what is marked (\(pdf.spokenMarks.compactMap { $0.accessibilityLabel() }))")
        await key(53, "\u{1b}", pdf)
        report(pdf.selectedMark == nil && annotate.isOpen, "Escape lets go of it first")
        await key(53, "\u{1b}", pdf)
        report(!annotate.isOpen && annotate.tool == nil, "then closes the bar")
        // (The pages moved up with the bar gone.)
        await click(inWindow(CGPoint(x: expected.midX, y: expected.midY), page: 0, pdf), pdf)
        await key(51, "\u{7f}", pdf)
        report(marks(0, pdf, .highlight).isEmpty && pdf.selectedMark == nil && document.undoManager?.undoActionName == "Delete Highlight",
               "Delete removes it (\(document.undoManager?.undoActionName ?? "none"))")
        await undo(document)
        report(marks(0, pdf, .highlight).count == 1, "and Undo brings it back")

        // Saved, and on from there.
        pdf.go(to: PagePosition(page: 1, x: 0, y: 40, zoom: 1.5))
        await settle()
        let place = pdf.position
        let attribute = Data("kept".utf8)
        _ = attribute.withUnsafeBytes { setxattr(url.path, "se.hellsoft.test", $0.baseAddress, $0.count, 0, 0) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let error = await save(document)
        var value = [UInt8](repeating: 0, count: 4)
        let length2 = getxattr(url.path, "se.hellsoft.test", &value, 4, 0, 0)
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
        report(error == nil && !document.isDocumentEdited, "it saves (\(error.map { "\($0)" } ?? "no error"))")
        report(written(url).map(\.type) == ["StrikeOut", "Highlight"] || written(url).map(\.type) == ["Highlight", "StrikeOut"],
               "with its marks in the file (\(written(url).map { $0.type ?? "" }))")
        report(written(url, page: 1).first?.quadrilateralPoints?.count == 8 && written(url, page: 2).count == 1, "on every page")
        report(length2 == 4 && Data(value) == attribute && mode == 0o640, "and the file keeps its permissions and attributes (\(String(mode ?? 0, radix: 8)))")
        report(abs(pdf.position.y - place.y) < 1 && pdf.position.page == place.page && pdf.position.zoom == 1.5 && pdf.isReady,
               "the page and the zoom stay (\(place) → \(pdf.position))")
        report((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { $0.hasPrefix(".kiri") } == [], "nothing else is left beside it")
        let shown = pdf.pagesForTests.document
        document.presentedItemDidChange()
        await settle(400)
        report(pdf.pagesForTests.document === shown && document.undoManager?.canUndo == true, "Kiri's own save isn't read again")
        await undo(document)
        report(document.isDocumentEdited && document.undoManager?.canRedo == true, "Undo goes on past the save")
        await redo(document)
        report(!document.isDocumentEdited, "and Redo is back at what was saved")
        keep(url, as: "marks.pdf")
        document.close()
        await settle(150)
        guard let (again, _, second2) = await openPDF(url) else { report(false, "the saved file opens again"); return }
        report(MarkColor(annotation: marks(0, second2, .highlight).first) == .green && !again.isDocumentEdited, "opened again, the marks are there")
        again.close()
        await settle(150)
    }

    // MARK: The bar

    private static func barStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("bar.pdf")
        guard makePDF(at: url, pages: 2, annotate: annotate), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF opens for the bar"); return }
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
        let annotate = tab.model.annotate
        await waitFor(1000) { menuItem("Annotation Bar")?.isEnabled == true }
        report(menuItem("Annotation Bar")?.isEnabled == true && menuItem("Highlight")?.isEnabled == true, "View has the bar and Format the marks")
        report(menuItem("Highlight")?.keyEquivalent == "h" && menuItem("Highlight")?.keyEquivalentModifierMask == [.control, .command]
               && menuItem("Underline")?.keyEquivalent == "u" && menuItem("Strikethrough")?.keyEquivalent.isEmpty == true, "with their keys")
        let taken = Dictionary(grouping: ShortcutCommand.allCases.compactMap { ShortcutCommand.defaults[$0] }, by: \.self).filter { $0.value.count > 1 }
        report(taken.isEmpty, "no two commands have the same key (\(taken.keys))")
        annotate.open()
        await settle(300)
        report(annotate.isOpen && annotate.height < 60, "the bar is one row (\(annotate.height))")
        if let window = tab.window {
            let frame = window.frame
            window.setFrame(NSRect(origin: frame.origin, size: NSSize(width: 480, height: frame.height)), display: true)
            if window.tabs.list.count < 2 { report(false, "a second tab, to show the PDF beside") }
            window.tabs.openToSide(tab, source: .tab)
            await settle(500)
            report(window.tabs.isSplit && annotate.isOpen && annotate.height > 60, "and two in a narrow panel (\(annotate.height))")
            window.tabs.closeSplit()
            window.setFrame(frame, display: true)
            await settle(400)
        }
        EditAction.find(.show)
        await settle()
        report(tab.model.find.isOpen && !annotate.isOpen, "find takes its place")
        annotate.open()
        await settle()
        report(!tab.model.find.isOpen && annotate.isOpen, "and it takes find's")
        // One another app made: a square of the file's.
        let square = page(0, pdf).annotations.first { $0.type == "Square" }!
        pdf.go(to: PagePosition(page: 0, x: 0, y: 300, zoom: 1))
        await settle(200)
        await click(inWindow(CGPoint(x: square.bounds.midX, y: square.bounds.midY), page: 0, pdf), pdf)
        report(pdf.selectedMark?.annotation === square && annotate.selected?.tool == nil, "another app's annotation is selected too (\(annotate.selected?.name ?? "none"))")
        let count = document.pdf?.annotationCount ?? 0
        annotate.deleteSelected()
        await settle(60)
        report(document.pdf?.annotationCount == count - 1 && !page(0, pdf).annotations.contains(square), "and deleted")
        await undo(document)
        report(page(0, pdf).annotations.contains(square), "and brought back")
        document.close()
        await settle(150)

        // The first edit keeps the preview tab.
        guard let window = DocumentWindow.all.first else { return }
        SidebarOpen.open(url, keep: false, from: window)
        await waitFor { PreviewTabs.preview(among: window)?.mediaViewer?.pdf?.isReady == true }
        guard let shown = PreviewTabs.preview(among: window), let viewer = shown.mediaViewer?.pdf else { report(false, "a PDF shows in the preview tab"); return }
        await settle(200)
        select("apple", page: 0, viewer)
        shown.model.annotate.press(.highlight)
        await settle(60)
        report(!shown.preview && shown.document.isDocumentEdited, "marking keeps the preview tab")
        shown.document.updateChangeCount(.changeCleared)
        shown.document.close()
        await settle(150)
    }

    // MARK: What a save leaves alone

    private static func keptStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("kept.pdf"), link = folder.appendingPathComponent("link")
        let made = makePDF(at: url, pages: 5) { document in
            annotate(document)
            let first = document.page(at: 0)!, second = document.page(at: 1)!
            let field = PDFAnnotation(bounds: CGRect(x: 40, y: 60, width: 160, height: 22), forType: .widget, withProperties: nil)
            field.widgetFieldType = .text
            field.fieldName = "who"
            field.widgetStringValue = "Bea Keeper"
            second.addAnnotation(field)
            let note = PDFAnnotation(bounds: CGRect(x: 300, y: 400, width: 20, height: 20), forType: .text, withProperties: nil)
            note.contents = "Look here"
            note.userName = "Someone"
            second.addAnnotation(note)
            let ink = PDFAnnotation(bounds: CGRect(x: 200, y: 200, width: 80, height: 60), forType: .ink, withProperties: nil)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 5, y: 5))
            path.curve(to: NSPoint(x: 70, y: 50), controlPoint1: NSPoint(x: 20, y: 60), controlPoint2: NSPoint(x: 50, y: 0))
            ink.add(path)
            ink.color = .red
            second.addAnnotation(ink)
            let outline = PDFOutline(), chapter = PDFOutline()
            chapter.label = "Chapter two"
            chapter.destination = PDFDestination(page: document.page(at: 1)!, at: NSPoint(x: 0, y: 500))
            outline.insertChild(chapter, at: 0)
            document.outlineRoot = outline
            _ = first
        }
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        func facts(_ url: URL) -> [String] {
            guard let document = PDFDocument(url: url) else { return ["unreadable"] }
            var facts = ["outline " + (document.outlineRoot?.child(at: 0)?.label ?? "none")]
            for i in 0..<document.pageCount {
                let page = document.page(at: i)!
                facts.append("text " + (page.string ?? ""))
                facts += page.annotations.filter { $0.type != "Popup" }.map {
                    "\(i) \($0.type ?? "") \($0.bounds.integral) \($0.contents ?? "") \($0.userName ?? "") \($0.widgetStringValue ?? "") \(($0.action as? PDFActionURL)?.url?.absoluteString ?? "") \($0.shouldDisplay)"
                }.sorted()
            }
            return facts
        }
        let before = facts(url)
        keep(url, as: "kept-before.pdf")
        guard made, let (document, tab, pdf) = await openPDF(link.appendingPathComponent("kept.pdf")) else { report(false, "a PDF full of things opens (made: \(made), \(before.count) facts)"); return }
        let count = document.pdf?.annotationCount ?? 0
        report(count == 4, "its annotations are counted, not its links and fields (\(count), \(status(tab)))")
        pdf.go(toPage: 1)
        await settle(200)
        select("apple", page: 1, pdf)
        tab.model.annotate.press(.highlight)
        await settle(60)
        let error = await save(document)
        let after = facts(url)
        let added = after.filter { !before.contains($0) }, lost = before.filter { !after.contains($0) }
        report(error == nil && lost.isEmpty && added.count == 1 && added[0].contains("Highlight"),
               "links, fields, notes, drawings, outline and text are all there after a save, and one highlight more (lost \(lost), new \(added))")
        report((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil, "through a folder that is a symlink, which stays one")
        keep(url, as: "kept.pdf")
        document.close()
        await settle(150)
    }

    // MARK: A save that goes wrong

    private static func failedSaveStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("failing.pdf")
        guard makePDF(at: url, pages: 3), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens for the failed save"); return }
        let original = try? Data(contentsOf: url)
        select("apple", page: 0, pdf)
        tab.model.annotate.press(.highlight)
        await settle(60)
        PDFFile.spoilsNextForTests = true
        document.save(nil)
        let asked = await sheet(on: window)
        let said = texts(in: asked?.contentView)
        report(said.contains { $0.contains("could not be saved") } && said.contains { $0.contains("page 1") }, "a file that comes out wrong isn't saved, and says so (\(said))")
        if let button = buttons(in: asked?.contentView).first { await press(button.title, on: window) }
        report((try? Data(contentsOf: url)) == original && document.isDocumentEdited && marks(0, pdf, .highlight).count == 1,
               "the file is as it was, byte for byte, and the mark is still here")
        report((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { $0.hasPrefix(".kiri") } == [], "with nothing left beside it")
        let error = await save(document)
        report(error == nil && written(url).count == 1, "and the next save goes through (\(error.map { "\($0)" } ?? "no error"))")
        document.close()
        await settle(150)
    }

    // MARK: Files that are left alone

    /// A small PDF with a signature field; `signed` as a signing app leaves it.
    private static func signedPDF(signed: Bool) -> Data {
        var data = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        func object(_ text: String) {
            offsets.append(data.count)
            data.append(Data("\(offsets.count) 0 obj\n\(text)\nendobj\n".utf8))
        }
        object("<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] /SigFlags 3 >> >>")
        object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 500] /Contents 4 0 R /Annots [5 0 R] /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >>")
        let text = "BT /F1 16 Tf 40 430 Td (A signed apple.) Tj ET"
        object("<< /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream")
        object("<< /Type /Annot /Subtype /Widget /FT /Sig /T (Signature) /Rect [40 40 200 90] /P 3 0 R\(signed ? " /V 6 0 R" : "") >>")
        var hole: Range<Int>?
        if signed {
            let digits = String(repeating: "30", count: 64)
            object("<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 0000000000 0000000000 0000000000] /Contents <\(digits)> >>")
            hole = data.range(of: Data("<\(digits)>".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        if let hole, let range = data.range(of: Data("0000000000 0000000000 0000000000]".utf8)) {
            data.replaceSubrange(range, with: Data(String(format: "%010d %010d %010d]", hole.lowerBound, hole.upperBound, data.count - hole.upperBound).utf8))
        }
        return data
    }

    private static func limitStage(_ folder: URL) async {
        let signed = folder.appendingPathComponent("signed.pdf"), empty = folder.appendingPathComponent("unsigned.pdf")
        let encrypted = folder.appendingPathComponent("encrypted.pdf"), restricted = folder.appendingPathComponent("restricted.pdf")
        try? signedPDF(signed: true).write(to: signed)
        try? signedPDF(signed: false).write(to: empty)
        _ = makePDF(at: encrypted, pages: 2, options: [kCGPDFContextOwnerPassword: "amber", kCGPDFContextAllowsCopying: true])
        _ = makePDF(at: restricted, pages: 2, options: [kCGPDFContextOwnerPassword: "amber",
                                                       kCGPDFContextAccessPermissions: CGPDFAccessPermissions.allowsLowQualityPrinting.rawValue])
        let saveItem = NSMenuItem(title: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "")
        for (url, limit) in [(signed, AnnotationLimit.signed), (encrypted, .encrypted), (restricted, .restricted)] {
            guard let (document, tab, pdf) = await openPDF(url) else { report(false, "\(url.lastPathComponent) opens"); continue }
            let original = try? Data(contentsOf: url)
            FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
            select("apple", page: 0, pdf)
            tab.model.annotate.press(.highlight)
            await settle(300)
            report(document.pdf?.limit == limit && document.isReadOnly && marks(0, pdf, .highlight).isEmpty && !document.isDocumentEdited,
                   "\(url.lastPathComponent) isn't annotated (\(String(describing: document.pdf?.limit)))")
            report(tab.model.annotate.isOpen && tab.model.annotate.limit == limit && tab.model.annotate.tool == nil, "and its bar says why")
            report(!document.validateUserInterfaceItem(saveItem), "nor saved")
            var refused = false
            do { try document.pdf?.write(to: url) } catch { refused = true }
            report(refused && (try? Data(contentsOf: url)) == original, "nor written at all")
            if limit == .signed {
                tab.model.annotate.annotateCopy()
                await waitFor { NSDocumentController.shared.documents.contains { $0.displayName == "signed copy" } }
                let copy = NSDocumentController.shared.documents.first { $0.displayName == "signed copy" } as? KiriDocument
                await waitFor { copy?.pdf?.state == .ready }
                await settle(300)
                let copyTab = copy.flatMap { DocumentWindow.tab(of: $0) }, viewer = copyTab?.mediaViewer?.pdf
                report(copy?.fileURL == nil && copy?.isReadOnly == false && copy?.isDocumentEdited == true && copyTab?.model.annotate.isOpen == true,
                       "Annotate a Copy opens one that isn't saved yet, with the bar (limit \(String(describing: copy?.pdf?.limit)), edited \(String(describing: copy?.isDocumentEdited)))")
                if let copy, let copyTab, let viewer {
                    select("apple", page: 0, viewer)
                    copyTab.model.annotate.press(.highlight)
                    await settle(60)
                    let recovery = await recoveryCopy(copy)
                    report(recovery?.pathExtension == "pdf" && recovery.map { written($0).count } == 1, "its recovery copy is a PDF (\(recovery?.lastPathComponent ?? "none"))")
                    let to = folder.appendingPathComponent("signed copy.pdf")
                    let error = await save(copy, to: to, for: .saveAsOperation)
                    report(error == nil && written(to).count == 1 && copy.fileURL?.lastPathComponent == "signed copy.pdf" && copy.media?.url.lastPathComponent == "signed copy.pdf",
                           "and is saved where it is told (\(error.map { "\($0)" } ?? "no error"))")
                    report(recovery.map { FileManager.default.fileExists(atPath: $0.path) } == false, "with its recovery copy gone")
                    report((try? Data(contentsOf: signed)) == original, "the signed file is as it was")
                    keep(to, as: "signed-copy.pdf")
                    copy.close()
                }
            }
            document.close()
            await settle(150)
        }
        guard let (document, _, _) = await openPDF(empty) else { report(false, "a PDF to sign opens"); return }
        report(document.pdf?.limit == nil, "a signature field nobody signed is no limit")
        document.close()
        await settle(150)
    }

    // MARK: Recovery copies

    private static func recoveryStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("crashed.pdf")
        guard makePDF(at: url, pages: 3), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF opens for the recovery copy"); return }
        let original = try? Data(contentsOf: url)
        select("apple", page: 1, pdf)
        tab.model.annotate.press(.underline)
        await settle(60)
        let copy = await recoveryCopy(document)
        report(copy?.deletingLastPathComponent().standardizedFileURL == RecoveryCopies.folder.standardizedFileURL && copy.map { written($0, page: 1).count } == 1
               && (try? Data(contentsOf: url)) == original && document.isDocumentEdited, "a recovery copy has the marks; the file doesn't")
        guard let copy else { return }
        // As a crash leaves it, and as the next launch opens it.
        let left = copy.deletingLastPathComponent().appendingPathComponent("crashed (test \(getpid())).pdf")
        try? FileManager.default.copyItem(at: copy, to: left)
        document.updateChangeCount(.changeCleared)
        document.close()
        await settle(200)
        let back: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.reopenDocument(for: url, withContentsOf: left, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        await waitFor { back?.pdf?.state == .ready }
        await settle(200)
        guard let back, let again = DocumentWindow.tab(of: back)?.mediaViewer?.pdf else { report(false, "a recovery copy opens again"); return }
        report(back.fileURL?.lastPathComponent == "crashed.pdf" && back.isDocumentEdited && marks(1, again, .underline).count == 1
               && back.media?.url.lastPathComponent == "crashed.pdf",
               "after a crash the marks are back, unsaved, on the right file (\(back.fileURL?.lastPathComponent ?? "none"), edited \(back.isDocumentEdited), \(back.media?.url.lastPathComponent ?? ""))")
        let error = await save(back)
        report(error == nil && written(url, page: 1).count == 1 && !back.isDocumentEdited && !FileManager.default.fileExists(atPath: left.path),
               "and are saved to it, and the copy goes (\(error.map { "\($0)" } ?? "no error"))")
        // One that is too large has none, and is as unsaved as it was.
        let largest = KiriDocument.largestRecoveredFile
        KiriDocument.largestRecoveredFile = 100
        select("apple", page: 0, again)
        DocumentWindow.tab(of: back)?.model.annotate.press(.highlight)
        await settle(60)
        let none = await recoveryCopy(back)
        KiriDocument.largestRecoveredFile = largest
        report(none == nil && back.isDocumentEdited, "a very large PDF gets no recovery copy, and still has changes to save")
        // Duplicate: the marks come along, and it has a file of its own to get.
        let twin = try? back.duplicate() as? KiriDocument
        await waitFor { twin?.pdf?.state == .ready }
        report(twin?.pdf?.annotationCount == 2 && twin?.fileURL == nil && twin?.isReadOnly == false && written(url).isEmpty,
               "Duplicate opens a copy with the marks (\(String(describing: twin?.pdf?.annotationCount)), \(twin?.displayName ?? "none"))")
        twin?.updateChangeCount(.changeCleared)
        twin?.close()
        back.updateChangeCount(.changeCleared)
        back.close()
        try? FileManager.default.removeItem(at: left)
        await settle(150)
    }

    /// `-KiriRelaunchTest pdf-crash` marks the PDF, waits for the recovery
    /// copy that is written by itself and kills the app; `pdf-recover`, with
    /// no arguments, finds the PDF back with its mark, and saves it.
    static func pdfRelaunch(_ phase: String, _ tab: DocumentTab, _ pdf: PDFViewer) {
        guard !isKiriItself, !relaunchStarted else { return }
        relaunchStarted = true
        Task { @MainActor in
            await settle(500)
            let document = tab.document
            if phase == "pdf-crash" || phase == "pdf-quit" {
                select("apple", page: 0, pdf)
                tab.model.annotate.press(.highlight)
                let page = page(0, pdf), size = TurnedPage(page).size
                drawn([CGPoint(x: 60, y: 60), CGPoint(x: 90, y: 90), CGPoint(x: 120, y: 60)].map(TurnedPage(page).page), .thick, .blue, page, pdf)
                // A note that is still being written.
                tab.model.annotate.press(.note)
                await click(spot(size.width / 2, size.height - 150, 0, pdf), pdf)
                pdf.card?.text.insertText("Half a thou", replacementRange: NSRange(location: 0, length: 0))
                if phase == "pdf-quit" {
                    // The quit writes the copy, also of the note.
                    report(document.autosavedContentsFileURL == nil && document.isDocumentEdited, "a marked PDF with a drawing and an open note has no copy yet; now Kiri quits")
                    print("SELFTEST DONE pdf-quit")
                    fflush(stdout)
                    SessionQuit.quit()
                    return
                }
                await waitFor(12_000) { document.autosavedContentsFileURL != nil }
                report(document.autosavedContentsFileURL != nil && document.isDocumentEdited && notes(0, pdf).map(\.contents) == ["Half a thou"] && pdf.card != nil,
                       "a marked PDF with a drawing and an open note has a recovery copy, written by itself; now the app is killed")
                fflush(stdout)
                kill(getpid(), SIGKILL)
            }
            let copy = document.autosavedContentsFileURL
            let before = document.fileURL.map { written($0).count }
            let line = drawings(0, pdf).first
            report(document.fileURL != nil && document.isDocumentEdited && marks(0, pdf, .highlight).count == 1 && before == 0
                   && drawings(0, pdf).count == 1 && line?.paths?.count == 1 && PenWidth(near: Double(line?.border?.lineWidth ?? 0)) == .thick
                   && notes(0, pdf).map(\.contents) == ["Half a thou"]
                   && NSDocumentController.shared.documents.count == 1,
                   "after the crash the PDF is back, edited, with its mark, its drawing and the text of the open note; its file is as it was (\(document.fileURL?.lastPathComponent ?? "none"))")
            let error = await save(document)
            report(error == nil && document.fileURL.map { Set(written($0).compactMap(\.type)) }?.isSuperset(of: ["Highlight", "Text", "Ink"]) == true
                   && copy.map { FileManager.default.fileExists(atPath: $0.path) } == false,
                   "saved, the file has all three and the copy is gone")
            document.close()
            print("SELFTEST DONE pdf-recover")
            fflush(stdout)
            quit()
        }
    }

    // MARK: Changes on disk, Revert

    private static func diskStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("shared.pdf")
        guard makePDF(at: url, pages: 4), let (document, tab, pdf) = await openPDF(url), let window = tab.window else { report(false, "a PDF opens for the changes on disk"); return }
        select("apple", page: 0, pdf)
        tab.model.annotate.press(.highlight)
        await settle(60)
        await save(document)
        await settle(1100)
        // Nothing unsaved: read again, and nothing of the one before to undo.
        _ = makePDF(at: url, pages: 6)
        document.presentedItemDidChange()
        await waitFor { status(tab).contains("of 6") }
        report(status(tab).contains("of 6") && !status(tab).contains("annotation") && document.undoManager?.canUndo == false && !document.isDocumentEdited,
               "with nothing unsaved a changed file is read again (\(status(tab)))")
        // Unsaved marks: they stay, and the next Save asks.
        select("apple", page: 0, pdf)
        tab.model.annotate.press(.highlight)
        await settle(1100)
        _ = makePDF(at: url, pages: 7)
        let theirs = try? Data(contentsOf: url)
        document.presentedItemDidChange()
        await settle(500)
        report(status(tab).contains("of 6") && marks(0, pdf, .highlight).count == 1 && document.isDocumentEdited, "with unsaved marks they stay (\(status(tab)))")
        document.save(nil)
        let asked = await sheet(on: window)
        let titles = buttons(in: asked?.contentView).map(\.title)
        report(asked != nil && titles.count > 1 && (try? Data(contentsOf: url)) == theirs, "and Save asks first (\(titles))")
        if let cancel = titles.first(where: { $0 == "Cancel" }) ?? titles.last { await press(cancel, on: window) }
        await settle(200)
        report((try? Data(contentsOf: url)) == theirs, "and leaves the file, told not to")
        // Revert.
        document.revertToSaved(nil)
        _ = await sheet(on: window)
        await press("Revert", on: window)
        await waitFor { status(tab).contains("of 7") }
        report(status(tab).contains("of 7") && !document.isDocumentEdited && document.undoManager?.canUndo == false && pdf.selectedMark == nil,
               "Revert reads the file (\(status(tab)))")
        // Revert to a file that didn't change: the marks still go.
        select("apple", page: 0, pdf)
        tab.model.annotate.press(.highlight)
        await settle(60)
        document.revertToSaved(nil)
        _ = await sheet(on: window)
        await press("Revert", on: window)
        await waitFor { marks(0, pdf, .highlight).isEmpty }
        report(marks(0, pdf, .highlight).isEmpty && !document.isDocumentEdited && document.pdf?.canAnnotate == true, "and drops the marks when the file is the same")
        // The file is emptied, or gone: Revert can't, and the marks stay.
        select("apple", page: 0, pdf)
        tab.model.annotate.press(.highlight)
        await settle(60)
        for (data, what) in [(Data(), "an empty file"), (Data("no PDF any more\n".utf8), "a file that is no PDF any more")] {
            // (With its size asked for just before, which a URL remembers.)
            _ = try? url.resourceValues(forKeys: [.fileSizeKey])
            try? data.write(to: url)
            var failed = false
            do { try document.revert(toContentsOf: url, ofType: document.fileType!) } catch { failed = true }
            await settle(200)
            report(failed && marks(0, pdf, .highlight).count == 1 && pdf.isReady && document.media != nil && document.isDocumentEdited,
                   "Revert to \(what) fails, and keeps the marks (failed \(failed), edited \(document.isDocumentEdited))")
        }
        document.updateChangeCount(.changeCleared)
        document.close()
        await settle(150)
    }

    // MARK: Another window, Save As, closing

    private static func placesStage(_ folder: URL) async {
        let url = folder.appendingPathComponent("moved.pdf"), other = folder.appendingPathComponent("other.pdf")
        guard makePDF(at: url, pages: 4), let (document, tab, pdf) = await openPDF(url) else { report(false, "a PDF opens for the moves"); return }
        let original = try? Data(contentsOf: url)
        select("apple", page: 0, pdf)
        tab.model.annotate.press(.highlight)
        await settle(60)
        DocumentWindow.moveToNewWindow(tab)
        await settle(400)
        guard let moved = tab.mediaViewer?.pdf, let window = tab.window else { report(false, "the PDF shows in another window"); return }
        report(marks(0, moved, .highlight).count == 1 && document.isDocumentEdited && tab.model.annotate.available, "unsaved marks go along to another window")
        await undo(document)
        report(marks(0, moved, .highlight).isEmpty && !status(tab).contains("annotation"), "and are undone there (\(status(tab)))")
        await redo(document)
        let drawn = moved.overlaysForTests.first { $0.page === page(0, moved) }?.drawsAnnotationsForTests
        report(marks(0, moved, .highlight).count == 1 && drawn?.highlights == 1, "and drawn there (\(String(describing: drawn)))")
        select("Page", page: 0, moved)
        tab.model.annotate.press(.underline)
        await settle(60)
        report(marks(0, moved, .underline).count == 1, "and marking goes on")

        let error = await save(document, to: other, for: .saveAsOperation)
        report(error == nil && (try? Data(contentsOf: url)) == original && written(other).count == 2 && document.fileURL?.lastPathComponent == "other.pdf"
               && document.media?.url.lastPathComponent == "other.pdf" && !document.isDocumentEdited,
               "Save As writes another file and goes on with it; the first is as it was (\(error.map { "\($0)" } ?? "no error"))")
        select("number", page: 0, moved)
        tab.model.annotate.press(.strikethrough)
        await settle(60)
        closeTab(of: document)
        let asked = await sheet(on: window)
        report(buttons(in: asked?.contentView).map(\.title).contains("Save"), "closing with unsaved marks asks")
        await press("Save", on: window)
        await waitFor { !NSDocumentController.shared.documents.contains(document) }
        report(written(other).count == 3 && !NSDocumentController.shared.documents.contains(document), "and saves them (\(written(other).count))")
        keep(other, as: "other.pdf")
    }
}

extension MarkColor {
    fileprivate init?(annotation: PDFAnnotation?) {
        guard let color = annotation?.value(forAnnotationKey: .color) as? NSColor, color.colorSpace.colorSpaceModel == .rgb else { return nil }
        self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }
}
#endif
