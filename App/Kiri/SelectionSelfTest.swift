#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriSelectionTest YES` (and, without the times, part of
/// `-KiriBehaviorTest`): Expand Selection and Shrink Selection
/// (`EditorSelection`), in files of the test's own in the temporary folder.
/// The menu items and their keys; the steps in Markdown, code, data files,
/// plain text and a file without a grammar, and the same way back; what ends
/// the steps; several carets; an edit just made; folded lines; the borders of
/// a text; and how long a press takes in large files.
extension SelfTest {
    /// A tab with a text of the test's own. In its texts `|` is the caret.
    private struct SelectionTab {
        let tab: DocumentTab
        var tv: KiriTextView { tab.container.textView }
        var controller: EditorController { tab.controller }
        var text: NSString { tv.string as NSString }

        var selected: String { text.substring(with: tv.selectedRange()) }
        var place: NSRange { tv.selectedRange() }

        func caret(at offset: Int) { tv.setSelectedRange(NSRange(location: offset, length: 0)) }

        /// The caret `offset` units after the start of `needle`.
        func caret(in needle: String, _ offset: Int = 1) {
            let found = text.range(of: needle)
            if found.location == NSNotFound { return report(false, "\(needle) is in the text") }
            caret(at: found.location + offset)
        }

        /// No parse is on its way.
        func parsed() async {
            for _ in 0..<500 where controller.syntax?.isParsing == true { await settle(20) }
        }

        /// Expand until nothing changes, and what each step selected.
        func expandAll() -> [String] {
            var steps: [String] = []
            for _ in 0..<60 {
                let before = place
                controller.expandSelection()
                if place == before { break }
                steps.append(selected)
            }
            return steps
        }

        /// Shrink until nothing changes.
        func shrinkAll() -> [String] {
            var steps: [String] = []
            for _ in 0..<60 {
                let before = place
                controller.shrinkSelection()
                if place == before { break }
                steps.append(selected)
            }
            return steps
        }

        /// ⌃⌘→ or ⌃⌘←, through the menu bar as a key press goes. False when
        /// no menu item took it.
        @discardableResult func key(expand: Bool) async -> Bool {
            guard let main = NSApp.mainMenu else { return false }
            FrontEditor.shared.selfTestMain(tab.window)
            updateMenu(main)
            guard let event = event(expand ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey, code: expand ? 124 : 123, [.control, .command])
            else { return false }
            let handled = main.performKeyEquivalent(with: event)
            // (What the window does with a key that the menu bar leaves.)
            if !handled { tv.keyDown(with: event) }
            await settle(60)
            return handled
        }

        func event(_ key: Int, code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> NSEvent? {
            let character = UnicodeScalar(key).map { String(Character($0)) } ?? ""
            return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers.union([.numericPad, .function]),
                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tab.window?.windowNumber ?? 0,
                                    context: nil, characters: character, charactersIgnoringModifiers: character,
                                    isARepeat: false, keyCode: code)
        }
    }

    private static func openSelectionTab(_ folder: URL, _ name: String, _ text: String) async -> SelectionTab? {
        guard let tab = await openLongText(text, name, in: folder) else {
            report(false, "\(name) opens")
            return nil
        }
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        let t = SelectionTab(tab: tab)
        await t.parsed()
        return t
    }

    private static func closeSelectionTab(_ t: SelectionTab) async {
        t.tab.document.updateChangeCount(.changeCleared)
        closeTab(of: t.tab.document)
        await settle(100)
    }

    private static func selectionItem(_ title: String) -> NSMenuItem? {
        guard let main = NSApp.mainMenu else { return nil }
        updateMenu(main)
        return main.item(withTitle: "Edit")?.submenu?.items.first { $0.title == title }
    }

    private static func brief(_ steps: [String]) -> String {
        steps.map { $0.count > 40 ? "\($0.prefix(18))…\($0.suffix(18))" : $0 }.debugDescription
    }

