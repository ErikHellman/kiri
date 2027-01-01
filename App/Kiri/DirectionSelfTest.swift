#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit

/// `-KiriTextDirectionTest YES`: View ▸ Text Direction, in Hebrew and Arabic
/// files of the test's own. The side of each line in prose and in code, with
/// and without Wrap Lines, in a short and in a long text; the caret, the find
/// marks and the badge of a fold; a change of the language; that edits of all
/// kinds keep the direction; and that it is kept with the file. Then large
/// files and tables (`DirectionViewersSelfTest.swift`). Wrap Lines is
/// changed among the launch's arguments, so nothing is saved.
extension SelfTest {
    private enum Side: String { case left, right, both, none }

    /// A tab, and what the checks ask of it.
    private struct DirectionTab {
        let tab: DocumentTab
        var text: KiriTextView { tab.container.textView }
        var string: NSString { text.string as NSString }
        var clip: NSRect { tab.container.scrollView.contentView.bounds }
        /// Where the lines start and end at most, in the text view.
        var edges: (left: CGFloat, right: CGFloat) {
            let left = text.textContainerOrigin.x + text.textContainer!.lineFragmentPadding
            return (left, left + text.textContainer!.size.width - 2 * text.textContainer!.lineFragmentPadding)
        }

        func place(_ what: String) -> NSRange { string.range(of: what) }
        func layOut() {
            tab.container.layoutSubtreeIfNeeded()
            text.textLayoutManager!.textViewportLayoutController.layoutViewport()
        }
        func rects(_ range: NSRange) -> [NSRect] {
            layOut()
            return text.visibleCharacters().map { text.rects(for: range.location..<NSMaxRange(range), near: $0) } ?? []
        }
        func caret(_ offset: Int) -> CGFloat { rects(NSRange(location: offset, length: 0)).first?.minX ?? .nan }
        /// The edge that the line of `what` is at.
        func side(_ what: String) -> Side {
            layOut()
            let line = string.lineRange(for: place(what)), index = tab.controller.currentLineIndex
            guard let ends = text.visualLine(endingAt: index.range(ofLine: index.line(at: line.location)).upperBound) else { return .none }
            let isLeft = abs(ends.left - edges.left) < 1, isRight = abs(ends.right - edges.right) < 1
            return isLeft && isRight ? .both : isLeft ? .left : isRight ? .right : .none
        }
        func sides(_ lines: [String]) -> [Side] { lines.map(side) }
        /// Some of the line of `what` is in sight.
        func inSight(_ what: String) -> Bool { rects(place(what)).first.map { $0.intersects(clip) } ?? false }
        /// All of the text has one direction and alignment.
        func directions() -> Set<Int> {
            var found: Set<Int> = []
            text.textStorage!.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: string.length)) { style, _, _ in
                found.insert((style as? NSParagraphStyle)?.baseWritingDirection.rawValue ?? 99)
            }
            return found
        }
        /// The font that draws it (the one in the text is the whole text's).
        func fontName(_ what: String) -> String {
            let line = CTLineCreateWithAttributedString(text.textStorage!.attributedSubstring(from: place(what)))
            guard let run = (CTLineGetGlyphRuns(line) as? [CTRun])?.first else { return "" }
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            // (A letter that the font doesn't have is a box.)
            guard !glyphs.contains(0) else { return "boxes" }
            return ((CTRunGetAttributes(run) as NSDictionary)[NSAttributedString.Key.font] as? NSFont)?.fontName ?? ""
        }
        func lineHeight(_ what: String) -> CGFloat {
            layOut()
            let tlm = text.textLayoutManager!
            let location = tlm.location(tlm.documentRange.location, offsetBy: place(what).location)!
            return tlm.textLayoutFragment(for: location)?.textLineFragments.first?.typographicBounds.height ?? 0
        }
        func show(_ language: Language) async {
            tab.model.language = language
            tab.controller.setLanguage(language)
            await settle(60)
        }
        /// As the person picks it.
        func choose(_ direction: TextDirection) async { await chooseDirection(direction, in: tab) }
    }

    static func chooseDirection(_ direction: TextDirection, in tab: DocumentTab) async {
        guard let menu = directionMenu(tab), let item = menu.items.first(where: { $0.title == direction.label }), item.isEnabled else {
            return report(false, "View ▸ Text Direction ▸ \(direction.label) is there and on")
        }
        menu.performActionForItem(at: menu.index(of: item))
        await settle(80)
    }

    private static func directionMenu(_ tab: DocumentTab) -> NSMenu? {
        guard let main = NSApp.mainMenu else { return nil }
        FrontEditor.shared.selfTestMain(tab.window)
        updateMenu(main)
        return main.item(withTitle: "View")?.submenu?.item(withTitle: KiriCommands.textDirectionMenu)?.submenu
    }

    private static let hebrewProse = """
    שלום עולם, זה טקסט קצר
    Hello world
    123 مرحبا بالعالم
    - [ ] משימה ראשונה with English
    سلام دنیا، این یک متن است

    """
    private static let hebrewLines = ["שלום עולם", "Hello world", "مرحبا", "משימה", "سلام"]

    static func directionStage(_ window: NSWindow) async {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-direction-test-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let given = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.wrapLinesKey]
        let domain = Bundle.main.bundleIdentifier ?? ""
        func saved() -> [Bool] {
            let all = UserDefaults.standard.persistentDomain(forName: domain)
            return [all?[Prefs.wrapLinesKey] as? Bool ?? true, all?[FilePositions.key] == nil]
        }
        let before = saved()
        defer {
            setArgument(Prefs.wrapLinesKey, plist: given)
            try? FileManager.default.removeItem(at: folder)
            window.makeKeyAndOrderFront(nil)
            FrontEditor.shared.selfTestMain(window)
        }
        setArgument(Prefs.wrapLinesKey, plist: true)
        FilePositions.forgetAll()
        await directionInProse(folder)
        await directionInCode(folder)
        await directionOfFolds(folder)
        await directionOfEdits(folder)
        await directionWithoutWrapping(folder)
        await directionIsKept(folder)
        await directionInLargeFiles(folder)
        await directionInTables(folder)
        report(saved() == before, "no setting is saved")
    }

    private static func openDirection(_ text: String, _ name: String, in folder: URL) async -> DirectionTab? {
        guard let tab = await openLongText(text, name, in: folder) else {
            report(false, "\(name) opens")
            return nil
        }
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        return DirectionTab(tab: tab)
    }

    private static func closeDirection(_ t: DirectionTab) async {
        t.tab.document.updateChangeCount(.changeCleared)
        closeTab(of: t.tab.document)
        await settle(60)
    }

    // MARK: Prose

    private static func directionInProse(_ folder: URL) async {
        guard let t = await openDirection(hebrewProse, "prose.txt", in: folder) else { return }
        report(directionMenu(t.tab)?.items.map(\.title) == ["Automatic", "Left to Right", "Right to Left"],
               "View ▸ Text Direction has three choices")
        report(directionMenu(t.tab)?.items.first?.state == .on, "and Automatic is the one that is on")
        report(t.sides(hebrewLines) == [.right, .left, .right, .right, .right],
               "in prose each line starts at the side of its first letter (\(t.sides(hebrewLines).map(\.rawValue)))")
        let first = NSRange(location: 0, length: t.tab.controller.currentLineIndex.range(ofLine: 0).upperBound)
        report(abs(t.caret(0) - t.edges.right) < 1 && t.caret(first.length) < t.caret(0) - 50,
               "the caret is at the right edge at the start of a Hebrew line, and left of it at its end (\(t.caret(0)), \(t.caret(first.length)))")

        let word = t.rects(t.place("עולם")), all = t.rects(first)
        report(word.count == 1 && word[0].width > 15 && all.contains { $0.insetBy(dx: -1, dy: -1).contains(word[0]) },
               "a mark covers a Hebrew word (\(word.map(\.width)))")
        let find = t.tab.model.find
        find.perform(.show)
        find.query = "עולם"
        await settle(200)
        report(t.text.marks.currentRects.count == 1 && abs((t.text.marks.currentRects.first?.width ?? 0) - (word.first?.width ?? -9)) < 1,
               "and so does the mark of find (\(t.text.marks.currentRects.map(\.width)))")
        find.close()

        report(t.fontName("שלום") == ".SFHebrew-Regular" && t.fontName("مرحبا") == ".SFArabic-Regular",
               "Hebrew and Arabic letters are the system font's (\(t.fontName("שלום")), \(t.fontName("مرحبا")))")
        report(abs(t.lineHeight("שלום") - t.lineHeight("Hello")) < 0.01,
               "and their lines are as high as the others (\(t.lineHeight("שלום")), \(t.lineHeight("Hello")))")

        await t.choose(.leftToRight)
        report(t.sides(hebrewLines).allSatisfy { $0 == .left } && abs(t.caret(0) - t.edges.left) < 1,
               "Left to Right puts every line at the left (\(t.sides(hebrewLines).map(\.rawValue)))")
        await t.choose(.rightToLeft)
        report(t.sides(hebrewLines).allSatisfy { $0 == .right } && directionMenu(t.tab)?.items.last?.state == .on,
               "Right to Left puts every line at the right (\(t.sides(hebrewLines).map(\.rawValue)))")
        let end = t.string.length
        report(abs(t.caret(end) - t.edges.right) < 1, "also the caret on the empty line at the end (\(t.caret(end)) of \(t.edges.right))")
        t.text.setSelectedRange(NSRange(location: 0, length: 0))
        await settle(60)
        if let bar = t.text.effects?.shownCaret {
            report(abs(bar.midX - t.edges.right) < 3 && t.clip.contains(bar), "the caret that is drawn is at the right edge, in sight (\(bar.midX))")
        }
        await t.choose(.automatic)
        report(t.sides(hebrewLines) == [.right, .left, .right, .right, .right], "Automatic goes back to the letters")

        // The gutter finds its lines also where none starts at the left.
        var lines: [Int] = []
        t.text.forEachVisibleLine(lineIndex: t.tab.controller.currentLineIndex) { line, _, _, _ in lines.append(line) }
        report(lines == Array(0...5), "every line has its number (\(lines))")
        report(t.tab.document.isDocumentEdited == false && (try? Data(contentsOf: t.tab.document.fileURL!)) == Data(hebrewProse.utf8),
               "the text and the file stay as they are")

        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: t.text.convert(NSPoint(x: 40, y: 24), to: nil), modifierFlags: [],
                                       timestamp: 0, windowNumber: t.tab.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        func actions(_ menu: NSMenu?) -> [String] {
            (menu?.items ?? []).flatMap { [$0.action.map(NSStringFromSelector) ?? ""] + actions($0.submenu) }
        }
        let found = actions(t.text.menu(for: event))
        report(found.contains("paste:") && !found.contains { $0.contains("WritingDirection") }, "the context menu has no writing direction of its own")
        t.text.makeBaseWritingDirectionRightToLeft(nil)
        report(t.directions() == [NSWritingDirection.natural.rawValue], "and a key for it changes no paragraph")
        await closeDirection(t)

        guard let empty = await openDirection("", "empty.txt", in: folder) else { return }
        await empty.choose(.rightToLeft)
        report(abs(empty.caret(0) - empty.edges.right) < 1, "an empty file has its caret at the right too (\(empty.caret(0)) of \(empty.edges.right))")
        empty.text.insertText("abc", replacementRange: NSRange(location: 0, length: 0))
        await settle(60)
        report(empty.side("abc") == .right, "and what is typed starts there (\(empty.side("abc")), \(empty.rects(empty.place("abc"))))")
        report(empty.text.font?.fontDescriptor.object(forKey: .cascadeList) == nil, "a text without Hebrew or Arabic letters looks for no font for them")
        empty.text.insertText(" שלום", replacementRange: NSRange(location: 3, length: 0))
        await settle(60)
        report(empty.fontName("שלום") == ".SFHebrew-Regular", "the first one that is typed brings it (\(empty.fontName("שלום")))")
        await closeDirection(empty)
    }

    // MARK: Code

    private static func directionInCode(_ folder: URL) async {
        let code = "// הערה בעברית\nlet שם = \"שלום\" // הסבר\nfunc greet() {}\n"
        guard let t = await openDirection(code, "code.swift", in: folder) else { return }
        for _ in 0..<100 where !t.tab.controller.hasAllColors { await settle(20) }
        let lines = ["הערה", "let", "func"]
        report(t.sides(lines) == [.left, .left, .left] && t.directions() == [NSWritingDirection.leftToRight.rawValue],
               "in code every line starts at the left (\(t.sides(lines).map(\.rawValue)))")
        report(t.fontName("הערה") == "CourierNewPSMT", "with the letters that macOS picks (\(t.fontName("הערה")))")
        await t.choose(.rightToLeft)
        report(t.sides(lines) == [.right, .right, .right], "Right to Left is for code too")
        await t.choose(.automatic)
        await t.show(.plainText)
        report(t.fontName("הערה") == ".SFHebrew-Regular", "as plain text it has the system's letters (\(t.fontName("הערה")))")
        report(t.sides(lines) == [.right, .left, .left], "and each line follows its letters (\(t.sides(lines).map(\.rawValue)))")
        await t.show(.swift)
        for _ in 0..<100 where !t.tab.controller.hasAllColors { await settle(20) }
        let color = t.text.textStorage!.attribute(.foregroundColor, at: t.place("func").location, effectiveRange: nil) as? NSColor
        report(t.sides(lines) == [.left, .left, .left] && color != SyntaxHighlighter.fgColor, "as Swift again, all are at the left, with their colors")
        await closeDirection(t)

        for (name, text) in [("data.yaml", "שם: ערך\n"), ("table.csv", "שם,גיל\n"), ("page.html", "שלום <b>x</b>\n"), ("run.sh", "# הערה\n")] {
            guard let other = await openDirection(text, name, in: folder) else { continue }
            if other.tab.showsTextPreview { other.tab.setTextPreview(false); await settle(80) }
            report(other.directions() == [NSWritingDirection.leftToRight.rawValue], "\(name) is left to right")
            await closeDirection(other)
        }
        guard let markdown = await openDirection("# כותרת\n\nטקסט **חזק** כאן\n\nEnglish\n", "notes.md", in: folder) else { return }
        for _ in 0..<100 where !markdown.tab.controller.hasAllColors { await settle(20) }
        report(markdown.sides(["כותרת", "חזק", "English"]) == [.right, .right, .left], "Markdown is prose")
        let names = ["טקסט", "כותרת", "חזק"].map(markdown.fontName)
        report(names[0] == ".SFHebrew-Regular" && names[1...].allSatisfy { $0 == ".SFHebrew-Bold" }, "its headings and bold words have the system's letters too (\(names))")
        await closeDirection(markdown)
    }

    // MARK: Folding

    private static func directionOfFolds(_ folder: URL) async {
        let json = "{\n  \"שלום\": {\n    \"א\": 1\n  },\n  \"b\": 2\n}\n"
        guard let t = await openDirection(json, "fold.json", in: folder), let folding = t.tab.controller.folding else { return }
        for _ in 0..<250 where folding.regions.isEmpty { await settle(20) }
        folding.toggle(line: 1)
        await settle(150)
        func badge() -> NSRect { t.text.foldBadges.shown.first?.rect ?? .zero }
        let end = t.tab.controller.currentLineIndex.range(ofLine: 1).upperBound
        func line() -> (left: CGFloat, right: CGFloat) { t.text.visualLine(endingAt: end) ?? (0, 0) }
        report(badge().width > 0 && abs(badge().minX - line().right - FoldBadges.gap) < 1, "the badge of a fold is right of its line (\(badge().minX), \(line().right))")
        await t.choose(.rightToLeft)
        await settle(100)
        report(badge().width > 0 && abs(line().left - badge().maxX - FoldBadges.gap) < 1 && t.clip.contains(badge()),
               "from right to left it is left of it (\(badge().maxX), \(line().left))")
        await closeDirection(t)

        // The line ends with a Hebrew word: the caret after it is in the middle of the line.
        guard let yaml = await openDirection("garden: # גינה יפה\n  a: 1\n  b: 2\nlast: 3\n", "fold.yaml", in: folder),
              let folds = yaml.tab.controller.folding else { return }
        for _ in 0..<250 where folds.regions.isEmpty { await settle(20) }
        folds.toggle(line: 0)
        await settle(150)
        let shown = yaml.text.foldBadges.shown.first?.rect ?? .zero, word = yaml.rects(yaml.place("גינה יפה")).first ?? .zero
        report(shown.width > 0 && shown.minX >= word.maxX, "the badge covers no Hebrew word at the end of its line (\(shown.minX), \(word.maxX))")
        await closeDirection(yaml)
    }

    // MARK: Edits

    private static func directionOfEdits(_ folder: URL) async {
        guard let t = await openDirection(hebrewProse, "edits.txt", in: folder) else { return }
        let right = [NSWritingDirection.rightToLeft.rawValue]
        t.text.setSelectedRange(t.place("Hello world\n"))
        t.text.deleteBackward(nil)
        await settle(60)
        await t.choose(.rightToLeft)
        report(t.tab.controller.undoManager?.undoActionName != "Set Writing Direction", "the choice is no step of undo")
        t.tab.controller.undoManager?.undo()
        await settle(60)
        report(t.string.contains("Hello world") && Array(t.directions()) == right, "undo puts text back in the direction of now (\(t.directions()))")
        t.tab.controller.undoManager?.redo()
        await settle(60)

        let board = NSPasteboard(name: NSPasteboard.Name("kiri-direction-test-\(getpid())"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("pasted\nlines\n", forType: .string)
        t.text.setSelectedRange(NSRange(location: 0, length: 0))
        _ = t.text.readSelection(from: board, type: .string)
        await settle(60)
        report(t.string.hasPrefix("pasted") && Array(t.directions()) == right, "a paste and a drop take it (\(t.directions()))")
        let find = t.tab.model.find
        find.perform(.showReplace)
        find.query = "lines"
        find.replacement = "שורות"
        find.replaceAll()
        find.close()
        await settle(100)
        report(t.string.contains("שורות") && Array(t.directions()) == right, "Replace All too")
        t.tab.document.updateChangeCount(.changeCleared)
        t.text.themeDidChange()
        await settle(60)
        report(t.side("pasted") == .right, "and a change of the theme keeps it")

        // Something else writes the file.
        t.tab.document.save(nil)
        for _ in 0..<100 where t.tab.document.isDocumentEdited { await settle(20) }
        await settle(200)
        try? Data("new text\nטקסט\n".utf8).write(to: t.tab.document.fileURL!)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: t.tab.document.fileURL!.path)
        t.tab.document.presentedItemDidChange()
        for _ in 0..<150 where !t.string.hasPrefix("new text") { await settle(20) }
        report(t.string.hasPrefix("new text") && t.tab.model.direction == .rightToLeft && Array(t.directions()) == right,
               "a file that is read again keeps its direction (\(t.tab.model.direction), \(t.directions()))")
        await closeDirection(t)

        guard let json = await openDirection("{\"א\":1,\"b\":[1,2]}", "format.json", in: folder) else { return }
        await json.choose(.rightToLeft)
        json.tab.controller.formatText()
        for _ in 0..<100 where !json.string.contains("\n") { await settle(20) }
        report(json.string.contains("\n") && Array(json.directions()) == right, "Format Document keeps it")
        await closeDirection(json)
    }

    // MARK: Without wrapping

    private static func directionWithoutWrapping(_ folder: URL) async {
        let long = String(repeating: "מילה ועוד אחת ", count: 40) + "סוףהשורה"
        let short = hebrewProse + long + "\n"
        let many = short + String(repeating: "שורה קצרה\nshort line\n", count: 2600)
        for (name, text) in [("short", short), ("long", many)] {
            setArgument(Prefs.wrapLinesKey, plist: true)
            guard let t = await openDirection(text, "\(name).txt", in: folder) else { return }
            setArgument(Prefs.wrapLinesKey, plist: false)
            for _ in 0..<80 where t.text.textContainer!.widthTracksTextView { await settle(20) }
            await settle(150)
            let lines = hebrewLines
            report(t.sides(lines).allSatisfy { $0 == .left } && lines.allSatisfy(t.inSight) && t.clip.minX == 0,
                   "\(name), without wrapping: every line starts at the left edge, in sight (\(t.sides(lines).map(\.rawValue)))")
            report(t.caret(0) > t.edges.left + 50, "a Hebrew line still runs from right to left (\(t.caret(0)))")

            let top = t.clip.minY
            await t.choose(.rightToLeft)
            await settle(100)
            report(t.clip.minY == 0 && top == 0, "\(name), the head of the text stays at the top (\(t.clip.minY), \(top))")
            report(lines.allSatisfy { t.side($0) == .right } && lines.allSatisfy(t.inSight) && abs(t.text.frame.width - t.clip.maxX) < 1,
                   "\(name), Right to Left: every line starts at the right edge, in sight (\(t.sides(lines).map(\.rawValue)), \(t.clip.maxX) of \(t.text.frame.width))")
            // The end of a long line, and back.
            let last = t.place("סוףהשורה")
            t.tab.controller.reveal(last)
            await settle(100)
            report(t.rects(last).first.map { t.clip.contains($0) } ?? false, "the end of a long line comes in sight, on the left (\(t.clip.minX))")
            let away = t.tab.container.scrolledFromRight
            let window = t.tab.window!
            window.setFrame(NSRect(x: 100, y: 80, width: 640, height: 860), display: true)
            await settle(150)
            report(away > 100 && abs(t.text.frame.width - t.clip.maxX - away) < 1, "a narrower window keeps the place from the right (\(t.text.frame.width - t.clip.maxX), \(away))")
            t.text.setSelectedRange(NSRange(location: 0, length: 0))
            t.text.scrollRangeToVisible(NSRange(location: 0, length: 0))
            await settle(150)
            let caret = t.rects(NSRange(location: 0, length: 0)).first ?? .zero
            report(caret.minX >= t.clip.minX && caret.maxX <= t.clip.maxX, "the caret at the start of a line is in sight (\(caret.minX) in \(t.clip.minX)...\(t.clip.maxX))")
            t.tab.controller.goTo(line: 1)
            t.text.insertText("אבג", replacementRange: NSRange(location: 0, length: 0))
            await settle(100)
            report(abs(t.rects(t.place("אבג")).last!.maxX - t.edges.right) < 1 && t.inSight("אבג"), "what is typed there is at the right edge")
            await t.choose(.automatic)
            await settle(100)
            report(t.clip.minX == 0 && lines.allSatisfy { t.side($0) == .left }, "\(name), Automatic again: at the left, scrolled there (\(t.clip.minX))")
            await closeDirection(t)
        }
        // A long text that is narrower than the window: the edge is the window's.
        if let t = await openDirection(String(repeating: "שורה קצרה\nshort\n", count: 2600), "narrow.txt", in: folder) {
            await t.choose(.rightToLeft)
            await settle(100)
            report(abs(t.caret(0) - t.edges.right) < 1 && t.clip.maxX - t.caret(0) < 20, "a narrow long text starts at the window's right edge (\(t.caret(0)) of \(t.clip.maxX))")
            await closeDirection(t)
        }
        // From the start, without wrapping.
        guard let t = await openDirection(short, "start.txt", in: folder) else { return }
        report(t.sides(hebrewLines).allSatisfy { $0 == .left }, "a file that opens without wrapping has its lines at the left")
        await closeDirection(t)
        setArgument(Prefs.wrapLinesKey, plist: true)
    }

    // MARK: Kept with the file

    private static func directionIsKept(_ folder: URL) async {
        for wraps in [true, false] {
            setArgument(Prefs.wrapLinesKey, plist: wraps)
            let name = "kept-\(wraps).swift", text = "let a = 1 // הערה\n" + String(repeating: "let long = 1; ", count: 30) + "\n"
            guard let t = await openDirection(text, name, in: folder) else { return }
            await t.choose(.rightToLeft)
            await closeDirection(t)
            guard let again = await openDirection(text, name, in: folder) else { return }
            await settle(150)
            report(again.tab.model.direction == .rightToLeft && again.side("let a") == .right && again.inSight("let a")
                   && abs(again.text.frame.width - again.clip.maxX) < 1,
                   "a file that opens again has its direction, scrolled to the right edge (wrapping \(wraps), \(again.clip.maxX) of \(again.text.frame.width))")

            // As a window is brought back.
            let tabs = again.tab.window!.tabs
            let records = TabRestoration.records(of: tabs)
            await again.choose(.automatic)
            let none = TabRestoration.records(of: tabs)
            TabRestoration.restore(records.filter { $0["selected"] as? Bool == true }, in: again.tab.window!)
            await settle(80)
            report(none.allSatisfy { $0["direction"] == nil } && again.tab.model.direction == .rightToLeft && again.side("let a") == .right,
                   "a window that comes back has it too")
            await again.choose(.automatic)
            await closeDirection(again)
            report(FilePositions.position(for: folder.appendingPathComponent(name))?.direction ?? .automatic == .automatic,
                   "Automatic again is kept as well")
        }
        setArgument(Prefs.wrapLinesKey, plist: true)
        // The preview tab goes from file to file: the next one has its own.
        guard let t = await openDirection("one\n", "first.txt", in: folder) else { return }
        await t.choose(.rightToLeft)
        let second = folder.appendingPathComponent("second.txt")
        try? Data("two\n".utf8).write(to: second)
        if let document = try? KiriDocument(contentsOf: second, ofType: "public.plain-text") {
            t.tab.controller.show(document)
            report(t.tab.model.direction == .automatic && t.side("two") == .left, "another file in the same tab is automatic again")
        } else { report(false, "a second document opens") }
        await closeDirection(t)
    }
}
#endif
