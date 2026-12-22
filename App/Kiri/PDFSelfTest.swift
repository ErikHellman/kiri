#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit
import PDFKit

extension SelfTest {
    /// Screenshot helper: `-KiriGoToLine <page>` goes to a page of a PDF
    /// (with `-KiriShowGoToLine YES`, with Go to Page open on it),
    /// `-KiriZoom <percent>` zooms it, `-KiriFind <word>` (with
    /// `-KiriFindNext <n>`) finds in it, `-KiriPDFPassword <wrong one>`
    /// tries a password. `-KiriPDFMark "highlight yellow apple; underline
    /// blue pear"` marks words on the page that shows, `-KiriPDFBar YES`
    /// opens the annotation bar, `-KiriPDFTool <kind>` turns a tool on,
    /// `-KiriPDFWrite "note blue 100 200 words; text pink 60 300 words"` puts
    /// notes and text boxes on it (from its bottom left corner), the last of
    /// them still being typed unless `-KiriPDFWritten YES`,
    /// `-KiriPDFDraw "blue medium 60,300 80,320 100,300; pink thick 60,200"`
    /// draws a line through places of it,
    /// `-KiriPDFSelect <n>` selects the page's nth annotation, and
    /// `-KiriPDFSaveTo <path>` saves as another file and says how long it took.
    static func pdfShown(_ tab: DocumentTab) {
        guard let pdf = tab.mediaViewer?.pdf else { return }
        if case .reading = pdf.file.state {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { pdfShown(tab) }
            return
        }
        let defaults = UserDefaults.standard
        if let phase = defaults.string(forKey: "KiriRelaunchTest") {
            pdfRelaunch(phase, tab, pdf)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if let percent = defaults.string(forKey: "KiriZoom").flatMap(Double.init) {
                pdf.go(to: PagePosition(page: 0, x: 0, y: 0, zoom: percent / 100))
            }
            if let password = defaults.string(forKey: "KiriPDFPassword") {
                pdf.passwordForTests?.text = password
                pdf.passwordForTests?.submit()
            }
            if let page = defaults.string(forKey: "KiriGoToLine").flatMap(Int.init) {
                if defaults.bool(forKey: "KiriShowGoToLine") {
                    tab.model.goToLine.open()
                    tab.model.palette.text = ":\(page)"
                } else {
                    tab.controller.goTo(line: page)
                }
            }
            pdfMarked(tab, pdf)
            guard let query = defaults.string(forKey: "KiriFind") else { return }
            let find = tab.model.find
            find.board = NSPasteboard.withUniqueName()
            find.show()
            find.query = query
            Task { @MainActor in
                for _ in 0..<400 where find.isSearching { await settle(25) }
                for _ in 0..<defaults.integer(forKey: "KiriFindNext") { find.step(forward: true) }
                print("SELFTEST info find “\(query)”: \(find.label)")
                fflush(stdout)
            }
        }
    }

    /// A line as the pen makes it, without a mouse.
    static func drawn(_ places: [CGPoint], _ width: PenWidth, _ color: MarkColor, _ page: PDFPage, _ pdf: PDFViewer) {
        guard let first = places.first else { return }
        var pen = PagePen(at: first, width: width.rawValue, scale: Double(pdf.pagesForTests.scaleFactor), page: page.bounds(for: .cropBox))
        for place in places.dropFirst() { pen.move(to: place) }
        guard let ink = InkAnnotation.new(pen.strokes, width: width.rawValue, color: color.nsColor(with: .pen), on: page) else { return }
        pdf.file.add([PDFFile.Mark(page: page, annotation: ink)], named: "Add Drawing")
    }

