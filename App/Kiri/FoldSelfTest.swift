#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriFoldTest YES` (and part of `-KiriBehaviorTest`): code folding in a
/// JSON and a YAML file of the test's own. The commands, the arrow in the
/// gutter and the badge fold and unfold; the text and the file stay as they
/// are; the arrow keys pass folded lines, and find, Go to Line and an edit
/// open them; a format that doesn't fold has no commands.
/// `-KiriFoldPerfTest YES`: how long the steps take in a long text.
extension SelfTest {
    private static let foldJSON = """
    {
      "name": "bees",
      "hive": {
        "bees": [
          "Maja",
          "Willi"
        ],
        "honey": 12
      },
      "garden": {
        "flower": "clover"
      },
      "last": true
    }

    """

    /// The lines (from 1) that the editor shows.
    private static func shownLines(_ tab: DocumentTab) -> [Int] {
        var lines: [Int] = []
        let text = tab.container.textView
        text.layoutSubtreeIfNeeded()
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        text.forEachVisibleLine(lineIndex: tab.controller.currentLineIndex) { line, _, _, _ in lines.append(line + 1) }
        return lines
    }

    private static func openFoldTab(_ url: URL, _ text: String) async -> DocumentTab? {
        guard let tab = await openLongText(text, url.lastPathComponent, in: url.deletingLastPathComponent()) else { return nil }
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        for _ in 0..<250 where tab.model.canFold && tab.controller.folding?.regions.isEmpty != false { await settle(20) }
        return tab
    }

    private static func foldKey(_ tab: DocumentTab, _ key: Int, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async {
        guard let character = UnicodeScalar(key).map({ String(Character($0)) }) else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers.union([.numericPad, .function]),
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tab.window?.windowNumber ?? 0,
                                        context: nil, characters: character, charactersIgnoringModifiers: character,
                                        isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
        }
        await settle(60)
    }

    private static func foldClick(_ view: NSView, _ point: NSPoint) async {
        guard let window = view.window,
              let e = NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        view.mouseDown(with: e)
        await settle(80)
    }

    static func foldStage(_ window: NSWindow) async {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-fold-test-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // (With a number of random steps, only those.)
        let steps = UserDefaults.standard.integer(forKey: "KiriFoldSteps")
        if steps == 0 {
            await foldCommands(folder)
            await foldCaret(folder)
            await foldMoves(folder)
            await foldYAML(folder)
            await foldFormat(folder)
            await foldLimit(folder)
            await foldDrag(folder)
        }
        await foldAnywhere(folder, steps: steps > 0 ? steps : 300)
        window.makeKeyAndOrderFront(nil)
        FrontEditor.shared.selfTestMain(window)
    }

    private static func closeFoldTab(_ tab: DocumentTab) async {
        tab.document.updateChangeCount(.changeCleared)
        closeTab(of: tab.document)
        await settle(100)
    }

