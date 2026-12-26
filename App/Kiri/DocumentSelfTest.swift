#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import WebKit

extension SelfTest {
    /// Documents of Office and iWork (`DocumentViewer`): none is prepared at
    /// launch or for a text file; a Word document opens read-only, with what
    /// it is in the status bar; ⌘+ and ⌘0 zoom it; a change on disk shows; a
    /// tab in the back loads nothing until it shows, and a closed one lets
    /// its preview go; fast clicks draw only what stays; a damaged file says
    /// so; text by such a name opens as text; a dropped file goes to Kiri.
    /// `-KiriDocumentTest YES` runs these, in a launch with any small file.
    /// `-KiriDocumentSamples <folder>` also opens each file of a folder, and
    /// prints how long it took.
    static func documentStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-documents-\(UUID().uuidString)").resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = NSMenuItem(title: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "")
        func viewer(_ tab: DocumentTab?) -> DocumentViewer? { tab?.mediaViewer?.contentForTests as? DocumentViewer }

        report(DocumentViewer.previewsMade == 0, "no Quick Look preview is made at launch")
        let plain = folder.appendingPathComponent("plain.txt")
        try? Data("text\n".utf8).write(to: plain)
        _ = await openForTest(plain)
        report(DocumentViewer.previewsMade == 0, "a text file makes no Quick Look preview")

        // A Word document, made by AppKit.
        let docx = folder.appendingPathComponent("letter.docx")
        guard writeWord("A letter about honey", to: docx), let doc = await openForTest(docx), let tab = DocumentWindow.tab(of: doc),
              let word = viewer(tab) else {
            report(false, "a Word document opens in its viewer"); return
        }
        await until { documentReady(word) }
        await settle(300)
        report(doc.media?.kind.name == "Word" && doc.isReadOnly && doc.text.isEmpty && tab.container.superview == nil,
               "a Word document opens in its viewer, not the editor")
        let shownText = await pageText(word)
        report(shownText.contains("A letter about honey"), "it shows its text (“\(shownText.prefix(40))”)")
        let status = tab.model.mediaStatus?.text ?? ""
        report(status.hasPrefix("Word · ") && status.hasSuffix("KB"), "the status bar says what it is (\(status))")
        report(!doc.validateUserInterfaceItem(save), "a document can't be saved")
        FrontEditor.shared.selfTestMain(tab.window ?? NSWindow())
        EditAction.find(.show)
        await settle()
        report(!tab.model.find.isOpen, "find doesn't open on a document")

        // Zoom.
        let before = word.webForTests?.magnification ?? 0
        let zoomed = EditAction.zoomMedia(.bigger)
        report(zoomed && (word.webForTests?.magnification ?? 0) > before,
               "⌘+ zooms a document (\(before) → \(word.webForTests?.magnification ?? 0))")
        _ = EditAction.zoomMedia(.actualSize)
        report(abs((word.webForTests?.magnification ?? 0) - 1) < 0.01, "⌘0 shows it at its actual size")

        // A dropped file is Kiri's, not the web view's.
        if let window = tab.window, let shield = word.view.subviews.compactMap({ $0 as? DocumentShield }).first {
            let board = pasteboard(files: [plain])
            defer { board.releaseGlobally() }
            let entered = shield.draggingEntered(TestDrag(board, on: window, at: NSPoint(x: 200, y: 200)))
            report(!entered.isEmpty && word.view.subviews.last === shield, "a file dragged over a document is taken by Kiri")
            shield.draggingExited(nil)
        } else {
            report(false, "a document has a shield for dropped files")
        }