    private static func pdfMarked(_ tab: DocumentTab, _ pdf: PDFViewer) {
        let defaults = UserDefaults.standard, annotate = tab.model.annotate
        for mark in defaults.string(forKey: "KiriPDFMark")?.components(separatedBy: ";") ?? [] {
            let parts = mark.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3, let kind = MarkKind(rawValue: parts[0]), let color = MarkColor(rawValue: parts[1]),
                  let page = pdf.pagesForTests.document?.page(at: pdf.currentPage),
                  let range = page.string?.range(of: parts[2]) else { continue }
            pdf.pagesForTests.setCurrentSelection(page.selection(for: NSRange(range, in: page.string!)), animate: false)
            annotate.pick(color)
            annotate.press(AnnotationTool(kind))
        }
        if defaults.bool(forKey: "KiriPDFBar") { annotate.open() }
        for item in defaults.string(forKey: "KiriPDFDraw")?.components(separatedBy: "; ") ?? [] {
            let parts = item.split(separator: " ").map(String.init)
            let places = parts.dropFirst(2).map { $0.split(separator: ",").compactMap { Double($0) } }.filter { $0.count == 2 }.map { CGPoint(x: $0[0], y: $0[1]) }
            let width: PenWidth? = switch parts.dropFirst().first { case "thin": .thin; case "medium": .medium; case "thick": .thick; default: nil }
            guard let width, let color = MarkColor(rawValue: parts[0]), let page = pdf.pagesForTests.document?.page(at: pdf.currentPage) else { continue }
            drawn(places, width, color, page, pdf)
        }
        for item in defaults.string(forKey: "KiriPDFWrite")?.components(separatedBy: "; ") ?? [] {
            let parts = item.split(separator: " ", maxSplits: 4).map(String.init)
            guard parts.count == 5, let tool = AnnotationTool(rawValue: parts[0]), let color = MarkColor(rawValue: parts[1]),
                  let x = Double(parts[2]), let y = Double(parts[3]), let page = pdf.pagesForTests.document?.page(at: pdf.currentPage) else { continue }
            pdf.finishWriting()
            pdf.deselectAnnotation()
            annotate.pick(color)
            let place = CGPoint(x: x, y: y)
            if tool == .note { pdf.addNote(at: TurnedPage(page).page(place), on: page) } else { pdf.addTextBox(from: place, to: place, on: page) }
            (pdf.card?.text ?? pdf.boxText)?.insertText(parts[4], replacementRange: NSRange(location: 0, length: 0))
        }
        if defaults.bool(forKey: "KiriPDFWritten") { pdf.finishWriting(focusPages: true) }
        PDFViewer.endStep()
        if let tool = defaults.string(forKey: "KiriPDFTool").flatMap(AnnotationTool.init(rawValue:)) { annotate.press(tool) }
        if let index = defaults.string(forKey: "KiriPDFSelect").flatMap(Int.init), let page = pdf.pagesForTests.document?.page(at: pdf.currentPage) {
            let marks = page.annotations.filter(PDFFile.isMark)
            if marks.indices.contains(index) { pdf.select(PDFFile.Mark(page: page, annotation: marks[index])) }
        }
        if let path = defaults.string(forKey: "KiriPDFSaveTo") {
            let start = Date()
            tab.document.save(to: URL(fileURLWithPath: path), ofType: tab.document.fileType!, for: .saveAsOperation) { error in
                print("SELFTEST info saved in \(ms(Date().timeIntervalSince(start))) \(error.map { "\($0)" } ?? "")")
                fflush(stdout)
            }
        }
    }

