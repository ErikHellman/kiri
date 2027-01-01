#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit
import PDFKit
import WebKit

/// `-KiriPrintTest YES`: File ▸ Print…, with files of the test's own. Each
/// one goes to a PDF in the temporary folder, as Save as PDF in the print
/// window makes it, and the pages are read back. No print window shows, and
/// no printer is used. `-KiriPrintKeep <folder>` keeps the PDFs, to look at.
extension SelfTest {
    private static var printStarted = false

    static func printFlags() -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriPrintTest") else { return false }
        guard !printStarted else { return true }
        printStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                await printStage()
                reportStayedInTheBackground()
                print("SELFTEST DONE print")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    private static func printStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-print-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let given = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.lineNumbersKey]
        let domain = Bundle.main.bundleIdentifier ?? ""
        func saved() -> Set<String> { Set((UserDefaults.standard.persistentDomain(forName: domain) ?? [:]).keys) }
        let before = saved()
        defer {
            setArgument(Prefs.lineNumbersKey, plist: given)
            try? FileManager.default.removeItem(at: folder)
        }
        setArgument(Prefs.lineNumbersKey, plist: true)

        await printTextStage(folder)
        await printRightToLeftStage(folder)
        await printMarkdownStage(folder)
        await printPagesStage(folder)
        await printPDFStage(folder)
        await printPictureStage(folder)
        await printOffStage(folder)
        await printLongStage(folder)

        for document in NSDocumentController.shared.documents where (document.fileURL?.path ?? "").hasPrefix(folder.path) {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        await settle(200)
        report(saved() == before, "no preference was added")
    }

    // MARK: Helpers

    /// Prints what the tab shows to a PDF, and reads it.
    private static func printed(_ tab: DocumentTab, _ name: String, in folder: URL, set: (NSPrintOperation) -> Void = { _ in }) async -> PDFDocument? {
        let url = folder.appendingPathComponent("printed \(name).pdf")
        try? FileManager.default.removeItem(at: url)
        let done = await tab.printShown { operation in
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            operation.printInfo.jobDisposition = .save
            operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
            // The same on every Mac, whatever its printer has.
            let isWide = operation.printInfo.orientation == .landscape
            operation.printInfo.paperSize = isWide ? NSSize(width: 842, height: 595) : NSSize(width: 595, height: 842)
            set(operation)
        }
        guard done else { return nil }
        keepPrinted(url)
        return PDFDocument(url: url)
    }

    private static func keepPrinted(_ url: URL) {
        guard let folder = UserDefaults.standard.string(forKey: "KiriPrintKeep") else { return }
        let to = URL(fileURLWithPath: folder).appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.copyItem(at: url, to: to)
    }

    /// A page as pixels, one for each point.
    private struct Picture {
        let wide: Int, high: Int
        private let bytes: [UInt8]

        init(_ page: PDFPage, box: PDFDisplayBox = .mediaBox) {
            let size = page.bounds(for: box).size, wide = Int(size.width.rounded()), high = Int(size.height.rounded())
            var bytes = [UInt8](repeating: 255, count: wide * high * 4)
            bytes.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                page.draw(with: box, to: context)
            }
            (self.wide, self.high, self.bytes) = (wide, high, bytes)
        }

        /// 0xRRGGBB, from the top left.
        subscript(x: Int, y: Int) -> UInt32 {
            let at = (min(max(y, 0), high - 1) * wide + min(max(x, 0), wide - 1)) * 4
            return UInt32(bytes[at]) << 16 | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2])
        }

        /// How many pixels are close to `color`.
        func count(_ color: UInt32, within: Int = 24) -> Int {
            var found = 0
            for y in 0..<high { for x in 0..<wide where Self.near(self[x, y], color, within) { found += 1 } }
            return found
        }

        /// What part of it is white, and what part is darker than a middle gray.
        var white: Double { Double(count(0xFFFFFF, within: 2)) / Double(wide * high) }
        var dark: Double {
            var found = 0
            for y in 0..<high { for x in 0..<wide where Self.channels(self[x, y]).reduce(0, +) < 300 { found += 1 } }
            return Double(found) / Double(wide * high)
        }

        /// Around all that isn't white, from the top left.
        var inked: CGRect {
            var box = CGRect.null
            for y in 0..<high { for x in 0..<wide where !Self.near(self[x, y], 0xFFFFFF, 6) { box = box.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
            return box
        }

        /// Around the ink of each row of text, from the top: a row without any is between two.
        var rows: [CGRect] {
            var found: [CGRect] = [], isInRow = false
            for y in 0..<high {
                let inked = (0..<wide).filter { !Self.near(self[$0, y], 0xFFFFFF, 40) }
                if let first = inked.first, let last = inked.last {
                    let line = CGRect(x: first, y: y, width: last - first + 1, height: 1)
                    if isInRow { found[found.count - 1] = found[found.count - 1].union(line) } else { found.append(line) }
                }
                isInRow = !inked.isEmpty
            }
            return found
        }

        static func near(_ a: UInt32, _ b: UInt32, _ within: Int) -> Bool {
            zip(channels(a), channels(b)).allSatisfy { abs($0 - $1) <= within }
        }

        private static func channels(_ color: UInt32) -> [Int] { [Int(color >> 16 & 255), Int(color >> 8 & 255), Int(color & 255)] }
    }

    /// (macOS makes 595 × 842 the exact size, which has a fraction.)
    private static func isA4(_ page: PDFPage) -> Bool {
        let size = page.bounds(for: .mediaBox).size
        return abs(size.width - 595) < 0.5 && abs(size.height - 842) < 0.5
    }

    private static func light(_ token: Honey.Token) -> UInt32 { Honey.theme[token].value(dark: false, highContrast: false) & 0xFFFFFF }

    /// File ▸ Print… as the menu has it for the tab.
    private static func printItem(_ tab: DocumentTab) async -> NSMenuItem? {
        FrontEditor.shared.selfTestMain(tab.window)
        await settle(150)
        guard let main = NSApp.mainMenu else { return nil }
        updateMenu(main)
        return main.item(withTitle: "File")?.submenu?.item(withTitle: KiriCommands.printTitle)
    }

    private static func setAppearance(_ name: NSAppearance.Name?, _ tab: DocumentTab) async {
        tab.window?.appearance = name.flatMap(NSAppearance.init(named:))
        tab.textPreview?.restyle()
        await settle(400)
    }

    // MARK: Text

    private static func printTextStage(_ folder: URL) async {
        var lines = ["// A comment at the top", "import Foundation", "", "func greet(_ name: String) -> String {", "\treturn \"Hello, \\(name) 👋 漢字\"", "}"]
        lines += (1...140).map { "let value\($0) = \($0)" }
        lines.append("// " + (1...60).map { "word\($0)" }.joined(separator: " "))
        lines.append("let last = true")
        guard let tab = await openLongText(lines.joined(separator: "\n") + "\n", "Greeter.swift", in: folder) else {
            report(false, "a text to print opens"); return
        }
        let item = await printItem(tab)
        report(item?.isEnabled == true && item?.keyEquivalent == "p"
               && item?.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == .command, "File ▸ Print… is on, with ⌘P")
        await setAppearance(.darkAqua, tab)

        guard let pdf = await printed(tab, "text", in: folder), let first = pdf.page(at: 0) else { report(false, "a text prints"); return }
        let count = pdf.pageCount, text = (0..<count).map { pdf.page(at: $0)?.string ?? "" }
        let all = text.joined(separator: "\n")
        report(count == 3 && isA4(first), "150 lines take three pages of A4 (\(count), \(first.bounds(for: .mediaBox)))")
        report(text.indices.allSatisfy { text[$0].contains("Greeter.swift") && text[$0].contains("Page \($0 + 1) of \(count)") },
               "each page has the name of the file and its number")
        let missing = (1...140).filter { !all.contains("let value\($0) = \($0)\n") } + (1...60).filter { !all.contains("word\($0)") }
        report(missing.isEmpty && all.contains("漢字") && all.contains("let last = true"), "all of the text is on them (missing \(missing))")
        report(all.contains("140 ") || all.contains("140\n"), "with the line numbers")
        let picture = Picture(first)
        report(picture.white > 0.8 && picture.dark < 0.1, "the paper is white, also in a dark window (\(picture.white), dark \(picture.dark))")
        let keyword = picture.count(light(Honey.synKeyword)), comment = picture.count(light(Honey.synComment)), string = picture.count(light(Honey.synString))
        report(keyword > 20 && comment > 10 && string > 10, "in the light theme's colors (keyword \(keyword), comment \(comment), string \(string))")
        let ink = picture.inked
        report(ink.minX >= 44 && ink.maxX <= 552 && ink.minY >= 48 && ink.maxY <= 794, "inside the margins (\(ink))")
        let last = Picture(pdf.page(at: count - 1)!).inked
        report(last.maxX > 480 && last.maxX <= 552, "a long line wraps at the margin (\(last))")

        // Without the numbers, on wide paper.
        setArgument(Prefs.lineNumbersKey, plist: false)
        if let wide = await printed(tab, "text wide", in: folder, set: {
            $0.printInfo.orientation = .landscape
            $0.printInfo.paperSize = NSSize(width: 842, height: 595)
        }), let page = wide.page(at: 0) {
            let picture = Picture(page).inked, text = page.string ?? ""
            report(wide.pageCount == 4 || wide.pageCount == 5, "on wide paper it takes more pages (\(wide.pageCount), \(page.bounds(for: .mediaBox)))")
            report(!text.contains("7 let value1 ") && text.contains("let value1 ") && picture.minX >= 44, "without the line numbers, as in the editor (\(text.prefix(120)))")
        } else {
            report(false, "a text prints on wide paper")
        }
        setArgument(Prefs.lineNumbersKey, plist: true)

        // At half the size.
        if let half = await printed(tab, "text half", in: folder, set: { $0.printInfo.scalingFactor = 0.5 }), let page = half.page(at: 0) {
            let picture = Picture(page).inked, all = (0..<half.pageCount).map { half.page(at: $0)?.string ?? "" }.joined(separator: "\n") + "\n"
            let missing = (1...140).filter { !all.contains("let value\($0) = \($0)\n") }
            report(half.pageCount == 2 && missing.isEmpty && page.string?.contains("let value100 = 100") == true && page.string?.contains("Page 1 of 2") == true,
                   "at 50% two times as much goes on a page (\(half.pageCount), missing \(missing))")
            report(picture.minX >= 44 && picture.maxX > 540 && picture.maxX <= 552 && picture.maxY > 700 && picture.maxY <= 794, "and it is as large as the paper (\(picture))")
        } else {
            report(false, "a text prints at 50%")
        }
        if let few = await printed(tab, "text page 2", in: folder, set: {
            $0.printInfo.dictionary()[NSPrintInfo.AttributeKey.allPages] = false
            $0.printInfo.dictionary()[NSPrintInfo.AttributeKey.firstPage] = 2
            $0.printInfo.dictionary()[NSPrintInfo.AttributeKey.lastPage] = 2
        }) {
            report(few.pageCount == 1 && few.string?.contains("Page 2 of 3") == true, "one page of it (\(few.pageCount))")
        } else {
            report(false, "one page prints")
        }
        report(tab.controller.textView?.string.hasPrefix("// A comment") == true && !tab.document.isDocumentEdited && !tab.isPrinting,
               "the document is as it was")
        await setAppearance(nil, tab)
        closeTab(of: tab.document)
        await settle(100)

        if let empty = await openLongText("", "empty.txt", in: folder) {
            let pdf = await printed(empty, "empty", in: folder)
            report(pdf?.pageCount == 1, "an empty text is one page (\(pdf?.pageCount ?? -1))")
            closeTab(of: empty.document)
        }
    }

    // MARK: Previews

    /// Hebrew lines are at the right side of the paper, and so is each row of
    /// one that wraps, also a row that starts with an English word.
    private static func printRightToLeftStage(_ folder: URL) async {
        setArgument(Prefs.lineNumbersKey, plist: false)
        defer { setArgument(Prefs.lineNumbersKey, plist: true) }
        let long = Array(repeating: "מילה English words", count: 14).joined(separator: " ")
        let text = "שלום עולם\nHello world\n\(long)\n"
        for (name, direction, sides) in [("hebrew.txt", TextDirection.automatic, "RLRRR"), ("hebrew.swift", .automatic, "LLLLL"), ("right.swift", .rightToLeft, "RRRRR")] {
            guard let tab = await openLongText(text, name, in: folder) else { report(false, "\(name) opens"); continue }
            tab.controller.setDirection(direction)
            guard let pdf = await printed(tab, name, in: folder), let page = pdf.page(at: 0) else { report(false, "\(name) prints"); continue }
            let rows = Picture(page).rows.dropFirst()
            let found = rows.map { abs($0.maxX - 550) <= 4 && $0.minX > 50 ? "R" : abs($0.minX - 45) <= 3 ? "L" : "?" }.joined()
            report(found.count >= 4 && sides.hasPrefix(found), "\(name) prints with its lines at their sides (\(found), \(rows.map { "\($0.minX)-\($0.maxX)" }))")
            tab.document.updateChangeCount(.changeCleared)
            closeTab(of: tab.document)
            await settle(60)
        }
    }

    private static func showPreview(_ tab: DocumentTab) async -> Bool {
        tab.setTextPreview(true)
        await waitFor { tab.textPreview?.isReady == true && tab.textPreview?.view.window != nil }
        await settle(500)
        return tab.textPreview?.isReady == true
    }

    private static func printMarkdownStage(_ folder: URL) async {
        let long = "let " + (1...40).map { "name\($0)" }.joined(separator: ", ")
        let paragraphs = (1...45).map { "Paragraph \($0). " + String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 4) }.joined(separator: "\n\n")
        let source = """
            ---
            title: A note
            ---
            # Printed page

            - [x] Done
            - [ ] Open

            ```swift
            // A comment
            \(long)
            ```

            ```mermaid
            graph LR
              A[First box] --> B[Second box]
            ```

            | One | Two |
            |---|---|
            | cell | other |

            | Parameter | Kind | Text |
            |---|---|---|
            | first | Number | \(String(repeating: "Some words about it. ", count: 12)) |

            |\((1...14).map { " Heading\($0) |" }.joined())
            |\(String(repeating: "---|", count: 14))
            |\((1...14).map { " a_long_value_\($0) |" }.joined())

            > [!NOTE]
            > Something to know.

            \(paragraphs)

            The last line.
            """
        guard let tab = await openLongText(source, "Note.md", in: folder), await showPreview(tab), let preview = tab.markdownPreview else {
            report(false, "a Markdown preview to print"); return
        }
        FrontEditor.shared.selfTestMain(tab.window)
        report(tab.printable == .preview, "the preview prints when it shows")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let look = appearance == .aqua ? "light" : "dark"
            await setAppearance(appearance, tab)
            await waitFor(10000) { preview.isReady }
            for _ in 0..<100 where await pageJSON(preview.webView, "return { drawn: !!document.querySelector('figure.mermaid.drawn') };")?["drawn"] as? Bool != true { await settle(50) }
            guard let pdf = await printed(tab, "markdown \(look)", in: folder), let first = pdf.page(at: 0) else {
                report(false, "a \(look) Markdown preview prints"); continue
            }
            let all = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }.joined(separator: "\n")
            let missing = (1...45).filter { !all.contains("Paragraph \($0).") } + (1...40).filter { !all.contains("name\($0)") }
            report(pdf.pageCount >= 3 && missing.isEmpty && all.contains("The last line.") && all.contains("Second box"),
                   "\(look): the whole page is on \(pdf.pageCount) pages (missing \(missing))")
            report(!all.contains("Copy") && !all.contains("100%"), "\(look): without the buttons")
            let picture = Picture(first)
            let ink = picture.inked
            report(picture.white > 0.5 && picture.dark < 0.12, "\(look): on white paper (\(picture.white), dark \(picture.dark))")
            report(ink.minX >= 50 && ink.maxX <= 545, "\(look): inside the margins (\(ink))")
            let box = picture.count(light(Honey.surface2), within: 3), keyword = picture.count(light(Honey.synKeyword)), accent = picture.count(light(Honey.accent), within: 30)
            report(box > 2000 && keyword > 5 && accent > 20, "\(look): in the light colors (boxes \(box), keyword \(keyword), accent \(accent))")
            report(all.contains("Parameter") && all.contains("Number"), "\(look): a table breaks its lines between words")
            let left = await pageJSON(preview.webView, "return { paper: document.querySelectorAll('.mermaid-paper, .tight').length, scheme: getComputedStyle(document.documentElement).colorScheme };")
            report(left?["paper"] as? Int == 0 && left?["scheme"] as? String == look, "\(look): the preview is as it was (\(left ?? [:]))")
        }
        await setAppearance(nil, tab)
        await preview.startPrinting()
        let tight = await pageJSON(preview.webView, "return { tables: Array.from(document.querySelectorAll('.table')).map((t) => t.classList.contains('tight')) };")?["tables"] as? [Bool]
        preview.endPrinting()
        report(tight == [false, false, true], "only a table that is too wide breaks its words (\(tight ?? []))")

        // Beside the text: the side with the keyboard.
        tab.setTextPreview(false)
        tab.window?.tabs.togglePreviewBeside(source: .menu)
        await waitFor { tab.previewsBeside && tab.textPreview?.view.window != nil }
        await settle(300)
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        let text = tab.printable
        _ = tab.window?.makeFirstResponder(preview.keyView)
        report(tab.previewsBeside && text == .text && tab.printable == .preview, "with the preview beside the text, the side with the keyboard prints")
        tab.window?.tabs.endSplit()
        closeTab(of: tab.document)
        await settle(100)
    }

    /// The other previews.
    private static func printPagesStage(_ folder: URL) async {
        let files: [(name: String, text: String, says: String)] = [
            ("page.html", "<!DOCTYPE html><html><head><style>body{font-family:Helvetica} @media print{.screen{display:none}}</style></head>"
                + "<body><h1>A web page</h1><p class='screen'>Only on the screen</p>" + (1...80).map { "<p>Line \($0) of the page</p>" }.joined() + "</body></html>", "A web page"),
            ("drawing.svg", "<svg xmlns='http://www.w3.org/2000/svg' width='300' height='200'><rect width='300' height='200' fill='#d02020'/></svg>", ""),
            ("plan.ics", "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nSUMMARY:Lunch with paper\r\nDTSTART:20270105T120000Z\r\nDTEND:20270105T130000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n", "Lunch with paper"),
            ("letter.eml", "From: a@example.com\r\nTo: b@example.com\r\nSubject: A long letter\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<p>Dear reader</p><table width='900'><tr><td width='700'>Left</td><td>Right edge</td></tr></table>"
                + (1...90).map { "<p>Mail line \($0).</p>" }.joined() + "<p>The end of the mail</p>\r\n", "Dear reader"),
            ("rich.rtf", "{\\rtf1\\ansi{\\fonttbl\\f0\\fswiss Helvetica;}\\f0\\fs28 A rich \\b text\\b0 .\\par " + String(repeating: "Words of a long line. ", count: 20) + "\\par " + (1...70).map { "Row \($0).\\par " }.joined() + "}", "A rich text")
        ]
        for (name, text, says) in files {
            guard let tab = await openLongText(text, name, in: folder) else { report(false, "\(name) opens"); continue }
            if !tab.showsTextPreview { _ = await showPreview(tab) } else { await waitFor { tab.textPreview?.isReady == true } }
            await setAppearance(.darkAqua, tab)
            guard let pdf = await printed(tab, name, in: folder), let first = pdf.page(at: 0) else { report(false, "\(name) prints"); continue }
            let all = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }.joined(separator: "\n"), picture = Picture(first)
            report((says.isEmpty || all.contains(says)) && picture.white > 0.3 && picture.dark < 0.12, "\(name) prints on white paper (\(pdf.pageCount) pages, white \(picture.white), dark \(picture.dark))")
            switch name {
            case "page.html":
                report(pdf.pageCount >= 2 && all.contains("Line 80 of the page") && !all.contains("Only on the screen"), "all of it, with its own styles for paper")
            case "drawing.svg":
                let red = picture.count(0xD02020)
                report(pdf.pageCount == 1 && red > 20_000, "the picture is on one page (\(pdf.pageCount), \(red) pixels, \(picture.inked))")
            case "letter.eml":
                let missing = (1...90).filter { !all.contains("Mail line \($0).") }
                report(pdf.pageCount >= 2 && missing.isEmpty && all.contains("The end of the mail"), "all of the mail (\(pdf.pageCount) pages, missing \(missing))")
                let edge = pdf.findString("Right edge", withOptions: []).first?.bounds(for: first) ?? .null
                report(edge.minX > 300 && edge.maxX <= 542, "also the right side of a wide one (\(edge))")
            case "rich.rtf":
                report(pdf.pageCount >= 2 && all.contains("Row 70."), "all of the text (\(pdf.pageCount) pages)")
                let wide = await printed(tab, "\(name) wide", in: folder, set: {
                    $0.printInfo.orientation = .landscape
                    $0.printInfo.paperSize = NSSize(width: 842, height: 595)
                })?.page(at: 0).map { Picture($0).inked } ?? .null
                let half = await printed(tab, "\(name) half", in: folder, set: { $0.printInfo.scalingFactor = 0.5 })?.page(at: 0).map { Picture($0).inked } ?? .null
                report(wide.maxX > 680 && wide.maxX <= 789 && half.maxX > 480 && half.maxX <= 542, "as wide as the paper, also turned and at 50% (\(wide), \(half))")
            default: break
            }
            await setAppearance(nil, tab)
            closeTab(of: tab.document)
            await settle(100)
        }
    }

    // MARK: PDFs and pictures

    private static func printPDFStage(_ folder: URL) async {
        // An A4 page, a turned one, a wide slide, a poster and a small page.
        let plain = folder.appendingPathComponent("plain.pdf"), book = folder.appendingPathComponent("book.pdf")
        let sizes = [CGSize(width: 595, height: 842), CGSize(width: 842, height: 595), CGSize(width: 960, height: 540),
                     CGSize(width: 1190, height: 1684), CGSize(width: 200, height: 200)]
        guard let context = CGContext(plain as CFURL, mediaBox: nil, nil) else { report(false, "a PDF to print"); return }
        for (index, size) in sizes.enumerated() {
            var box = CGRect(origin: .zero, size: size)
            context.beginPage(mediaBox: &box)
            // Blue in the bottom left corner, green in the top right one, and gray between.
            context.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
            context.fill(box)
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width / 10, height: size.height / 10))
            context.setFillColor(CGColor(srgbRed: 0, green: 0.6, blue: 0, alpha: 1))
            context.fill(CGRect(x: size.width * 0.9, y: size.height * 0.9, width: size.width / 10, height: size.height / 10))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: size.width * 0.4, y: size.height * 0.5, width: size.width * 0.2, height: 4))
            context.textPosition = CGPoint(x: size.width * 0.4, y: size.height * 0.6)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Sheet \(index + 1)", attributes: [.font: NSFont.systemFont(ofSize: 16)])), context)
            context.endPage()
        }
        context.closePDF()
        guard let made = PDFDocument(url: plain) else { report(false, "a PDF to print"); return }
        made.page(at: 1)?.rotation = 90
        guard made.write(to: book), let (document, tab, pdf) = await openPDF(book) else { report(false, "a PDF to print opens"); return }

        // Kiri's own annotations, on an upright page and on a turned one.
        let file = pdf.file
        for index in 0...1 {
            let page = page(index, pdf), size = page.bounds(for: .cropBox).size
            let highlight = PDFAnnotation(bounds: CGRect(x: size.width * 0.35, y: size.height * 0.5 - 10, width: size.width * 0.3, height: 24), forType: .highlight, withProperties: nil)
            highlight.color = .yellow
            let note = NoteAnnotation.new(at: CGPoint(x: size.width * 0.5, y: size.height * 0.25), color: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1), on: page)
            let square = PDFAnnotation(bounds: CGRect(x: size.width * 0.7, y: size.height * 0.2, width: 60, height: 60), forType: .square, withProperties: nil)
            square.color = .red
            square.interiorColor = .red
            file.add([highlight, note, square].map { PDFFile.Mark(page: page, annotation: $0) }, named: "Marks")
        }
        await settle(300)
        let displays = (0..<5).map { page($0, pdf).displaysAnnotations }
        let kinds = page(0, pdf).annotations.map { "\($0.type ?? "?") \($0.shouldPrint)" }
        report(await printItem(tab)?.isEnabled == true && tab.printable == .pdf, "File ▸ Print… is on for a PDF (\(kinds))")

        guard let paper = await printed(tab, "pdf", in: folder), paper.pageCount == 5 else { report(false, "a PDF prints, page by page"); return }
        report((0..<5).allSatisfy { paper.page(at: $0)?.string?.contains("Sheet \($0 + 1)") == true }, "a PDF prints, page by page, as text")
        report((0..<5).map { page($0, pdf).displaysAnnotations } == displays, "the PDF on the screen is as it was")
        let pictures = (0..<5).map { Picture(paper.page(at: $0)!) }
        func corners(_ picture: Picture) -> String {
            let box = picture.inked, dx = Int(box.width / 20), dy = Int(box.height / 20)
            let places = [(Int(box.minX) + dx, Int(box.minY) + dy), (Int(box.maxX) - dx, Int(box.minY) + dy), (Int(box.minX) + dx, Int(box.maxY) - dy), (Int(box.maxX) - dx, Int(box.maxY) - dy)]
            return places.map { Picture.near(picture[$0.0, $0.1], 0x0000FF, 40) ? "b" : Picture.near(picture[$0.0, $0.1], 0x009900, 60) ? "g" : "-" }.joined()
        }
        report(pictures.allSatisfy { $0.wide == 595 && $0.high == 842 }, "all on the same paper")
        // (Top left, top right, bottom left, bottom right.)
        let found = pictures.map(corners)
        report(found[0] == "-gb-" && pictures[0].inked == CGRect(x: 0, y: 0, width: 595, height: 842), "a page of A4 is as large as the paper (\(pictures[0].inked), \(found[0]))")
        report(found[1] == "b--g", "a turned page prints as it shows (\(pictures[1].inked), \(found[1]))")
        report(found[2] == "g--b" || found[2] == "b--g", "a slide is turned (\(found[2]))")
        report(pictures[2].inked.height > 830 && pictures[2].inked.width < 480, "and as large as the paper (\(pictures[2].inked))")
        report(found[3] == "-gb-" && pictures[3].inked.width > 590, "a poster is smaller (\(pictures[3].inked))")
        report(found[4] == "-gb-" && abs(pictures[4].inked.width - 200) <= 2 && abs(pictures[4].inked.midX - 297) <= 2 && abs(pictures[4].inked.midY - 421) <= 2,
               "a small page keeps its size, in the middle (\(pictures[4].inked))")
        for index in 0...1 {
            let picture = pictures[index], yellow = picture.count(0xE6E600, within: 60), red = picture.count(0xFF0000, within: 60), note = picture.count(0xFF00FF, within: 90)
            report(yellow > 1500 && red > 2500 && note > 40, "the annotations of page \(index + 1) are on paper (highlight \(yellow), square \(red), note \(note))")
        }
        // The black bar under the highlight shows through it.
        let bar = pictures[0][297, 419], beside = pictures[0][220, 419]
        report(Picture.near(bar, 0, 60) && Picture.near(beside, 0xE6E600, 60), "the words show through a highlight (\(String(bar, radix: 16)), \(String(beside, radix: 16)))")

        if let half = await printed(tab, "pdf half", in: folder, set: { $0.printInfo.scalingFactor = 0.5 }), let page = half.page(at: 0) {
            let picture = Picture(page)
            report(half.pageCount == 5 && corners(picture) == "-gb-" && abs(picture.inked.width - 297) <= 2 && abs(picture.inked.midX - 297) <= 2 && abs(picture.inked.midY - 421) <= 2,
                   "at 50% a page is half as large, in the middle (\(picture.inked))")
        } else {
            report(false, "a PDF prints at 50%")
        }

        // Its owner says that it is not for paper.
        document.updateChangeCount(.changeCleared)
        closeTab(of: document)
        await settle(100)
        let locked = folder.appendingPathComponent("no paper.pdf")
        made.write(to: locked, withOptions: [.ownerPasswordOption: "owner", .accessPermissionsOption: PDFAccessPermissions.allowsContentCopying.rawValue])
        if let (document, tab, _) = await openPDF(locked) {
            report(tab.printable == nil && tab.document.pdf?.document?.allowsPrinting == false, "a PDF that forbids it doesn't print")
            closeTab(of: document)
        } else {
            report(false, "a PDF that forbids printing opens")
        }
    }

    private static func printPictureStage(_ folder: URL) async {
        for (name, wide, high) in [("wide.png", 1600, 900), ("small.png", 100, 160)] {
            let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: wide, height: high))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: high * 3 / 4, width: wide / 4, height: high / 4))
            let url = folder.appendingPathComponent(name)
            let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
            try? data.write(to: url)
            let document: NSDocument? = await withCheckedContinuation { done in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in done.resume(returning: document) }
            }
            guard let tab = documentTab(of: document) else { report(false, "\(name) opens"); continue }
            await waitFor { tab.printable == .picture }
            report(await printItem(tab)?.isEnabled == true, "File ▸ Print… is on for a picture")
            guard let pdf = await printed(tab, name, in: folder), pdf.pageCount == 1, let page = pdf.page(at: 0) else { report(false, "\(name) prints"); continue }
            let picture = Picture(page), ink = picture.inked
            let top = Picture.near(picture[Int(ink.minX) + 5, Int(ink.minY) + 5], 0x0000FF, 60)
            if name == "wide.png" {
                report(picture.wide == 842 && abs(ink.width - 770) <= 2 && abs(ink.width / ink.height - 16 / 9) < 0.02 && top,
                       "a wide picture is on wide paper, inside the margins (\(picture.wide) × \(picture.high), \(ink))")
            } else {
                report(picture.wide == 595 && abs(ink.width - 100) <= 2 && abs(ink.midX - 297) <= 2 && top, "a small picture keeps its size, in the middle (\(ink))")
            }
            closeTab(of: tab.document)
            await settle(100)
        }
    }

    // MARK: What doesn't print

    private static func printOffStage(_ folder: URL) async {
        if let tab = await openLongText("name,age\nAnn,30\nBo,40\n", "people.csv", in: folder) {
            let text = tab.printable
            _ = await showPreview(tab)
            let table = tab.printable, item = await printItem(tab)
            report(text == .text && table == nil && item?.isEnabled == false, "the text of a CSV file prints, and a table doesn't")
            tab.setTextPreview(false)
            tab.document.setHex(true)
            await waitFor { tab.document.hex != nil }
            let hex = await printItem(tab)
            report(tab.document.hex != nil && tab.printable == nil && hex?.isEnabled == false, "the bytes of a file don't print")
            tab.document.setHex(false)
            await settle(200)
            closeTab(of: tab.document)
        } else {
            report(false, "a CSV file opens")
        }
        let archive = folder.appendingPathComponent("empty.zip")
        try? Data([0x50, 0x4B, 5, 6] + [UInt8](repeating: 0, count: 18)).write(to: archive)
        let document: NSDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: archive, display: true) { document, _, _ in done.resume(returning: document) }
        }
        if let tab = documentTab(of: document) {
            await settle(300)
            let printedAnyway = await tab.printShown()
            report(tab.document.media != nil && tab.printable == nil && !printedAnyway, "an archive doesn't print")
            closeTab(of: tab.document)
        } else {
            report(false, "an archive opens")
        }
        FrontEditor.shared.selfTestMain(nil)
        await settle(150)
        updateMenu(NSApp.mainMenu!)
        report(NSApp.mainMenu?.item(withTitle: "File")?.submenu?.item(withTitle: KiriCommands.printTitle)?.isEnabled == false, "Print… is off without a document window")
    }

    /// How long it takes until the pages of a long text are there.
    private static func printLongStage(_ folder: URL) async {
        for megabytes in [1, 10] {
            let line = "let value = compute(first, second) // and a few words that go over the end of the row, for a row more\n"
            let text = String(repeating: line, count: (megabytes << 20) / line.utf8.count)
            guard let tab = await openLongText(text, "long\(megabytes).swift", in: folder), let string = tab.controller.textView?.string else {
                report(false, "a long text opens"); continue
            }
            let clock = ContinuousClock(), start = clock.now
            let read = await PrintedText.read(string, language: tab.model.language)
            let reading = clock.now - start
            let info = NSPrintInfo()
            info.paperSize = NSSize(width: 595, height: 842)
            let view = TextPrintView(read, name: "long", tab: 4, numbers: true, direction: .leftToRight, systemLetters: false)
            let laying = clock.measure { view.layOut(for: info) }
            report(laying < .seconds(megabytes == 1 ? 1 : 3), "\(megabytes) MB: colors \(reading), \(view.pageCount) pages in \(laying)")
            closeTab(of: tab.document)
            await settle(100)
        }
    }
}
#endif
