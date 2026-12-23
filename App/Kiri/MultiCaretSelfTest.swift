#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriMultiCaretTest YES` (and part of `-KiriBehaviorTest`): multi-line
/// editing (`EditorCarets`), in files of the test's own in the temporary
/// folder. The menu items on their keys; carets added and taken away;
/// typing, deleting, moving, copying and pasting at every caret, with keys
/// sent through the event loop; undo and redo with the carets; a dead key
/// and the accent menu; the ways back to one caret; what is drawn; the two
/// sides of a split; and what a key costs with many carets. The pasteboard
/// is the test's own, and nothing is written to the saved preferences.
extension SelfTest {
    /// A tab with a text of the test's own, its carets shown in the text:
    /// `|` a caret, `[` and `]` around a selection.
    private struct CaretTab {
        let tab: DocumentTab
        var tv: KiriTextView { tab.container.textView }
        var model: EditorModel { tab.model }
        var carets: EditorCarets { tv.carets }

        var shown: String {
            let ranges = tv.carets.several?.ordered.map { NSRange($0.range) } ?? [tv.selectedRange()]
            let text = NSMutableString(string: tv.string)
            for range in ranges.reversed() {
                if range.length == 0 {
                    text.insert("|", at: range.location)
                } else {
                    text.insert("]", at: NSMaxRange(range))
                    text.insert("[", at: range.location)
                }
            }
            return text.replacingOccurrences(of: "\n", with: "⏎")
        }

        /// The text all new, with one caret at `offset`.
        func start(_ text: String, at offset: Int) async {
            carets.leave()
            tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
            tv.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            tv.breakUndoCoalescing()
            tv.setSelectedRange(NSRange(location: offset, length: 0))
            await settle(30)
            tab.document.undoManager?.removeAllActions()
        }

        /// A key through the event loop, as typing sends it.
        func key(_ characters: String, code: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = [], times: Int = 1) async {
            for _ in 0..<times {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tab.window?.windowNumber ?? 0,
                                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                isARepeat: false, keyCode: code) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
                await settle(25)
            }
        }
        func arrow(_ key: Int, _ modifiers: NSEvent.ModifierFlags = [], times: Int = 1) async {
            let codes = [NSUpArrowFunctionKey: 126, NSDownArrowFunctionKey: 125, NSLeftArrowFunctionKey: 123, NSRightArrowFunctionKey: 124]
            await self.key(UnicodeScalar(key).map { String(Character($0)) } ?? "", code: UInt16(codes[key] ?? 0),
                           modifiers.union([.numericPad, .function]), times: times)
        }
        func type(_ text: String) async { for c in text { await key(String(c)) } }
        func delete(_ modifiers: NSEvent.ModifierFlags = [], times: Int = 1) async { await key("\u{7f}", code: 51, modifiers, times: times) }
        func undo() async { tab.document.undoManager?.undo(); await settle(30) }
        func redo() async { tab.document.undoManager?.redo(); await settle(30) }