    private static func foldCommands(_ folder: URL) async {
        guard let tab = await openFoldTab(folder.appendingPathComponent("fold.json"), foldJSON), let folding = tab.controller.folding else {
            return report(false, "the folding test's file opens")
        }
        let text = tab.container.textView, gutter = tab.container.gutter
        let all = Array(1...15)
        func menuItem(_ title: String) -> NSMenuItem? {
            guard let main = NSApp.mainMenu else { return nil }
            FrontEditor.shared.selfTestMain(tab.window)
            updateMenu(main)
            return main.item(withTitle: "View")?.submenu?.items.first { $0.title == title }
        }
        func choose(_ title: String) async {
            guard let item = menuItem(title), item.isEnabled, let menu = item.menu else { return report(false, "View ▸ \(title) is there and on") }
            menu.performActionForItem(at: menu.index(of: item))
            await settle(120)
        }
        report(folding.regions.map(\.line) == [0, 2, 3, 9] && gutter.showsFolds, "a JSON file has its objects and arrays to fold (\(folding.regions))")
        report(shownLines(tab) == all, "at first all of its lines show (\(shownLines(tab)))")
        // (Of the text: the view is as high as the window at least.)
        func textHeight() -> CGFloat { text.textLayoutManager?.usageBoundsForTextContainer.height ?? 0 }
        let height = textHeight()

        text.setSelectedRange((text.string as NSString).range(of: "Willi"))
        await choose(KiriCommands.foldTitle)
        report(shownLines(tab) == [1, 2, 3, 4, 7, 8, 9, 10, 11, 12, 13, 14, 15], "Fold takes the array around the caret away (\(shownLines(tab)))")
        report(tab.model.line == 4, "and puts the caret on the line that stays (\(tab.model.line))")
        report(textHeight() < height, "the text is shorter (\(textHeight()) of \(height))")
        await choose(KiriCommands.foldTitle)
        report(shownLines(tab) == [1, 2, 3, 9, 10, 11, 12, 13, 14, 15], "again, the object around that (\(shownLines(tab)))")
        await choose(KiriCommands.unfoldTitle)
        report(shownLines(tab) == [1, 2, 3, 4, 7, 8, 9, 10, 11, 12, 13, 14, 15], "Unfold opens it, and the array in it stays folded (\(shownLines(tab)))")
        await choose(KiriCommands.unfoldAllTitle)
        report(shownLines(tab) == all && abs(textHeight() - height) < 1, "Unfold All brings all lines back (\(textHeight()) of \(height))")
        await choose(KiriCommands.foldAllTitle)
        report(shownLines(tab) == [1, 2, 3, 9, 10, 12, 13, 14, 15], "Fold All leaves the outermost object open (\(shownLines(tab)))")
        report(text.string == foldJSON && !tab.document.isDocumentEdited && tab.document.undoManager?.canUndo == false,
               "folding is no edit")
        text.selectAll(nil)
        report(text.selectedRange().length == (foldJSON as NSString).length, "Select All selects the folded lines too")
        text.setSelectedRange(NSRange(location: 0, length: 0))

        // The badge and the arrow.
        await settle(100)
        let badge = text.foldBadgesIfLoaded?.shown.first { $0.line == 2 }?.rect
        report(text.foldBadgesIfLoaded?.shown.map(\.line) == [2, 9], "each folded line has a badge (\(text.foldBadgesIfLoaded?.shown.map(\.line) ?? []))")
        if let badge { await foldClick(text, NSPoint(x: badge.midX, y: badge.midY)) }
        report(shownLines(tab) == [1, 2, 3, 4, 7, 8, 9, 10, 12, 13, 14, 15], "a click on it opens the object (\(shownLines(tab)))")
        if let row = gutter.visibleRows().first(where: { $0.line == 2 }) {
            await foldClick(gutter, NSPoint(x: gutter.bounds.width - 15, y: row.top + row.height / 2))
        }
        report(shownLines(tab) == [1, 2, 3, 9, 10, 12, 13, 14, 15], "a click on the arrow in the gutter folds it (\(shownLines(tab)))")

        // Another language.
        tab.model.language = .plainText
        tab.controller.setLanguage(.plainText)
        await settle(60)
        report(shownLines(tab) == all && !gutter.showsFolds && menuItem(KiriCommands.foldTitle)?.isEnabled == false,
               "as plain text it has nothing folded, and Fold is off (\(shownLines(tab)))")
        await closeFoldTab(tab)
    }

