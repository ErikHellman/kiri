#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriMarkdownEditingTest YES` (and part of `-KiriBehaviorTest`): what the
/// keys do in the lists and quotes of a Markdown file (`MarkdownEditing`), in
/// files of the test's own in the temporary folder. Return, ⌥Return, Tab,
/// ⇧Tab and Backspace through the event loop, with one caret and several;
/// undo; a pasted address, on the test's own pasteboard; a file that is no
/// Markdown; Bold and Italic, with their keys; the setting, among the
/// launch's arguments; and what Return costs in a long text. Nothing is
/// written to the saved preferences.
extension SelfTest {
    /// A tab of the test's: `|` in a text is a caret, `[` and `]` are
    /// around a selection where `select` is used.
    private struct MarkdownTab {
        let tab: DocumentTab
        var tv: KiriTextView { tab.container.textView }

        /// The text with the carets in it, on one line.
        var shown: String {
            let carets = tv.carets.several?.ordered.map(\.range.upperBound) ?? [NSMaxRange(tv.selectedRange())]
            let text = NSMutableString(string: tv.string)
            for caret in carets.reversed() { text.insert("|", at: caret) }
            return text.replacingOccurrences(of: "\n", with: "⏎")
        }

        /// The text all new, with a caret at each `|`.
        func start(_ marked: String) async {
            tv.carets.leave()
            let parts = marked.components(separatedBy: "|")
            tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
            tv.insertText(parts.joined(), replacementRange: NSRange(location: NSNotFound, length: 0))
            tv.breakUndoCoalescing()
            var at = 0
            for (n, part) in parts.dropLast().enumerated() {
                at += part.utf16.count
                if n == 0 { tv.setSelectedRange(NSRange(location: at, length: 0)) } else { tv.carets.toggle(at: at) }
            }
            await settle(30)
            tab.document.undoManager?.removeAllActions()
        }