        // It changes on disk.
        _ = writeWord("A longer letter about wax", to: docx)
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: docx.path)
        doc.presentedItemDidChange()
        var changed = ""
        for _ in 0..<40 where !changed.contains("wax") { await settle(100); changed = await pageText(word) }
        report(changed.contains("wax"), "a change on disk shows (“\(changed.prefix(40))”)")
        report(viewer(tab) === word, "in the same viewer")

        await linkChecks(folder, viewer: viewer)
        await backTabChecks(folder, viewer: viewer)
        await fastClickChecks(folder, from: tab.window, viewer: viewer)

        // A sheet with a value past what macOS shows, and one without.
        for (name, row) in [("long.xlsx", 5000), ("short.xlsx", 12)] {
            let sheet = folder.appendingPathComponent(name)
            _ = writeSheet(row: row, to: sheet)
            guard let doc = await openForTest(sheet), let tab = DocumentWindow.tab(of: doc), let excel = viewer(tab) else {
                report(false, "\(name) opens in its viewer"); continue
            }
            await until { documentReady(excel) && (row < 4096 || tab.model.mediaStatus?.notice != nil) }
            await settle(200)
            let notice = tab.model.mediaStatus?.notice
            report(row > 4096 ? notice?.contains("rows after 4,096 are missing") == true : notice == nil,
                   row > 4096 ? "a sheet of \(row) rows says that some are missing (\(notice ?? "nothing"))" : "a short sheet says nothing")
        }

        // Damaged, and only text.
        let damaged = folder.appendingPathComponent("damaged.docx")
        try? (Data(contentsOf: docx).prefix(900)).write(to: damaged)
        if let doc = await openForTest(damaged), let bad = viewer(DocumentWindow.tab(of: doc)) {
            await until { bad.messageForTests != nil }
            report(bad.messageForTests != nil && bad.previewForTests == nil, "a damaged document says that it can't be shown")
        } else {
            report(false, "a damaged document opens in its viewer")
        }
        let fake = folder.appendingPathComponent("fake.docx")
        try? Data("only text\n".utf8).write(to: fake)
        let fakeDoc = await openForTest(fake)
        report(fakeDoc?.media == nil && fakeDoc?.text == "only text\n", "a text file called .docx opens as text")

        for document in NSDocumentController.shared.documents where document.fileURL?.path.hasPrefix(folder.path) == true { document.close() }
        await settle(300)
        report(word.previewForTests == nil, "a closed document lets its preview go")
        if let path = UserDefaults.standard.string(forKey: "KiriDocumentSamples") { await documentSamples(URL(fileURLWithPath: path)) }
    }

    /// A web link in a document goes to Kiri, which opens it without a
    /// wait, and not to Quick Look; also after the file changed.
    private static func linkChecks(_ folder: URL, viewer: (DocumentTab?) -> DocumentViewer?) async {
        let url = folder.appendingPathComponent("link.docx")
        guard let first = URL(string: "https://kiri.hellsoft.se/first"), let second = URL(string: "https://kiri.hellsoft.se/second") else { return }
        _ = writeLink("The website of Kiri", to: first, in: url)
        guard let doc = await openForTest(url), let shown = viewer(DocumentWindow.tab(of: doc)) else { report(false, "a document with a link opens"); return }
        var opened: [URL] = []
        DocumentLink.openedForTests = { opened.append($0) }
        defer { DocumentLink.openedForTests = nil }
        await until { documentReady(shown) }
        await settle(300)
        let clicked = await clickLink(in: shown)
        await until(2000) { !opened.isEmpty }
        report(clicked && opened == [first], "Kiri opens a web link in a document, once (\(clicked), \(opened))")

        _ = writeLink("The other website of Kiri", to: second, in: url)
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: url.path)
        doc.presentedItemDidChange()
        var text = ""
        for _ in 0..<40 where !text.contains("other") { await settle(100); text = await pageText(shown) }
        await settle(300)
        opened = []
        let again = await clickLink(in: shown)
        await until(2000) { !opened.isEmpty }
        report(again && opened == [second], "and the link of the changed file (\(again), \(opened))")
        doc.close()

        // A workbook with two sheets: each is in a frame, which tells the
        // page around it nothing. The link is in its first cell.
        let book = folder.appendingPathComponent("links.xlsx")
        _ = writeSheet(row: 3, link: first, to: book)
        guard let doc = await openForTest(book), let shown = viewer(DocumentWindow.tab(of: doc)) else { report(false, "a workbook with a link opens"); return }
        await until { documentReady(shown) }
        await settle(600)
        opened = []
        let inSheet = await clickLink(in: shown, at: "(() => { const r = document.querySelector('iframe, frame')?.getClientRects()[0]; return r ? [r.x + 40, r.y + 12] : [] })()")
        await until(2000) { !opened.isEmpty }
        report(inSheet && opened == [first], "and the link in a sheet of a workbook with two (\(inSheet), \(opened))")
        doc.close()
        await settle(200)
    }

    private static let firstLink =
        "(() => { const r = document.querySelector('a[href]')?.getClientRects()[0]; return r ? [r.x + r.width / 2, r.y + r.height / 2] : [] })()"

    /// Clicks the place in the page that `script` gives, as the mouse does:
    /// the first link.
    private static func clickLink(in viewer: DocumentViewer, at script: String = firstLink) async -> Bool {
        guard let web = viewer.webForTests, let window = web.window else { return false }
        let place = await withCheckedContinuation { (done: CheckedContinuation<[Double], Never>) in
            web.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in done.resume(returning: (try? result.get()) as? [Double] ?? []) }
        }
        guard place.count == 2 else { return false }
        let point = web.convert(NSPoint(x: place[0], y: web.isFlipped ? place[1] : web.bounds.height - place[1]), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return false }
        // (Events that a test makes don't go by way of the shield's hitTest
        // with a current event.)
        viewer.pressForTests()
        web.mouseDown(with: down)
        web.mouseUp(with: up)
        return true
    }

    /// A document in a tab that hasn't shown is not drawn until it does.
    private static func backTabChecks(_ folder: URL, viewer: (DocumentTab?) -> DocumentViewer?) async {
        let made = DocumentViewer.previewsMade
        let url = folder.appendingPathComponent("back.docx")
        _ = writeWord("In the back", to: url)
        let hidden = DocumentViewer(format: DocumentFormat(family: .word, name: "Word", container: .zip))
        hidden.load(url)
        await settle(500)
        report(DocumentViewer.previewsMade == made, "a document that doesn't show makes no preview")
        hidden.stop()
        if let doc = await openForTest(url), let tab = DocumentWindow.tab(of: doc), let back = viewer(tab) {
            await until { documentReady(back) }
            show(NSDocumentController.shared.documents.first { $0.fileURL?.lastPathComponent == "plain.txt" })
            await settle(200)
            report(back.view.window == nil && back.previewForTests != nil, "a document whose tab goes to the back leaves the window")
            let kept = DocumentViewer.previewsMade
            show(doc)
            await settle(300)
            report(back.view.window != nil && DocumentViewer.previewsMade == kept, "and shows again without being drawn anew")
        } else {
            report(false, "a second document opens")
        }
    }

    /// Six documents clicked one after another in the sidebar.
    private static func fastClickChecks(_ folder: URL, from window: NSWindow?, viewer: (DocumentTab?) -> DocumentViewer?) async {
        guard let window else { report(false, "a window for the fast clicks"); return }
        let files = (1...6).map { folder.appendingPathComponent("click\($0).docx") }
        for (i, file) in files.enumerated() { _ = writeWord("Click \(i + 1)", to: file) }
        await settle(400)
        let made = DocumentViewer.previewsMade
        for file in files {
            SidebarOpen.open(file, keep: false, from: window, keyboard: .stays) { _ in }
            await settle(60)
        }
        func last() -> DocumentViewer? { viewer(NSDocumentController.shared.document(for: files[5]).flatMap { DocumentWindow.tab(of: $0) }) }
        await until { last().map(documentReady) == true }
        await settle(300)
        var text = ""
        if let shown = last() { text = await pageText(shown) }
        report(last()?.view.window != nil && text.contains("Click 6"), "the last of six fast clicks shows (“\(text.prefix(20))”)")
        report(DocumentViewer.previewsMade - made <= 2,
               "fast clicks don't draw each file on the way (\(DocumentViewer.previewsMade - made) of 6 drawn)")
    }

    // MARK: Samples

    /// Each document of a folder in turn: the time until it shows, the
    /// longest the main thread was busy, and Kiri's memory. With
    /// `-KiriDocumentHold <seconds>` each stays that long, for a picture.
    private static func documentSamples(_ folder: URL) async {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let hold = UserDefaults.standard.double(forKey: "KiriDocumentHold")
        let watch = MainThreadWatch()
        for file in files {
            let start = ContinuousClock.now, memory = footprintMB()
            _ = watch.take()
            let made = DocumentViewer.previewsMade
            guard let doc = await openForTest(file), let tab = DocumentWindow.tab(of: doc) else { continue }
            guard let viewer = tab.mediaViewer?.contentForTests as? DocumentViewer else {
                print("SELFTEST info \(file.lastPathComponent): \(doc.media.map { $0.kind.name } ?? "the editor")")
                doc.close()
                continue
            }
            await until(15_000) { viewer.messageForTests != nil || documentReady(viewer) }
            let time = (ContinuousClock.now - start) / .milliseconds(1)
            await settle(500)
            let busy = watch.take(), shown = footprintMB()
            let what = viewer.messageForTests != nil ? "message" : documentReady(viewer) ? "shown" : "NOT SHOWN"
            let status = tab.model.mediaStatus?.text ?? ""
            print("SELFTEST info window \(tab.window?.windowNumber ?? 0) \(file.lastPathComponent)")
            fflush(stdout)
            if hold > 0 { await settle(Int(hold * 1000)) }
            doc.close()
            await settle(700)
            print("SELFTEST info \(file.lastPathComponent): \(what) in \(Int(time)) ms, main thread busy at most \(Int(busy)) ms, "
                + "memory \(Int(memory)) → \(Int(shown)) → \(Int(footprintMB())) MB, \(DocumentViewer.previewsMade - made) preview, \(status)\(tab.model.mediaStatus?.notice.map { " | \($0)" } ?? "")")
            fflush(stdout)
        }
    }

    // MARK: Helpers

    private static func openForTest(_ url: URL) async -> KiriDocument? {
        await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
    }

    private static func until(_ ms: Int = 6000, _ condition: () -> Bool) async {
        for _ in 0..<(ms / 20) where !condition() { await settle(20) }
    }

    /// Quick Look has put something in the preview other than its progress.
    private static func documentReady(_ viewer: DocumentViewer) -> Bool {
        if let web = viewer.webForTests { return web.url != nil && !web.isLoading }
        func names(_ view: NSView) -> [String] { [NSStringFromClass(type(of: view))] + view.subviews.flatMap(names) }
        return viewer.previewForTests.map(names)?.contains { name in
            ["QLPDFContainerView", "NSRemoteView", "LayerBased", "Password"].contains { name.contains($0) }
        } ?? false
    }

    private static func pageText(_ viewer: DocumentViewer) async -> String {
        guard let web = viewer.webForTests else { return "" }
        return await withCheckedContinuation { done in
            web.evaluateJavaScript("document.body.innerText", in: nil, in: .defaultClient) { result in
                done.resume(returning: (try? result.get()) as? String ?? "")
            }
        }
    }

    private static func writeWord(_ text: String, to url: URL) -> Bool {
        let string = NSAttributedString(string: text + "\n", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let data = try? string.data(from: NSRange(location: 0, length: string.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        return (try? data?.write(to: url, options: .atomic)) != nil && data != nil
    }

    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let package = "http://schemas.openxmlformats.org/package/2006"
    private static let relationships = "application/vnd.openxmlformats-package.relationships+xml"

    /// A Word document with one link. (macOS leaves the links out of those
    /// that it writes.)
    private static func writeLink(_ text: String, to link: URL, in url: URL) -> Bool {
        let main = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let type = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
        return writeParts([
            "[Content_Types].xml": "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"\(relationships)\"/><Override PartName=\"/word/document.xml\" ContentType=\"\(type)\"/></Types>",
            "_rels/.rels": "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"r1\" Type=\"\(office)/officeDocument\" Target=\"word/document.xml\"/></Relationships>",
            "word/document.xml": "<w:document xmlns:w=\"\(main)\" xmlns:r=\"\(office)\"><w:body><w:p><w:hyperlink r:id=\"r1\"><w:r><w:t>\(text)</w:t></w:r></w:hyperlink></w:p></w:body></w:document>",
            "word/_rels/document.xml.rels": "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"r1\" Type=\"\(office)/hyperlink\" Target=\"\(link.absoluteString)\" TargetMode=\"External\"/></Relationships>",
        ], to: url)
    }

    /// The least that is an Excel file: one sheet with a value in A1 and in
    /// column A of `row`. With a link, A1 has it, and there is a second sheet.
    private static func writeSheet(row: Int, link: URL? = nil, to url: URL) -> Bool {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let type = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let count = link == nil ? 1 : 2
        func sheets(_ text: (Int) -> String) -> String { (1...count).map(text).joined() }
        let cells = "<sheetData><row r=\"1\"><c r=\"A1\"><v>123456</v></c></row><row r=\"\(row)\"><c r=\"A\(row)\"><v>2</v></c></row></sheetData>"
        var parts = [
            "[Content_Types].xml": "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"\(relationships)\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"\(type).sheet.main+xml\"/>"
                + sheets { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"\(type).worksheet+xml\"/>" } + "</Types>",
            "_rels/.rels": "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"r1\" Type=\"\(office)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>",
            "xl/workbook.xml": "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\"><sheets>" + sheets { "<sheet name=\"Sheet \($0)\" sheetId=\"\($0)\" r:id=\"r\($0)\"/>" } + "</sheets></workbook>",
            "xl/_rels/workbook.xml.rels": "<Relationships xmlns=\"\(package)/relationships\">"
                + sheets { "<Relationship Id=\"r\($0)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" } + "</Relationships>",
        ]
        for i in 1...count { parts["xl/worksheets/sheet\(i).xml"] = "<worksheet xmlns=\"\(main)\">\(cells)</worksheet>" }
        if let link {
            parts["xl/worksheets/sheet1.xml"] = "<worksheet xmlns=\"\(main)\" xmlns:r=\"\(office)\">\(cells)<hyperlinks><hyperlink ref=\"A1\" r:id=\"r1\"/></hyperlinks></worksheet>"
            parts["xl/worksheets/_rels/sheet1.xml.rels"] = "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"r1\" Type=\"\(office)/hyperlink\" Target=\"\(link.absoluteString)\" TargetMode=\"External\"/></Relationships>"
        }
        return writeParts(parts, to: url)
    }

    /// Packs the parts of an Office document, by path.
    private static func writeParts(_ parts: [String: String], to url: URL) -> Bool {
        let folder = url.deletingPathExtension()
        for (path, text) in parts {
            let file = folder.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", folder.path, url.path]
        try? process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1_048_576
    }
}

/// How long the main thread takes to answer, asked all the time.
nonisolated final class MainThreadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var longest = 0.0

    init() {
        Thread.detachNewThread { [weak self] in
            while self != nil {
                let start = ProcessInfo.processInfo.systemUptime
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                self?.note(ProcessInfo.processInfo.systemUptime - start)
                usleep(2000)
            }
        }
    }

    private func note(_ seconds: Double) { lock.withLock { longest = max(longest, seconds) } }

    /// The longest since the last time it was asked, in milliseconds.
    func take() -> Double { lock.withLock { defer { longest = 0 }; return longest * 1000 } }
}
#endif