    private static func foldCaret(_ folder: URL) async {
        guard let tab = await openFoldTab(folder.appendingPathComponent("caret.json"), foldJSON), let folding = tab.controller.folding else {
            return report(false, "the folding test's second file opens")
        }
        let text = tab.container.textView, controller = tab.controller
        let folded = [1, 2, 3, 9, 10, 11, 12, 13, 14, 15]
        func fold() async {
            if folding.state(ofLine: 2) == .open { folding.toggle(line: 2) }
            await settle(60)
        }
        await fold()
        report(shownLines(tab) == folded, "the object is folded (\(shownLines(tab)))")
        controller.goTo(line: 3)
        await foldKey(tab, NSDownArrowFunctionKey, 125)
        report(tab.model.line == 9 && shownLines(tab) == folded, "↓ goes to the line after the folded ones (\(tab.model.line))")
        await foldKey(tab, NSUpArrowFunctionKey, 126)
        report(tab.model.line == 3 && shownLines(tab) == folded, "↑ goes back (\(tab.model.line))")
        text.moveToEndOfLine(nil)
        await foldKey(tab, NSRightArrowFunctionKey, 124)
        report(tab.model.line == 9 && tab.model.column == 1 && shownLines(tab) == folded, "→ too (\(tab.model.line):\(tab.model.column))")
        await foldKey(tab, NSLeftArrowFunctionKey, 123)
        report(tab.model.line == 3 && tab.model.column == 12 && shownLines(tab) == folded, "and ← (\(tab.model.line):\(tab.model.column))")
        await foldKey(tab, NSDownArrowFunctionKey, 125, .shift)
        report(shownLines(tab) == folded && text.selectedRange().length > 60, "⇧↓ selects the folded lines and leaves them folded (\(text.selectedRange()))")

        // Edits around it, and in it.
        controller.goTo(line: 2)
        text.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(400)
        report(shownLines(tab) == [1, 2, 3, 4, 10, 11, 12, 13, 14, 15, 16], "a line typed above moves it (\(shownLines(tab)))")
        tab.document.undoManager?.undo()
        await settle(400)
        report(shownLines(tab) == folded, "and undo moves it back (\(shownLines(tab)))")
        controller.goTo(line: 9)
        text.deleteBackward(nil)
        await settle(400)
        report(shownLines(tab) == Array(1...14), "a delete into the folded lines opens them (\(shownLines(tab)))")
        tab.document.undoManager?.undo()
        await settle(400)
        report(text.string == foldJSON && shownLines(tab) == Array(1...15), "undo puts the text back (\(shownLines(tab)))")
        await fold()
        controller.goTo(line: 5)
        await settle(60)
        report(tab.model.line == 5 && shownLines(tab) == Array(1...15), "Go to Line opens what the line is in (\(tab.model.line))")
        controller.goTo(line: 1)
        await fold()
        // (Not the find pasteboard that all apps share.)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        tab.model.find.board = board
        tab.model.find.perform(.show)
        tab.model.find.query = "Willi"
        await settle(400)
        report(shownLines(tab) == Array(1...15), "and so does a match of find (\(shownLines(tab)))")
        tab.model.find.close()
        await closeFoldTab(tab)
    }

