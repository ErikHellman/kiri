#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import WebKit

extension SelfTest {
    /// The file types that show in a view of their own: MIDI, calendars,
    /// mails, fonts, 7z archives and packages, RTF and certificates. The files are made here,
    /// but for the font, which is one of macOS. `-KiriFormatsTest YES` runs these.
    static func formatsStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-formats-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        MarkdownPreview.policyForTests = .ask
        await midiStage(folder)
        await calendarStage(folder)
        await mailStage(folder)
        await fontStage()
        await listStage(folder)
        await richTextStage(folder)
        await certificateStage(folder)
    }

    private static func open(_ url: URL) async -> KiriDocument? {
        await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
    }

    private static func open(_ name: String, _ data: Data, in folder: URL) async -> (KiriDocument, DocumentTab)? {
        let url = folder.appendingPathComponent(name)
        try? data.write(to: url)
        guard let document = await open(url), let tab = DocumentWindow.tab(of: document) else {
            report(false, "\(name) opens")
            return nil
        }
        return (document, tab)
    }

    private static func until(_ seconds: Double = 8, _ isDone: () -> Bool) async {
        for _ in 0..<Int(seconds * 20) where !isDone() { await settle(50) }
    }

    // MARK: MIDI

    /// Two seconds of notes, as soft as a note can be.
    private static func midiStage(_ folder: URL) async {
        var track: [UInt8] = [0, 0xFF, 0x03, 5]
        track += Array("Scale".utf8)
        track += [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20]
        for note: UInt8 in [60, 62, 64, 65] { track += [0, 0x90, note, 1, 96, 0x80, note, 0] }
        track += [0, 0xFF, 0x2F, 0]
        var bytes: [UInt8] = Array("MThd".utf8)
        bytes += [0, 0, 0, 6, 0, 0, 0, 1, 0, 96]
        bytes += Array("MTrk".utf8)
        bytes += [0, 0, 0, UInt8(track.count)]
        bytes += track
        guard let (document, tab) = await open("scale.mid", Data(bytes), in: folder) else { return }
        guard let viewer = tab.mediaViewer?.contentForTests as? MIDIViewer else { report(false, "MIDI opens in its player"); return }
        await until { viewer.model.isReady || viewer.model.failure != nil }
        report(viewer.model.isReady && viewer.model.file?.tracks.count == 1 && document.isReadOnly, "MIDI shows its tracks, ready to play (\(viewer.model.failure ?? "-"))")
        viewer.toggle()
        await until(4) { viewer.model.position > 0.2 }
        report(viewer.model.isPlaying && viewer.model.position > 0.2, "it plays (\(viewer.model.position) s)")
        viewer.toggle()
        let paused = viewer.model.position
        await settle(300)
        report(!viewer.model.isPlaying && viewer.model.position == paused, "and pauses")
        viewer.seek(to: 1.5)
        report(viewer.model.position == 1.5, "and goes to a place")
        document.close()
        report(!viewer.model.isPlaying, "closing the tab stops it")
    }

    // MARK: Calendars and mails

    private static func pageText(_ tab: DocumentTab, _ script: String) async -> String {
        guard let web = tab.markdownPreview?.webView else { return "no page" }
        return (try? await web.evaluateJavaScript(script)) as? String ?? "no text"
    }

    private static func calendarStage(_ folder: URL) async {
        let text = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nDTSTART:20270104T090000Z\r\nDTEND:20270104T100000Z\r\nSUMMARY:Hive check\r\nLOCATION:Meadow\r\n"
            + "RRULE:FREQ=WEEKLY;BYDAY=MO\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        guard let (document, tab) = await open("hive.ics", Data(text.utf8), in: folder) else { return }
        report(tab.previewKind == .calendar && !tab.showsTextPreview && !document.isReadOnly, "a calendar opens as text that can be edited")
        tab.setTextPreview(true)
        await until { tab.textPreview?.isReady == true }
        await settle(300)
        let shown = await pageText(tab, "document.body.innerText")
        report(shown.contains("Hive check") && shown.contains("Meadow") && !shown.contains("RRULE"), "and previews its event")
        tab.setTextPreview(false)
        report(!tab.showsTextPreview, "and goes back to the text")
        document.close()
    }

    private static func mailStage(_ folder: URL) async {
        let mail = """
        From: Bee <bee@example.com>\r
        To: hive@example.com\r
        Subject: =?utf-8?Q?Sm=C3=A5land?=\r
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary=b\r
        \r
        --b\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <style>p{color:red}</style><p>Honey for all</p><script>document.title='ran'</script><img src="https://example.invalid/pixel.png">\r
        --b\r
        Content-Type: text/plain; name=list.txt\r
        Content-Disposition: attachment; filename=list.txt\r
        \r
        one\r
        --b--\r

        """
        guard let (document, tab) = await open("bee.eml", Data(mail.utf8), in: folder) else { return }
        report(tab.previewKind == .mail && !tab.showsTextPreview, "a mail opens as text")
        tab.setTextPreview(true)
        await until { tab.textPreview?.isReady == true }
        await settle(400)
        let head = await pageText(tab, "document.body.innerText")
        report(head.contains("Småland") && head.contains("Bee") && head.contains("list.txt"), "its preview has the subject, the sender and the attachment")
        let body = await pageText(tab, "[...document.querySelectorAll('*')].filter(e => e.shadowRoot).map(e => e.shadowRoot.textContent).join('|') + '#' + document.title")
        report(body.contains("Honey for all") && !body.hasSuffix("#ran"), "and the message, whose script doesn't run")
        report((tab.previewNotice?.isEmpty ?? true) == false, "pictures from the internet are held back until the person says so")
        document.close()
    }

    // MARK: Fonts

    private static func fontStage() async {
        let url = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Baskerville.ttc")
        guard let document = await open(url), let tab = DocumentWindow.tab(of: document), let viewer = tab.mediaViewer?.contentForTests as? FontViewer else {
            report(false, "a font opens in its viewer"); return
        }
        await until { viewer.model.face != nil }
        await settle(200)
        report(viewer.model.faces.count > 1 && viewer.model.face?.family == "Baskerville" && document.isReadOnly, "a font collection shows its fonts (\(viewer.model.faces.count))")
        report(viewer.model.face?.sample.hasPrefix("The quick") == true, "with a sample text")
        let grid = viewer.gridForTests
        report(grid.frame.height > 1000 && grid.frame.minY > 300, "the characters are under it (\(grid.frame))")
        grid.select(viewer.model.face?.characters.firstIndex(of: "å"))
        report(tab.model.mediaStatus?.text.contains("U+00E5 Latin Small Letter A With Ring Above") == true, "a character says its name (\(tab.model.mediaStatus?.text ?? "-"))")
        viewer.model.choose?(1)
        report(viewer.model.face?.style != viewer.model.faces[0].style && grid.selected == nil, "another font of the file shows")
        document.close()
    }

    // MARK: 7z and packages

    private static func listStage(_ folder: URL) async {
        let source = folder.appendingPathComponent("made")
        try? FileManager.default.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for i in 0..<30 { try? Data(repeating: 65, count: i * 10).write(to: source.appendingPathComponent("sub/file\(i).txt")) }
        for (name, format) in [("a.7z", "7zip"), ("a.pkg", "xar")] {
            let url = folder.appendingPathComponent(name)
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
            tar.arguments = ["--format", format, "-cf", url.path, "-C", source.path, "."]
            try? tar.run()
            await until { !tar.isRunning }
            guard let document = await open(url), let tab = DocumentWindow.tab(of: document) else { report(false, "\(name) opens"); continue }
            await until { tab.model.mediaStatus?.text.contains("30 files") == true }
            report(tab.mediaViewer?.contentForTests is ArchiveViewer && tab.model.mediaStatus?.text.contains("30 files") == true,
                   "\(name) lists its files (\(tab.model.mediaStatus?.text ?? "-"))")
            document.close()
        }
    }

    // MARK: RTF

    private static func richTextStage(_ folder: URL) async {
        // (With the zero at its end that some programs write.)
        let bytes = Data("{\\rtf1\\ansi{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs48\\b Bee report\\b0\\par Sm\\'e5land\\par}\0".utf8)
        guard let (document, tab) = await open("report.rtf", bytes, in: folder) else { return }
        await until { tab.textPreview?.isReady == true }
        guard let preview = tab.textPreview as? RichTextPreview else { report(false, "RTF opens on its preview"); return }
        report(tab.showsTextPreview && preview.text.string == "Bee report\nSmåland\n" && !preview.text.isEditable, "RTF opens as it reads (\(preview.text.string.debugDescription))")
        report((preview.text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 24, "with its fonts")
        report(preview.view.window != nil, "in the editor's place")
        // As the text size does, but the preference stays as it is.
        preview.scale(to: 2)
        await settle(100)
        let clip = preview.text.enclosingScrollView?.contentView.frame.width ?? 0
        let drawn = preview.text.convert(NSSize(width: 10, height: 10), to: nil).width
        report(clip > 0 && abs(preview.text.frame.width - clip / 2) < 1 && abs(drawn - 20) < 0.1,
               "a larger text size makes all of it larger, in the same width (\(preview.text.frame.width) in \(clip), 10 pt drawn as \(drawn))")
        preview.restyle()
        var opened: [URL] = [], asked = 0
        DocumentLink.openedForTests = { opened.append($0) }
        DocumentLink.askedForTests = { _ in asked += 1; return false }
        for link in ["https://example.com/hive", "x-apple.systempreferences:"] { _ = preview.textView(preview.text, clickedOnLink: link, at: 0) }
        DocumentLink.openedForTests = nil
        DocumentLink.askedForTests = nil
        report(opened.map(\.absoluteString) == ["https://example.com/hive"] && asked == 1, "a web link opens, and one to another app asks first (\(opened), asked \(asked))")
        tab.setTextPreview(false)
        report(tab.controller.textView?.string.hasPrefix("{\\rtf1") == true && !document.isReadOnly, "its text is there to edit")
        tab.controller.textView?.insertText("X", replacementRange: NSRange(location: (tab.controller.textView?.string as NSString?)?.range(of: "Bee").location ?? 0, length: 0))
        tab.setTextPreview(true)
        await until { preview.text.string.hasPrefix("XBee") }
        report(preview.text.string.hasPrefix("XBee"), "and the preview follows an edit")
        if let url = document.fileURL {
            await withCheckedContinuation { done in document.save(to: url, ofType: document.fileType ?? "public.data", for: .saveOperation) { _ in done.resume() } }
            let saved = try? Data(contentsOf: url)
            report(saved?.last == 0 && saved?.count == bytes.count + 1, "a save keeps the zero at the end")
        }
        document.close()
    }

    // MARK: Certificates

    private static func certificateStage(_ folder: URL) async {
        let data = Data(base64Encoded: """
            MIIBNDCB2gIJAKdeiOJU1da9MAoGCCqGSM49BAMCMCIxETAPBgNVBAoMCFNtw6VsYW5kMQ0wCwYDVQQLDARCZWVzMB4XDTI2MTIyMzA5MjYzMFoXDTI3MDEyMjA5MjYzMFowIjERMA8G
            A1UECgwIU23DpWxhbmQxDTALBgNVBAsMBEJlZXMwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAASM0R0XELEPxsVIimx42bFFOVBSlt6ayNWt230w1nkHVq/MhlS2sZPGhnoLJEwjTEb8
            8Jl26V9EMfG3K+5/QLNrMAoGCCqGSM49BAMCA0kAMEYCIQCEECHmzHSoU4U6ZfTgChrrvV+F/xVGYIOzkuwkPdISkwIhAKEanWbL8YPrmRoz6gvU7JxaQrnv3GeqUhsKVKe253XO
            """, options: .ignoreUnknownCharacters) ?? Data()
        guard let (document, tab) = await open("bee.cer", data, in: folder) else { return }
        guard let viewer = tab.mediaViewer?.contentForTests as? CertificateViewer else { report(false, "a certificate opens in its viewer"); return }
        await until { viewer.model.content != nil || viewer.model.failed }
        let item = viewer.model.content?.items.first
        report(item?.certificate.name == "Småland" && item?.certificate.key == "Elliptic curve, P-256", "a certificate says whose it is (\(item?.certificate.name ?? "-"))")
        report(item?.sha256 == "AF:67:EC:6B:DE:A5:87:60:93:FB:49:54:6E:4F:B8:92:9E:73:CB:8A:69:75:CF:01:C7:2C:48:2E:57:74:4B:73", "with its fingerprint")
        report(tab.model.mediaStatus?.text.contains("Certificate · ") == true && document.isReadOnly, "read-only (\(tab.model.mediaStatus?.text ?? "-"))")
        document.close()
        guard let (broken, brokenTab) = await open("broken.cer", Data([0x30, 0x82, 1, 0, 1, 2, 3, 4]), in: folder) else { return }
        await until { (brokenTab.mediaViewer?.contentForTests as? CertificateViewer)?.model.failed == true }
        report((brokenTab.mediaViewer?.contentForTests as? CertificateViewer)?.model.failed == true, "a damaged one says so")
        broken.close()
        await settle(100)
    }
}
#endif