        /// Every part that follows the text agrees with it.
        var isSound: Bool { tab.controller.currentLineIndex == LineIndex(tv.string) }
    }

    static func multiCaretStage(_ window: NSWindow) async {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-multi-caret-test-\(getpid())")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []
        let board = NSPasteboard(name: NSPasteboard.Name("kiri-multi-caret-test-\(getpid())"))
        defer { board.releaseGlobally() }
        let forced = KiriTextView.forceCaretActive
        KiriTextView.forceCaretActive = true
        defer { KiriTextView.forceCaretActive = forced }

        guard let first = await openCaretTab(base, "carets.swift"), let second = await openCaretTab(base, "other.md") else {
            report(false, "the multi-line test's files open")
            return
        }
        for t in [first, second] { t.carets.board = board }
        show(first.tab.document)
        _ = await caretWait { isShowing(first.tab.document) }
        _ = first.tab.window?.makeFirstResponder(first.tv)
        await settle(100)

        await caretMenuChecks(first)
        await caretTypingChecks(first)
        await caretMoveChecks(first)
        await caretBoardChecks(first, board)
        await caretInputChecks(first)
        await caretLeaveChecks(first)
        await caretLineChecks(first)
        await caretDrawingChecks(first)
        await caretSplitChecks(first, second)
        await manyCaretsChecks(first)

        for t in [second, first] {
            t.tab.document.updateChangeCount(.changeCleared)
            let doc = t.tab.document
            closeTab(of: doc)
            _ = await caretWait { !NSDocumentController.shared.documents.contains { $0 === doc } }
        }
        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore,
               "multi-line editing writes nothing to the saved preferences")
        window.orderFront(nil)
    }

    private static func caretWait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let clock = ContinuousClock(), start = clock.now
        while clock.now - start < .seconds(seconds) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    private static func openCaretTab(_ folder: URL, _ name: String) async -> CaretTab? {
        let url = folder.appendingPathComponent(name)
        try? Data("let a = 1\n".utf8).write(to: url)
        let doc: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
        }
        guard let doc else { return nil }
        var found: DocumentTab?
        _ = await caretWait {
            found = DocumentWindow.tab(of: doc)
            return found?.window != nil && isShowing(doc) && found?.container.bounds.height ?? 0 > 0
        }
        return found.map(CaretTab.init)
    }

    private static func caretItem(_ title: String) -> NSMenuItem? {
        guard let main = NSApp.mainMenu else { return nil }
        updateMenu(main)
        return main.item(withTitle: "Edit")?.submenu?.items.first { $0.title == title }
    }

    /// A menu key, through the menu bar as a key press goes.
    private static func pressCaretKey(_ t: CaretTab, _ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags) async -> Bool {
        guard let main = NSApp.mainMenu else { return false }
        updateMenu(main)
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                       windowNumber: t.tab.window?.windowNumber ?? 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return false }
        let handled = main.performKeyEquivalent(with: e)
        await settle(60)
        return handled
    }
    private static func pressAdd(_ t: CaretTab, above: Bool) async -> Bool {
        await pressCaretKey(t, above ? "\u{F700}" : "\u{F701}", code: above ? 126 : 125, [.control, .shift, .numericPad, .function])
    }

    // MARK: The menu and the mode

    private static func caretMenuChecks(_ t: CaretTab) async {
        await t.start("one\ntwo\nthree\nfour\n", at: 5)
        report(t.shown == "one⏎t|wo⏎three⏎four⏎", "the test's text is in (\(t.shown))")
        let titles = [KiriCommands.multiLineTitle, KiriCommands.addCaretAboveTitle, KiriCommands.addCaretBelowTitle]
        let items = titles.map(caretItem)
        report(items.allSatisfy { $0?.isEnabled == true } && items[0]?.state == .off,
               "Edit ▸ Multi-Line Editing, Add Caret Above and Add Caret Below are there, the mode off")
        let below = await pressAdd(t, above: false)
        report(below && t.shown == "one⏎t|wo⏎t|hree⏎four⏎" && t.carets.isOn, "⌃⇧↓ adds a caret on the line below and turns the mode on (\(t.shown))")
        report(t.model.multiLineCount == 2 && caretItem(titles[0])?.state == .on, "the status bar counts the lines, and the menu item is ticked")
        report(t.tab.container.gutter.caretLines == [1, 2], "both lines' numbers are marked")
        _ = await pressAdd(t, above: false)
        _ = await pressAdd(t, above: true)
        report(t.shown == "one⏎t|wo⏎t|hree⏎four⏎", "⌃⇧↑ after ⌃⇧↓ takes the newest away (\(t.shown))")
        _ = await pressAdd(t, above: true)
        report(t.shown == "one⏎t|wo⏎three⏎four⏎" && !t.carets.isOn && t.model.multiLineCount == nil,
               "with the last one gone the mode is off (\(t.shown))")
        _ = await pressAdd(t, above: true)
        _ = await pressAdd(t, above: true)
        report(t.shown == "o|ne⏎t|wo⏎three⏎four⏎", "⌃⇧↑ adds above, and stops at the first line (\(t.shown))")
        await t.key("\u{1b}", code: 53)
        // (Once more, with nothing left to leave: nothing raises.)
        await t.key("\u{1b}", code: 53)
        report(t.shown == "one⏎t|wo⏎three⏎four⏎" && !t.carets.isOn, "Escape goes back to the first caret (\(t.shown))")

        let on = await pressCaretKey(t, "m", code: 46, [.control, .command])
        report(on && t.carets.isOn && t.model.multiLineCount == 1 && t.carets.several == nil, "⌃⌘M turns the mode on with one caret")
        await t.arrow(NSDownArrowFunctionKey, .shift, times: 2)
        report(t.shown == "one⏎t|wo⏎t|hree⏎f|our⏎", "in the mode ⇧↓ adds carets (\(t.shown))")
        await t.arrow(NSUpArrowFunctionKey, .shift)
        report(t.shown == "one⏎t|wo⏎t|hree⏎four⏎", "and ⇧↑ takes the newest away (\(t.shown))")
        _ = await pressCaretKey(t, "m", code: 46, [.control, .command])
        report(!t.carets.isOn && t.carets.several == nil, "⌃⌘M again turns it off")
        await t.arrow(NSDownArrowFunctionKey, .shift)
        report(t.shown == "one⏎t[wo⏎t]hree⏎four⏎", "with the mode off ⇧↓ selects as before (\(t.shown))")
        _ = await pressCaretKey(t, "m", code: 46, [.control, .command])
        t.tv.setSelectedRange(NSRange(location: 0, length: 0))
        report(t.carets.isOn, "a mode turned on by ⌃⌘M stays on when the caret is put elsewhere")
        t.carets.leave()
    }

    // MARK: Typing, deleting and undo

    private static func caretTypingChecks(_ t: CaretTab) async {
        await t.start("one\ntwo\nsix\n", at: 3)
        t.carets.add(.below)
        t.carets.add(.below)
        await t.type("ab;")
        report(t.shown == "oneab;|⏎twoab;|⏎sixab;|⏎" && t.isSound, "typed letters come at every caret (\(t.shown))")
        await t.undo()
        report(t.shown == "one|⏎two|⏎six|⏎" && t.isSound, "one undo takes the typing back, at every caret, and the carets stay (\(t.shown))")
        report(t.tab.document.undoManager?.canUndo == false, "and there is nothing more to undo")
        await t.redo()
        report(t.shown == "oneab;|⏎twoab;|⏎sixab;|⏎", "redo types it again (\(t.shown))")
        await t.delete(times: 2)
        report(t.shown == "onea|⏎twoa|⏎sixa|⏎", "⌫ deletes at every caret (\(t.shown))")
        await t.undo()
        report(t.shown == "oneab;|⏎twoab;|⏎sixab;|⏎", "one undo takes the deleting back (\(t.shown))")
        await t.undo()
        await t.undo()
        report(t.shown == "one|⏎two|⏎six|⏎" && t.tab.document.undoManager?.canUndo == false,
               "undo stops at the start (\(t.shown))")

        await t.start("one\ntwo\nsix\n", at: 3)
        t.carets.add(.below)
        await t.type("a")
        await t.arrow(NSLeftArrowFunctionKey)
        await t.type("b")
        report(t.shown == "oneb|a⏎twob|a⏎six⏎", "← moves both and typing goes on there (\(t.shown))")
        await t.undo()
        report(t.shown == "one|a⏎two|a⏎six⏎", "a move ends the typing that one undo takes back (\(t.shown))")
        await t.undo()
        report(t.shown == "one|⏎two|⏎six⏎", "the next undo takes the rest (\(t.shown))")

        await t.start("one\ntwo\n", at: 3)
        t.carets.add(.below)
        await t.type("a")
        // (As a recovery copy, and then a save, leave it, with no file written.)
        t.tab.document.updateChangeCount(.changeAutosaved)
        let kept = !t.tab.document.hasUnautosavedChanges
        await t.type("c")
        report(kept && t.tab.document.hasUnautosavedChanges, "typing on after a recovery copy asks for another")
        await t.undo()
        t.tab.document.updateChangeCount(.changeCleared)
        await t.type("b")
        report(t.tab.document.isDocumentEdited, "typing after a save makes the document edited again")
        await t.undo()
        report(t.shown == "onea|⏎twoa|⏎", "and undo goes back to what was saved (\(t.shown))")
        report(!t.tab.document.isDocumentEdited, "which is not edited")
        await t.redo()
        report(t.shown == "oneab|⏎twoab|⏎" && t.tab.document.isDocumentEdited, "and edited again after redo (\(t.shown))")
        await t.start("one\ntwo\n", at: 3)
        t.carets.add(.below)
        t.tab.document.updateChangeCount(.changeCleared)
        await t.type("abc")
        let typed = t.tab.document.isDocumentEdited
        await t.undo()
        report(typed && t.shown == "one|⏎two|⏎" && !t.tab.document.isDocumentEdited, "a run of typing taken back leaves the document as saved (\(t.shown))")

        await t.start("one two\nsix ten\n", at: 7)
        t.carets.add(.below)
        await t.delete(.option)
        report(t.shown == "one |⏎six |⏎", "⌥⌫ deletes a word at both (\(t.shown))")
        await t.undo()
        await t.delete(.command)
        report(t.shown == "|⏎|⏎", "⌘⌫ deletes to the line's start at both (\(t.shown))")
        await t.undo()
        report(t.shown == "one two|⏎six ten|⏎", "undo puts the lines back (\(t.shown))")

        await t.start("one\ntwo\n", at: 1)
        t.carets.add(.below)
        await t.key("\u{F728}", code: 117, .function)
        report(t.shown == "o|e⏎t|o⏎", "⌦ deletes after both (\(t.shown))")
        await t.key("\r", code: 36)
        report(t.shown == "o⏎|e⏎t⏎|o⏎" && t.isSound, "Return breaks both lines (\(t.shown))")
        await t.key("\t", code: 48)
        report(t.shown == "o⏎    |e⏎t⏎    |o⏎", "Tab puts the file's indentation in at both (\(t.shown))")
        await t.undo()
        report(t.shown == "o|e⏎t|o⏎", "one undo takes the Return and the Tab back (\(t.shown))")

        // Carets that meet are one.
        await t.start("a\nb\n", at: 1)
        t.carets.add(.below)
        await t.delete(times: 2)
        report(t.shown == "|⏎" && t.carets.several == nil && !t.carets.isOn && t.isSound, "carets that meet become one (\(t.shown))")
        await t.undo()
        report(t.shown == "|⏎|⏎" && t.carets.isOn, "undo parts them again (\(t.shown))")
        await t.undo()
        report(t.shown == "a|⏎b|⏎" && t.carets.isOn, "and brings back what went before (\(t.shown))")
        t.carets.leave()
    }

    // MARK: Moving and selecting

    private static func caretMoveChecks(_ t: CaretTab) async {
        // The words are NSTextView's: the same places one caret goes to.
        let line = "let fooBar = obj.call(a_b, \"it's\")"
        for (arrow, name) in [(NSRightArrowFunctionKey, "⌥→"), (NSLeftArrowFunctionKey, "⌥←")] {
            let from = arrow == NSRightArrowFunctionKey ? 0 : line.utf16.count
            var alone: [Int] = [], together: [[Int]] = []
            await t.start(line + "\n" + line, at: from)
            for _ in 0..<5 { await t.arrow(arrow, .option); alone.append(t.tv.selectedRange().location) }
            await t.start(line + "\n" + line, at: from)
            t.carets.add(.below)
            for _ in 0..<5 {
                await t.arrow(arrow, .option)
                together.append(t.carets.several?.ordered.map(\.head) ?? [])
            }
            report(together == alone.map { [$0, $0 + line.utf16.count + 1] }, "\(name) goes by the same words as with one caret (\(alone), \(together))")
        }
        await t.start("one two\nsix\nten four\n", at: 7)
        t.carets.add(.below)
        t.carets.add(.below)
        report(t.shown == "one two|⏎six|⏎ten fou|r⏎", "a short line's caret is at its end, and the column comes back (\(t.shown))")
        await t.arrow(NSLeftArrowFunctionKey, .command)
        report(t.shown == "|one two⏎|six⏎|ten four⏎", "⌘← goes to the start of each line (\(t.shown))")
        await t.arrow(NSRightArrowFunctionKey, [.option, .shift])
        report(t.shown == "[one] two⏎[six]⏎[ten] four⏎" && t.carets.hasSelection, "⌥⇧→ selects a word on each (\(t.shown))")
        t.tv.uppercaseWord(nil)
        await settle(30)
        report(t.shown == "[ONE] two⏎[SIX]⏎[TEN] four⏎", "Make Upper Case does every selection (\(t.shown))")
        await t.undo()
        report(t.shown == "[one] two⏎[six]⏎[ten] four⏎", "undo has the selections back (\(t.shown))")
        await t.type("x")
        report(t.shown == "x| two⏎x|⏎x| four⏎", "typing replaces every selection (\(t.shown))")
        await t.undo()
        await t.arrow(NSRightArrowFunctionKey, .command)
        report(t.shown == "one two|⏎six|⏎ten four|⏎", "⌘→ goes to the end of each (\(t.shown))")
        await t.arrow(NSDownArrowFunctionKey)
        report(t.shown == "one two⏎six|⏎ten| four⏎|", "↓ moves them all down (\(t.shown))")
        t.carets.leave()
    }

    // MARK: Copy and paste

    private static func caretBoardChecks(_ t: CaretTab, _ board: NSPasteboard) async {
        await t.start("one a\ntwo b\nsix c\n", at: 0)
        t.carets.add(.below)
        t.carets.add(.below)
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        report(!t.tv.validateUserInterfaceItem(copy), "Copy is off with nothing selected")
        await t.arrow(NSRightArrowFunctionKey, .shift, times: 3)
        report(t.tv.validateUserInterfaceItem(copy), "and on with a selection on each line")
        t.tv.copy(nil)
        report(board.string(forType: .string) == "one\ntwo\nsix", "Copy joins the selections, a line each (\(board.string(forType: .string) ?? "nil"))")
        await t.arrow(NSRightArrowFunctionKey, .command)
        t.tv.paste(nil)
        await settle(30)
        report(t.shown == "one aone|⏎two btwo|⏎six csix|⏎", "Paste puts a line at each caret (\(t.shown))")
        await t.undo()
        board.clearContents()
        board.setString("1\n2", forType: .string)
        t.tv.paste(nil)
        await settle(30)
        report(t.shown == "one a1⏎2|⏎two b1⏎2|⏎six c1⏎2|⏎" && t.isSound, "any other text goes in whole at each (\(t.shown))")
        await t.undo()
        report(t.shown == "one a|⏎two b|⏎six c|⏎", "one undo takes a paste back (\(t.shown))")
        await t.arrow(NSLeftArrowFunctionKey, .shift)
        t.tv.cut(nil)
        await settle(30)
        report(t.shown == "one |⏎two |⏎six |⏎" && board.string(forType: .string) == "a\nb\nc", "Cut takes the selections out (\(t.shown))")
        t.carets.leave()
    }

    // MARK: Input methods

    private static func caretInputChecks(_ t: CaretTab) async {
        let nowhere = NSRange(location: NSNotFound, length: 0)
        await t.start("caf\nres\n", at: 3)
        t.carets.add(.below)
        // A dead key: the accent shows at the first caret, then the letter
        // comes everywhere.
        t.tv.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
        await settle(30)
        report(t.tv.string == "caf´\nres\n" && t.tv.hasMarkedText() && t.carets.several?.carets.count == 2,
               "a dead key shows its accent at the first caret (\(t.shown))")
        t.tv.insertText("é", replacementRange: nowhere)
        await settle(30)
        report(t.shown == "café|⏎resé|⏎" && !t.tv.hasMarkedText() && t.isSound, "and the letter comes at both (\(t.shown))")
        await t.undo()
        report(t.shown == "caf|⏎res|⏎" && t.isSound, "undo takes it back with no accent left (\(t.shown))")
        await t.redo()
        report(t.shown == "café|⏎resé|⏎", "redo puts it in again (\(t.shown))")

        // Composed over several keys, and given up.
        t.tv.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
        t.tv.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
        await settle(30)
        t.tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: nowhere)
        await settle(30)
        report(t.shown == "café|⏎resé|⏎" && t.isSound, "text composed and given up leaves nothing (\(t.shown))")
        t.tv.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
        t.tv.unmarkText()
        await settle(30)
        report(t.shown == "café日本|⏎resé日本|⏎" && t.isSound, "text composed and kept comes at both (\(t.shown))")

        // The accent menu of a key held down replaces the letter typed.
        await t.start("caf\nres\n", at: 3)
        t.carets.add(.below)
        await t.type("e")
        t.tv.insertText("è", replacementRange: NSRange(location: 3, length: 1))
        await settle(30)
        report(t.shown == "cafè|⏎resè|⏎" && t.isSound, "the accent menu replaces the letter at both (\(t.shown))")
        t.carets.leave()
    }

    // MARK: Back to one caret

    private static func caretLeaveChecks(_ t: CaretTab) async {
        func two() async {
            await t.start("one\ntwo\nsix\n", at: 1)
            t.carets.add(.below)
            await settle(60)
        }
        func click(_ offset: Int, _ modifiers: NSEvent.ModifierFlags = []) async {
            guard let visible = t.tv.visibleCharacters(), let rect = t.tv.rects(for: offset..<offset, near: visible).first else { return }
            let point = t.tv.convert(NSPoint(x: rect.minX, y: rect.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: t.tab.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
            if modifiers.isEmpty {
                // The button up waits in the queue for the press's tracking.
                NSApp.postEvent(up, atStart: false)
                t.tv.mouseDown(with: down)
            } else {
                // Through the window, which is what makes a ⌃-click a right one.
                t.tab.window?.sendEvent(down)
                t.tab.window?.sendEvent(up)
            }
            await settle(80)
        }
        await two()
        await click(9, [.control, .shift])
        report(t.shown == "o|ne⏎t|wo⏎s|ix⏎", "a ⌃⇧-click adds a caret (\(t.shown))")
        await click(5, [.control, .shift])
        report(t.shown == "o|ne⏎two⏎s|ix⏎", "and on a caret takes it away (\(t.shown))")
        await t.type("x")
        report(t.shown == "ox|ne⏎two⏎sx|ix⏎" && t.isSound, "carets apart type together (\(t.shown))")
        await t.undo()
        await click(6)
        report(t.shown == "one⏎tw|o⏎six⏎" && !t.carets.isOn, "a plain click leaves one caret, where it is (\(t.shown))")
        await two()
        await click(1)
        report(t.shown == "o|ne⏎two⏎six⏎" && !t.carets.isOn, "also a click on the first caret itself (\(t.shown))")

        await two()
        t.model.find.show()
        await settle(60)
        report(t.carets.several == nil && t.model.multiLineCount == nil, "the find bar leaves one caret")
        t.model.find.close()
        await settle(60)
        _ = t.tab.window?.makeFirstResponder(t.tv)
        await two()
        t.model.palette.open(with: ":")
        await settle(60)
        report(t.carets.several == nil, "so does Go to Line")
        t.model.palette.cancel()
        await settle(60)
        _ = t.tab.window?.makeFirstResponder(t.tv)
        await two()
        t.carets.end()
        report(t.shown == "o|ne⏎two⏎six⏎" && t.model.multiLineCount == nil, "and a click on the status bar's item")

        // Something else changes the text: the carets stay on theirs.
        await two()
        t.tv.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "// ")
        await settle(30)
        report(t.carets.several?.ordered.map(\.head) == [4, 8], "the carets follow a change from elsewhere (\(t.shown))")
        t.carets.leave()
    }

    // MARK: Whole lines

    private static func caretLineChecks(_ t: CaretTab) async {
        await t.start("if a {\n    one\n    two\n}\nif b {\n    x\n}\n", at: 14)
        t.carets.add(.below)
        t.tab.controller.shiftLines(right: true)
        await settle(30)
        report(t.shown == "if a {⏎        one|⏎        two|⏎}⏎if b {⏎    x⏎}⏎", "Shift Right moves every caret's line (\(t.shown))")
        t.tab.controller.shiftLines(right: false)
        await settle(30)
        report(t.shown == "if a {⏎    one|⏎    two|⏎}⏎if b {⏎    x⏎}⏎", "Shift Left moves them back (\(t.shown))")
        t.tab.controller.toggleComment()
        await settle(30)
        report(t.shown == "if a {⏎    // one|⏎    // two|⏎}⏎if b {⏎    x⏎}⏎" && t.isSound, "Toggle Comment comments every caret's line (\(t.shown))")
        await t.undo()
        report(t.shown == "if a {⏎    one|⏎    two|⏎}⏎if b {⏎    x⏎}⏎", "one undo takes it back (\(t.shown))")
        t.carets.leave()
    }

    // MARK: Drawing

    private static func caretDrawingChecks(_ t: CaretTab) async {
        await t.start("one\n\ttwo\nsix\n", at: 2)
        let was = t.tv.animation
        for mode in [EditorAnimation.full, .fades, .none] {
            t.tv.setAnimation(mode)
            t.carets.add(.below)
            t.carets.add(.below)
            await settle(250)
            let shown = t.carets.shown, main = t.tv.caretRect()
            report(shown.carets.count == 2 && shown.lines == 2 && main.map { $0.maxY <= (shown.carets.first?.minY ?? 0) + 1 } == true,
                   "two more carets and their lines are drawn, below the first (\(mode), \(shown.carets.map { "\(Int($0.minX)),\(Int($0.minY))" }))")
            await t.arrow(NSRightArrowFunctionKey, .shift)
            await settle(60)
            report(t.carets.shown.selections == 2 && t.carets.shown.carets.isEmpty, "selections are drawn in their place (\(mode))")
            t.carets.end()
            t.tv.setSelectedRange(NSRange(location: 2, length: 0))
            await settle(250)
            report(t.carets.shown.carets.isEmpty && t.carets.shown.lines == 0, "and nothing is left of them (\(mode))")
        }
        t.tv.setAnimation(was)
    }

    // MARK: Side by side, previews and large files

    private static func caretSplitChecks(_ a: CaretTab, _ b: CaretTab) async {
        guard let tabs = a.tab.window?.tabs else { report(false, "the multi-line test's window"); return }
        await a.start("one\ntwo\n", at: 1)
        await b.start("x\ny\n", at: 1)
        _ = tabs.openToSide(b.tab, source: .menu)
        await settle(300)
        tabs.focus(.left)
        await settle(60)
        a.carets.add(.below)
        tabs.focus(.right)
        await settle(60)
        report(tabs.isSplit && a.carets.several != nil && b.carets.several == nil && b.model.multiLineCount == nil,
               "each side of a split has its own carets (\(a.shown), \(b.shown))")
        b.carets.add(.below)
        await b.type("z")
        report(b.shown == "xz|⏎yz|⏎" && a.tv.string == "one\ntwo\n", "and types only its own (\(a.shown), \(b.shown))")
        b.tab.setTextPreview(true)
        await settle(300)
        report(b.carets.several == nil && !b.carets.isOn && caretItem(KiriCommands.addCaretBelowTitle)?.isEnabled == false
               && caretItem(KiriCommands.multiLineTitle)?.isEnabled == false, "a preview has no carets, and the menu items are off")
        b.tab.controller.addCaret(.below)
        b.tab.controller.toggleMultiLine()
        report(!b.carets.isOn, "nor can it be turned on there")
        b.tab.setTextPreview(false)
        await settle(200)
        tabs.closeSplit()
        a.carets.leave()
        b.carets.leave()
        show(a.tab.document)
        await settle(100)
        _ = a.tab.window?.makeFirstResponder(a.tv)
    }

    // MARK: What it costs

    private static func manyCaretsChecks(_ t: CaretTab) async {
        let lines = 1000
        await t.start(String(repeating: "let value = compute(first, second)\n", count: lines), at: 3)
        let clock = ContinuousClock()
        let adding = clock.measure { for _ in 1..<lines { t.carets.add(.below) } }
        await settle(100)
        var keys: [Duration] = []
        for c in "abcde" {
            keys.append(clock.measure { t.tv.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) })
            await settle(30)
        }
        keys.sort()
        report(t.carets.several?.carets.count == lines && t.tv.string.components(separatedBy: "letabcde value").count == lines + 1 && t.isSound,
               "\(lines) carets type on every line")
        print("SELFTEST info \(lines) carets: added in \(adding), a key \(keys[2]), at most \(keys[4])")
        await t.undo()
        report(!t.tv.string.contains("abcde"), "and undo takes it all back")
        t.carets.leave()
    }
}

#endif
