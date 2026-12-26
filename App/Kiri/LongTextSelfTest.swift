#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriLongTextTest YES`: a text of 600,000 lines, with and without
/// wrapped lines. Its end is there at once, and so is what is typed there:
/// each step that is measured has a second, where a layout of all the lines
/// takes many. The test's own files go to the temporary folder.
/// -KiriLongTextStage <name> runs one stage alone.
extension SelfTest {
    private static var longTextStarted = false

    static func longTextFlags() -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriLongTextTest") else { return false }
        guard !longTextStarted else { return true }
        longTextStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            Task { @MainActor in
                let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-long-text-test-\(getpid())")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let only = UserDefaults.standard.string(forKey: "KiriLongTextStage")
                let stages: [(String, (URL) async -> Void)] = [("end", longTextEnds), ("width", longTextWidth)]
                for (name, stage) in stages where only == nil || only == name { await stage(folder) }
                try? FileManager.default.removeItem(at: folder)
                reportStayedInTheBackground()
                print("SELFTEST DONE long text")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    private static let longTextLines = 600_000

    /// The most a step may take. (About 30 ms in a release build.)
    private static let longTextLimit = 1.0

    static func openLongText(_ text: String, _ name: String, in folder: URL) async -> DocumentTab? {
        let url = folder.appendingPathComponent(name)
        try? Data(text.utf8).write(to: url)
        let doc: NSDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in done.resume(returning: document) }
        }
        guard let doc else { return nil }
        for _ in 0..<100 where DocumentWindow.tab(of: doc)?.window == nil { await settle(20) }
        guard let tab = DocumentWindow.tab(of: doc), let window = tab.window else { return nil }
        window.alphaValue = 0.02
        window.ignoresMouseEvents = true
        window.setFrame(NSRect(x: 100, y: 80, width: 760, height: 860), display: true)
        window.orderFrontRegardless()
        await settle(300)
        return tab
    }

    /// How long `step`, and drawing after it, holds the main thread.
    static func longTextSeconds(_ tab: DocumentTab, _ step: () -> Void) -> Double {
        let start = ContinuousClock.now
        step()
        tab.container.layoutSubtreeIfNeeded()
        tab.container.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        tab.container.displayIfNeeded()
        return (ContinuousClock.now - start) / .seconds(1)
    }

    private static func longTextEnds(_ folder: URL) async {
        let lines = (0..<longTextLines).map { String(format: "%08d\n", $0) }.joined()
        guard let tab = await openLongText(lines, "tall.txt", in: folder) else { return report(false, "a long text opens") }
        let text = tab.container.textView, controller = tab.controller
        _ = tab.window?.makeFirstResponder(text)
        func said(_ seconds: Double) -> String { "\(Int(seconds * 1000)) ms" }

        for wraps in [true, false] {
            let how = wraps ? "" : ", lines not wrapped"
            text.setSelectedRange(NSRange(location: 0, length: 0))
            text.scrollRangeToVisible(text.selectedRange())
            let turn = longTextSeconds(tab) { controller.setWrap(wraps) }
            report(turn < 4, "Wrap Lines \(wraps ? "on" : "off") in a long text is quick (\(said(turn)))")
            let end = longTextSeconds(tab) { text.moveToEndOfDocument(nil) }
            report(end < longTextLimit, "the end of a long text is there at once\(how) (\(said(end)))")
            var keys: [Double] = []
            for key in ["a", "b", "c"] {
                keys.append(longTextSeconds(tab) { text.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0)) })
                await settle(20)
            }
            report(keys.allSatisfy { $0 < longTextLimit }, "and so is what is typed there\(how) (\(keys.map(said).joined(separator: ", ")))")
            let up = longTextSeconds(tab) { text.moveUp(nil) }
            report(up < longTextLimit && controller.model.line == longTextLines, "and the line above it\(how) (\(said(up)), line \(controller.model.line))")
            // The last line, on the screen where the text ends.
            let caret = text.caretRect(), visible = text.visibleRect
            report(caret.map { visible.intersects($0) && $0.maxY > text.frame.height - 80 } ?? false,
                   "the caret shows, at the end of the text\(how) (\(caret.map { "\($0)" } ?? "none") of \(text.frame.height))")
            let undo = longTextSeconds(tab) { while text.undoManager?.canUndo == true { text.undoManager?.undo() } }
            report(undo < longTextLimit && text.string.utf16.count == longTextLines * 9, "undo takes the letters away again\(how) (\(said(undo)))")
        }
        controller.setWrap(true)
        tab.document.close()
        await settle(100)
    }

    /// Lines that don't wrap: Kiri says how wide a long text is. No line is
    /// cut or wrapped, and the text is never narrower than the editor.
    private static func longTextWidth(_ folder: URL) async {
        let count = EditorController.ownWidthLines
        var lines = (0..<count).map { "line \($0)" }
        lines[count / 2] = "\tTabs\tand " + String(repeating: "wide 漢字 ", count: 40) + "end"
        guard let tab = await openLongText(lines.joined(separator: "\n"), "wide.txt", in: folder) else { return report(false, "a text with a wide line opens") }
        let text = tab.container.textView, controller = tab.controller, scroll = tab.container.scrollView
        _ = tab.window?.makeFirstResponder(text)
        /// The line that has the caret: on how many rows it is drawn, and
        /// where it ends on the page.
        func row() -> (rows: Int, end: CGFloat) {
            guard let tlm = text.textLayoutManager, let place = tlm.textSelections.first?.textRanges.first?.location else { return (0, 0) }
            tlm.ensureLayout(for: NSTextRange(location: place))
            guard let fragment = tlm.textLayoutFragment(for: place) else { return (0, 0) }
            return (fragment.textLineFragments.count, fragment.layoutFragmentFrame.maxX + text.textContainerOrigin.x)
        }
        controller.setWrap(false)
        controller.goTo(line: count / 2 + 1)
        await settle(100)
        var at = row()
        report(at.rows == 1 && at.end > scroll.contentSize.width && at.end <= text.frame.width,
               "the widest line is on one row, all of it in the text's width (\(at.rows) rows, to \(Int(at.end)) of \(Int(text.frame.width)))")

        text.moveToEndOfLine(nil)
        text.insertText(String(repeating: "more letters ", count: 30), replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(100)
        at = row()
        report(at.rows == 1 && at.end <= text.frame.width, "a line that grows makes the text wider (\(at.rows) rows, to \(Int(at.end)) of \(Int(text.frame.width)))")
        let caret = text.caretRect()
        report(caret.map { text.visibleRect.intersects($0) } ?? false, "and the editor scrolls sideways to the caret (\(caret.map { "\($0)" } ?? "none") in \(text.visibleRect))")

        text.selectAll(nil)
        text.insertText((0..<count).map { "\($0)" }.joined(separator: "\n"), replacementRange: NSRange(location: NSNotFound, length: 0))
        tab.document.updateChangeCount(.changeCleared)
        if let url = tab.document.fileURL {
            try? Data((0..<count).map { "\($0)\n" }.joined().utf8).write(to: url)
            try? tab.document.revert(toContentsOf: url, ofType: tab.document.fileType ?? "public.plain-text")
        }
        await settle(200)
        report(abs(text.frame.width - scroll.contentSize.width) < 1, "a text with short lines is as wide as the editor (\(text.frame.width) of \(scroll.contentSize.width))")
        if let window = tab.window {
            window.setContentSize(NSSize(width: 980, height: 700))
            await settle(200)
            report(abs(text.frame.width - scroll.contentSize.width) < 1, "also after the window gets wider (\(text.frame.width) of \(scroll.contentSize.width))")
            window.setContentSize(NSSize(width: 700, height: 700))
            await settle(200)
            report(abs(text.frame.width - scroll.contentSize.width) < 1, "or narrower (\(text.frame.width) of \(scroll.contentSize.width))")
        }
        controller.setWrap(true)
        await settle(100)
        report(abs(text.frame.width - scroll.contentSize.width) < 1 && text.autoresizingMask == [.width], "Wrap Lines gives the text the editor's width again")
        tab.document.close()
        await settle(100)
    }
}
#endif