    private static func foldYAML(_ folder: URL) async {
        let yaml = "bees:\n- Maja\n- Willi\nhive:\n  honey: 12\n  size: 3\n"
        guard let tab = await openFoldTab(folder.appendingPathComponent("fold.yaml"), yaml), let folding = tab.controller.folding else {
            return report(false, "the folding test's YAML file opens")
        }
        let text = tab.container.textView
        folding.foldAll()
        await settle(100)
        report(shownLines(tab) == [1, 4], "in a YAML file the lists and the maps fold, to the end of the text (\(shownLines(tab)))")
        text.moveToEndOfDocument(nil)
        await settle(60)
        report(shownLines(tab) == [1, 4, 5, 6, 7] && tab.model.line == 7, "the caret at the end of the text opens what goes to there (\(shownLines(tab)))")
        text.insertText("x: 1", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(400)
        report(text.string == yaml + "x: 1" && shownLines(tab) == [1, 4, 5, 6, 7], "and what is typed there shows (\(shownLines(tab)))")
        tab.document.undoManager?.undo()
        await settle(400)
        text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
        folding.foldAll()
        await settle(100)
        report(shownLines(tab) == [1, 4] && tab.model.line == 4, "a caret at the end goes to the line that stays (\(shownLines(tab)), line \(tab.model.line))")
        await closeFoldTab(tab)
        guard let open = await openFoldTab(folder.appendingPathComponent("open.yaml"), "a:\n  b: 1") else { return }
        open.controller.folding?.foldAll()
        await settle(100)
        report(shownLines(open) == [1], "also when the last line has no end (\(shownLines(open)))")
        await closeFoldTab(open)
    }

    /// Every arrow key, with each of its modifiers, from both sides of the
    /// folded lines: neither the caret nor an end of the selection stops in them.
    private static func foldMoves(_ folder: URL) async {
        guard let tab = await openFoldTab(folder.appendingPathComponent("moves.json"), foldJSON), let folding = tab.controller.folding else {
            return report(false, "the folding test's third file opens")
        }
        let text = tab.container.textView, folded = [1, 2, 3, 9, 10, 11, 12, 13, 14, 15]
        folding.toggle(line: 2)
        await settle(60)
        let above = tab.controller.currentLineIndex.range(ofLine: 2), below = tab.controller.currentLineIndex.range(ofLine: 8)
        let ways = ["Right", "Left", "Forward", "Backward", "Up", "Down", "WordRight", "WordLeft", "WordForward", "WordBackward",
                    "ToEndOfLine", "ToBeginningOfLine", "ToRightEndOfLine", "ToLeftEndOfLine", "ToEndOfParagraph", "ToBeginningOfParagraph",
                    "ToBeginningOfDocument", "ToEndOfDocument"]
        let selecting = ways + ["ParagraphForward", "ParagraphBackward"]
        var wrong: [String] = [], count = 0
        for name in ways.map({ "move\($0):" }) + selecting.map({ "move\($0)AndModifySelection:" }) {
            for place in [above.lowerBound, above.upperBound, below.lowerBound, below.upperBound] {
                text.setSelectedRange(NSRange(location: place, length: 0))
                text.doCommand(by: Selector((name)))
                count += 1
                let selection = text.selectedRange(), hidden = folding.folded.hidden[0]
                // (Selected as a whole, the line above ends where they start.)
                let ends = selection.length == 0 ? [selection.location] : [selection.location, NSMaxRange(selection)].filter { $0 != hidden.lowerBound }
                if shownLines(tab) != folded || ends.contains(where: hidden.contains) { wrong.append("\(name) from \(place): \(selection)") }
                if shownLines(tab) != folded { folding.toggle(line: 2) }
            }
        }
        report(wrong.isEmpty, "\(count) moves pass the folded lines and leave them folded (\(wrong))")
        let end = above.upperBound
        for (name, result) in [("moveRight:", NSRange(location: below.lowerBound, length: 0)),
                               ("moveRightAndModifySelection:", NSRange(location: end, length: below.lowerBound - end))] {
            text.setSelectedRange(NSRange(location: end, length: 0))
            text.doCommand(by: Selector((name)))
            report(text.selectedRange() == result, "\(name) at the end of the line above goes to the line below (\(text.selectedRange()), not \(result))")
        }
        await closeFoldTab(tab)
    }

    /// A list of records of 10 lines each, in two halves.
    private static func foldRecords(_ count: Int) -> String {
        let half = (0..<count / 2).map {
            "    {\n      \"id\": \($0),\n      \"name\": \"Maja\",\n      \"flowers\": [\n        \"clover\",\n        \"heather\"\n      ],\n"
                + "      \"note\": \"\($0 % 20 == 0 ? String(repeating: "a long line that wraps ", count: 9) : "short")\"\n    },\n"
        }.joined()
        return "{\n  \"first\": [\n" + half + "    0\n  ],\n  \"second\": [\n" + half + "    0\n  ]\n}\n"
    }

    /// Format Document in a text with something folded: the screen shows the
    /// lines that the text then has.
    private static func foldFormat(_ folder: URL) async {
        let json = "{\"maja\": {\n\"flowers\": [1,\n2]\n},\n\"willi\": {\n\"flowers\": [3,\n4]\n},\n\"flip\": 5}\n"
        guard let tab = await openFoldTab(folder.appendingPathComponent("format.json"), json), let folding = tab.controller.folding else {
            return report(false, "the folding test's file to format opens")
        }
        let text = tab.container.textView
        folding.foldAll()
        await settle(200)
        let before = shownLines(tab), all = json.split(separator: "\n").count + 1
        tab.controller.formatText()
        for _ in 0..<250 where tab.controller.formatting != nil { await settle(20) }
        await settle(500)
        let lines = text.string.components(separatedBy: "\n").count
        var expected = Array(1...lines)
        let string = text.string as NSString
        for part in folding.folded.hidden {
            let first = string.substring(to: part.lowerBound).components(separatedBy: "\n").count
            let end = string.substring(to: part.upperBound).components(separatedBy: "\n").count
            expected.removeAll { first <= $0 && $0 < end }
        }
        report(before.count < all && text.string != json && shownLines(tab) == expected && drawsText(text),
               "Format Document in a folded text shows the right lines (\(before) of \(all), then \(shownLines(tab)) of \(lines))")
        folding.unfoldAll()
        await settle(200)
        report(shownLines(tab) == Array(1...lines), "and Unfold All then shows all of them (\(shownLines(tab).count))")
        tab.document.undoManager?.undo()
        await settle(300)
        report(text.string == json && shownLines(tab) == Array(1...all), "and one undo brings the old text back (\(shownLines(tab).count) lines)")
        await closeFoldTab(tab)
    }

    /// A text above the limit doesn't fold, and one that grows above it opens.
    private static func foldLimit(_ folder: URL) async {
        guard let tab = await openFoldTab(folder.appendingPathComponent("limit.json"), foldRecords(320)), let folding = tab.controller.folding else {
            return report(false, "the folding test's file for the limits opens")
        }
        let text = tab.container.textView
        folding.foldAll()
        await settle(200)
        let hidden = folding.folded.hidden.count
        let line = String(repeating: "bee ", count: 249) + "\n"
        for (name, more) in [("lines", String(repeating: "\n", count: EditorFolding.lineLimit)),
                             ("characters", String(repeating: line, count: EditorFolding.limit / line.utf16.count))] {
            text.setSelectedRange(NSRange(location: 0, length: 0))
            text.insertText(more, replacementRange: NSRange(location: NSNotFound, length: 0))
            await settle(500)
            report(hidden > 0 && folding.folded.isEmpty && !tab.model.canFold && text.screenIsFull,
                   "a text that grows above the limit of \(name) opens all of its \(hidden) folds, and doesn't fold any more")
            tab.document.undoManager?.undo()
            await settle(500)
            folding.foldAll()
            await settle(200)
            report(tab.model.canFold && folding.folded.hidden.count == hidden, "when it is shorter again, it folds (\(folding.folded.hidden.count) parts)")
        }
        // At the limit, with a line break and Backspace in turn.
        let room = EditorFolding.lineLimit - tab.controller.lineCount
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.insertText(String(repeating: "\n", count: room), replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(100)
        var states = [tab.model.canFold]
        for _ in 0..<3 {
            text.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
            states.append(tab.model.canFold)
            text.deleteBackward(nil)
            states.append(tab.model.canFold)
        }
        report(states == [true] + Array(repeating: false, count: 6), "typing at the limit turns folding off once (\(states))")
        await closeFoldTab(tab)
    }

    /// How far down the text is scrolled, from 0 to 1.
    private static func knobPlace(_ scroll: NSScrollView) -> Double {
        guard let text = scroll.documentView else { return 0 }
        return scroll.contentView.bounds.minY / max(1, text.frame.height - scroll.contentView.bounds.height)
    }

    /// The knob of the scroller, dragged through a text that is short for
    /// `KiriTextView.longText`, with half of it folded and with all records folded.
    private static func foldDrag(_ folder: URL) async {
        guard let tab = await openFoldTab(folder.appendingPathComponent("drag.json"), foldRecords(1_090)), let folding = tab.controller.folding,
              let window = tab.window else { return report(false, "the folding test's file to scroll opens") }
        let text = tab.container.textView, scroll = tab.container.scrollView
        guard window.occlusionState.contains(.visible) else {
            print("SELFTEST SKIP drags with folded lines (the screen is locked or the display asleep: the text isn't laid out)")
            return await closeFoldTab(tab)
        }
        report(text.textStorage.map { $0.length < KiriTextView.longText } ?? false, "the text is a short one (\(text.textStorage?.length ?? 0))")
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        await settle(300)
        for (name, fold) in [("half of it", { folding.toggle(line: 1) }), ("each record", { folding.unfoldAll(); folding.foldAll(); folding.toggle(line: 1) })] {
            fold()
            await settle(300)
            let hidden = folding.folded.hidden.count
            for (from, to) in [(0.0, 1.0), (1, 0), (0, 0.6), (0.6, 0.3)] {
                let longest = await dragKnob(scroll, from: from, to: to)
                let end = knobPlace(scroll)
                await settle(100)
                report(longest < 0.4 && abs(end - to) < 0.1 && text.screenIsFull && folding.folded.hidden.count == hidden && hidden > 0,
                       "with \(name) folded, a drag of the knob from \(from) to \(to) never waits long and shows text (at most \(Int(longest * 1000)) ms, to \(Int(end * 100)) %, \(hidden) parts)")
            }
        }
        await closeFoldTab(tab)
    }

    /// Whether the picture of the visible area has text all the way down,
    /// or to the end of the text: something in each band of two lines.
    private static func drawsText(_ text: KiriTextView) -> Bool {
        let visible = text.visibleRect
        var bottom: CGFloat = 0
        text.forEachVisibleLine(lineIndex: (text.delegate as? EditorController)?.currentLineIndex ?? LineIndex()) { _, top, height, _ in bottom = top + height }
        guard let picture = text.bitmapImageRepForCachingDisplay(in: visible), picture.bitsPerPixel == 32 else { return false }
        text.cacheDisplay(in: visible, to: picture)
        guard let data = picture.bitmapData else { return false }
        let scale = CGFloat(picture.pixelsHigh) / visible.height, alpha = picture.bitmapFormat.contains(.alphaFirst) ? 0 : 3
        let band = Int(40 * scale), end = Int(min(bottom - 20, visible.height) * scale)
        return stride(from: 0, to: end - band, by: band).allSatisfy { top in
            (top..<top + band).contains { y in
                stride(from: 0, to: picture.pixelsWide, by: 1).contains { data[y * picture.bytesPerRow + $0 * 4 + alpha] > 128 }
            }
        }
    }

    /// Folds, scrolls and keys at random (`-KiriFoldSteps`, `-KiriFoldSeed`):
    /// the screen is never blank, and has the lines that it should.
    private static func foldAnywhere(_ folder: URL, steps: Int) async {
        // -KiriFoldLines <number>: in a text of about that many lines.
        let lines = UserDefaults.standard.integer(forKey: "KiriFoldLines")
        guard let tab = await openFoldTab(folder.appendingPathComponent("random.json"), foldRecords(lines > 0 ? lines / 9 : 300)), let folding = tab.controller.folding,
              tab.window?.occlusionState.contains(.visible) == true else {
            print("SELFTEST SKIP folds at random (no visible window)")
            return
        }
        let text = tab.container.textView, clip = tab.container.scrollView.contentView
        var state = UInt64(max(1, UserDefaults.standard.integer(forKey: "KiriFoldSeed"))) &* 88_172_645_463_325_252 | 1
        func next(_ below: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state >> 1) % below
        }
        func scroll(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: max(0, min(y, text.frame.height - clip.bounds.height))))
            tab.container.scrollView.reflectScrolledClipView(clip)
        }
        KiriTextView.blankScreens = (0, 0)
        var blank: [Int] = [], passing = 0, wrong: [String] = []
        // (A text that was never folded is not looked after.)
        for _ in 0..<200 where folding.state(ofLine: 1) != .open { await settle(20) }
        folding.foldAll()
        folding.unfoldAll()
        for step in 1...steps {
            switch next(10) {
            case 0...3:
                let near = shownLines(tab).first ?? 1
                folding.toggle(line: next(2) == 0 ? next(tab.controller.lineCount) : min(max(0, near + next(60) - 10), tab.controller.lineCount - 1))
            case 4: if folding.folded.isEmpty { folding.foldAll() } else if next(3) == 0 { folding.unfoldAll() }
            case 5...7: scroll(to: clip.bounds.minY + CGFloat(next(3000) - 1500))
            case 8: scroll(to: text.frame.height * CGFloat(next(1000)) / 1000)
            default:
                guard let line = shownLines(tab).randomElement() else { continue }
                text.setSelectedRange(NSRange(location: tab.controller.currentLineIndex.range(ofLine: line - 1).upperBound, length: 0))
                text.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            tab.container.layoutSubtreeIfNeeded()
            await settle(1)
            tab.container.layoutSubtreeIfNeeded()
            // (Asked before the picture, which would lay out what is missing.)
            if !text.screenIsFull {
                passing += 1
                await settle(50)
            }
            if !drawsText(text) { blank.append(step) }
            let lines = shownLines(tab), index = tab.controller.currentLineIndex
            if let first = lines.first, let last = lines.last,
               lines != (first...last).filter({ folding.folded.hiddenPart(at: index.starts[$0 - 1]) == nil || index.starts[$0 - 1] == index.length }) {
                wrong.append("step \(step): \(first)...\(last)")
            }
        }
        let cured = KiriTextView.blankScreens
        report(blank.isEmpty, "after \(steps) folds, scrolls and keys at random the screen was never left blank (\(blank.prefix(10)); \(passing) times for a moment; laid out again \(cured.filled) times, unfolded \(cured.unfolded))")
        report(wrong.isEmpty, "and showed the lines that aren't folded (\(wrong.prefix(5)))")
        await closeFoldTab(tab)
    }

