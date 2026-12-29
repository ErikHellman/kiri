#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriLongTextTest YES`: a text of 600,000 lines, with and without
/// wrapped lines. Its end is there at once, and so is what is typed there:
/// each step that is measured has a second, where a layout of all the lines
/// takes many. It saves off the main thread: what is typed meanwhile is not
/// in the file, and still a change. The knob of the scroller, dragged through
/// a long text, never waits long. The test's own files go to the temporary folder.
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
                let stages: [(String, (URL) async -> Void)] = [("end", longTextEnds), ("width", longTextWidth), ("save", longTextSaves),
                                                             ("find", longTextFinds), ("limit", longTextLimits), ("drag", longTextDrags)]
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

    /// The knob of the scroller, dragged through a text of 12 MB with
    /// paragraphs of all lengths: no step of a drag holds the main thread
    /// for long, and what goes to a place in the text afterwards gets there.
    private static func longTextDrags(_ folder: URL) async {
        guard let tab = await openLongText(mixedText(12_000_000), "mixed.md", in: folder), let window = tab.window else {
            return report(false, "a long text of all kinds of paragraphs opens")
        }
        let text = tab.container.textView, scroll = tab.container.scrollView
        defer { tab.document.close() }
        guard window.occlusionState.contains(.visible) else {
            print("SELFTEST SKIP drags of the scroller's knob (the screen is locked or the display asleep: the text isn't laid out)")
            return
        }
        // (The knob of an overlay scroller is there only while it shows.)
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        await settle(300)
        text.scrollToEndOfDocument(nil)
        await settle(300)
        for (what, from, to) in [("up from the end", 1.0, 0.0), ("down", 0, 1), ("up again", 1, 0), ("up a part of the way", 0.9, 0.7), ("and up once more", 1, 0)] {
            let longest = await dragKnob(scroll, from: from, to: to)
            let end = scroll.contentView.bounds.minY / (text.frame.height - scroll.contentView.bounds.height)
            report(longest < longTextLimit && abs(end - to) < 0.1,
                   "a drag of the scroller's knob through a long text, \(what), never waits long (at most \(Int(longest * 1000)) ms, to \(Int(end * 100)) %)")
        }
        // The layout that the drags dropped is no loss to what comes next.
        let line = tab.controller.lineCount / 3
        let went = longTextSeconds(tab) { tab.controller.goTo(line: line) }
        await settle(100)
        let caret = text.caretRect(), visible = text.visibleRect
        report(went < longTextLimit && tab.model.line == line && caret.map { visible.contains(NSPoint(x: $0.midX, y: $0.midY)) } ?? false,
               "Go to Line after the drags shows its line (\(Int(went * 1000)) ms, line \(tab.model.line), \(caret.map { "\($0)" } ?? "none") in \(visible))")
        let before = scroll.contentView.bounds.minY
        await settle(700)
        report(abs(scroll.contentView.bounds.minY - before) < 1, "and the text stays there")
    }

    /// Drags the knob from one part of the way to another, as the mouse
    /// does, in 1.5 s. The longest time between two turns of the main run
    /// loop, in seconds.
    private static func dragKnob(_ scroll: NSScrollView, from: Double, to: Double) async -> Double {
        guard let text = scroll.documentView, let knob = scroll.verticalScroller, let window = scroll.window else { return .infinity }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: (text.frame.height - scroll.contentView.bounds.height) * from))
        scroll.reflectScrolledClipView(scroll.contentView)
        await settle(300)
        let part = knob.rect(for: .knob), start = knob.convert(NSPoint(x: part.midX, y: part.midY), to: nil)
        let way = (knob.rect(for: .knobSlot).height - part.height) * (from - to)
        func event(_ type: NSEvent.EventType, _ done: Double) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x, y: start.y + way * done), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown, 0) else { return .infinity }
        nonisolated(unsafe) let moves = (1...90).compactMap { event(.leftMouseDragged, Double($0) / 90) } + [event(.leftMouseUp, 1)].compactMap(\.self)
        var step = 0, longest = 0.0, last = CACurrentMediaTime()
        // The scroller has a loop of its own until the mouse is up.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                longest = max(longest, now - last)
                last = now
                // (The mouse goes up again and again, should one get lost.)
                NSApp.postEvent(moves[min(step, moves.count - 1)], atStart: false)
                step += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        knob.mouseDown(with: down)
        timer.invalidate()
        return max(longest, CACurrentMediaTime() - last)
    }

    /// Headings, paragraphs of 20 to 100 words, lists and code, the same in every run.
    private static func mixedText(_ length: Int) -> String {
        let words = ["scroll", "editor", "window", "layout", "text", "viewport", "paragraph", "column", "honey", "line", "quick", "native"]
        var state: UInt32 = 7, text = "", section = 0
        func next(_ low: Int, _ high: Int) -> Int {
            state = state &* 1_664_525 &+ 1_013_904_223
            return low + Int(state >> 16) % (high - low + 1)
        }
        func some(_ count: Int) -> String { (0..<count).map { _ in words[next(0, words.count - 1)] }.joined(separator: " ") }
        while text.utf8.count < length {
            section += 1
            text += "## Section \(section)\n\n"
            for _ in 0..<3 { text += some(next(20, 100)) + " **bold** `code`.\n\n" }
            for _ in 0..<4 { text += "- " + some(next(4, 14)) + "\n" }
            text += "\n```swift\n" + (0..<6).map { "let value\($0) = \($0)\n" }.joined() + "```\n\n"
        }
        return text
    }

    private static func longTextSaves(_ folder: URL) async {
        await undoneTextSaves(folder)
        let lines = (0..<longTextLines).map { String(format: "%08d\n", $0) }.joined()
        guard let tab = await openLongText(lines, "saved.txt", in: folder), let doc = tab.document as KiriDocument?, let url = doc.fileURL,
              let fileType = doc.fileType else { return report(false, "a long text opens to be saved") }
        let text = tab.container.textView
        _ = tab.window?.makeFirstResponder(text)
        func typed(_ letters: String) { text.insertText(letters, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        /// Typed, and the event is over: AppKit counts the change then.
        func type(_ letters: String) async {
            typed(letters)
            await settle(20)
        }
        func onDisk(_ url: URL? = nil) -> String { (try? String(contentsOf: url ?? doc.fileURL ?? folder, encoding: .utf8)) ?? "" }

        /// Starts a save; what is typed `meanwhile` is typed as soon as the
        /// main thread is free again.
        func save(to target: URL? = nil, _ operation: NSDocument.SaveOperationType = .saveOperation, meanwhile: () -> Void = {})
            async -> (error: Error?, inBackground: Bool) {
            var error: Error?, finished = false
            doc.save(to: target ?? doc.fileURL ?? url, ofType: fileType, for: operation) {
                error = $0
                finished = true
            }
            let inBackground = !finished
            meanwhile()
            for _ in 0..<500 where !finished { await settle(20) }
            return (error, inBackground && finished)
        }

        // (What the file had stays: its permissions, an extended attribute.)
        chmod(url.path, 0o750)
        _ = "kept".withCString { setxattr(url.path, "se.hellsoft.kiri.test", $0, 4, 0, 0) }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        await type("x")
        var saved = await save { typed("y") }
        report(saved.error == nil && saved.inBackground, "a long text saves off the main thread (\(saved.error.map { "\($0)" } ?? "no error"))")
        report(onDisk() == "x" + lines, "the file is the text as it was at the save")
        report(text.string.hasPrefix("xy0") && doc.isDocumentEdited && doc.hasUnautosavedChanges, "what is typed during the save is a change that isn't saved")
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
        report(mode == 0o750 && getxattr(url.path, "se.hellsoft.kiri.test", nil, 0, 0, 0) == 4,
               "the file keeps its permissions and attributes (\(mode.map { String($0, radix: 8) } ?? "none"))")
        text.undoManager?.undo()
        report(text.string.hasPrefix("x0"), "it is an undo step of its own")
        await settle(20)
        report(!doc.isDocumentEdited, "without it the document is as it was saved")
        text.undoManager?.redo()
        saved = await save()
        report(saved.error == nil && onDisk() == "xy" + lines && !doc.isDocumentEdited, "the next save has it, and the document has no changes")

        // Two saves, with a letter typed between them.
        await type("1")
        var isFirstDone = false
        doc.save(to: doc.fileURL ?? url, ofType: fileType, for: .saveOperation) { _ in isFirstDone = true }
        typed("2")
        let second = await save()
        report(isFirstDone && second.error == nil && onDisk() == "xy12" + lines && !doc.isDocumentEdited, "a save during a save has all of the text")

        // Key presses, as typing sends them: all through a save, and after it.
        let length = text.string.utf16.count
        await type("k")
        isFirstDone = false
        doc.save(to: doc.fileURL ?? url, ofType: fileType, for: .saveOperation) { _ in isFirstDone = true }
        var after = 0
        for _ in 0..<500 where after < 5 {
            if isFirstDone { after += 1 }
            pressKey("k", in: tab.window)
            try? await Task.sleep(for: .milliseconds(20))
        }
        await settle(50)
        let pressed = text.string.utf16.count - length
        report(pressed > 6 && onDisk() == "xy12k" + lines && doc.isDocumentEdited && doc.hasUnautosavedChanges,
               "keys that are pressed during a save and after it are changes that aren't saved (\(pressed - 1) keys)")
        while text.string.utf16.count > length, text.undoManager?.canUndo == true { text.undoManager?.undo() }
        saved = await save()
        report(saved.error == nil && onDisk() == "xy12" + lines && !doc.isDocumentEdited, "undo takes them away again, and the next save has no changes left")

        // A recovery copy.
        await type("r")
        var copied: Error?, isCopied = false
        doc.autosave(withImplicitCancellability: false) {
            copied = $0
            isCopied = true
        }
        let copiesInBackground = !isCopied
        typed("s")
        for _ in 0..<500 where !isCopied { await settle(20) }
        let copy = doc.autosavedContentsFileURL
        report(copied == nil && copiesInBackground && onDisk(copy) == "xy12r" + lines, "a recovery copy is written off the main thread too (\(copied.map { "\($0)" } ?? "no error"), \(copiesInBackground), \(copy?.path ?? "no copy"), \(onDisk(copy).prefix(8)))")
        await settle(50)
        report(doc.isDocumentEdited && doc.hasUnautosavedChanges && onDisk() == "xy12" + lines, "the file stays, and what came after the copy is still to be copied (\(doc.isDocumentEdited), \(doc.hasUnautosavedChanges))")

        // The copy that AppKit makes by itself waits for a save.
        var isSaved = false, answer: Error?
        doc.save(to: folder.appendingPathComponent("elsewhere.txt"), ofType: fileType, for: .saveToOperation) { _ in isSaved = true }
        let start = ContinuousClock.now
        doc.autosave(withImplicitCancellability: true) { answer = $0 }
        let held = (ContinuousClock.now - start) / .seconds(1)
        report(!isSaved && (answer as? CocoaError)?.code == .userCancelled && held < 0.05, "a recovery copy waits for a save, and holds nothing up (\(Int(held * 1000)) ms)")
        for _ in 0..<200 where !isSaved { await settle(20) }

        // Text that doesn't fit its encoding: the save says so, a copy doesn't.
        doc.setEncoding(.windowsLatin1)
        await type("漢")
        saved = await save()
        report(saved.error != nil && doc.isDocumentEdited && onDisk() == "xy12" + lines, "a save that fails leaves the file and the changes (\(saved.error.map { "\(($0 as NSError).code)" } ?? "no error"))")
        saved = await save(to: copy, .autosaveElsewhereOperation)
        report(saved.error == nil && onDisk(copy) == "xy12rs漢" + lines, "its recovery copy is UTF-8")
        doc.setEncoding(.utf8)

        // A folder nobody can write to.
        let locked = folder.appendingPathComponent("locked")
        try? FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        chmod(locked.path, 0o500)
        saved = await save(to: locked.appendingPathComponent("no.txt"), .saveToOperation)
        report(saved.error != nil && doc.isDocumentEdited, "a save where nothing can be written says so")
        chmod(locked.path, 0o700)

        // Save As, through a link, and a tab that closes at once.
        let other = folder.appendingPathComponent("other.txt")
        saved = await save(to: other, .saveAsOperation)
        report(saved.error == nil && doc.fileURL?.lastPathComponent == "other.txt" && doc.location == doc.fileURL && !doc.isDocumentEdited
               && onDisk(other) == "xy12rs漢" + lines, "Save As moves the document to the new file")
        report(copy.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false, "the recovery copy is gone after the save")
        let third = folder.appendingPathComponent("third.txt")
        saved = await save(to: third, .saveAsOperation) { typed("w") }
        report(saved.error == nil && onDisk(third) == "xy12rs漢" + lines && doc.isDocumentEdited, "what is typed during Save As is a change too")
        text.undoManager?.undo()
        saved = await save(to: other, .saveAsOperation)
        await type("z")
        doc.save(to: other, ofType: fileType, for: .saveOperation) { _ in }
        doc.close()
        for _ in 0..<200 where !onDisk(other).hasPrefix("xy12rs漢z") { await settle(20) }
        report(onDisk(other) == "xy12rs漢z" + lines, "a save goes on when the tab closes")
    }

    /// Undo and Redo, then Save, with the actions of the menus: the file is
    /// what the editor shows.
    private static func undoneTextSaves(_ folder: URL) async {
        guard let tab = await openLongText("one\ntwo\n", "undone.txt", in: folder), let url = tab.document.fileURL else {
            return report(false, "a short text opens to be saved")
        }
        let doc = tab.document, text = tab.container.textView
        _ = tab.window?.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        for _ in 0..<3 {
            pressKey("k", in: tab.window)
            await settle(20)
        }
        func saved(after action: Selector?) async -> String {
            if let action { NSApp.sendAction(action, to: tab.window, from: nil) }
            await settle(50)
            NSApp.sendAction(#selector(NSDocument.save(_:)), to: doc, from: nil)
            for _ in 0..<100 where doc.isDocumentEdited { await settle(20) }
            return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        let typed = await saved(after: nil)
        let undone = await saved(after: Selector(("undo:"))), shown = text.string
        report(typed == "kkkone\ntwo\n" && undone == "one\ntwo\n" && shown == undone, "a save after Undo has the text without what was undone (\(undone.prefix(6)))")
        let redone = await saved(after: Selector(("redo:")))
        report(redone == typed && text.string == redone, "and a save after Redo has it again (\(redone.prefix(6)))")
        doc.close()
    }

    /// One key press, to this window only.
    private static func pressKey(_ key: String, in window: NSWindow?) {
        guard let window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                                        isARepeat: false, keyCode: 0) { NSApp.postEvent(e, atStart: false) }
        }
    }

    /// Find Next with the bar closed and Replace All, off the main thread.
    private static func longTextFinds(_ folder: URL) async {
        let every = 1000, count = longTextLines / every
        let lines = (0..<longTextLines).map { $0 % every == 0 ? "needle\($0)\n" : "\($0)\n" }.joined()
        guard let tab = await openLongText(lines + String(repeating: "end of the text\n", count: 30_000), "found.txt", in: folder) else {
            return report(false, "a long text opens to be searched")
        }
        let text = tab.container.textView, find = tab.model.find, length = text.string.utf16.count
        _ = tab.window?.makeFirstResponder(text)
        report(length > FindController.longText, "the text is long (\(length))")
        func wait(_ done: () -> Bool) async { for _ in 0..<500 where !done() { await settle(20) } }

        // (A pasteboard of the test's own.)
        find.board = NSPasteboard.withUniqueName()
        find.query = "NEEDLE"
        text.setSelectedRange(NSRange(location: 3, length: 0))
        find.step(forward: true)
        let waits = text.selectedRange().length == 0 && find.isSearching
        await wait { text.selectedRange().length == 6 }
        report(waits && (text.string as NSString).substring(with: text.selectedRange()) == "needle" && !find.isOpen,
               "Find Next with the bar closed searches off the main thread, then goes there (\(text.selectedRange()))")
        let first = text.selectedRange().location
        find.step(forward: true)
        await settle(50)
        report(text.selectedRange().location > first, "the next one is known already")

        find.show(replace: true)
        find.replacement = "pin"
        await wait { !find.isSearching }
        find.replaceAll()
        let began = find.notice
        await wait { find.notice != began }
        report(began == "Replacing…" && find.notice == "Replaced \(count.formatted())" && text.string.utf16.count == length - 3 * count,
               "Replace All works off the main thread (\(find.notice ?? "no notice"))")
        text.undoManager?.undo()
        await settle(50)
        report(text.string.utf16.count == length, "and is one undo step")

        await wait { !find.isSearching }
        find.replaceAll()
        text.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        await wait { find.notice == nil && !find.isSearching }
        await settle(100)
        report(text.string.utf16.count == length + 1 && find.notice == nil, "what is typed meanwhile stays, and nothing is replaced (\(find.notice ?? "no notice"))")

        // The same for a file that another program changes.
        text.undoManager?.undo()
        await settle(50)
        await wait { !find.isSearching }
        let other = String(repeating: "another needle\n", count: 300_000)
        find.replaceAll()
        if let url = tab.document.fileURL, let type = tab.document.fileType {
            try? Data(other.utf8).write(to: url)
            try? tab.document.revert(toContentsOf: url, ofType: type)
        }
        await wait { find.notice == nil && !find.isSearching }
        await settle(100)
        report(text.string == other, "nor is anything in a text that was read again meanwhile")

        find.query = "another"
        text.setSelectedRange(NSRange(location: 40, length: 0))
        find.close()
        find.query = "needle"
        find.replaceCurrent()
        await wait { text.selectedRange().length == 6 }
        report(text.string == other && text.selectedRange().length == 6, "Replace before the matches are known goes to the next one (\(text.selectedRange()))")
        find.close()
        tab.document.close()
        await settle(100)
    }

    /// Which files open in the editor: a large one when asked to, up to a
    /// limit. (Over limits of 4,096 and 100,000 bytes.)
    private static func longTextLimits(_ folder: URL) async {
        report(KiriDocument.editLimit(memory: 8 << 30) == 250 << 20 && KiriDocument.editLimit(memory: 16 << 30) == 500 << 20
               && KiriDocument.editLimit(memory: 24 << 30) == 500 << 20 && KiriDocument.editLimit(memory: 32 << 30) == 1 << 30,
               "the editor opens 250 MB, 500 MB with 16 GB of memory, or 1 GB with 32 GB")
        KiriDocument.largeFileThresholdForTests = 4096
        KiriDocument.editLimitForTests = 100_000
        defer {
            KiriDocument.largeFileThresholdForTests = nil
            KiriDocument.editLimitForTests = nil
            LargeFileAnswer.forTests = nil
        }
        let lines = (1...500).map { "# line \($0)\n" }.joined()
        func isEdited(_ tab: DocumentTab, _ text: String) -> Bool {
            !tab.document.isLargeFile && tab.largeViewer == nil && tab.container.textView.string == text && tab.container.textView.isEditable
        }

        LargeFileAnswer.forTests = .edit
        guard let edited = await openLongText(lines, "edited.md", in: folder), let url = edited.document.fileURL else {
            return report(false, "a large file opens to be edited")
        }
        report(isEdited(edited, lines) && !edited.document.isReadOnly, "Edit opens a large file in the editor")
        report(edited.previewKind == nil, "it has no preview")
        edited.container.textView.insertText("new ", replacementRange: NSRange(location: 0, length: 0))
        await settle(50)
        let failed: Error? = await withCheckedContinuation { done in
            edited.document.save(to: url, ofType: edited.document.fileType ?? "public.plain-text", for: .saveOperation) { done.resume(returning: $0) }
        }
        report(failed == nil && (try? String(contentsOf: url, encoding: .utf8)) == "new " + lines && isEdited(edited, "new " + lines), "it saves, and stays in the editor")
        try? Data((lines + "more\n").utf8).write(to: url)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        edited.document.presentedItemDidChange()
        for _ in 0..<100 where !isEdited(edited, lines + "more\n") { await settle(20) }
        report(isEdited(edited, lines + "more\n") && !edited.document.isDocumentEdited, "a change on disk is read into the editor")
        edited.document.close()

        LargeFileAnswer.forTests = .readOnly
        guard let looked = await openLongText(lines, "looked.txt", in: folder), let viewer = looked.largeViewer else {
            return report(false, "a large file opens read-only")
        }
        for _ in 0..<100 where viewer.file.lineCount < 500 { await settle(20) }
        looked.controller.goTo(line: 300)
        report(looked.document.canEditLargeFile && looked.document.isReadOnly, "one that is open read-only can be edited")
        looked.document.editLargeFile()
        await settle(200)
        report(isEdited(looked, lines) && looked.model.line == 300 && looked.model.largeStatus == nil && !looked.document.isDocumentEdited,
               "Edit shows it in the editor, at the same line (\(looked.model.line))")
        looked.container.textView.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(50)
        report(looked.document.isDocumentEdited, "and it can be changed")

        // Unsaved text comes back in the editor, whatever its size.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            looked.document.autosave(withImplicitCancellability: false) { _ in done.resume() }
        }
        let typed = looked.container.textView.string
        if let copy = looked.document.autosavedContentsFileURL, let bytes = try? Data(contentsOf: copy), let original = looked.document.fileURL {
            looked.document.close()
            try? bytes.write(to: copy)
            KiriDocument.editLimitForTests = 4097
            let back: NSDocument? = await withCheckedContinuation { done in
                NSDocumentController.shared.reopenDocument(for: original, withContentsOf: copy, display: true) { document, _, _ in done.resume(returning: document) }
            }
            await settle(200)
            report((back as? KiriDocument)?.text == typed && (back as? KiriDocument)?.isLargeFile == false, "a recovery copy opens in the editor, also over the limit")
            back?.close()
            try? FileManager.default.removeItem(at: copy)
            KiriDocument.editLimitForTests = 100_000
        } else {
            report(false, "a recovery copy of a large file")
        }

        LargeFileAnswer.forTests = .edit
        let over = await openLongText(String(repeating: lines, count: 20), "over.txt", in: folder)
        report(over?.document.isLargeFile == true && over?.document.canEditLargeFile == false, "a file over the limit only opens read-only")
        over?.document.close()
        await settle(100)
    }
}
#endif
