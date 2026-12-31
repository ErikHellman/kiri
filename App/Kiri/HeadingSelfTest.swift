#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit

/// `-KiriHeadingTest YES`: the larger `#` headings of a Markdown text, in
/// files of the test's own in the temporary folder. The sizes; that a letter
/// has its size from the start; that line numbers, blame, change marks, the
/// caret, its line, find marks and several carets are where the text is;
/// that the text at the top stays while the headings get their size; and
/// where headings stay as large as the text. The settings are changed among
/// the launch's arguments, so nothing is saved.
extension SelfTest {
    private static var headingStarted = false

    static func headingFlags(_ textView: NSTextView) -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriHeadingTest") else { return false }
        guard !headingStarted else { return true }
        headingStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                await headingStage()
                reportStayedInTheBackground()
                print("SELFTEST DONE headings")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    private static let headingSample = """
    # Title with **bold** and `code`

    A paragraph with *some* **bold** words in it.
    ## Second title
    Text after it.
    ### Third title
    #### Fourth title

    Setext title
    ===

    ```sh
    # a comment
    ```

    > ## Quoted title

    The end with a title word.

    """

    /// A tab with the sample, and what the checks ask of it.
    private struct HeadingTab {
        let tab: DocumentTab
        var text: KiriTextView { tab.container.textView }
        var string: NSString { text.string as NSString }
        var base: CGFloat { text.textFont!.pointSize }