    // MARK: Speed

    /// `-KiriFoldPerfTest YES -KiriFoldPerfMB <size>`: the time of each step
    /// on the main thread, in a JSON or YAML file with an object for each record.
    static func foldPerfStage() async {
        // (-KiriFoldPerfKB for a text of less than 1 MB, -KiriFoldPerfLines
        // for one of that many lines.)
        let kilobytes = UserDefaults.standard.integer(forKey: "KiriFoldPerfKB"), lines = UserDefaults.standard.integer(forKey: "KiriFoldPerfLines")
        let bytes = kilobytes > 0 ? kilobytes * 1000 : max(1, UserDefaults.standard.integer(forKey: "KiriFoldPerfMB")) * 1_000_000
        let size = lines > 0 ? "\(lines) lines" : kilobytes > 0 ? "\(kilobytes) KB" : "\(bytes / 1_000_000) MB"
        /// Half of the text: `record` as often as it fits.
        func half(of record: String) -> String {
            String(repeating: record, count: lines > 0 ? (lines - 10) / 2 / record.count { $0 == "\n" } : bytes / 2 / record.utf8.count)
        }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-fold-perf-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var record = "    {\n      \"id\": 1234567,\n      \"name\": \"Maja the bee\",\n      \"flowers\": [\n        \"clover\",\n        \"heather\"\n      ]\n    },\n"
        // -KiriFoldPerfWide YES: each line is about 100 characters long, and wraps.
        if UserDefaults.standard.bool(forKey: "KiriFoldPerfWide") {
            record = record.split(separator: "\n").map { $0 + String(repeating: " ", count: 40) + String(repeating: " bee", count: 15).prefix(58 - $0.count) + "\n" }.joined()
        }
        var json = "{\n  \"first\": [\n" + half(of: record) + "    0\n  ],\n  \"second\": [\n" + half(of: record) + "    0\n  ]\n}\n"
        // -KiriFoldPerfYAML YES: YAML with short lines, many more of them.
        let isYAML = UserDefaults.standard.bool(forKey: "KiriFoldPerfYAML")
        if isYAML {
            let item = "  - a: 1\n    b: 2\n    c:\n      - 3\n      - 4\n"
            json = "# data\nfirst:\n" + half(of: item) + "second:\n" + half(of: item)
        }
        func step(_ name: String, _ seconds: [Double]) {
            print("FOLDPERF \(size) \(name): median \(String(format: "%.1f", seconds.sorted()[seconds.count / 2] * 1000)) ms, most \(String(format: "%.1f", (seconds.max() ?? 0) * 1000)) ms")
            fflush(stdout)
        }
        func folding(_ tab: DocumentTab) -> Int { tab.controller.folding?.folded.hidden.count ?? 0 }
        func keys(_ tab: DocumentTab, _ name: String) async {
            let text = tab.container.textView, scroll = tab.container.scrollView
            var typed: [Double] = [], scrolled: [Double] = []
            for _ in 0..<15 {
                typed.append(longTextSeconds(tab) { text.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0)) })
                await settle(15)
            }
            for i in 1...30 {
                scrolled.append(longTextSeconds(tab) {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(i) * 300))
                    scroll.reflectScrolledClipView(scroll.contentView)
                })
                await settle(15)
            }
            step("\(name), type", typed)
            step("\(name), scroll", scrolled)
            var ends: [Double] = []
            for _ in 0..<5 {
                ends.append(longTextSeconds(tab) { text.moveToEndOfDocument(nil) })
                await settle(15)
                text.moveToBeginningOfDocument(nil)
                await settle(15)
            }
            step("\(name), go to the end", ends)
            // Jumps with the scroller, set by code and then as real drags.
            var jumps: [Double] = []
            for part in [0.25, 0.5, 0.75, 1, 0.75, 0.5, 0.25, 0] {
                jumps.append(longTextSeconds(tab) {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: (text.frame.height - scroll.contentView.bounds.height) * part))
                    scroll.reflectScrolledClipView(scroll.contentView)
                })
                await settle(15)
            }
            step("\(name), jump by code", jumps)
            scroll.scrollerStyle = .legacy
            scroll.autohidesScrollers = false
            await settle(100)
            var drags: [Double] = [], places: [String] = []
            for (from, to) in [(0.0, 1.0), (1, 0), (0, 0.5), (0.5, 0.25), (0.25, 0.75)] {
                drags.append(await dragKnob(scroll, from: from, to: to))
                places.append("\(Int(to * 100)): \(Int(knobPlace(scroll) * 100))")
            }
            step("\(name), longest wait in a drag of the knob", drags)
            print("FOLDPERF \(size) \(name): the drags to % went to % (\(places.joined(separator: ", ")))")
            // (A person has let go of the knob for a moment by then.)
            await settle(250)
            var again: [Double] = []
            for _ in 0..<15 {
                again.append(longTextSeconds(tab) { text.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0)) })
                await settle(15)
            }
            step("\(name), type after the jumps", again)
            print("FOLDPERF \(size) \(name): \(Int(text.frame.height)) pt high, the screen is \(text.screenIsFull ? "full" : "BLANK"), \(folding(tab)) parts hidden, laid out again \(KiriTextView.blankScreens)")
        }
        // The limits come from these numbers, so they go beyond them.
        EditorFolding.ignoresLimits = true
        // -KiriFoldPerfPart half or all: only that part. json: all but the text without folding.
        let only = UserDefaults.standard.string(forKey: "KiriFoldPerfPart")
        // The same text without folding.
        if only == nil, let plain = await openFoldTab(folder.appendingPathComponent("plain.txt"), json) {
            await keys(plain, "no folding")
            await closeFoldTab(plain)
        }
        guard let tab = await openFoldTab(folder.appendingPathComponent(isYAML ? "data.yaml" : "data.json"), json), let folding = tab.controller.folding else {
            return report(false, "the long JSON file opens")
        }
        print("FOLDPERF \(size): \(tab.controller.lineCount) lines, \(json.utf16.count) characters")
        let copy = NSString(string: json)
        let start = ContinuousClock.now
        let regions = await Task.detached { FoldRegion.find(in: copy, style: isYAML ? .yaml : .json).count }.value
        step("find \(regions) regions (in the background)", [(ContinuousClock.now - start) / .seconds(1)])
        if only == nil || only == "json" { await keys(tab, "nothing folded") }
        func times(_ name: String, _ action: () -> Void, _ back: () -> Void) async {
            var there: [Double] = [], again: [Double] = []
            for _ in 0..<5 {
                there.append(longTextSeconds(tab, action))
                await settle(30)
                again.append(longTextSeconds(tab, back))
                await settle(30)
            }
            step("fold \(name)", there)
            step("unfold \(name)", again)
        }
        for _ in 0..<500 where folding.state(ofLine: 1) != .open { await settle(20) }
        if only != "all" {
            await times("half of the file", { folding.toggle(line: 1) }, { folding.toggle(line: 1) })
            folding.toggle(line: 1)
            await settle(100)
            await keys(tab, "half folded")
            folding.toggle(line: 1)
            for _ in 0..<500 where folding.state(ofLine: 1) != .open { await settle(20) }
        }
        // What a blank screen costs (`fillBlankScreen`).
        if let tlm = tab.container.textView.textLayoutManager {
            var whole: [Double] = []
            for _ in 0..<5 {
                whole.append(longTextSeconds(tab) {
                    tlm.invalidateLayout(for: tlm.documentRange)
                    tlm.ensureLayout(for: tlm.documentRange)
                })
                await settle(50)
            }
            step("lay out all of the text", whole)
        }
        guard only != "half" else { return await closeFoldTab(tab) }
        await settle(500)
        await times("all", { folding.foldAll() }, { folding.unfoldAll() })
        // (All records, but not the lists that they are in.)
        folding.foldAll()
        folding.toggle(line: 1)
        await settle(100)
        await keys(tab, "each record folded")
        await closeFoldTab(tab)
    }
}
#endif
