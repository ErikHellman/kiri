#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

extension SelfTest {
    /// Screenshot helper: `-KiriFind <word>` (with `-KiriFindCase`,
    /// `-KiriFindRegex`, `-KiriFindNext <n>`) on a large file, as on any
    /// other; `-KiriGoToLine <n>` goes there first.
    static func largeFileShown(_ tab: DocumentTab) {
        guard let viewer = tab.largeViewer else { return }
        let defaults = UserDefaults.standard
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if let line = defaults.string(forKey: "KiriGoToLine").flatMap(Int.init) { tab.controller.goTo(line: line) }
            guard let query = defaults.string(forKey: "KiriFind") else { return }
            let find = tab.model.find
            find.board = NSPasteboard.withUniqueName()
            viewer.view.window?.makeFirstResponder(viewer.view)
            find.show()
            find.options = SearchOptions(matchCase: defaults.bool(forKey: "KiriFindCase"),
                                         regularExpression: defaults.bool(forKey: "KiriFindRegex"))
            find.query = query
            Task { @MainActor in
                for _ in 0..<400 where find.isSearching { await settle(25) }
                for _ in 0..<defaults.integer(forKey: "KiriFindNext") { find.step(forward: true) }
                print("SELFTEST info find “\(query)”: \(find.label)")
                fflush(stdout)
            }
        }
    }

    /// Large files (`LargeFileView`): a file over the limit opens read-only
    /// after asking (and not at all on Cancel), in the viewer instead of
    /// the editor; its lines are counted; nothing saves it; find counts
    /// its matches and goes to them; Go to Line goes to a line; it follows
    /// the file as it grows and starts over when it gets shorter. A file
    /// under the limit opens in the editor. `-KiriLargeFileTest YES` runs
    /// these, in a launch with any small file.
    static func largeFileStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-large-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Over the limit: numbered lines, with a needle on every 1000th.
        let lineCount = 1_500_000
        let url = folder.appendingPathComponent("big.log")
        do {
            var text = ""
            text.reserveCapacity(KiriDocument.largeFileThreshold + (8 << 20))
            for i in 0..<lineCount {
                text += "2026-11-25 line \(i) " + (i % 1000 == 0 ? "needle " : "") + String(repeating: "x", count: 50) + "\n"
            }
            try Data(text.utf8).write(to: url)
        } catch { report(false, "a large file to open (\(error))"); return }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        report(size >= KiriDocument.largeFileThreshold, "the test file is over the limit (\(size) bytes)")

        func open(_ url: URL) async -> KiriDocument? {
            await withCheckedContinuation { done in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                    done.resume(returning: document as? KiriDocument)
                }
            }
        }

        // Cancel: nothing opens.
        LargeFileAnswer.forTests = .cancel
        let cancelled = await open(url)
        report(cancelled == nil && NSDocumentController.shared.document(for: url) == nil, "Cancel on the read-only question opens nothing")

        LargeFileAnswer.forTests = .readOnly
        guard let document = await open(url) else { report(false, "a large file opens read-only"); return }
        await settle(300)
        guard let tab = DocumentWindow.tab(of: document), let viewer = tab.largeViewer else {
            report(false, "a large file shows in the read-only viewer"); return
        }
        let model = tab.model
        report(document.isLargeFile && document.text.isEmpty && viewer.view.window != nil
               && tab.container.superview == nil,
               "a large file opens in the read-only viewer, not the editor")

        // The lines are counted.
        for _ in 0..<100 where model.largeStatus?.counting != nil || viewer.file.lineCount < lineCount + 1 {
            await settle(50)
        }
        report(viewer.file.lineCount == lineCount + 1 && model.lineCount == lineCount + 1 && model.largeStatus?.counting == nil,
               "its lines are counted (\(viewer.file.lineCount))")

        // Nothing saves it.
        let observer = SaveObserver()
        let saved: Bool = await withCheckedContinuation { done in
            observer.save(document) { done.resume(returning: $0) }
        }
        withExtendedLifetime(observer) {}
        let sizeAfter = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        document.updateChangeCount(.changeDone)
        document.setEncoding(.utf16LE)
        if let main = NSApp.mainMenu { updateMenu(main) }
        let saveItem = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.action == #selector(NSDocument.save(_:)) }
        let saveEnabled = saveItem.map { document.validateUserInterfaceItem($0) } ?? false
        report(!saved && sizeAfter == size && !document.isDocumentEdited && document.encoding == .utf8 && !saveEnabled,
               "a large file never saves (saved \(saved), size \(sizeAfter == size), edited \(document.isDocumentEdited), menu \(saveEnabled))")

        // Find: every match counted, Next goes to the first after the caret.
        let find = model.find
        // (A find pasteboard of its own: the shared one is the person's.)
        find.board = NSPasteboard.withUniqueName()
        find.show()
        find.query = "needle"
        for _ in 0..<200 where find.isSearching { await settle(25) }
        await settle(100)
        let expected = lineCount / 1000
        report(find.label == "\(expected.formatted()) matches" || find.label == "1 of \(expected.formatted())",
               "find counts every match in a large file (\(find.label))")
        find.step(forward: true)
        find.close()
        let second = viewer.view.selectedBytes
        let text = String(decoding: viewer.file.read(second), as: UTF8.self)
        report(text == "needle" && model.line == 1001, "Find Next selects the next match, on its line (\(text), line \(model.line))")
        find.show()
        find.options.matchCase = true
        find.query = "NEEDLE"
        for _ in 0..<200 where find.isSearching { await settle(25) }
        await settle(100)
        report(find.label == "No matches", "Match Case is honoured (\(find.label))")
        find.options = SearchOptions(regularExpression: true)
        find.query = "line 12\\d{4} needle"
        for _ in 0..<400 where find.isSearching { await settle(25) }
        await settle(100)
        report(find.label.hasSuffix("10 matches") || find.label.hasSuffix("of 10"),
               "a regular expression finds its matches (\(find.label))")
        find.options = SearchOptions()
        find.query = "needle"
        for _ in 0..<200 where find.isSearching { await settle(25) }

        // Only the matching lines: one row each, with its own line number;
        // the bar closed, every line again, at the match.
        find.onlyMatchingLines = true
        await settle(50)
        report(viewer.view.rows?.count == expected && viewer.view.number(ofRow: 1) == 1001
               && viewer.view.number(ofRow: expected - 1) == (expected - 1) * 1000 + 1,
               "only matching lines shows one row per matching line, with its line number (\(viewer.view.rows?.count ?? -1))")
        find.step(forward: true)
        find.step(forward: true)
        find.close()
        await settle(50)
        // (A needle is on every 1000th line, from line 1.)
        report(viewer.view.rows == nil && model.line % 1000 == 1 && viewer.view.caret.line == model.line - 1
               && String(decoding: viewer.file.read(viewer.view.selectedBytes), as: UTF8.self) == "needle",
               "closing find shows every line again, at the match (line \(model.line))")

        // Go to Line.
        tab.controller.goTo(line: 750_000)
        await settle(50)
        report(model.line == 750_000 && viewer.view.caret.line == 749_999, "Go to Line goes to a line of a large file (\(model.line))")
        model.goToLine.open()
        await settle(100)
        model.goToLine.text = "1200000"
        await settle(50)
        model.goToLine.cancel()
        await settle(50)
        report(model.line == 750_000, "Escape in Go to Line goes back to where the viewer was (\(model.line))")

        // It follows the file as it grows: the new lines, and their matches.
        viewer.view.scrollToEndOfDocument(nil)
        find.show()
        for _ in 0..<200 where find.isSearching { await settle(25) }
        let before = viewer.file.lineCount
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("added one needle\nadded two\n".utf8))
            try? handle.close()
        }
        for _ in 0..<60 where viewer.file.lineCount == before { await settle(50) }
        for _ in 0..<100 where find.isSearching { await settle(25) }
        await settle(200)
        report(viewer.file.lineCount == before + 2 && model.lineCount == before + 2,
               "a large file that grows shows its new lines (\(before) → \(viewer.file.lineCount))")
        report(find.label.contains((expected + 1).formatted()), "find counts the matches in what was added (\(find.label))")
        find.close()

        // Shorter: opened again, from the top.
        try? Data("short\nfile\n".utf8).write(to: url)
        for _ in 0..<60 where viewer.file.lineCount != 3 { await settle(50) }
        report(viewer.file.lineCount == 3 && viewer.view.caret.line == 0, "a large file that gets shorter is read again from the top")
        document.close()

        // Quietly, without the question (Cancel is the answer it would
        // get): the folder sidebar's preview, and a window brought back.
        try? Data(String(repeating: "quiet line\n", count: 2000).utf8).write(to: url)
        KiriDocument.largeFileThresholdForTests = 4096
        LargeFileAnswer.forTests = .cancel
        if let window = NSApp.windows.first(where: { $0 is DocumentNSWindow }) {
            let shown: NSWindow? = await withCheckedContinuation { done in
                SidebarOpen.open(url, keep: false, from: window) { done.resume(returning: $0) }
            }
            await settle(200)
            let previewed = NSDocumentController.shared.document(for: url) as? KiriDocument
            report(shown != nil && previewed?.isLargeFile == true, "the sidebar's preview opens a large file without asking")
            previewed?.close()
            await settle(100)
        } else {
            report(false, "a window for the sidebar's preview")
        }
        let reopened: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.reopenDocument(for: url, withContentsOf: url, display: false) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        report(reopened?.isLargeFile == true, "a large file AppKit reopens (a restored window) opens without asking")
        reopened?.close()

        await wrappedLinesStage(in: folder)

        // A binary file over the limit shows in hex, without a question.
        LargeFileAnswer.forTests = .readOnly
        let binary = folder.appendingPathComponent("disk.img")
        try? Data([0x00, 0x01, 0x02] + [UInt8](repeating: 0x41, count: 8192)).write(to: binary)
        let refused = await open(binary)
        report(refused?.hex != nil && refused?.isLargeFile == false, "a binary file over the limit opens in hex")
        refused?.close()

        // A file open in the editor that grows past the limit while it is
        // open: read again, read-only, in the viewer.
        let growing = folder.appendingPathComponent("growing.log")
        try? Data("first\n".utf8).write(to: growing)
        if let doc = await open(growing), let growingTab = DocumentWindow.tab(of: doc) {
            await settle(200)
            let wasEditor = growingTab.largeViewer == nil && !doc.isLargeFile
            if let handle = try? FileHandle(forWritingTo: growing) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(String(repeating: "more\n", count: 2000).utf8))
                try? handle.close()
            }
            try? doc.revert(toContentsOf: growing, ofType: doc.fileType ?? "public.plain-text")
            await settle(300)
            report(wasEditor && doc.isLargeFile && growingTab.largeViewer != nil && growingTab.largeViewer?.view.window != nil
                   && doc.text.isEmpty,
                   "a file that grows past the limit while open goes on read-only in the viewer (\(doc.isLargeFile))")
            doc.close()
        } else {
            report(false, "a small file opens to grow")
        }
        KiriDocument.largeFileThresholdForTests = nil

        // Piped input that goes on (`adb logcat | kiri -`): the file the
        // script copies it into opens read-only at once, whatever its
        // size, and follows it; its tab closed, the file and its folder go.
        LargeFileAnswer.forTests = .cancel
        let streamFolder = KiriCLI.requestDirectory.appendingPathComponent("request.selftest\(UInt32.random(in: 0...UInt32.max)).stream")
        try? FileManager.default.createDirectory(at: streamFolder, withIntermediateDirectories: true)
        let streamFile = streamFolder.appendingPathComponent("Piped input.log")
        try? Data("first line\n".utf8).write(to: streamFile)
        KiriCLI.open(KiriCLI.Request(entries: [.stream(streamFile)]))
        var streamDoc: KiriDocument?
        for _ in 0..<60 where streamDoc == nil {
            await settle(50)
            streamDoc = NSDocumentController.shared.document(for: streamFile.standardizedFileURL) as? KiriDocument
        }
        if let streamDoc, let streamTab = DocumentWindow.tab(of: streamDoc), let streamViewer = streamTab.largeViewer {
            await settle(200)
            if let handle = try? FileHandle(forWritingTo: streamFile) {
                _ = try? handle.seekToEnd()
                for i in 0..<200 { try? handle.write(contentsOf: Data("streamed line \(i)\n".utf8)) }
                try? handle.close()
            }
            for _ in 0..<40 where streamViewer.file.lineCount < 202 { await settle(50) }
            await settle(100)
            let lastShown = streamViewer.view.topLine + 30 >= Double(streamViewer.file.lineCount)
            report(streamDoc.isLargeFile && streamViewer.file.lineCount == 202 && lastShown,
                   "piped input that goes on opens read-only and follows what comes, at its end (\(streamViewer.file.lineCount), top \(streamViewer.view.topLine))")
            streamDoc.close()
            await settle(100)
            report(!FileManager.default.fileExists(atPath: streamFolder.path), "closing piped input deletes its file and folder")
        } else {
            report(false, "piped input that goes on opens in the read-only viewer")
            try? FileManager.default.removeItem(at: streamFolder)
        }
        LargeFileAnswer.forTests = .readOnly

        // Under the limit: the editor, as always.
        let small = folder.appendingPathComponent("small.log")
        try? Data("small\n".utf8).write(to: small)
        if let doc = await open(small) {
            await settle(200)
            report(!doc.isLargeFile && DocumentWindow.tab(of: doc)?.largeViewer == nil && doc.text == "small\n",
                   "a file under the limit opens in the editor")
            doc.close()
        } else {
            report(false, "a file under the limit opens")
        }
        LargeFileAnswer.forTests = nil
    }

    /// Lines of a large file that wrap (View ▸ Wrap Lines): the setting
    /// reaches the viewer, also when one large file takes another's tab;
    /// a line is as many visual lines as it needs and none is wider than
    /// the view; the end, a match and the caret deep in a line come into
    /// sight; the top line stays there in another width; a view at the end
    /// stays there and follows the file. (Over a limit of 4096 bytes. What
    /// is checked is worked out when asked, not drawn: a covered window
    /// isn't. The setting itself is only read.)
    private static func wrappedLinesStage(in folder: URL) async {
        LargeFileAnswer.forTests = .readOnly
        let words = (0..<900).map { "word\($0)" }.joined(separator: " ")
        // Line 1 is short, line 2 has 900 words, line 3 no space at all and
        // more than shows of a line, line 4 is empty; then 400 like them.
        var text = "short\n" + words + "\n" + String(repeating: "x", count: LargeFile.displayLimit + 500) + "\n\n"
        for i in 0..<400 { text += i % 3 == 0 ? "line \(i) \(words.prefix(600))\n" : "line \(i)\n" }
        let url = folder.appendingPathComponent("wrapped.log"), other = folder.appendingPathComponent("other.log")
        do {
            try Data(text.utf8).write(to: url)
            try Data(text.utf8).write(to: other)
        } catch { report(false, "a large file with long lines to open (\(error))"); return }
        let setting = UserDefaults.standard.object(forKey: Prefs.wrapLinesKey) as? Bool ?? true

        // One large file, and another in the same (preview) tab.
        guard let window = NSApp.windows.first(where: { $0 is DocumentNSWindow }) else { report(false, "a window for long lines"); return }
        for url in [other, url] {
            _ = await withCheckedContinuation { done in
                SidebarOpen.open(url, keep: false, from: window) { done.resume(returning: $0 != nil) }
            }
            await settle(300)
        }
        guard let document = NSDocumentController.shared.document(for: url) as? KiriDocument,
              let tab = DocumentWindow.tab(of: document), let viewer = tab.largeViewer else {
            report(false, "a large file with long lines opens in the viewer"); return
        }
        let view = viewer.view, find = tab.model.find
        report(view.superview != nil && view.window != nil, "a large file that takes another's tab shows in it")
        report(view.wraps == setting, "Wrap Lines reaches the viewer of a large file (\(view.wraps), set \(setting))")
        // Changed while the file is open, as View ▸ Wrap Lines does, among
        // the launch's arguments: nothing is saved.
        let given = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.wrapLinesKey]
        setArgument(Prefs.wrapLinesKey, plist: !setting)
        for _ in 0..<80 where view.wraps == setting { await settle(25) }
        let changed = view.wraps != setting
        setArgument(Prefs.wrapLinesKey, plist: given)
        for _ in 0..<80 where view.wraps != setting { await settle(25) }
        report(changed && view.wraps == setting, "Wrap Lines, changed, reaches the large file that shows (\(setting) → \(changed) → \(view.wraps))")
        for _ in 0..<100 where viewer.file.lineCount < 405 { await settle(25) }

        // Its own size, whatever the window's.
        view.autoresizingMask = []
        func resize(_ width: CGFloat) { view.setFrameSize(NSSize(width: width, height: 600)) }
        resize(700)
        view.setWrap(false)
        report((0..<4).allSatisfy { view.visualLinesForTests($0).count == 1 }, "with Wrap Lines off, a line is one visual line")
        view.scrollToEndOfDocument(nil)
        let plainEnd = view.topLine
        view.scrollToBeginningOfDocument(nil)

        view.setWrap(true)
        let lines = (0..<4).map { view.visualLinesForTests($0) }
        let room = view.bounds.width - view.gutterWidth
        report(lines[0].count == 1 && lines[1].count > 20 && lines[2].count > 50 && lines[3].count == 1,
               "with it on, a line is as many visual lines as it needs (\(lines.map(\.count)))")
        report(lines.joined().allSatisfy { $0.inkWidth <= room }, "no visual line is wider than the view (\(lines.joined().map(\.inkWidth).max() ?? 0) of \(room))")
        // Every column once, in order, and the breaks between words.
        let whole = lines.allSatisfy { line in
            line.first?.columns.lowerBound == 0 && zip(line, line.dropFirst()).allSatisfy { $0.columns.upperBound == $1.columns.lowerBound }
        }
        let units = Array(words.utf16)
        report(whole && lines[1].last?.columns.upperBound == units.count && lines[2].last?.columns.upperBound == LargeFile.displayLimit
               && lines[1].dropLast().allSatisfy { units[$0.columns.upperBound - 1] == 0x20 },
               "the visual lines have all of the line, and end between words")

        // The end, by scrolling and with the caret.
        view.scrollToEndOfDocument(nil)
        report(view.isAtEnd && view.topLine > plainEnd, "the end of wrapped lines comes into sight (top line \(view.topLine), unwrapped \(plainEnd))")
        view.scrollToBeginningOfDocument(nil)
        view.moveToEndOfDocument(nil)
        report(view.isAtEnd && view.caret.line == viewer.file.lineCount - 1, "⌘↓ goes to the end of wrapped lines (top line \(view.topLine))")
        view.moveToBeginningOfDocument(nil)
        report(view.topLine == 0 && view.caret == LargePosition(line: 0, column: 0), "⌘↑ goes back to the start")

        // Down goes a visual line at a time, and up the same way back.
        var down: [LargePosition] = []
        for _ in 0..<4 { view.moveDown(nil); down.append(view.caret) }
        report(down == (0..<4).map { LargePosition(line: 1, column: lines[1][$0].columns.lowerBound) },
               "the down arrow goes from visual line to visual line (\(down.map(\.column)))")
        for _ in 0..<4 { view.moveUp(nil) }
        report(view.caret == LargePosition(line: 0, column: 0), "and the up arrow back (\(view.caret))")

        // Deep in a line: Find Next, Go to Line, a click.
        find.board = NSPasteboard.withUniqueName()
        find.show()
        find.query = "word777"
        for _ in 0..<200 where find.isSearching { await settle(25) }
        await settle(100)
        find.step(forward: true)
        report(view.caret.line == 1 && view.isInSightForTests(view.caret) && view.topLine > 1 && view.topLine < 2,
               "a match deep in a wrapped line comes into sight (top line \(view.topLine))")
        find.onlyMatchingLines = true
        await settle(50)
        report(view.rows?.count == 1 && view.isInSightForTests(view.caret), "and with only the matching lines (\(view.rows?.count ?? -1))")
        find.close()
        await settle(50)
        view.scrollToBeginningOfDocument(nil)
        tab.controller.previewLine(2, column: 5000)
        report(view.caret == LargePosition(line: 1, column: 4999) && view.isInSightForTests(view.caret),
               "Go to Line goes to a column deep in a wrapped line (top line \(view.topLine))")
        view.mark(line: nil)
        let deep = LargePosition(line: 1, column: lines[1][30].columns.lowerBound + 3)
        view.goTo(line: deep.line, column: deep.column)
        report(view.pointForTests(deep).map { view.positionForTests(at: $0) } == deep, "a click on a visual line is on its text")

        // Another width, and wrapping off and on: the line at the top stays.
        view.scrollToBeginningOfDocument(nil)
        view.goTo(line: 200, column: 0)
        let top = Int(view.topLine)
        resize(420)
        let narrow = Int(view.topLine), narrowCount = view.visualLinesForTests(1).count
        resize(700)
        view.setWrap(false)
        let off = Int(view.topLine)
        view.setWrap(true)
        report(top > 0 && [narrow, off, Int(view.topLine)] == [top, top, top] && narrowCount > lines[1].count,
               "the line at the top stays there in another width, and with wrapping off and on (\([top, narrow, off, Int(view.topLine)]))")

        // Without the line numbers, the text has their room. (Line 3 has no
        // spaces: a line that breaks between words may break at the same ones.)
        let numbered = view.gutterWidth, numberedCount = view.visualLinesForTests(2).count
        view.setLineNumbers(false)
        let bare = view.gutterWidth, bareCount = view.visualLinesForTests(2).count, bareTop = Int(view.topLine)
        view.setLineNumbers(true)
        report(bare == LineNumberGutter.margin && bareCount < numberedCount && bareTop == top && view.gutterWidth == numbered
               && view.visualLinesForTests(2).count == numberedCount && Int(view.topLine) == top,
               "without line numbers, wrapped lines have more room, and the line at the top stays there (\(numbered) → \(bare) pt, \(numberedCount) → \(bareCount) visual lines, \([top, bareTop, Int(view.topLine)]))")
        let givenNumbers = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.lineNumbersKey]
        let numbers = Prefs.lineNumbers
        setArgument(Prefs.lineNumbersKey, plist: !numbers)
        for _ in 0..<80 where view.showsNumbers == numbers { await settle(25) }
        let numbersChanged = view.showsNumbers != numbers
        setArgument(Prefs.lineNumbersKey, plist: givenNumbers)
        for _ in 0..<80 where view.showsNumbers != numbers { await settle(25) }
        report(numbersChanged && view.showsNumbers == numbers, "Show Line Numbers, changed, reaches the large file that shows")

        // At the end it stays at the end, and follows the file.
        view.scrollToEndOfDocument(nil)
        resize(420)
        let atEnd = view.isAtEnd
        let before = viewer.file.lineCount
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("added \(words)\nadded two\n".utf8))
            try? handle.close()
        }
        for _ in 0..<60 where viewer.file.lineCount == before { await settle(50) }
        report(atEnd && viewer.file.lineCount == before + 2 && view.isAtEnd && view.topLine > Double(before - 1),
               "a view at the end of wrapped lines stays there, and follows the file (top line \(view.topLine) of \(viewer.file.lineCount))")
        report((UserDefaults.standard.object(forKey: Prefs.wrapLinesKey) as? Bool ?? true) == setting, "the setting is as it was")
        document.close()
        await settle(100)
    }
}
#endif