    /// PDFs (`PDFViewer`): a PDF opens on its pages, as wide as
    /// the panel, with its page in the status bar; it zooms; its text is
    /// selected and copied unless the file forbids it; its links go to
    /// their page or ask, and its actions don't run; find, Go to Page, a
    /// password, a damaged file, a file that changes on disk, the place it
    /// is left at, another window, the side and the preview tab.
    /// `-KiriPDFTest YES` runs these, in a launch with any small file. The
    /// files are made in the temporary folder; nothing is saved.
    static func pdfStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-pdf-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        PagesView.pasteboardForTests = NSPasteboard.withUniqueName()
        let domain = Bundle.main.bundleIdentifier ?? ""
        func saved() -> NSDictionary { (UserDefaults.standard.persistentDomain(forName: domain) ?? [:]) as NSDictionary }
        let prefsBefore = saved()
        defer {
            try? FileManager.default.removeItem(at: folder)
            PagesView.pasteboardForTests = nil
            DocumentLink.openedForTests = nil
            DocumentLink.askedForTests = nil
        }
        let book = folder.appendingPathComponent("book.pdf")
        guard makePDF(at: book, pages: 12, annotate: annotate) else { report(false, "a PDF to open"); return }
        guard let opened = await openPDF(book) else { report(false, "a PDF opens"); return }
        let (document, tab, pdf) = opened
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())

        await pdfOpenStage(document, tab, pdf)
        await pdfZoomStage(tab, pdf)
        await pdfTextStage(tab, pdf)
        await pdfLinkStage(tab, pdf, in: folder)
        await pdfFindStage(tab, pdf, in: folder)
        await pdfGoToPageStage(tab, pdf)
        await pdfPlaceStage(document, tab, pdf, in: folder)
        await pdfLockedStage(in: folder)
        await pdfDamagedStage(in: folder)
        await pdfLongStage(in: folder)

        for document in NSDocumentController.shared.documents where (document.fileURL?.path ?? "").hasPrefix(folder.path) {
            document.close()
        }
        await settle(200)
        // (Kiri itself, when it is running, may save one of its own meanwhile.)
        report(saved()[FilePositions.key] as? Data == prefsBefore[FilePositions.key] as? Data
               && Set(saved().allKeys.compactMap { $0 as? String }) == Set(prefsBefore.allKeys.compactMap { $0 as? String }),
               "no saved preference was written")
    }

    // MARK: Making and opening

    /// Writes a PDF of `pages` pages of 400 × 500 points, each with its
    /// number, a line with "apple" and one that breaks in "red pear".
    static func makePDF(at url: URL, pages: Int, text: Bool = true, options: [CFString: Any] = [:],
                                annotate: ((PDFDocument) -> Void)? = nil) -> Bool {
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        let target = annotate == nil ? url : url.appendingPathExtension("plain")
        guard let context = CGContext(target as CFURL, mediaBox: &box, options as CFDictionary) else { return false }
        for page in 1...pages {
            context.beginPDFPage(nil)
            // (The link inside the file is made here: PDFKit writes one of
            // its own without the page it goes to.)
            if page == 1, annotate != nil { context.setDestination("five" as CFString, for: links[0].rect) }
            if page == 5 { context.addDestination("five" as CFString, at: CGPoint(x: 0, y: 440)) }
            if text {
                let lines = ["Page number \(page)", "An apple and an Apple and pineapple.", "Then there is a red", "pear on it."]
                for (i, line) in lines.enumerated() {
                    let string = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 16)])
                    context.textPosition = CGPoint(x: 40, y: 430 - CGFloat(i) * 24)
                    CTLineDraw(CTLineCreateWithAttributedString(string), context)
                }
            } else {
                context.setFillColor(CGColor(gray: 0.8, alpha: 1))
                context.fill(CGRect(x: 40, y: 200, width: 300, height: 200))
            }
            context.endPDFPage()
        }
        context.closePDF()
        guard let annotate else { return true }
        guard let document = PDFDocument(url: target) else { return false }
        annotate(document)
        return document.write(to: url)
    }

    /// The first page's links, one under the other, and a highlight and a
    /// square on it.
    static let links: [(name: String, rect: CGRect)] = ["page", "web", "file", "program", "script", "next"].enumerated().map {
        ($1, CGRect(x: 40, y: 300 - CGFloat($0) * 30, width: 120, height: 20))
    }

    static func annotate(_ document: PDFDocument) {
        guard let first = document.page(at: 0) else { return }
        let actions: [PDFAction] = [
            PDFActionURL(url: URL(string: "https://example.com/there")!),
            PDFActionURL(url: URL(string: "notes.txt")!),
            PDFActionURL(url: URL(fileURLWithPath: "/System/Applications/Chess.app")),
            PDFActionResetForm(),
            PDFActionNamed(name: .nextPage)
        ]
        for (link, action) in zip(links.dropFirst(), actions) {
            let annotation = PDFAnnotation(bounds: link.rect, forType: .link, withProperties: nil)
            annotation.action = action
            first.addAnnotation(annotation)
        }
        let highlight = PDFAnnotation(bounds: CGRect(x: 40, y: 400, width: 100, height: 20), forType: .highlight, withProperties: nil)
        highlight.color = .yellow
        first.addAnnotation(highlight)
        let square = PDFAnnotation(bounds: CGRect(x: 250, y: 100, width: 60, height: 60), forType: .square, withProperties: nil)
        square.color = .red
        first.addAnnotation(square)
    }

    static func openPDF(_ url: URL, ready: Bool = true) async -> (KiriDocument, DocumentTab, PDFViewer)? {
        let document: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        guard let document, let tab = DocumentWindow.tab(of: document) else { return nil }
        await waitFor { tab.mediaViewer?.pdf != nil }
        guard let pdf = tab.mediaViewer?.pdf else { return nil }
        if ready { await waitFor { pdf.isReady && pdf.view.window != nil } }
        await settle(200)
        return (document, tab, pdf)
    }

    static func waitFor(_ ms: Int = 5000, _ condition: () -> Bool) async {
        for _ in 0..<(ms / 25) where !condition() { await settle(25) }
    }

    static func status(_ tab: DocumentTab) -> String { tab.model.mediaStatus?.text ?? "" }

    private static func scroll(_ pdf: PDFViewer) -> NSScrollView { pdf.pagesForTests.scroll! }

    /// Scrolls as a wheel does, by `pages` heights of the panel.
    private static func scroll(_ pdf: PDFViewer, by panels: CGFloat) async {
        let view = scroll(pdf)
        let to = NSPoint(x: view.contentView.bounds.minX, y: view.contentView.bounds.minY + panels * view.contentView.bounds.height)
        view.contentView.scroll(to: view.contentView.constrainBoundsRect(NSRect(origin: to, size: view.contentView.bounds.size)).origin)
        view.reflectScrolledClipView(view.contentView)
        await settle(80)
    }

    /// Where a point of a page is in the window.
    static func inWindow(_ point: CGPoint, page: Int, _ pdf: PDFViewer) -> NSPoint {
        let view = pdf.pagesForTests
        return view.convert(view.convert(point, from: view.document!.page(at: page)!), to: nil)
    }

    static func click(_ point: NSPoint, count: Int = 1, _ pdf: PDFViewer) async {
        guard let window = pdf.view.window else { return }
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp),
              let hit = window.contentView?.superview?.hitTest(point) else { return }
        // (Over text PDFKit follows the mouse until it is let go: that has
        // to be on its way.)
        NSApp.postEvent(up, atStart: false)
        hit.mouseDown(with: down)
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
        hit.mouseUp(with: up)
        await settle(60)
    }

    // MARK: Opening

    private static func pdfOpenStage(_ document: KiriDocument, _ tab: DocumentTab, _ pdf: PDFViewer) async {
        let save = NSMenuItem(title: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "")
        await waitFor(1000) { menuItem("Go to Page…") != nil }
        report(menuItem("Go to Page…")?.isEnabled == true && menuItem("Go to Line…") == nil, "Edit ▸ Go to Line is Go to Page")
        report(pdf.pagesForTests.accessibilityLabel() == "PDF, 12 pages", "VoiceOver hears it is a PDF, and its pages")
        report(document.media?.kind == .pdf && !document.holdsText && document.text.isEmpty, "a PDF opens as a PDF, and holds no text")
        report(!document.isReadOnly && document.validateUserInterfaceItem(save) && !document.isDocumentEdited,
               "it can be saved once it is annotated (`-KiriPDFAnnotateTest`)")
        report(pdf.view.window != nil && tab.container.superview == nil, "a PDF shows in its viewer, not the editor")
        report(status(tab).hasPrefix("PDF · Page 1 of 12 · "), "the status bar says the page (\(status(tab)))")
        let view = scroll(pdf)
        let page = pdf.pagesForTests.convert(pdf.pagesForTests.document!.page(at: 0)!.bounds(for: .cropBox),
                                             from: pdf.pagesForTests.document!.page(at: 0)!)
        report(pdf.fitted && abs(page.width - (view.contentView.frame.width - 40)) < 3 || abs(pdf.scale - 4) < 0.01,
               "its pages are as wide as the panel (\(page.width) of \(view.contentView.frame.width))")
        report(!view.drawsBackground && pdf.pagesForTests.backgroundColor.alphaComponent == 0, "the paper shows around the pages")
        report(pdf.pagesForTests.registeredDraggedTypes.isEmpty, "a file dropped on a page is the window's")
        await scroll(pdf, by: 1.6)
        let on = pdf.currentPage + 1
        report(on > 1 && status(tab).hasPrefix("PDF · Page \(on) of 12 · "), "the status bar follows the scroll (\(status(tab)))")
        await scroll(pdf, by: 100)
        report(status(tab).hasPrefix("PDF · Page 12 of 12 · "), "the end of the file is its last page (\(status(tab)))")
        let last = pdf.pagesForTests.convert(CGPoint.zero, from: pdf.pagesForTests.document!.page(at: 11)!)
        let clear = pdf.pagesForTests.isFlipped ? pdf.pagesForTests.bounds.maxY - last.y : last.y
        report(clear >= 44, "the last page ends clear of the status bar (\(clear) points)")
        await scroll(pdf, by: -100)
        report(pdf.currentPage == 0, "and back at the top it is the first")
        // The file's own marks, drawn over the first page.
        await waitFor(1000) { !pdf.overlaysForTests.isEmpty }
        let drawn = pdf.overlaysForTests.first { $0.page === pdf.pagesForTests.document?.page(at: 0) }?.drawsAnnotationsForTests
        report(drawn?.highlights == 1 && (drawn?.others ?? 0) >= 1, "a highlight and a square are drawn over their page (\(String(describing: drawn)))")
    }

    static func menuItem(_ title: String) -> NSMenuItem? {
        guard let main = NSApp.mainMenu else { return nil }
        updateMenu(main)
        return main.items.compactMap(\.submenu).flatMap(\.items).first { $0.title == title }
    }

    // MARK: Zoom

    private static func pdfZoomStage(_ tab: DocumentTab, _ pdf: PDFViewer) async {
        guard let window = tab.window else { return }
        let fit = pdf.scale
        report(EditAction.zoomMedia(.smaller) && pdf.scale < fit && !pdf.fitted, "⌘− makes the pages smaller (\(fit) → \(pdf.scale))")
        _ = EditAction.zoomMedia(.actualSize)
        report(abs(pdf.scale - 1) < 0.001, "⌘0 shows them at their actual size (\(pdf.scale))")
        _ = EditAction.zoomMedia(.bigger)
        report(pdf.scale > 1.2, "⌘+ makes them larger (\(pdf.scale))")
        _ = EditAction.zoomMedia(.actualSize)
        _ = EditAction.zoomMedia(.actualSize)
        report(pdf.fitted && abs(pdf.scale - fit) < 0.001, "⌘0 again fits the width (\(pdf.scale))")

        // Around the pointer: what is under it stays there.
        await scroll(pdf, by: 1)
        let view = pdf.pagesForTests
        let point = view.convert(NSPoint(x: view.bounds.width * 0.4, y: view.bounds.height * 0.4), to: nil)
        func under() -> (Int, CGPoint) {
            let here = view.convert(point, from: nil)
            let page = view.page(for: here, nearest: true)!
            return (view.document!.index(for: page), view.convert(here, to: page))
        }
        func moved(_ a: (Int, CGPoint), _ b: (Int, CGPoint)) -> CGFloat {
            a.0 == b.0 ? hypot(a.1.x - b.1.x, a.1.y - b.1.y) * pdf.scale : .infinity
        }
        let was = under()
        await postPinch(0.12, steps: 6, at: point, in: window)
        report(pdf.scale > fit * 1.6 && moved(was, under()) < 2,
               "a pinch zooms around the pointer (\(fit) → \(pdf.scale), \(moved(was, under())) points off)")
        let pinched = pdf.scale
        let took = commandScrolled(at: point, in: window, lines: 1)
        report(took && pdf.scale > pinched && moved(was, under()) < 3, "so does a ⌘-scroll (\(pinched) → \(pdf.scale))")
        report(pdf.scale <= 10, "and not without end")

        // A double-click beside the text.
        let blank = inWindow(CGPoint(x: 200, y: 40), page: pdf.currentPage, pdf)
        await click(blank, count: 2, pdf)
        report(pdf.fitted && abs(pdf.scale - fit) < 0.001, "a double-click beside the text fits the width (\(pdf.scale))")
        await scroll(pdf, by: -100)
        await click(inWindow(CGPoint(x: 60, y: 434), page: 0, pdf), count: 2, pdf)
        report(view.currentSelection?.string == "Page", "and on a word selects it (\(view.currentSelection?.string ?? "nothing"))")
        view.clearSelection()
    }

    // MARK: Text

    private static func pdfTextStage(_ tab: DocumentTab, _ pdf: PDFViewer) async {
        let view = pdf.pagesForTests, board = PagesView.pasteboardForTests!
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        report(!view.validateMenuItem(copy), "Copy is off with nothing selected")
        view.setCurrentSelection(view.document!.page(at: 0)!.selection(for: NSRange(location: 0, length: 13)), animate: false)
        report(view.validateMenuItem(copy), "and on with a selection")
        view.copy(nil)
        report(board.string(forType: .string) == "Page number 1", "Copy copies the text (\(board.string(forType: .string) ?? "nothing"))")
        report(view.validRequestor(forSendType: .string, returnType: nil) != nil, "Services take it too")
        view.clearSelection()
        report(view.acceptsFirstResponder && tab.window?.makeFirstResponder(view) == true, "the pages take the keyboard")
    }

    // MARK: Links

    private static func pdfLinkStage(_ tab: DocumentTab, _ pdf: PDFViewer, in folder: URL) async {
        try? Data("notes\n".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        var opened: [URL] = [], asked: [String] = []
        DocumentLink.openedForTests = { opened.append($0) }
        DocumentLink.askedForTests = {
            asked.append($0.title)
            return false
        }
        func press(_ name: String) async {
            // (Small enough for every link to be in sight.)
            pdf.go(to: PagePosition(page: 0, zoom: 1))
            await settle()
            let link = links.first { $0.name == name }!
            // (PDFKit takes a click for a drag when the real pointer, which
            // is the person's, moves in the meantime: once more, then.)
            let followed = pdf.followedForTests
            for _ in 0..<8 where pdf.followedForTests == followed {
                await click(inWindow(CGPoint(x: link.rect.midX, y: link.rect.midY), page: 0, pdf), pdf)
            }
        }
        await press("page")
        report(pdf.currentPage == 4 && status(tab).contains("Page 5 of 12"), "a link inside the file goes to its page (\(status(tab)))")
        await press("web")
        report(opened.map(\.absoluteString) == ["https://example.com/there"] && asked.isEmpty, "a web link opens as a preview's does (\(opened))")
        await press("file")
        report(asked == ["Open “notes.txt”?"] && opened.count == 1, "a link to a file asks first (\(asked))")
        let refused = pdf.refusedForTests
        await press("program")
        let asksOrRefuses = asked.count == 2 || pdf.refusedForTests == refused + 1
        report(opened.count == 1 && asksOrRefuses, "one to a program doesn't open it (\(asked), \(pdf.refusedForTests - refused) refused)")
        let before = pdf.refusedForTests
        await press("script")
        report(opened.count == 1 && pdf.refusedForTests == before + 1, "an action isn't run")
        pdf.pagesForTests.perform(PDFActionNamed(name: .print))
        report(pdf.refusedForTests == before + 2, "nor does a link print")
        await press("next")
        report(pdf.currentPage == 1, "a link to the next page goes there (page \(pdf.currentPage + 1))")
        DocumentLink.openedForTests = nil
        DocumentLink.askedForTests = nil
        pdf.fitWidth()
        await scroll(pdf, by: -100)
    }

    // MARK: Find

    private static func pdfFindStage(_ tab: DocumentTab, _ pdf: PDFViewer, in folder: URL) async {
        let find = tab.model.find
        // (A find pasteboard of its own: the shared one is the person's.)
        find.board = NSPasteboard.withUniqueName()
        func searched() async { await waitFor { !find.isSearching } }
        func total() -> Int { if case .found(_, let total, _) = find.status { total } else { 0 } }
        func current() -> Int? { if case .found(let current, _, _) = find.status { current } else { nil } }

        EditAction.find(.showReplace)
        await settle()
        report(find.isOpen && !find.showsReplace && find.isReadOnly && find.searchesPDF, "⌘F opens find on a PDF, without replace")
        find.query = "apple"
        await searched()
        report(total() == 36 && current() == 0, "it finds in every page (\(find.label))")
        find.options.wholeWord = true
        await searched()
        report(total() == 24, "whole words only (\(find.label))")
        find.options.matchCase = true
        await searched()
        report(total() == 12, "and the case (\(find.label))")
        await waitFor(1000) { pdf.overlaysForTests.contains { !$0.marksForTests.current.isEmpty } }
        let marks = pdf.overlaysForTests.first { $0.page === pdf.pagesForTests.document?.page(at: 0) }?.marksForTests
        let word = pdf.pagesForTests.document!.page(at: 0)!.selection(for: NSRange(location: 17, length: 5))!
        let there = word.bounds(for: pdf.pagesForTests.document!.page(at: 0)!)
        report(marks?.current.count == 1 && marks.map { abs($0.current[0].midX - there.midX) < 1 } == true,
               "the match is marked where the word is (\(String(describing: marks?.current)), “\(word.string ?? "")” at \(there))")
        for _ in 0..<7 { EditAction.find(.next) }
        await settle()
        report(current() == 7 && pdf.currentPage >= 6, "⌘G goes to the next, and scrolls to it (\(find.label), page \(pdf.currentPage + 1))")
        let view = pdf.pagesForTests, page = view.document!.page(at: 7)!
        let match = view.convert(page.selection(for: NSRange(location: 17, length: 5))!.bounds(for: page), from: page)
        let top = view.isFlipped ? match.minY : view.bounds.height - match.maxY
        report(top > FindBar.obstruction(replace: false) && top < view.bounds.height - 44, "clear of the bars (\(top) from the top)")
        for _ in 0..<8 { EditAction.find(.previous) }
        report(current() == 11, "⇧⌘G goes back, and round (\(find.label))")

        find.options = SearchOptions(matchCase: false, regularExpression: true)
        find.query = "number (1|2)\\d"
        await searched()
        report(total() == 3, "a regular expression (\(find.label))")
        find.query = "number ("
        await searched()
        report(find.status == .invalid, "one that isn't valid says so (\(find.label))")
        find.options = SearchOptions()
        find.query = "red pear"
        await searched()
        report(total() == 12, "words over the end of a line (\(find.label))")
        find.query = "plum"
        await searched()
        report(find.status == .none, "no matches says so (\(find.label))")
        find.query = "Page number 3"
        await searched()
        find.close()
        report(view.currentSelection?.string == "Page number 3", "closing leaves the match selected (\(view.currentSelection?.string ?? "nothing"))")
        report(pdf.overlaysForTests.allSatisfy { $0.marksForTests.matches.isEmpty && $0.marksForTests.current.isEmpty }, "and the marks go")
        view.setCurrentSelection(page.selection(for: NSRange(location: 17, length: 5)), animate: false)
        EditAction.find(.useSelection)
        await settle()
        report(find.query == "apple", "⌘E takes the selection (\(find.query))")
        find.close()

        // Pages without text.
        let scan = folder.appendingPathComponent("scan.pdf")
        guard makePDF(at: scan, pages: 3, text: false), let (document, tab, _) = await openPDF(scan) else {
            report(false, "a PDF without text opens"); return
        }
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
        tab.model.find.board = NSPasteboard.withUniqueName()
        EditAction.find(.show)
        await waitFor { tab.model.find.status == .noText }
        report(tab.model.find.status == .noText, "a PDF without text says it has none (\(tab.model.find.label))")
        document.close()
        await settle(150)
    }

    // MARK: Go to Page

    private static func pdfGoToPageStage(_ tab: DocumentTab, _ pdf: PDFViewer) async {
        let model = tab.model
        tab.window?.tabs.select(tab)
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
        await scroll(pdf, by: -100)
        await scroll(pdf, by: 0.3)
        let before = scroll(pdf).contentView.bounds.minY
        model.goToLine.open()
        await settle()
        report(model.goToLine.isOpen && model.palette.lineStatus?.text == "Type a page number", "⌘L asks for a page (\(model.palette.lineStatus?.text ?? "nothing"))")
        model.palette.text = ":9"
        await settle()
        report(pdf.currentPage == 8 && model.palette.lineStatus?.text == "Go to page 9", "the page shows as it is typed (page \(pdf.currentPage + 1))")
        model.palette.text = ":plum"
        report(model.palette.lineStatus?.text == "Not a page", "a word isn't one")
        model.palette.cancel()
        await settle()
        report(abs(scroll(pdf).contentView.bounds.minY - before) < 1.5, "Escape goes back (\(before), \(scroll(pdf).contentView.bounds.minY))")
        model.goToLine.open()
        model.palette.text = ":12"
        report(model.goToLine.commit(), "Return goes there")
        model.palette.close()
        await settle()
        report(pdf.currentPage == 11 && status(tab).contains("Page 12 of 12"), "to the last page too (\(status(tab)))")
        await scroll(pdf, by: -100)
    }

    // MARK: Its place

    private static func pdfPlaceStage(_ document: KiriDocument, _ tab: DocumentTab, _ pdf: PDFViewer, in folder: URL) async {
        // The file changes on disk.
        pdf.go(toPage: 6)
        await scroll(pdf, by: 0.1)
        let file = document.pdf, place = pdf.position
        guard let url = document.fileURL else { return }
        func near(_ a: PagePosition, _ b: PagePosition) -> Bool { a.page == b.page && abs(a.y - b.y) < 2 && (a.zoom == nil) == (b.zoom == nil) }
        try? Data().write(to: url)
        document.presentedItemDidChange()
        await settle(300)
        report(pdf.isReady && status(tab).contains("of 12"), "a file that is empty for a moment goes on showing (\(status(tab)))")
        _ = makePDF(at: url, pages: 14)
        document.presentedItemDidChange()
        await waitFor { status(tab).contains("of 14") }
        report(status(tab).contains("of 14") && near(place, pdf.position), "a changed file shows at the same place (\(place) → \(pdf.position), \(status(tab)))")
        _ = makePDF(at: url, pages: 3)
        document.presentedItemDidChange()
        await waitFor { status(tab).contains("of 3") }
        report(pdf.currentPage == 2, "and with fewer pages at its last (\(status(tab)))")
        _ = makePDF(at: url, pages: 12, annotate: annotate)
        document.presentedItemDidChange()
        await waitFor { status(tab).contains("of 12") }

        // To a window of its own, and to the side.
        pdf.go(to: PagePosition(page: 4, x: 30, y: 60, zoom: 2.5))
        await settle()
        let there = pdf.position, count = tab.window?.tabs.list.count ?? 0
        let from = tab.window
        report(there.page == 4 && there.zoom == 2.5, "it goes to a place and a zoom (\(there))")
        if count > 1 {
            DocumentWindow.moveToNewWindow(tab)
            await settle(300)
            report(tab.window !== from && document.pdf === file && tab.mediaViewer?.pdf?.isReady == true
                   && tab.mediaViewer.flatMap(\.pdf).map { near($0.position, there) } == true,
                   "in another window it is the same file at the same place (\(String(describing: tab.mediaViewer?.pdf?.position)))")
        } else {
            report(false, "a second tab, to move the PDF from")
        }
        if let from, let window = tab.window, let other = from.tabs.list.first {
            window.tabs.insert(other)
            await settle(100)
            report(window.tabs.openToSide(tab, source: .tab), "it opens to the side")
            await settle(300)
            let side = tab.mediaViewer?.pdf
            report(side?.isReady == true && side?.view.window === window && side?.position.page == 4,
                   "and shows there (\(String(describing: side?.position)))")
            window.tabs.closeSplit()
            await settle(100)
        }

        // Closed, and opened again.
        let now = tab.mediaViewer?.pdf ?? pdf
        now.go(to: PagePosition(page: 7, x: 0, y: 100, zoom: 1.5))
        await settle()
        let left = now.position
        let window = tab.window
        document.close()
        await settle(200)
        if let window, let again = await previewed(url, in: window) {
            report(near(left, again.1.position) && again.1.position.zoom == 1.5 && again.0.preview,
                   "opened again, in the preview tab, it is where it was left (\(left) → \(again.1.position))")
        } else {
            report(false, "a PDF opens in the preview tab")
        }

        // Text that says "%PDF-".
        let text = folder.appendingPathComponent("about.txt")
        try? Data("Every PDF begins with %PDF-1.7, and a line of bytes.\n".utf8).write(to: text)
        let about: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: text, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        report(about?.media == nil && about?.text.contains("%PDF-1.7") == true, "a text about PDFs is text")
    }

    private static func previewed(_ url: URL, in window: NSWindow) async -> (DocumentTab, PDFViewer)? {
        SidebarOpen.open(url, keep: false, from: window)
        await waitFor { PreviewTabs.preview(among: window)?.mediaViewer?.pdf?.isReady == true }
        await settle(200)
        guard let tab = PreviewTabs.preview(among: window), let pdf = tab.mediaViewer?.pdf else { return nil }
        return (tab, pdf)
    }

    // MARK: Passwords and damage

    private static func pdfLockedStage(in folder: URL) async {
        let locked = folder.appendingPathComponent("locked.pdf")
        guard makePDF(at: locked, pages: 5, options: [kCGPDFContextUserPassword: "honey", kCGPDFContextOwnerPassword: "amber"]),
              let (document, tab, pdf) = await openPDF(locked, ready: false) else { report(false, "a locked PDF opens"); return }
        await waitFor { pdf.passwordForTests != nil }
        guard let field = pdf.passwordForTests else { report(false, "a locked PDF asks for its password"); return }
        report(!pdf.isReady && status(tab).contains("Password needed") && tab.model.mediaStatus?.pages == nil,
               "a locked PDF asks for its password (\(status(tab)))")
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
        EditAction.find(.show)
        report(!tab.model.find.isOpen, "find has nothing to open on until then")
        field.text = "wax"
        field.submit()
        report(field.text.isEmpty && field.isTrying, "a password is let go of as it is tried")
        await waitFor { !field.isTrying }
        report(field.isWrong && !pdf.isReady, "a wrong one says so")
        field.text = "h"
        report(!field.isWrong, "until the next is typed")
        field.text = "honey"
        field.submit()
        await waitFor { pdf.isReady }
        report(pdf.isReady && status(tab).contains("Page 1 of 5") && pdf.passwordForTests == nil, "the right one opens it (\(status(tab)))")
        tab.model.find.board = NSPasteboard.withUniqueName()
        EditAction.find(.show)
        tab.model.find.query = "number"
        await waitFor { !tab.model.find.isSearching }
        report(tab.model.find.label.contains("5"), "and find reads it (\(tab.model.find.label))")
        document.close()

        // One that opens, but doesn't let its text out.
        let kept = folder.appendingPathComponent("kept.pdf")
        guard makePDF(at: kept, pages: 1, options: [kCGPDFContextOwnerPassword: "amber", kCGPDFContextAllowsCopying: false]),
              let (keptDocument, keptTab, keptPDF) = await openPDF(kept) else { report(false, "a PDF that forbids copying opens"); return }
        FrontEditor.shared.selfTestMain(keptTab.window ?? NSWindow())
        let view = keptPDF.pagesForTests, board = PagesView.pasteboardForTests!
        board.clearContents()
        view.setCurrentSelection(view.document!.page(at: 0)!.selection(for: NSRange(location: 0, length: 4)), animate: false)
        report(!keptPDF.canCopy && view.validRequestor(forSendType: .string, returnType: nil) == nil, "a file that forbids copying: Copy is off")
        view.copy(nil)
        report(board.string(forType: .string) == nil, "and copies nothing")
        let find = keptTab.model.find
        find.board = NSPasteboard.withUniqueName()
        find.query = ""
        EditAction.find(.useSelection)
        await settle()
        report(find.query.isEmpty && find.board.string(forType: .string) == nil, "nor does ⌘E (\(find.query))")
        keptDocument.close()
        await settle(150)
    }

    private static func pdfDamagedStage(in folder: URL) async {
        let damaged = folder.appendingPathComponent("damaged.pdf")
        try? (Data("%PDF-1.7\n".utf8) + Data([0x25, 0xe2, 0xe3, 0xcf, 0xd3, 0x0a]) + Data(repeating: 0x41, count: 3000)).write(to: damaged)
        guard let (document, tab, pdf) = await openPDF(damaged, ready: false) else { report(false, "a damaged PDF opens"); return }
        await waitFor { document.pdf?.state == .damaged }
        await settle()
        report(!pdf.isReady && (pdf.view as? ViewerContainer)?.message != nil && pdf.passwordForTests == nil,
               "a damaged PDF says so in its place (\(status(tab)))")
        report(!EditAction.zoomMedia(.bigger) || !pdf.isReady, "and nothing goes wrong with it")
        document.close()
        await settle(150)
    }

    // MARK: A long file

    /// Thousands of pages open and are searched without holding up the window.
    private static func pdfLongStage(in folder: URL) async {
        let long = folder.appendingPathComponent("long.pdf")
        guard makePDF(at: long, pages: 3000) else { report(false, "a long PDF to open"); return }
        let pulse = Pulse()
        let start = Date()
        guard let (document, tab, pdf) = await openPDF(long) else { report(false, "a long PDF opens"); return }
        let opened = Date().timeIntervalSince(start)
        let opening = pulse.longest
        report(pdf.isReady && opening < 0.35, "3000 pages open in \(ms(opened)), the window held up for \(ms(opening)) at most")
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
        pulse.reset()
        let find = tab.model.find
        find.board = NSPasteboard.withUniqueName()
        let asked = Date()
        EditAction.find(.show)
        find.query = "pineapple"
        await waitFor { if case .found(.some, _, _) = find.status { true } else { false } }
        let first = Date().timeIntervalSince(asked)
        await waitFor(60_000) { !find.isSearching }
        let all = Date().timeIntervalSince(asked)
        let total = if case .found(_, let total, false) = find.status { total } else { 0 }
        report(total == 3000, "find counts them all (\(find.label))")
        report(pulse.longest < 0.35, "the first match in \(ms(first)), all in \(ms(all)), the window held up for \(ms(pulse.longest)) at most")
        pulse.stop()
        document.close()
        await settle(150)
    }

    private static func ms(_ seconds: TimeInterval) -> String { "\(Int(seconds * 1000)) ms" }

    /// Measures how long the main thread is away at most.
    private final class Pulse {
        private(set) var longest: TimeInterval = 0
        private var last = Date()
        private var timer: Timer?

        init() {
            timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = Date()
                    self.longest = max(self.longest, now.timeIntervalSince(self.last) - 0.01)
                    self.last = now
                }
            }
        }

        func reset() {
            longest = 0
            last = Date()
        }

        func stop() { timer?.invalidate() }
    }
}
#endif
