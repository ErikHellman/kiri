#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriIndentTest YES` (and part of `-KiriBehaviorTest`): what a file
/// indents with and the keys that use it, in files of the test's own in the
/// temporary folder. Tab, ⇧Tab and ⌥Tab through the event loop, with one
/// caret, a selection and several carets; an .editorconfig, also one that
/// changes; the language's own; one picked in the status bar; and the
/// setting. Nothing is written to the saved preferences.
extension SelfTest {
    static func indentStage(_ window: NSWindow) async {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-indent-test-\(getpid())")
        let configured = base.appendingPathComponent("configured")
        try? FileManager.default.createDirectory(at: configured, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // (Nothing over the temporary folder has a say.)
        write("root = true\n", to: base.appendingPathComponent(".editorconfig"))
        write("[*.swift]\nindent_style = space\nindent_size = 3\n", to: configured.appendingPathComponent(".editorconfig"))
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []

        await indentKeyChecks(base)
        await indentSourceChecks(base, configured)

        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore,
               "the indentation writes nothing to the saved preferences")
        window.orderFront(nil)
    }

    private static func write(_ text: String, to url: URL) { try? Data(text.utf8).write(to: url) }

    private static func indentWait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let clock = ContinuousClock(), start = clock.now
        while clock.now - start < .seconds(seconds) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    private static func openIndentTab(_ url: URL, _ text: String) async -> DocumentTab? {
        write(text, to: url)
        let doc: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
        }
        guard let doc else { return nil }
        _ = await indentWait { DocumentWindow.tab(of: doc)?.window != nil && isShowing(doc) }
        guard let tab = DocumentWindow.tab(of: doc) else { return nil }
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        await settle(60)
        return tab
    }

    private static func closeIndentTab(_ tab: DocumentTab) async {
        let doc = tab.document
        doc.updateChangeCount(.changeCleared)
        closeTab(of: doc)
        _ = await indentWait { !NSDocumentController.shared.documents.contains { $0 === doc } }
    }

    /// Tab with these modifiers through the event loop, as pressed.
    private static func pressTab(_ tab: DocumentTab, _ modifiers: NSEvent.ModifierFlags = []) async {
        let characters = modifiers.contains(.shift) ? "\u{19}" : "\t"
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tab.window?.windowNumber ?? 0,
                                        context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                        isARepeat: false, keyCode: 48) {
                NSApp.postEvent(e, atStart: false)
            }
        }
        await settle(40)
    }

    // MARK: The keys

    private static func indentKeyChecks(_ base: URL) async {
        let text = "if a {\n    one\n    two\n}\n"
        guard let tab = await openIndentTab(base.appendingPathComponent("keys.swift"), text) else {
            report(false, "the indentation test's file opens")
            return
        }
        let tv = tab.container.textView
        func shown() -> String { tv.string.replacingOccurrences(of: "\n", with: "⏎") }
        func select(_ location: Int, _ length: Int = 0) { tv.setSelectedRange(NSRange(location: location, length: length)) }
        func undo() async { tab.document.undoManager?.undo(); await settle(30) }

        select(13)
        await pressTab(tab, .shift)
        report(shown() == "if a {⏎one⏎    two⏎}⏎" && tv.selectedRange() == NSRange(location: 9, length: 0),
               "⇧Tab takes a level off the caret's line, and the caret stays on its text (\(shown()), \(tv.selectedRange()))")
        await pressTab(tab, .shift)
        report(shown() == "if a {⏎one⏎    two⏎}⏎", "with none left it does nothing (\(shown()))")
        await undo()
        report(tv.string == text, "one undo puts it back (\(shown()))")

        select(8, 10)
        await pressTab(tab)
        report(shown() == "if a {⏎        one⏎        two⏎}⏎", "Tab indents the lines a selection reaches over (\(shown()))")
        await pressTab(tab, .shift)
        report(shown() == "if a {⏎    one⏎    two⏎}⏎", "⇧Tab takes that one level off each of them (\(shown()))")
        await pressTab(tab, .shift)
        report(shown() == "if a {⏎one⏎two⏎}⏎", "and the next one after it (\(shown()))")
        await undo()
        await undo()
        await undo()
        report(tv.string == text, "each was a step of undo (\(shown()))")

        // One whole line stays selected, and goes on being indented.
        select(7, 7)
        await pressTab(tab)
        await pressTab(tab)
        report(shown() == "if a {⏎            one⏎    two⏎}⏎", "Tab on a whole selected line indents it, twice (\(shown()))")
        await undo()
        await undo()

        select(12)
        await pressTab(tab)
        report(shown() == "if a {⏎    o   ne⏎    two⏎}⏎" && tv.selectedRange().location == 15,
               "Tab in a line types the spaces to the next level (\(shown()))")
        await undo()
        await pressTab(tab, .option)
        report(shown() == "if a {⏎    o\tne⏎    two⏎}⏎", "⌥Tab types a tab character (\(shown()))")
        await undo()
        report(tv.string == text, "undo takes them back (\(shown()))")

        select(11)
        tv.carets.add(.below)
        await pressTab(tab, .shift)
        report(shown() == "if a {⏎one⏎two⏎}⏎" && tv.carets.several?.carets.count == 2, "⇧Tab at two carets (\(shown()))")
        await pressTab(tab)
        report(shown() == "if a {⏎    one⏎    two⏎}⏎" && tv.carets.several?.carets.count == 2, "and Tab puts it back (\(shown()))")
        report(tab.controller.currentLineIndex == LineIndex(tv.string), "the line index agrees with the text")
        tv.carets.leave()
        await closeIndentTab(tab)
    }

    // MARK: Where it comes from

    private static func indentSourceChecks(_ base: URL, _ configured: URL) async {
        guard let plain = await openIndentTab(base.appendingPathComponent("flat.swift"), "let a = 1\n") else {
            report(false, "the flat file opens")
            return
        }
        report(plain.model.indentation.style == .spaces(4) && plain.model.indentation.detected == nil,
               "a Swift file with no indented line has 4 spaces (\(plain.model.indentation.style.label))")
        // Read again at the key, not a pause after the last one.
        let tv = plain.container.textView
        tv.insertText("a\n\tb\n", replacementRange: NSRange(location: 0, length: 0))
        report(plain.controller.indent == .tabs, "the text decides as soon as it shows one (\(plain.controller.indent.label))")
        plain.model.indentation.picked = .spaces(2)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        await pressTab(plain)
        report(tv.string.hasPrefix("  a\n") && plain.model.indentation.source == "picked for this tab",
               "one picked in the status bar goes before it (\(tv.string.prefix(4).debugDescription))")
        await closeIndentTab(plain)

        guard let file = await openIndentTab(configured.appendingPathComponent("a.swift"), "if a {\n    b\n}\n") else {
            report(false, "the file with an .editorconfig opens")
            return
        }
        var read = await indentWait { file.model.indentation.style == .spaces(3) }
        report(read && file.model.indentation.source == "from .editorconfig",
               "an .editorconfig goes before the text (\(file.model.indentation.style.label), \(file.model.indentation.source))")
        write("[*]\nindent_style = tab\n", to: configured.appendingPathComponent(".editorconfig"))
        _ = file.window?.makeFirstResponder(nil)
        _ = file.window?.makeFirstResponder(file.container.textView)
        read = await indentWait { file.model.indentation.style == .tabs }
        report(read, "a change to it counts when the editor gets the keyboard again (\(file.model.indentation.style.label))")
        await closeIndentTab(file)

        // The setting, among the launch's arguments.
        let before = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.indentKey]
        setArgument(Prefs.indentKey, plist: 2)
        guard let text = await openIndentTab(base.appendingPathComponent("flat.txt"), "one\n") else {
            report(false, "the plain text opens")
            return
        }
        report(text.model.indentation.style == .spaces(2) && text.model.indentation.source == "from Settings",
               "plain text with no indented line goes by the setting (\(text.model.indentation.style.label))")
        setArgument(Prefs.indentKey, plist: before)
        await closeIndentTab(text)
    }
}
#endif
