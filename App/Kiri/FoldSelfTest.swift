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
        await foldCommands(folder)
        await foldCaret(folder)
        await foldYAML(folder)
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
        let height = text.frame.height

        text.setSelectedRange((text.string as NSString).range(of: "Willi"))
        await choose(KiriCommands.foldTitle)
        report(shownLines(tab) == [1, 2, 3, 4, 7, 8, 9, 10, 11, 12, 13, 14, 15], "Fold takes the array around the caret away (\(shownLines(tab)))")
        report(tab.model.line == 4, "and puts the caret on the line that stays (\(tab.model.line))")
        report(text.frame.height < height, "the text is shorter (\(text.frame.height) of \(height))")
        await choose(KiriCommands.foldTitle)
        report(shownLines(tab) == [1, 2, 3, 9, 10, 11, 12, 13, 14, 15], "again, the object around that (\(shownLines(tab)))")
        await choose(KiriCommands.unfoldTitle)
        report(shownLines(tab) == [1, 2, 3, 4, 7, 8, 9, 10, 11, 12, 13, 14, 15], "Unfold opens it, and the array in it stays folded (\(shownLines(tab)))")
        await choose(KiriCommands.unfoldAllTitle)
        report(shownLines(tab) == all && abs(text.frame.height - height) < 1, "Unfold All brings all lines back (\(text.frame.height) of \(height))")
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
        report(shownLines(tab) == [1, 4, 7], "in a YAML file the lists and the maps fold, to the end of the text (\(shownLines(tab)))")
        text.moveToEndOfDocument(nil)
        text.insertText("x: 1", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(400)
        report(text.string == yaml + "x: 1" && shownLines(tab) == [1, 4, 7], "what is typed at the end shows, and is after them (\(shownLines(tab)))")
        await closeFoldTab(tab)
        guard let open = await openFoldTab(folder.appendingPathComponent("open.yaml"), "a:\n  b: 1") else { return }
        open.controller.folding?.foldAll()
        await settle(100)
        report(shownLines(open) == [1], "also when the last line has no end (\(shownLines(open)))")
        await closeFoldTab(open)
    }

    // MARK: Speed

    /// `-KiriFoldPerfTest YES -KiriFoldPerfMB <size>`: the time of each step
    /// on the main thread, in a JSON file with an object for each record.
    static func foldPerfStage() async {
        let megabytes = max(1, UserDefaults.standard.integer(forKey: "KiriFoldPerfMB"))
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-fold-perf-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = "    {\n      \"id\": 1234567,\n      \"name\": \"Maja the bee\",\n      \"flowers\": [\n        \"clover\",\n        \"heather\"\n      ]\n    },\n"
        let half = String(repeating: record, count: megabytes * 500_000 / record.utf8.count)
        let json = "{\n  \"first\": [\n" + half + "    0\n  ],\n  \"second\": [\n" + half + "    0\n  ]\n}\n"
        func step(_ name: String, _ seconds: [Double]) {
            print("FOLDPERF \(megabytes) MB \(name): median \(String(format: "%.1f", seconds.sorted()[seconds.count / 2] * 1000)) ms, most \(String(format: "%.1f", (seconds.max() ?? 0) * 1000)) ms")
            fflush(stdout)
        }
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
        }
        // The same text without folding.
        if let plain = await openFoldTab(folder.appendingPathComponent("plain.txt"), json) {
            await keys(plain, "no folding")
            await closeFoldTab(plain)
        }
        guard let tab = await openFoldTab(folder.appendingPathComponent("data.json"), json), let folding = tab.controller.folding else {
            return report(false, "the long JSON file opens")
        }
        guard tab.model.canFold else {
            print("FOLDPERF \(megabytes) MB: folding is off, \(json.utf16.count) characters")
            return
        }
        let copy = NSString(string: json)
        let start = ContinuousClock.now
        let regions = await Task.detached { FoldRegion.find(in: copy, style: .json).count }.value
        step("find \(regions) regions (in the background)", [(ContinuousClock.now - start) / .seconds(1)])
        await keys(tab, "nothing folded")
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
        await times("half of the file", { folding.toggle(line: 1) }, { folding.toggle(line: 1) })
        folding.toggle(line: 1)
        await settle(100)
        await keys(tab, "half folded")
        folding.toggle(line: 1)
        for _ in 0..<500 where folding.state(ofLine: 1) != .open { await settle(20) }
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
