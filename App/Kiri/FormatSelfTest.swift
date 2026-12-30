#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriFormatTest YES` (and part of `-KiriBehaviorTest`): Format Document
/// in files of the test's own in the temporary folder. The menu item and its
/// key, one step of undo, the caret, a selection, the rules of the folder,
/// text that is wrong, JSON pasted into plain text, an edit while the
/// formatter works, and the line length of Markdown.
extension SelfTest {
    static func formatStage(_ window: NSWindow) async {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-format-test-\(getpid())")
        let prettier = base.appendingPathComponent("prettier")
        try? FileManager.default.createDirectory(at: prettier, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // (Nothing over the temporary folder has a say.)
        write("root = true\n[*.json]\nindent_style = space\nindent_size = 4\nend_of_line = crlf\n[wrap/*.md]\nmax_line_length = 20\n", to: base.appendingPathComponent(".editorconfig"))
        write("useTabs: true\nendOfLine: lf\n", to: prettier.appendingPathComponent(".prettierrc"))

        await formatDocumentChecks(base)
        await formatProblemChecks(base)
        await formatRuleChecks(base, prettier)
        await formatMarkdownChecks(base, prettier)
        window.orderFront(nil)
    }

    private static func write(_ text: String, to url: URL) { try? Data(text.utf8).write(to: url) }

    private static func formatWait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let clock = ContinuousClock(), start = clock.now
        while clock.now - start < .seconds(seconds) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    private static func openFormatTab(_ url: URL, _ text: String) async -> DocumentTab? {
        write(text, to: url)
        let doc: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
        }
        guard let doc else { return nil }
        _ = await formatWait { DocumentWindow.tab(of: doc)?.window != nil && isShowing(doc) }
        guard let tab = DocumentWindow.tab(of: doc) else { return nil }
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        await settle(60)
        return tab
    }

    private static func closeFormatTab(_ tab: DocumentTab) async {
        let doc = tab.document
        doc.updateChangeCount(.changeCleared)
        closeTab(of: doc)
        _ = await formatWait { !NSDocumentController.shared.documents.contains { $0 === doc } }
    }

    /// Formats, and waits until that is over.
    private static func format(_ tab: DocumentTab) async -> String {
        tab.controller.formatText()
        _ = await formatWait { tab.controller.formatting == nil }
        return tab.container.textView.string
    }