        func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tab.window?.windowNumber ?? 0,
                                            context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: false, keyCode: code) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            await settle(30)
        }
        func enter(_ modifiers: NSEvent.ModifierFlags = []) async { await key("\r", code: 36, modifiers) }
        func press(tab modifiers: NSEvent.ModifierFlags = []) async { await key(modifiers.contains(.shift) ? "\u{19}" : "\t", code: 48, modifiers) }
        func backspace() async { await key("\u{7f}", code: 51) }
        func undo() async { tab.document.undoManager?.undo(); await settle(30) }
        func redo() async { tab.document.undoManager?.redo(); await settle(30) }

        /// The line index and the document agree with the text.
        var isSound: Bool { tab.controller.currentLineIndex == LineIndex(tv.string) && tab.document.text == tv.string }
    }

    static func markdownEditingStage(_ window: NSWindow) async {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-markdown-editing-test-\(getpid())")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try? Data("root = true\n[*]\nindent_style = space\nindent_size = 2\n".utf8).write(to: base.appendingPathComponent(".editorconfig"))
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []
        let board = NSPasteboard(name: NSPasteboard.Name("kiri-markdown-editing-test-\(getpid())"))
        defer { board.releaseGlobally() }
        let setting = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.smartMarkdownKey]
        setArgument(Prefs.smartMarkdownKey, plist: true)
        defer { setArgument(Prefs.smartMarkdownKey, plist: setting) }

        guard let t = await openMarkdownTab(base.appendingPathComponent("list.md")) else {
            report(false, "the Markdown editing test's file opens")
            return
        }
        t.tv.carets.board = board
        await markdownReturnChecks(t)
        await markdownLevelChecks(t)
        await markdownLinkChecks(t, board)
        await markdownCaretChecks(t)
        await markdownEmphasisChecks(t)
        await markdownOffChecks(t)
        await markdownCostChecks(t)
        await closeMarkdownTab(t)

        if let plain = await openMarkdownTab(base.appendingPathComponent("list.txt")) {
            await plain.start("- a|")
            await plain.enter()
            report(plain.shown == "- a⏎|", "in a file that is no Markdown, Return is a line break (\(plain.shown))")
            await plain.start("wo|rd")
            await emphasisKey(plain, "b", code: 11)
            report(plain.shown == "wo|rd" && emphasisItem(KiriCommands.boldTitle)?.isEnabled == false,
                   "and Format ▸ Bold is off (\(plain.shown))")
            await closeMarkdownTab(plain)
        } else {
            report(false, "the plain text opens")
        }
        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore,
               "Markdown editing writes nothing to the saved preferences")
        window.orderFront(nil)
    }

    private static func markdownWait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let clock = ContinuousClock(), start = clock.now
        while clock.now - start < .seconds(seconds) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    private static func openMarkdownTab(_ url: URL) async -> MarkdownTab? {
        try? Data("Text\n".utf8).write(to: url)
        let doc: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
        }
        guard let doc else { return nil }
        _ = await markdownWait { DocumentWindow.tab(of: doc)?.window != nil && isShowing(doc) }
        guard let tab = DocumentWindow.tab(of: doc) else { return nil }
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        _ = await markdownWait { tab.model.indentation.style == .spaces(2) }
        await settle(60)
        return MarkdownTab(tab: tab)
    }

    private static func closeMarkdownTab(_ t: MarkdownTab) async {
        let doc = t.tab.document
        doc.updateChangeCount(.changeCleared)
        closeTab(of: doc)
        _ = await markdownWait { !NSDocumentController.shared.documents.contains { $0 === doc } }
    }

    // MARK: Return

    private static func markdownReturnChecks(_ t: MarkdownTab) async {
        await t.start("- one|")
        await t.enter()
        report(t.shown == "- one⏎- |" && t.isSound, "Return goes on with a list (\(t.shown))")
        await t.key("t", code: 17)
        await t.key("w", code: 13)
        await t.undo()
        report(t.shown == "- one|", "one undo takes the item and its text away (\(t.shown))")
        await t.redo()
        report(t.tv.string == "- one\n- tw" && t.isSound, "and redo brings it back (\(t.shown))")

        for (before, after, what) in [
            ("* a|", "* a⏎* |", "a list with *"),
            ("9. a|", "9. a⏎10. |", "a numbered list"),
            ("- [x] a|", "- [x] a⏎- [ ] |", "a task list, with an open task"),
            ("> a|", "> a⏎> |", "a quote"),
            ("- one| two", "- one⏎- |two", "the text after the caret, as the next item"),
            ("- a⏎- |⏎b", "- a⏎|⏎b", "no more at an item with no text"),
            ("- a⏎  - |", "- a⏎- |", "the list around, from a nested item with no text"),
            ("> |", "|", "no more at a quote with no text"),
            ("```⏎- a|", "```⏎- a⏎|", "only a line break, in code"),
            ("-| a", "-⏎| a", "only a line break, in front of the text"),
        ] {
            await t.start(before.replacingOccurrences(of: "⏎", with: "\n"))
            await t.enter()
            report(t.shown == after && t.isSound, "Return: \(what) (\(t.shown))")
            await t.undo()
            report(t.tv.string == before.replacingOccurrences(of: "⏎", with: "\n").replacingOccurrences(of: "|", with: ""),
                   "one undo puts it back (\(t.shown))")
        }

        await t.start("- a|")
        await t.enter(.option)
        report(t.shown == "- a⏎|", "⌥Return is a line break in a list too (\(t.shown))")
        await t.start("- a|")
        await t.enter(.shift)
        print("SELFTEST info ⇧Return: \(t.shown)")

        // Composed text is the input method's.
        await t.start("- |")
        let nowhere = NSRange(location: NSNotFound, length: 0)
        t.tv.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
        report(t.tab.controller.markdown == nil, "while an input method composes, the keys are its own")
        t.tv.insertText("に", replacementRange: nowhere)
        report(t.shown == "- に|" && t.tab.controller.markdown != nil, "and after that they know the list again (\(t.shown))")
    }

    // MARK: Tab and Backspace

    private static func markdownLevelChecks(_ t: MarkdownTab) async {
        await t.start("- a\n- |")
        await t.press(tab: [])
        report(t.shown == "- a⏎  - |" && t.isSound, "Tab nests an item with no text (\(t.shown))")
        await t.press(tab: [])
        report(t.shown == "- a⏎  - |", "and no deeper than the item before it takes (\(t.shown))")
        await t.press(tab: .shift)
        report(t.shown == "- a⏎- |", "⇧Tab takes it out again (\(t.shown))")
        await t.undo()
        await t.undo()
        report(t.shown == "- a⏎- |" && t.isSound, "each is a step of undo (\(t.shown))")

        await t.start("1. a\n2. |")
        await t.press(tab: [])
        report(t.shown == "1. a⏎   1. |", "in a numbered list it goes under the text (\(t.shown))")
        await t.press(tab: .shift)
        report(t.shown == "1. a⏎2. |", "and gets its number back (\(t.shown))")

        await t.start("- a|")
        await t.press(tab: [])
        report(t.shown == "- a |", "Tab in text types the indentation (\(t.shown))")
        await t.press(tab: .option)
        report(t.shown == "- a \t|", "⌥Tab types a tab (\(t.shown))")
        await t.start("  - a|")
        await t.press(tab: .shift)
        report(t.shown == "- a|", "⇧Tab in text moves the line (\(t.shown))")

        await t.start("- a\n- [ ] |")
        await t.backspace()
        report(t.shown == "- a⏎|" && t.isSound, "Backspace takes a marker away whole (\(t.shown))")
        await t.undo()
        report(t.tv.string == "- a\n- [ ] ", "and undo puts it back (\(t.shown))")
        await t.start("- ab|")
        await t.backspace()
        report(t.shown == "- a|", "in text it deletes a character (\(t.shown))")
    }

    // MARK: Links

    private static func markdownLinkChecks(_ t: MarkdownTab, _ board: NSPasteboard) async {
        func paste(_ text: String) async {
            board.clearContents()
            board.setString(text, forType: .string)
            t.tv.paste(nil)
            await settle(30)
        }
        await t.start("See the site now|")
        t.tv.setSelectedRange(NSRange(location: 4, length: 8))
        await paste("https://kiri.hellsoft.se")
        report(t.shown == "See [the site](https://kiri.hellsoft.se)| now" && t.isSound, "an address pasted on text makes a link (\(t.shown))")
        report(t.tab.document.undoManager?.undoActionName == "Paste", "it is a paste to undo (\(t.tab.document.undoManager?.undoActionName ?? "none"))")
        await t.undo()
        report(t.tv.string == "See the site now", "and undo puts the text back (\(t.shown))")
        // (Without a link the paste is NSTextView's, from the pasteboard of
        // everyone. So here only what is asked before that.)
        for text in ["no address", "https://a.se https://b.se"] {
            board.clearContents()
            board.setString(text, forType: .string)
            t.tv.setSelectedRange(NSRange(location: 4, length: 8))
            report(!t.tab.controller.pasteLink(), "“\(text)” makes no link")
        }
        board.clearContents()
        board.setString("https://kiri.hellsoft.se", forType: .string)
        t.tv.setSelectedRange(NSRange(location: 4, length: 0))
        report(!t.tab.controller.pasteLink(), "nor does an address with nothing selected")
    }

    // MARK: Several carets

    private static func markdownCaretChecks(_ t: MarkdownTab) async {
        await t.start("- a|\n1. b|\ntext|")
        await t.enter()
        report(t.shown == "- a⏎- |⏎1. b⏎2. |⏎text⏎|" && t.isSound, "Return at each caret goes on with its list (\(t.shown))")
        await t.undo()
        report(t.shown == "- a|⏎1. b|⏎text|", "one undo for all of them (\(t.shown))")
        await t.enter(.option)
        report(t.shown == "- a⏎|⏎1. b⏎|⏎text⏎|", "⌥Return is a line break at each (\(t.shown))")

        await t.start("- a\n- |\n\ntext\n\n- b\n- |")
        await t.press(tab: [])
        report(t.shown == "- a⏎  - |⏎⏎text⏎⏎- b⏎  - |" && t.isSound, "Tab nests each (\(t.shown))")
        await t.press(tab: .shift)
        report(t.shown == "- a⏎- |⏎⏎text⏎⏎- b⏎- |", "and ⇧Tab takes them out (\(t.shown))")
        await t.backspace()
        report(t.shown == "- a⏎|⏎⏎text⏎⏎- b⏎|" && t.isSound, "Backspace takes each marker away (\(t.shown))")
        t.tv.carets.leave()
    }

    // MARK: Bold and italic

    private static func emphasisItem(_ title: String) -> NSMenuItem? {
        guard let main = NSApp.mainMenu else { return nil }
        updateMenu(main)
        return main.item(withTitle: "Format")?.submenu?.item(withTitle: title)
    }

    /// ⌘B or ⌘I, through the menu bar as a key press goes.
    @discardableResult
    private static func emphasisKey(_ t: MarkdownTab, _ character: String, code: UInt16) async -> Bool {
        guard let main = NSApp.mainMenu, let window = t.tab.window else { return false }
        FrontEditor.shared.selfTestMain(window)
        await settle(60)
        updateMenu(main)
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: character,
                                       charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) else { return false }
        let handled = main.performKeyEquivalent(with: e)
        await settle(60)
        return handled
    }

    private static func markdownEmphasisChecks(_ t: MarkdownTab) async {
        func bold() async { await emphasisKey(t, "b", code: 11) }
        func italic() async { await emphasisKey(t, "i", code: 34) }
        func selected() -> String { (t.tv.string as NSString).substring(with: t.tv.selectedRange()) }
        func undoName() -> String { t.tab.document.undoManager?.undoActionName ?? "none" }

        await t.start("one two| three")
        let handled = await emphasisKey(t, "b", code: 11)
        for (title, key) in [(KiriCommands.boldTitle, "b"), (KiriCommands.italicTitle, "i")] {
            let item = emphasisItem(title)
            report(item?.isEnabled == true && item?.keyEquivalent == key && item?.keyEquivalentModifierMask == .command,
                   "Format ▸ \(title) is on for a Markdown text, on ⌘\(key.uppercased()) (⌘\(item?.keyEquivalent ?? "none"))")
        }
        report(handled && t.shown == "one **two|** three" && t.isSound, "⌘B makes the word of the caret bold (\(t.shown))")
        report(undoName() == "Bold", "it is called Bold in the Edit menu (\(undoName()))")
        await italic()
        report(t.shown == "one ***two|*** three" && undoName() == "Italic", "⌘I makes it italic too (\(t.shown), \(undoName()))")
        await bold()
        report(t.shown == "one *two|* three", "⌘B takes only its own marks away (\(t.shown))")
        await t.undo()
        await t.undo()
        await t.undo()
        report(t.tv.string == "one two three" && t.isSound, "each press is one undo (\(t.shown))")
        await t.redo()
        report(t.tv.string == "one **two** three" && t.isSound, "and redo brings it back (\(t.shown))")

        await t.start("one two three|")
        t.tv.setSelectedRange(NSRange(location: 3, length: 5))
        await bold()
        report(t.tv.string == "one **two** three" && selected() == "two", "a selection stays selected, its spaces outside (\(t.shown), “\(selected())”)")
        await bold()
        report(t.tv.string == "one two three" && selected() == "two", "the same key again takes the marks away (\(t.shown), “\(selected())”)")

        await t.start("a |")
        await bold()
        report(t.shown == "a **|**", "in no word both marks come, with the caret between them (\(t.shown))")
        await t.key("x", code: 7)
        await t.key("y", code: 16)
        report(t.shown == "a **xy|**", "and what is typed goes there (\(t.shown))")
        await t.undo()
        report(t.tv.string == "a ****", "the typing is an undo of its own (\(t.shown))")
        await t.start("a |")
        await italic()
        await italic()
        report(t.shown == "a |", "the same key again takes the pair away (\(t.shown))")

        let list = "- one\n\n> two\n# three"
        await t.start(list + "|")
        t.tv.setSelectedRange(NSRange(location: 0, length: (list as NSString).length))
        await bold()
        report(t.tv.string == "- **one**\n\n> **two**\n# **three**" && t.isSound, "each line gets its own marks (\(t.shown))")
        await t.undo()
        report(t.tv.string == list && t.isSound, "as one undo (\(t.shown))")

        await t.start("`co|de` text")
        let couldUndo = t.tab.document.undoManager?.canUndo
        await bold()
        report(t.shown == "`co|de` text" && t.tab.document.undoManager?.canUndo == couldUndo, "in code nothing changes (\(t.shown))")

        await t.start("- o|ne\n- **tw|o**")
        await bold()
        report(t.shown == "- **o|ne**⏎- tw|o" && t.isSound, "with several carets each has its word (\(t.shown))")
        await t.undo()
        report(t.shown == "- o|ne⏎- **tw|o**" && t.isSound, "as one undo, with the carets (\(t.shown))")
        t.tv.carets.leave()

        // Smart Markdown is about keys that also do something else.
        setArgument(Prefs.smartMarkdownKey, plist: false)
        await t.start("wo|rd")
        await italic()
        report(t.shown == "*wo|rd*", "with Smart Markdown off, ⌘I works too (\(t.shown))")
        setArgument(Prefs.smartMarkdownKey, plist: true)

        t.tab.setTextPreview(true)
        await settle(400)
        report(emphasisItem(KiriCommands.boldTitle)?.isEnabled == false, "while only the preview shows, Bold is off")
        t.tab.setTextPreview(false)
        await settle(400)
        _ = t.tab.window?.makeFirstResponder(t.tv)
        report(emphasisItem(KiriCommands.boldTitle)?.isEnabled == true, "and on again with the text")
    }

    // MARK: The setting

    private static func markdownOffChecks(_ t: MarkdownTab) async {
        setArgument(Prefs.smartMarkdownKey, plist: false)
        await t.start("- a|")
        await t.enter()
        report(t.shown == "- a⏎|", "with the setting off, Return is a line break (\(t.shown))")
        await t.start("- a\n- |")
        await t.backspace()
        report(t.shown == "- a⏎-|", "and Backspace deletes a character (\(t.shown))")
        await t.press(tab: [])
        report(t.shown == "- a⏎- |", "and Tab types the indentation (\(t.shown))")
        setArgument(Prefs.smartMarkdownKey, plist: true)
    }

    // MARK: What it costs

    /// Return in a list at the end of a text as long as code is looked for in,
    /// with the setting on and off.
    private static func markdownCostChecks(_ t: MarkdownTab) async {
        let block = "## Heading\n\nSome text as long as a line in a README often is, with *some* words.\n\n- one item\n\n```swift\nlet a = 1\n```\n\n"
        let clock = ContinuousClock()
        for length in [30_000, MarkdownEditing.codeLimit - 10_000] {
            var medians: [Bool: Duration] = [:]
            var asked: [Duration] = []
            for on in [true, false] {
                setArgument(Prefs.smartMarkdownKey, plist: on)
                await t.start(String(repeating: block, count: length / block.utf16.count) + "- last|")
                await settle(500)
                var keys: [Duration] = []
                for _ in 0..<15 {
                    if on {
                        let range = t.tv.selectedRange()
                        asked.append(clock.measure { _ = t.tab.controller.markdown?.newline(replacing: range.location..<range.location) })
                    }
                    keys.append(clock.measure { t.tv.insertNewline(nil) })
                    t.tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                    await settle(30)
                }
                medians[on] = keys.sorted()[7]
            }
            asked.sort()
            print("SELFTEST info Return in \(length) characters: \(medians[true] ?? .zero), with the setting off \(medians[false] ?? .zero); "
                + "the list alone \(asked[7]), at most \(asked[14])")
            report(asked[7] < .milliseconds(5), "what Return asks of \(length) characters is no wait (\(asked[7]))")
        }
        setArgument(Prefs.smartMarkdownKey, plist: true)
        await t.start("|")
    }
}
#endif