        func place(of what: String, last: Bool = false) -> Int { string.range(of: what, options: last ? .backwards : []).location }
        func font(at place: Int) -> NSFont { text.textStorage!.attribute(.font, at: place, effectiveRange: nil) as! NSFont } // swiftlint:disable:this force_cast
        /// How much larger than the text the character is.
        func size(at place: Int) -> Double { (font(at: place).pointSize / base * 100).rounded() / 100 }
        func size(of what: String) -> Double { size(at: place(of: what)) }
        func isBold(_ place: Int) -> Bool { NSFontManager.shared.traits(of: font(at: place)).contains(.boldFontMask) }
        func waitForColors() async {
            await settle(60)
            for _ in 0..<250 where !tab.controller.hasAllColors { await settle(20) }
            await settle(60)
        }
        func type(_ what: String, at place: Int) {
            text.setSelectedRange(NSRange(location: place, length: 0))
            text.insertText(what, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        /// Where the characters are drawn.
        func rect(_ place: Int, _ length: Int = 1) -> NSRect {
            text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            return text.visibleCharacters().flatMap { text.rects(for: place..<place + length, near: $0).first } ?? .zero
        }
        /// The width that a character takes in its font: the layout has it too.
        func isLaidOut(_ place: Int) -> Bool {
            let wanted = string.substring(with: NSRange(location: place, length: 1)).size(withAttributes: [.font: font(at: place)]).width
            return abs(rect(place).width - wanted) < 0.6
        }
    }

    static func headingStage() async {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-heading-test-\(getpid())")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let given = [Prefs.largerHeadingsKey, Prefs.wrapLinesKey].map { ($0, UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[$0]) }
        defer {
            for (key, value) in given { setArgument(key, plist: value) }
            try? FileManager.default.removeItem(at: base)
        }
        setArgument(Prefs.largerHeadingsKey, plist: true)
        setArgument(Prefs.wrapLinesKey, plist: true)
        guard let page = await headingTab(headingSample, "sample.md", base) else { return }
        headingSizes(page)
        await headingPlaces(page)
        await headingTyping(page)
        await headingSwitch(page)
        await closeHeadings(page)
        await headingTop(base)
        await headingLimits(base)
        await headingGit(base)
    }

    private static func headingTab(_ text: String, _ name: String, _ base: URL) async -> HeadingTab? {
        guard let tab = await openLongText(text, name, in: base) else { report(false, "the file \(name) opens"); return nil }
        let page = HeadingTab(tab: tab)
        await page.waitForColors()
        return page
    }

    private static func closeHeadings(_ page: HeadingTab) async {
        page.tab.document.updateChangeCount(.changeCleared)
        closeTab(of: page.tab.document)
        await settle(200)
    }

    private static func headingSizes(_ page: HeadingTab) {
        let sizes = ["Title with", "Second", "Third", "Fourth", "Setext", "Quoted", "a comment", "A paragraph"].map(page.size(of:))
        report(sizes == [1.5, 1.3, 1.15, 1, 1, 1.3, 1, 1], "the headings are 1.5, 1.3 and 1.15 times as large, all else as the text (\(sizes))")
        let mark = page.place(of: "# Title"), stars = page.place(of: "**bold** and")
        report(page.size(at: mark) == 1.5 && !page.isBold(mark) && page.isBold(mark + 2), "the # is as large as its heading, and not bold")
        report(page.size(at: stars) == 1.5 && !page.isBold(stars) && page.isBold(stars + 2) && page.size(of: "`code`") == 1.5,
               "so are ** and code in a heading")
        let plain = page.place(of: "**bold** words")
        report(!page.isBold(plain) && page.isBold(plain + 2) && !page.isBold(plain + 7), "in a paragraph ** is not bold, the word is")
        report(!page.tab.document.isDocumentEdited && page.text.undoManager?.canUndo != true, "sizes are no edit, and nothing to undo")
        let letter = "0".size(withAttributes: [.font: page.text.textFont!]).width
        report(page.text.tabColumns == Int((page.text.tabStop / letter).rounded()), "a tab stop has its width in letters of the text")
    }

    /// What is drawn beside, under and over the text.
    private static func headingPlaces(_ page: HeadingTab) async {
        let text = page.text, index = page.tab.controller.currentLineIndex, clip = page.tab.container.scrollView.contentView
        var wrong: [Int] = [], rows = 0, heights: [Int: CGFloat] = [:]
        text.forEachVisibleLine(lineIndex: index) { line, top, height, baseline in
            rows += 1
            heights[line] = height
            let range = index.range(ofLine: line)
            guard !range.isEmpty, page.string.character(at: range.lowerBound) != 0x0A else { return }
            let drawn = page.rect(range.lowerBound), middle = drawn.midY - clip.bounds.minY
            // (The number stands on the text's baseline.)
            let isInside = middle > top && middle < top + height && baseline > height * 0.5 && baseline < height
            if !isInside || abs(drawn.minY - clip.bounds.minY - top) > 1.5 { wrong.append(line + 1) }
        }
        report(rows == index.lineCount && wrong.isEmpty, "each line number is at its line, on its baseline (\(rows) lines, wrong: \(wrong))")
        report(heights[0]! > heights[2]! * 1.4 && abs(heights[8]! - heights[2]!) < 0.6,
               "the row of a heading is as high as its text (\(heights[0]!), \(heights[2]!))")

        // The caret and its line, in a heading and after it.
        let forced = KiriTextView.forceCaretActive
        KiriTextView.forceCaretActive = true
        defer { KiriTextView.forceCaretActive = forced }
        _ = page.tab.window?.makeFirstResponder(text)
        text.setAnimation(.full)
        for (name, place) in [("a heading", page.place(of: "itle with")), ("the text", page.place(of: "aragraph")), ("a quote", page.place(of: "uoted"))] {
            text.setSelectedRange(NSRange(location: place, length: 0))
            await settle(120)
            let before = page.rect(place - 1), caret = text.effects?.shownCaret ?? .zero, line = text.effects?.shownLine ?? .zero
            report(abs(caret.midX - before.maxX) < 2.5 && line.minY <= caret.midY && caret.midY <= line.maxY && abs(line.minY - before.minY) < 1.5
                   && caret.height > page.font(at: place).ascender,
                   "the caret in \(name) is at its letter, and as high (\(caret), its line \(line))")
        }

        // Find's marks.
        let word = page.place(of: "itle with"), second = page.place(of: "title")
        for (name, place, length) in [("the title", word, 4), ("the second", second, 5)] {
            let mark = page.rect(place, length)
            let wide = page.string.substring(with: NSRange(location: place, length: length)).size(withAttributes: [.font: page.font(at: place)]).width
            report(abs(mark.width - wide) < 1 && abs(mark.minX - page.rect(place).minX) < 0.6, "a match in \(name) is marked at its letters (\(mark.width) of \(wide))")
        }

        // Several carets.
        let places = [page.place(of: "itle with"), page.place(of: "econd title"), page.place(of: "ext after")]
        text.setSelectedRange(NSRange(location: places[0], length: 0))
        for place in places.dropFirst() { text.carets.toggle(at: place) }
        await settle(120)
        let carets = text.carets.shown.carets.sorted { $0.minY < $1.minY }
        let isRight = zip(carets, places.dropFirst()).allSatisfy { caret, place in
            let before = page.rect(place - 1)
            return abs(caret.midX - before.maxX) < 2.5 && abs(caret.midY - before.midY) < before.height / 2
        }
        report(carets.count == 2 && isRight, "several carets are at their letters (\(carets))")
        text.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = [page.size(of: "Txitle"), page.size(of: "Sxecond"), page.size(at: page.place(of: "xecond")), page.size(at: page.place(of: "xitle with")),
                     page.size(of: "xext after")]
        report(typed == [1.5, 1.3, 1.3, 1.5, 1], "what they type has the size of its line at once (\(typed))")
        text.carets.leave()
        text.undoManager?.undo()
        await page.waitForColors()
        report(page.text.string == headingSample, "undo takes it back")
        text.setAnimation(.none)
    }

    private static func headingTyping(_ page: HeadingTab) async {
        /// Types and looks before the text is parsed again, and after.
        func check(_ what: String, at place: Int, _ size: Double, then after: Double? = nil, _ name: String) async {
            page.type(what, at: place)
            let last = place + what.utf16.count - 1
            let now = page.size(at: last), isDrawn = page.isLaidOut(last)
            await page.waitForColors()
            let later = page.size(at: last)
            report(now == size && isDrawn && later == after ?? size && page.isLaidOut(last), "\(name) (\(now), then \(later))")
        }
        await check("x", at: page.place(of: "itle with"), 1.5, "a letter in a heading is large at once")
        await check("x", at: NSMaxRange(page.string.lineRange(for: NSRange(location: 0, length: 0))) - 1, 1.5, "also at its end")
        await check("x", at: page.place(of: "Quoted"), 1.3, "and in a quote")
        await check("x", at: page.place(of: "a comment"), 1, "a comment in a code block stays small")
        let end = NSMaxRange(page.string.lineRange(for: NSRange(location: 0, length: 0))) - 1
        page.type("\n", at: end)
        await settle(60)
        let empty = page.text.caretRect()?.height ?? 0
        await check("y", at: end + 1, 1, "a letter on the line after a heading is small at once")
        let normal = page.text.caretRect()?.height ?? 0
        report(abs(empty - normal) < 1, "and so is the caret there before it (\(empty), \(normal))")
        await check("# ", at: page.place(of: "The end"), 1, then: 1.5, "a paragraph gets large with its #")
        await check("#", at: page.place(of: "# The end"), 1.5, then: 1.3, "a second # makes it smaller")
        page.text.insertText("", replacementRange: NSRange(location: page.place(of: "## The end"), length: 3))
        await page.waitForColors()
        report(page.size(of: "The end") == 1, "and without them it is as the text again")
        page.type("\r", at: end)
        page.type("\n", at: end + 1)
        await page.waitForColors()
        report(page.size(at: end - 1) == 1.5, "a line break that comes in two parts after a heading is fine")
        let place = page.string.length
        page.type("# Last", at: place)
        await page.waitForColors()
        page.type("\n", at: page.string.length)
        await settle(80)
        let caret = page.text.caretRect()?.height ?? 0
        report(abs(caret - normal) < 1, "the caret on the last, empty line after a heading is as high as the text (\(caret), \(normal))")
        for _ in 0..<40 where page.text.undoManager?.canUndo == true { page.text.undoManager?.undo() }
        await page.waitForColors()
        report(page.text.string == headingSample && page.size(of: "Title with") == 1.5 && page.size(of: "The end") == 1, "undo takes all of it back, with its sizes")
    }

    private static func headingSwitch(_ page: HeadingTab) async {
        setArgument(Prefs.largerHeadingsKey, plist: false)
        for _ in 0..<80 where page.size(of: "Title with") != 1 { await settle(25) }
        await page.waitForColors()
        let sizes = Set((0..<page.string.length).map(page.size(at:)))
        report(sizes == [1] && page.isBold(page.place(of: "Title with")), "with the setting off all of the text has one size, headings bold (\(sizes))")
        setArgument(Prefs.largerHeadingsKey, plist: true)
        for _ in 0..<80 where page.size(of: "Title with") != 1.5 { await settle(25) }
        report(page.size(of: "Title with") == 1.5, "on again, they are large again")
        page.tab.model.language = .plainText
        await settle(100)
        let plain = page.size(of: "Title with")
        page.tab.model.language = .markdown
        await page.waitForColors()
        report(plain == 1 && page.size(of: "Title with") == 1.5, "plain text has none, Markdown has them again")
    }

    /// The headings get their size while the middle of a file shows.
    private static func headingTop(_ base: URL) async {
        let part = "# One\n\nA paragraph of some words that goes on.\n\n## Two\n\n- an item\n- another\n\n### Three\n\nMore words.\n\n"
        guard let page = await headingTab(String(repeating: part, count: 130), "long.md", base) else { return }
        guard let tlm = page.text.textLayoutManager else { return }
        let clip = page.tab.container.scrollView.contentView
        var moved: [CGFloat] = []
        for place in [0.3, 0.7] {
            page.tab.model.language = .plainText
            await settle(150)
            clip.scroll(to: NSPoint(x: 0, y: page.text.frame.height * place))
            await settle(400)
            guard let first = tlm.textLayoutFragment(for: CGPoint(x: 0, y: clip.bounds.minY - page.text.textContainerOrigin.y)) else { continue }
            let location = first.rangeInElement.location
            func top() -> CGFloat? {
                tlm.textLayoutFragment(for: location).map { $0.layoutFragmentFrame.minY + page.text.textContainerOrigin.y - clip.bounds.minY }
            }
            let before = top()
            page.tab.model.language = .markdown
            await page.waitForColors()
            if let before, let after = top() { moved.append(abs(after - before)) }
        }
        report(moved.count == 2 && moved.allSatisfy { $0 < 1 } && page.size(of: "One") == 1.5, "the line at the top stays while the headings get large (\(moved))")
        await closeHeadings(page)
    }

    private static func headingLimits(_ base: URL) async {
        let lines = String(repeating: "# One\ntext\n", count: 2600)
        setArgument(Prefs.wrapLinesKey, plist: false)
        if let page = await headingTab(lines, "unwrapped.md", base) {
            report(page.size(of: "One") == 1, "with Wrap Lines off, a text of 5,200 lines keeps one size")
            setArgument(Prefs.wrapLinesKey, plist: true)
            for _ in 0..<100 where page.size(of: "One") != 1.5 { await settle(25) }
            report(page.size(of: "One") == 1.5, "and has large headings with Wrap Lines on")
            await closeHeadings(page)
        }
        setArgument(Prefs.wrapLinesKey, plist: true)
        let row = "# One\n" + String(repeating: "word ", count: 200) + "\n"
        if let page = await headingTab(String(repeating: row, count: 1 + SyntaxHighlighter.fillLimit / row.utf16.count), "large.md", base) {
            report(page.string.length > SyntaxHighlighter.fillLimit && page.size(of: "One") == 1, "a text that is colored only where it shows keeps one size")
            page.text.insertText("", replacementRange: NSRange(location: page.string.length - 3000, length: 3000))
            await page.waitForColors()
            let small = page.size(of: "One")
            page.text.undoManager?.undo()
            await page.waitForColors()
            let sizes = [0, page.place(of: "# One", last: true)].map(page.size(at:))
            report(small == 1.5 && sizes == [1, 1], "it gets them when it is short enough, and loses all of them when it isn't (\(small), \(sizes))")
            await closeHeadings(page)
        }
    }

    /// Blame and the marks of changes, in a repository of the test's own.
    private static func headingGit(_ base: URL) async {
        guard let git = GitRunner.executable() else { print("SELFTEST SKIP git beside headings: no git on this Mac"); return }
        let file = base.appendingPathComponent("git.md")
        try? Data(headingSample.utf8).write(to: file)
        for arguments in [["init", "-q"], ["add", "git.md"], ["-c", "commit.gpgsign=false", "commit", "-q", "-m", "Start"]] {
            let process = Process()
            process.executableURL = git
            process.arguments = ["-C", base.path] + arguments
            process.environment = ProcessInfo.processInfo.environment.merging(
                ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "Ada", "GIT_AUTHOR_EMAIL": "ada@example.com",
                 "GIT_COMMITTER_NAME": "Ada", "GIT_COMMITTER_EMAIL": "ada@example.com"]) { $1 }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return report(false, "git runs") }
            process.waitUntilExit()
        }
        guard let page = await headingTab(headingSample, "git.md", base) else { return }
        page.type("x", at: page.place(of: "itle with"))
        page.type("x", at: page.place(of: "ext after"))
        page.tab.controller.blame?.setShown(true)
        for _ in 0..<200 where page.tab.controller.blame?.blame == nil || page.tab.controller.gitChanges?.changes?.changes.count != 2 { await settle(25) }
        await page.waitForColors()
        let index = page.tab.controller.currentLineIndex, clip = page.tab.container.scrollView.contentView
        let blame = page.tab.container.blameGutter, gutter = page.tab.container.gutter
        var wrong: [Int] = []
        for line in [0, 2, 3, 4, 5, 15] {
            let drawn = page.rect(index.starts[line]).minY - clip.bounds.minY
            let row = gutter.visibleRows().first { $0.line == line }
            guard let rect = blame.rect(ofLine: line), let row, abs(rect.minY - drawn) < 1.5, abs(row.top - drawn) < 1.5, abs(rect.height - row.height) < 1
            else { wrong.append(line + 1); continue }
        }
        report(wrong.isEmpty && !blame.isHidden, "blame and the marks of changes are beside their lines (wrong: \(wrong))")
        let marked = page.tab.controller.gitChanges?.changes?.changes.map(\.anchorLine) ?? []
        report(marked == [0, 4], "the changed heading and the changed line are marked (\(marked))")
        await closeHeadings(page)
    }
}
#endif