    static func selectionStage(_ window: NSWindow) async {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-selection-test-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []

        await selectionKeyChecks(folder)
        await selectionStepChecks(folder)
        await selectionEditChecks(folder)
        await selectionFoldChecks(folder)
        await selectionBorderChecks(folder)

        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore,
               "Expand Selection writes nothing to the saved preferences")
        window.makeKeyAndOrderFront(nil)
        FrontEditor.shared.selfTestMain(window)
    }

    // MARK: Keys

    private static func selectionKeyChecks(_ folder: URL) async {
        guard let t = await openSelectionTab(folder, "keys.txt", "One two. Three four.\n\nFive.\n") else { return }
        FrontEditor.shared.selfTestMain(t.tab.window)
        let expand = selectionItem(KiriCommands.expandSelectionTitle), shrink = selectionItem(KiriCommands.shrinkSelectionTitle)
        report(expand?.isEnabled == true && shrink?.isEnabled == true, "Edit ▸ Expand Selection and Shrink Selection are there")
        let arrows = [NSRightArrowFunctionKey, NSLeftArrowFunctionKey].map { UnicodeScalar($0).map { String(Character($0)) } }
        report([expand, shrink].map { $0?.keyEquivalent } == arrows
                && [expand, shrink].allSatisfy { $0?.keyEquivalentModifierMask.intersection([.control, .command, .option, .shift]) == [.control, .command] },
               "with ⌃⌘→ and ⌃⌘←")
        t.caret(in: "Three", 2)
        var steps: [String] = []
        for _ in 0..<4 { await t.key(expand: true); steps.append(t.selected) }
        report(steps == ["Three", "Three four.", "One two. Three four.", "One two. Three four.\n\nFive.\n"],
               "⌃⌘→ selects the word, the sentence, the paragraph and all of a plain text (\(steps))")
        steps = []
        for _ in 0..<4 { await t.key(expand: false); steps.append(t.selected) }
        report(steps == ["One two. Three four.", "Three four.", "Three", ""] && t.place.location == 11, "⌃⌘← goes back to the caret (\(steps))")

        // Several carets.
        t.caret(at: 2)
        t.tv.carets.toggleMode()
        t.controller.expandSelection()
        report(t.selected == "One", "with Multi-Line Editing on and one caret it works (\(t.selected))")
        t.caret(at: 2)
        t.tv.carets.add(.below)
        await settle(50)
        let before = t.tv.carets.several, style = t.tv.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        FrontEditor.shared.selfTestMain(t.tab.window)
        report(selectionItem(KiriCommands.expandSelectionTitle)?.isEnabled == false && selectionItem(KiriCommands.shrinkSelectionTitle)?.isEnabled == false,
               "with two carets the menu items are off")
        await t.key(expand: true)
        await t.key(expand: false)
        t.controller.expandSelection()
        let after = t.tv.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        report(before != nil && t.tv.carets.several == before && t.place.length == 0 && style == after, "and the keys change nothing")
        t.tv.carets.leave()

        // An input method that composes.
        t.caret(at: 3)
        t.tv.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = t.place
        await t.key(expand: true)
        report(t.tv.hasMarkedText() && t.place == marked, "nothing happens while an input method composes")
        t.tv.unmarkText()
        await closeSelectionTab(t)
    }

    // MARK: Steps

    private static func checkSteps(_ t: SelectionTab, _ what: String, _ needle: String, _ expected: [String]) {
        t.caret(in: needle)
        let caret = t.place
        let steps = t.expandAll()
        report(steps == expected, "\(what): Expand goes from step to step (\(brief(steps)))")
        let back = t.shrinkAll()
        report(back == Array(steps.dropLast().reversed()) + [""] && t.place == caret, "\(what): Shrink goes the same way back to the caret (\(brief(back)))")
    }

    /// Files without a syntax tree, and what is not in the tree of Markdown.
    private static let structureSamples: [(name: String, text: String, needle: String, steps: [String])] = [
        ("steps.toml", "a = 1\n\n[b]\nc = [\"one two\", 3]\n\n[d]\ne = 1\n", "two", [
            "two", "one two", "\"one two\"", "\"one two\", 3", "[\"one two\", 3]", "c = [\"one two\", 3]", "[b]\nc = [\"one two\", 3]",
            "a = 1\n\n[b]\nc = [\"one two\", 3]\n\n[d]\ne = 1\n",
        ]),
        ("steps.ini", "[b]\nc = one\n\n[d]\ne = 1\n", "one", ["one", "c = one", "[b]\nc = one", "[b]\nc = one\n\n[d]\ne = 1\n"]),
        ("steps.xml", "<a>\n  <b c=\"one two\">x</b>\n  <d/>\n</a>\n", "two", [
            "two", "one two", "\"one two\"", "<b c=\"one two\">x</b>", "<b c=\"one two\">x</b>\n  <d/>",
            "<a>\n  <b c=\"one two\">x</b>\n  <d/>\n</a>", "<a>\n  <b c=\"one two\">x</b>\n  <d/>\n</a>\n",
        ]),
        ("Makefile", "all: b\n\techo one\n\techo $(X)\n\nclean:\n\trm y\n", "X", [
            "X", "(X)", "echo $(X)", "echo one\n\techo $(X)", "all: b\n\techo one\n\techo $(X)", "all: b\n\techo one\n\techo $(X)\n\nclean:\n\trm y\n",
        ]),
        ("link.md", "See [the text](a.md) now. More.\n", "text", [
            "text", "the text", "[the text]", "See [the text](a.md) now.", "See [the text](a.md) now. More.", "See [the text](a.md) now. More.\n",
        ]),
    ]

    private static func selectionStepChecks(_ folder: URL) async {
        let list = "- one item. It is long.\n- two"
        let part = "## Part A\n\nSome text.\n\n\(list)\n\n### Sub A1\n\nDeep."
        let title = "# Title\n\nIntro here. And more\non two lines.\n\n\(part)\n\n## Part B\n\nEnd."
        if let t = await openSelectionTab(folder, "steps.md", title + "\n") {
            checkSteps(t, "Markdown", "long", ["long", "It is long.", "one item. It is long.", "- one item. It is long.", list, part, title, title + "\n"])
            checkSteps(t, "a Markdown paragraph", "more", ["more", "And more\non two lines.", "Intro here. And more\non two lines.", title, title + "\n"])
            t.tab.setTextPreview(true)
            await settle(300)
            FrontEditor.shared.selfTestMain(t.tab.window)
            report(selectionItem(KiriCommands.expandSelectionTitle)?.isEnabled == false && selectionItem(KiriCommands.shrinkSelectionTitle)?.isEnabled == false
                    && !t.controller.canSelectBySteps, "in a preview the menu items are off")
            t.tab.setTextPreview(false)
            await closeSelectionTab(t)
        }
        let json = #"{"a": {"b": [1, {"c": "hello world"}]}}"#
        if let t = await openSelectionTab(folder, "steps.json", json + "\n") {
            checkSteps(t, "JSON", "hello", [
                "hello", "hello world", #""hello world""#, #""c": "hello world""#, #"{"c": "hello world"}"#, #"1, {"c": "hello world"}"#,
                #"[1, {"c": "hello world"}]"#, #""b": [1, {"c": "hello world"}]"#, #"{"b": [1, {"c": "hello world"}]}"#,
                #""a": {"b": [1, {"c": "hello world"}]}"#, json, json + "\n",
            ])
            await closeSelectionTab(t)
        }
        let body = "// Say hi. Then go.\n    g(a_name + 1, \"some words\")\n    h()"
        let function = "func f() {\n    \(body)\n}"
        if let t = await openSelectionTab(folder, "steps.swift", function + "\n") {
            checkSteps(t, "Swift", "a_name", [
                "a_name", "a_name + 1", "a_name + 1, \"some words\"", "(a_name + 1, \"some words\")", "g(a_name + 1, \"some words\")",
                // (The grammar counts the comment to the block, not to its statements.)
                "g(a_name + 1, \"some words\")\n    h()", body, "{\n    \(body)\n}", function, function + "\n",
            ])
            t.caret(in: "Then")
            report(Array(t.expandAll().prefix(4)) == ["Then", "Then go.", "// Say hi. Then go.", body], "a comment: the word, the sentence, the comment")
            t.caret(in: "words")
            report(Array(t.expandAll().prefix(4)) == ["words", "some words", "\"some words\"", "a_name + 1, \"some words\""],
                   "a string: the word, its text, the string")
            t.caret(in: "g(a_name", 1)
            t.controller.expandSelection()
            report(t.selected == "g", "a caret at the end of a word selects it (\(t.selected))")
            t.caret(in: "words\")", 6)
            t.controller.expandSelection()
            report(t.selected == "\"some words\"", "a caret after a string selects it (\(t.selected))")
            await closeSelectionTab(t)
        }
        let doc = "/// Returns the sum of the\n    /// two numbers. More."
        if let t = await openSelectionTab(folder, "names.swift", "struct A {\n    \(doc)\n    func f() { flower.x; longFunctionName(x) }\n}\n") {
            t.caret(in: "flower.x", 6)
            report(Array(t.expandAll().prefix(2)) == ["flower", "flower.x"], "a caret after a name takes the name first, not the shorter .x")
            t.caret(in: "longFunctionName", 16)
            report(Array(t.expandAll().prefix(2)) == ["longFunctionName", "longFunctionName(x)"], "nor the (x)")
            t.caret(in: "numbers")
            let steps = t.expandAll()
            report(Array(steps.prefix(3)) == ["numbers", "Returns the sum of the\n    /// two numbers.", doc],
                   "a comment of more than one line is one comment (\(brief(Array(steps.prefix(3)))))")
            await closeSelectionTab(t)
        }
        if let t = await openSelectionTab(folder, "broken.yaml", "{{- if .a }}\nreplicas: 12\n{{- end }}\nb: 1\n") {
            t.caret(in: "12")
            report(Array(t.expandAll().prefix(2)) == ["12", "replicas: 12"], "the line is a step where the parser failed")
            await closeSelectionTab(t)
        }
        let item = "id: one\n    note: some words", items = "- \(item)\n  - id: two"
        if let t = await openSelectionTab(folder, "steps.yaml", "list:\n  \(items)\nend: 1\n") {
            let all = "list:\n  \(items)\nend: 1"
            checkSteps(t, "YAML", "words", ["words", "some words", "note: some words", item, "- \(item)", items, "list:\n  \(items)", all, all + "\n"])
            await closeSelectionTab(t)
        }
        for (name, text, needle, expected) in structureSamples {
            guard let t = await openSelectionTab(folder, name, text) else { continue }
            checkSteps(t, name, needle, expected)
            await closeSelectionTab(t)
        }
        let ruby = "class A\n  def b_c(d)\n    e\n  end\nend\n"
        if let t = await openSelectionTab(folder, "steps.rb", ruby) {
            checkSteps(t, "a file without a grammar", "b_c", ["b_c", "def b_c(d)", "def b_c(d)\n    e\n  end", "class A\n  def b_c(d)\n    e\n  end", ruby])
            await closeSelectionTab(t)
        }
    }

    // MARK: What ends the steps

    private static func selectionEditChecks(_ folder: URL) async {
        guard let t = await openSelectionTab(folder, "edits.json", #"{"key": [10, 20, 30], "text": "one two"}"# + "\n") else { return }
        t.caret(in: "20, 30", 0)
        for _ in 0..<4 {
            if let event = t.event(NSRightArrowFunctionKey, code: 124, .shift) { t.tv.keyDown(with: event) }
        }
        await settle(50)
        let byHand = t.selected
        t.controller.shrinkSelection()
        report(byHand == "20, " && t.selected == byHand, "Shrink does nothing with a selection made by hand (\(byHand))")
        t.controller.expandSelection()
        report(t.selected == "10, 20, 30", "Expand takes the smallest part around it (\(t.selected))")
        t.controller.shrinkSelection()
        report(t.selected == byHand, "and Shrink goes back to it (\(t.selected))")

        t.caret(in: "20")
        t.controller.expandSelection()
        t.controller.expandSelection()
        t.tv.setSelectedRange(NSRange(location: 1, length: 3))
        t.controller.shrinkSelection()
        report(t.place == NSRange(location: 1, length: 3), "another selection ends the steps")

        t.caret(in: "20")
        t.controller.expandSelection()
        t.tv.insertText("7", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = t.place
        t.controller.shrinkSelection()
        await settle(300)
        report(t.place == typed && t.text.contains("[10, 7, 30]"), "an edit ends the steps")

        // The tree is of the text before: the press waits for the parse.
        t.tv.insertText("5, [6", replacementRange: NSRange(location: NSNotFound, length: 0))
        t.tv.insertText("]", replacementRange: NSRange(location: NSNotFound, length: 0))
        let waits = t.controller.syntax?.isParsing == true
        t.controller.expandSelection()
        t.controller.expandSelection()
        for _ in 0..<100 where t.place.length == 0 { await settle(10) }
        report(waits && t.selected == "10, 75, [6], 30", "two presses right after an edit wait for its parse (\(waits), \(t.selected))")

        t.caret(in: "30", 2)
        t.tv.insertText("1", replacementRange: NSRange(location: NSNotFound, length: 0))
        t.controller.expandSelection()
        t.tv.insertText("2", replacementRange: NSRange(location: NSNotFound, length: 0))
        let last = t.place
        await settle(500)
        report(t.place == last, "a press is dropped when the text changes before the parse is there")
        t.tv.insertText("3", replacementRange: NSRange(location: NSNotFound, length: 0))
        t.controller.expandSelection()
        t.caret(at: 2)
        await settle(500)
        report(t.place == NSRange(location: 2, length: 0), "and when the caret moves")
        await closeSelectionTab(t)
    }

    // MARK: Folds

    private static func selectionFoldChecks(_ folder: URL) async {
        let text = "first: 1\nlist:\n  - one\n  - two\nlast: 2\n"
        guard let t = await openSelectionTab(folder, "folds.yaml", text), let folding = t.controller.folding else { return }
        for _ in 0..<250 where folding.regions.isEmpty { await settle(20) }
        t.caret(in: "list")
        folding.foldAtCaret()
        await settle(100)
        let folded = !folding.folded.isEmpty
        t.controller.expandSelection()
        let word = t.selected, still = !folding.folded.isEmpty
        t.controller.expandSelection()
        report(folded && still && word == "list" && t.selected == "list:\n  - one\n  - two" && folding.folded.isEmpty,
               "a part that ends in folded lines opens them (\(folded), \(still), \(word), \(t.selected.debugDescription))")
        t.controller.shrinkSelection()
        report(t.selected == "list", "and Shrink goes back (\(t.selected))")
        await closeSelectionTab(t)
    }

    // MARK: Borders

    private static func selectionBorderChecks(_ folder: URL) async {
        for name in ["empty.txt", "empty.md", "empty.json", "empty.rb"] {
            guard let t = await openSelectionTab(folder, name, "") else { continue }
            t.controller.expandSelection()
            t.controller.shrinkSelection()
            report(t.place == NSRange(location: 0, length: 0), "\(name): nothing to select")
            await closeSelectionTab(t)
        }
        let texts = [
            ("border.txt", "👍 One.\r\n\r\nTwo 👍"), ("border.md", "# One\r\n\r\n- 👍 two\r\n\r\nend"),
            ("border.swift", "func f() {\n\n}\n// 👍 one\n"), ("border.rb", "a = 1\n\nb"),
        ]
        for (name, text) in texts {
            guard let t = await openSelectionTab(folder, name, text) else { continue }
            let length = t.text.length
            var isSound = true
            for caret in 0...length where caret == length || t.text.rangeOfComposedCharacterSequence(at: caret).location == caret {
                t.caret(at: caret)
                let place = t.place
                for _ in 0..<20 {
                    let before = t.place
                    t.controller.expandSelection()
                    let now = t.place
                    if now == before { break }
                    isSound = isSound && now.location <= before.location && NSMaxRange(now) >= NSMaxRange(before)
                        && t.text.rangeOfComposedCharacterSequences(for: now) == now
                }
                isSound = isSound && t.place == NSRange(location: 0, length: length)
                _ = t.shrinkAll()
                isSound = isSound && t.place == place
            }
            report(isSound, "\(name): from every place to all of the text and back, and no character is cut")
            t.caret(at: length)
            let steps = t.expandAll()
            print("SELFTEST NOTE \(name), from the end: \(brief(steps))")
            await closeSelectionTab(t)
        }
    }

    // MARK: Speed

    /// A press may take one frame of a 60 Hz screen. (A debug build gets more,
    /// and shorter texts: there the package and the grammars have no
    /// optimization, and a parse stops after 2 s.)
    #if DEBUG
    private static let pressLimit = 0.25
    private static let speedSize = 1_000_000
    #else
    private static let pressLimit = 0.016
    private static let speedSize = 10_000_000
    #endif

    static func selectionSpeedStage() async {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-selection-speed-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func repeated(_ piece: String, _ size: Int) -> String { String(repeating: piece, count: size / piece.utf16.count) }
        let levels = 20_000
        LargeFileAnswer.forTests = .edit
        defer { LargeFileAnswer.forTests = nil }
        let texts: [(name: String, text: String, needsTree: Bool)] = [
            ("large.json", "[\n" + repeated("  {\"id\": 1, \"name\": \"some words\", \"list\": [1, 2, 3]},\n", speedSize) + "  0\n]\n", true),
            ("large.md", "# Title\n\n" + repeated("## Part\n\nSome words here. And more words.\n\n- one\n- two words\n\n", speedSize), true),
            ("deep.json", String(repeating: "[", count: levels) + "\"some words\"" + String(repeating: "]", count: levels), true),
            ("large.log", repeated("2026-12-31 12:00:00 INFO a line of a log, with some words\n", speedSize * 10), false),
            // Without a tree: a format without a grammar, and a text above the limit of Tree-sitter.
            ("large.toml", repeated("[part]\nid = 1\nlist = [\"some words\", {a = 1}]\n\n", speedSize), false),
            ("large.xml", "<a>\n" + repeated("  <b id=\"1\">\n    <c d=\"some words\"/>\n  </b>\n", speedSize) + "</a>\n", false),
            ("large.rb", "class A\n" + repeated("  def f(a)\n    g(\"some words\", [1, 2])\n  end\n\n", speedSize) + "end\n", false),
            ("huge.json", "[\n" + repeated("  {\"id\": 1, \"name\": \"some words\", \"list\": [1, 2, 3]},\n", 12_000_000) + "  0\n]\n", false),
            ("line.rb", repeated("f(\"some words\", [1, 2]); ", 1_000_000), false),
            // (TextKit takes minutes to draw a line of some million units.)
            ("line.txt", repeated("some words without an end, ", 1_000_000), false),
        ]
        // (With a name, only that one.)
        let only = UserDefaults.standard.string(forKey: "KiriSelectionFile")
        for (name, text, needsTree) in texts where only == nil || only == name {
            guard let t = await openSelectionTab(folder, name, text) else { continue }
            report(t.controller.canSelectBySteps, "\(name) opens in the editor")
            report((t.controller.syntax?.currentSnapshot != nil) == needsTree, "\(name): \(needsTree ? "has a tree" : "has no tree")")
            // (The string in the middle of the lists starts before the middle.)
            let start = t.text.length / 2 - 20
            let middle = t.text.range(of: "words", range: NSRange(location: start, length: t.text.length - start))
            guard middle.location != NSNotFound else { report(false, "\(name) has words"); continue }
            t.controller.goTo(line: t.controller.currentLineIndex.line(at: middle.location) + 1)
            await settle(300)
            var first: [Double] = [], steps: [Double] = [], whole: [Double] = [], all: [Double] = [], count = 0, slowest = (time: 0.0, press: 0, units: 0)
            for _ in 0..<20 {
                t.caret(at: middle.location + 1)
                count = 0
                for i in 0..<12 {
                    let before = t.place
                    let time = ContinuousClock().measure { t.controller.expandSelection() } / .seconds(1)
                    if t.place == before { break }
                    count += 1
                    // (macOS copies a new selection, and takes longer for a large one.)
                    if t.place.length == t.text.length { whole.append(time); break }
                    if time > slowest.time { slowest = (time, i + 1, t.place.length) }
                    if i == 0 { first.append(time) } else { steps.append(time) }
                }
                t.caret(at: middle.location + 1)
                all.append(ContinuousClock().measure { t.tv.selectAll(nil) } / .seconds(1))
            }
            func median(_ times: [Double]) -> Double { times.isEmpty ? 0 : times.sorted()[times.count / 2] }
            report(count > 1 && median(first) < pressLimit && median(steps) < pressLimit,
                   String(format: "%@: a press takes %.2f ms, the next ones %.2f ms (longest %.2f ms, press %d, %d units; %d steps)", name, median(first) * 1000,
                          median(steps) * 1000, slowest.time * 1000, slowest.press, slowest.units, count))
            // (Twelve presses are not enough for the 20,000 levels.)
            report(name == "deep.json" ? whole.isEmpty : !whole.isEmpty && median(whole) < median(all) + pressLimit,
                   String(format: "%@: the press that selects all takes %.2f ms, Select All %.2f ms", name, median(whole) * 1000, median(all) * 1000))
            // All of the text, and the view stays.
            t.caret(at: middle.location + 1)
            let origin = t.tv.enclosingScrollView?.contentView.bounds.origin
            for _ in 0..<(name == "deep.json" ? 40 : 8) { t.controller.expandSelection() }
            await settle(200)
            let now = t.tv.enclosingScrollView?.contentView.bounds.origin
            report(origin == now && t.place.length > 10, "\(name): the view stays where it is (\(t.place.length) units selected)")
            await closeSelectionTab(t)
        }
    }
}
#endif