    private static func shown(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\t", with: "⇥") }

    // MARK: The command

    private static func formatDocumentChecks(_ base: URL) async {
        let text = "a:   1\nb:\n    - c:   2\n      d: [1,2]\n"
        guard let tab = await openFormatTab(base.appendingPathComponent("a.yaml"), text) else {
            report(false, "the format test's file opens")
            return
        }
        let tv = tab.container.textView
        if let window = tab.window, let main = NSApp.mainMenu, let menu = main.item(withTitle: "Format")?.submenu {
            FrontEditor.shared.selfTestMain(window)
            await settle(250)
            updateMenu(main)
            let item = menu.item(withTitle: EditorController.formatTitle)
            report(item?.isEnabled == true && item?.keyEquivalent == "j"
                   && item?.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == [.option, .command],
                   "Format ▸ Format Document is on for YAML, on ⌥⌘J (⌥⌘\(item?.keyEquivalent ?? "none"))")
            tab.model.language = .swift
            await settle(250)
            updateMenu(main)
            report(menu.item(withTitle: EditorController.formatTitle)?.isEnabled == false, "and off for Swift")
            tab.model.language = .yaml
            await settle(60)
        } else {
            report(false, "the Format menu")
        }

        // The caret before the d.
        tv.setSelectedRange(NSRange(location: (text as NSString).range(of: "d:").location, length: 0))
        let result = await format(tab)
        report(result == "a: 1\nb:\n  - c: 2\n    d: [1, 2]\n" && tab.document.text == result, "a YAML file is laid out again (\(shown(result)))")
        report(tv.selectedRange() == (result as NSString).range(of: "d:").prefix(0), "the caret stays at its letter (\(tv.selectedRange()))")
        // (No event from here: the document has to know by itself.)
        let isEdited = await formatWait(2) { tab.document.isDocumentEdited }
        report(isEdited && tv.undoManager?.undoActionName == EditorController.formatTitle,
               "it is an edit called Format Document (edited \(isEdited), \(tv.undoManager?.undoActionName ?? ""))")
        report(tab.controller.currentLineIndex == LineIndex(tv.string), "the line index agrees with the text")
        await settle(60)
        tv.undoManager?.undo()
        await settle(60)
        report(tv.string == text && tab.document.text == text, "one undo takes it all back (\(shown(tv.string)))")
        tv.undoManager?.redo()
        await settle(60)
        report(tv.string == result, "and redo brings it back")
        let steps = tab.document.undoManager?.undoActionName
        _ = await format(tab)
        report(tv.string == result && tab.document.undoManager?.undoActionName == steps && tab.model.formatProblem == nil,
               "a text that is in order gets no edit")

        // An edit while it works: nothing is put over it.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertText("x:    1\n", replacementRange: NSRange(location: 0, length: 0))
        tab.controller.formatText()
        tv.insertText("y:    1\n", replacementRange: NSRange(location: 0, length: 0))
        await settle(300)
        report(tv.string == "y:    1\nx:    1\n" + result && tab.controller.formatting == nil, "an edit ends a run that still works (\(shown(tv.string)))")

        // A selection: only its lines.
        tv.setSelectedRange(NSRange(location: 3, length: 2))
        let part = await format(tab)
        report(part == "y: 1\nx:    1\n" + result, "with a selection only its lines change (\(shown(part)))")
        await closeFormatTab(tab)
    }

    // MARK: Text that is wrong

    private static func formatProblemChecks(_ base: URL) async {
        let text = "{\n  \"a\": 1\n  \"b\": 2\n}\n"
        guard let tab = await openFormatTab(base.appendingPathComponent("wrong.json"), text) else {
            report(false, "the wrong JSON opens")
            return
        }
        let tv = tab.container.textView
        let result = await format(tab)
        let problem = tab.model.formatProblem
        report(result == text && !tab.document.isDocumentEdited && problem?.line == 3 && problem?.column == 3,
               "wrong JSON stays as it is, and the notice says where (\(problem?.text ?? "no notice"))")
        tab.controller.goTo(line: problem?.line ?? 1, column: problem?.column ?? 1)
        report(tv.selectedRange().location == (text as NSString).range(of: "\"b\"").location, "Go There goes there (\(tv.selectedRange()))")
        tv.insertText(" ", replacementRange: NSRange(location: 0, length: 0))
        report(tab.model.formatProblem == nil, "the notice goes with the next edit")
        await closeFormatTab(tab)

        guard let plain = await openFormatTab(base.appendingPathComponent("pasted.txt"), "[1,{\"a\":2}]") else {
            report(false, "the plain text opens")
            return
        }
        let pasted = await format(plain)
        report(pasted == "[\n  1,\n  {\n    \"a\": 2\n  }\n]" && plain.model.language == .json,
               "JSON in a plain text is formatted, and gets its language (\(shown(pasted)), \(plain.model.language.name))")
        await closeFormatTab(plain)
        guard let prose = await openFormatTab(base.appendingPathComponent("prose.txt"), "Some words.\n") else {
            report(false, "the prose opens")
            return
        }
        _ = await format(prose)
        report(prose.model.formatProblem != nil && prose.model.formatProblem?.line == nil && prose.container.textView.string == "Some words.\n",
               "other plain text stays, with a notice (\(prose.model.formatProblem?.text ?? "none"))")
        await closeFormatTab(prose)
    }

    // MARK: The rules of the folder

    private static func formatRuleChecks(_ base: URL, _ prettier: URL) async {
        let text = "{\n  \"a\": [{\"b\":1}]\n}\n"
        guard let file = await openFormatTab(base.appendingPathComponent("a.json"), text) else {
            report(false, "the file with an .editorconfig opens")
            return
        }
        let result = await format(file)
        report(result == "{\n    \"a\": [\n        {\n            \"b\": 1\n        }\n    ]\n}\n" && file.document.lineEnding == .crlf,
               ".editorconfig gives the indentation and the line endings (\(shown(result)), \(file.document.lineEnding.label))")
        await settle(60)
        file.document.undoManager?.undo()
        await settle(60)
        report(file.container.textView.string == text && file.document.lineEnding == .lf, "one undo takes both back (\(file.document.lineEnding.label))")
        await closeFormatTab(file)

        guard let other = await openFormatTab(prettier.appendingPathComponent("a.json"), text) else {
            report(false, "the file with a Prettier configuration opens")
            return
        }
        let tabs = await format(other)
        report(tabs == "{\n\t\"a\": [{ \"b\": 1 }]\n}\n" && other.document.lineEnding == .lf,
               "a Prettier configuration goes before it (\(shown(tabs)), \(other.document.lineEnding.label))")
        await closeFormatTab(other)
    }

    // MARK: Markdown

    private static func formatMarkdownChecks(_ base: URL, _ prettier: URL) async {
        let folder = base.appendingPathComponent("wrap")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = "# A heading that is longer than that\n\n> one two three four five six\n\n- one two three four five\n\n```\none two three four five six\n```\n"
        guard let tab = await openFormatTab(folder.appendingPathComponent("a.md"), text) else {
            report(false, "the Markdown file opens")
            return
        }
        let tv = tab.container.textView
        // The caret in the list, after a quote that gets one more ">".
        tv.setSelectedRange(NSRange(location: (text as NSString).range(of: "five\n\n```").location, length: 0))
        let wrapped = "# A heading that is longer than that\n\n> one two three four\n> five six\n\n- one two three four\n  five\n\n```\none two three four five six\n```\n"
        let result = await format(tab)
        report(result == wrapped && tab.document.text == wrapped, "Markdown gets lines of max_line_length (\(shown(result)))")
        report(tv.selectedRange() == (result as NSString).range(of: "five\n\n```").prefix(0), "the caret stays at its word (\(tv.selectedRange()))")
        await settle(60)
        tv.undoManager?.undo()
        await settle(60)
        report(tv.string == text, "one undo takes it back")
        tv.setSelectedRange((text as NSString).range(of: "two three four five\n\n```"))
        let part = await format(tab)
        report(part == text.replacingOccurrences(of: "- one two three four five", with: "- one two three four\n  five"),
               "with a selection only its paragraph changes (\(shown(part)))")
        await closeFormatTab(tab)

        guard let other = await openFormatTab(prettier.appendingPathComponent("a.md"), "one\ntwo\n") else {
            report(false, "the Markdown file without a line length opens")
            return
        }
        let same = await format(other)
        report(same == "one\ntwo\n" && other.model.formatProblem?.text.contains("max_line_length") == true,
               "without a line length it stays, with a notice (\(other.model.formatProblem?.text ?? "none"))")
        await closeFormatTab(other)
    }
}

private extension NSRange {
    func prefix(_ length: Int) -> NSRange { NSRange(location: location, length: length) }
}
#endif
