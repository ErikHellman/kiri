#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import KiriMarkdown
import WebKit

extension SelfTest {
    /// A text with all that a page has, and the same words again and again,
    /// also where the page doesn't show them.
    private static let wordsText = """
        ---
        title: word
        ---

        # A word and `word`

        A word, a [link to word](word.md "word") and **a word** again,
        and ![word](word.png) one more word<br>and word.

        - word
          1. word and *word*
        - [ ] word to do

        > [!NOTE]
        > The word of a note.

        | word \\| word | a |
        |---|---|
        | 😀 word | `word \\| word` word |

        ```swift
        let word = "word"

        print(word) // word
        ```

        ```mermaid
        flowchart LR
          word --> other
        ```

        <div>
        Some <b>raw</b> word
        </div>


        """ + (1...90).map { "Paragraph \($0) has a word, and a word of its own: n\($0).\n" }.joined(separator: "\n")

    /// A double-click on a word of the Markdown preview goes to that word
    /// in the text. Each word that a grid of points over the page finds is
    /// where the text has it; a link, a button, a box and a diagram are left
    /// alone; with clicks as the mouse makes them, the preview in the text's
    /// place gives way to it, and beside the text neither side scrolls when
    /// the word is in sight. In a tab of the test's own.
    static func previewWordStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-preview-word-\(getpid())")
        let url = folder.appendingPathComponent("words.md")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(wordsText.utf8).write(to: url)
        defer {
            ScrollSync.isOnForTests = nil
            try? FileManager.default.removeItem(at: folder)
        }
        guard let document = await openPreviewForTest(url), let tab = DocumentWindow.tab(of: document) else {
            return report(false, "a Markdown file for the double-click on a word")
        }
        tab.setTextPreview(true)
        await untilPreview { tab.markdownPreview?.isReady == true && tab.markdownPreview?.webView.window != nil }
        guard let preview = tab.markdownPreview, let text = tab.controller.textView else {
            return report(false, "the preview of a file, for the double-click on a word")
        }
        let words = await wrongWords(of: preview, text: wordsText)
        report(words.told > 150 && words.wrong.isEmpty, "each word of the page is in the text where the page says (\(words.told) words, wrong: \(words.wrong.prefix(5)))")
        await blocksWithoutWords(preview)
        await clicksInPlace(tab, preview, text)
        await clicksBeside(tab, preview, text)
        tab.window?.tabs.close(tab.id)
        await settle(300)
    }

    static func openPreviewForTest(_ url: URL) async -> KiriDocument? {
        await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
    }

    static func untilPreview(_ isDone: () -> Bool) async {
        for _ in 0..<160 where !isDone() { await settle(50) }
    }

    /// How many words a grid of points over the page of `text` finds, and the
    /// ones that are not where the page says.
    static func wrongWords(of preview: MarkdownPreview, text: String) async -> (told: Int, wrong: [String]) {
        let web = preview.webView
        let lines = text.components(separatedBy: "\n")
        var told = Set<String>(), wrong: [String] = []
        for y in stride(from: 0, through: 2400, by: 400) {
            let found = await pageJSON(web, """
                window.scrollTo(0, \(y));
                const seen = new Map();
                for (let y = 2; y < window.innerHeight; y += 7) for (let x = 2; x < window.innerWidth; x += 9) {
                  const at = kiriPreview.clicked(x, y);
                  if (at && /^[\\p{L}\\p{M}\\p{N}]+$/u.test(at.word)) seen.set([at.line, at.word, at.before].join(" "), at);
                }
                return { words: [...seen.values()] };
                """)
            for at in found?["words"] as? [[String: Any]] ?? [] {
                guard let line = at["line"] as? Int, let word = at["word"] as? String, let before = at["before"] as? Int,
                      told.insert("\(line) \(word) \(before)").inserted else { continue }
                let place = MarkdownHTML.place(of: word, after: before, inBlockAt: line, of: text)
                let rest = (lines[place.line - 1] as NSString).substring(from: place.column - 1)
                if !rest.hasPrefix(word) || (place == MarkdownPlace(line: line) && !lines[line - 1].hasPrefix(word)) { wrong.append("\(at) → \(place)") }
            }
        }
        return (told.count, wrong)
    }

    private static func blocksWithoutWords(_ preview: MarkdownPreview) async {
        let web = preview.webView, lines = wordsText.components(separatedBy: "\n")
        let others = await pageJSON(web, """
            const at = (what) => {
              const el = document.querySelector(what);
              el.scrollIntoView({ block: "center" });
              const range = document.createRange();
              range.selectNodeContents(el);
              const r = el.textContent && !el.matches("figure") ? range.getClientRects()[0] : el.getBoundingClientRect();
              const found = kiriPreview.clicked(r.left + Math.min(12, r.width / 2), r.top + r.height / 2);
              return found ? found.line + found.word : "none";
            };
            return { link: at("p a"), copy: at(".copy"), box: at(".check"), diagram: at("figure"), empty: kiriPreview.clicked(1, 1) ? "found" : "none",
                     front: at(".front-matter td"), raw: at("#kiri-page > div:not([class])"), title: at(".alert-title") };
            """) ?? [:]
        report(["link", "copy", "box", "diagram", "empty"].allSatisfy { others[$0] as? String == "none" },
               "a link, a button, a box, a diagram and the room beside the text are no words (\(others))")
        let mermaid = lines.firstIndex(of: "```mermaid").map { "\($0 + 1)" }, note = lines.firstIndex(of: "> [!NOTE]").map { "\($0 + 1)" }
        report(others["front"] as? String == "1" && others["raw"] as? String == mermaid && others["title"] as? String == note,
               "front matter is line 1, and HTML of the file the block before it (\(others))")
    }

    /// Double-clicks the `n`th `word` of the page as the mouse does, once it
    /// is in sight. The page's scroll place then.
    static func doubleClick(_ word: String, _ n: Int = 0, in web: WKWebView, scroll: Bool = true) async -> Double? {
        let at = await pageJSON(web, """
            const tree = document.createTreeWalker(document.getElementById("kiri-page"), NodeFilter.SHOW_TEXT);
            let left = \(n);
            while (tree.nextNode()) {
              const text = tree.currentNode;
              for (const match of text.data.matchAll(/(?<!\\p{L})\(word)(?!\\p{L})/gu)) {
                if (left-- > 0) continue;
                if (\(scroll)) text.parentElement.scrollIntoView({ block: "center" });
                await new Promise((r) => setTimeout(r, 300));
                const range = document.createRange();
                range.setStart(text, match.index);
                range.setEnd(text, match.index + match[0].length);
                const r = range.getClientRects()[0];
                return { x: r.left + r.width / 2, y: r.top + r.height / 2, scrolled: window.scrollY };
              }
            }
            return {};
            """)
        guard let x = at?["x"] as? Double, let y = at?["y"] as? Double, let window = web.window else { return nil }
        // (The text follows the page that was scrolled.)
        await settle(400)
        let point = web.convert(NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), to: nil)
        for count in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count,
                                                     pressure: 1) else { return nil }
                if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
            }
        }
        return at?["scrolled"] as? Double
    }

    private static func place(of part: String) -> Int { (wordsText as NSString).range(of: part).location }

    /// The caret is at `place` and in sight, and the text has the keyboard.
    static func isThere(_ text: KiriTextView, _ place: Int) -> Bool {
        text.selectedRange() == NSRange(location: place, length: 0) && text.window?.firstResponder === text
            && text.visibleCharacters()?.range.contains(place) == true
    }

    private static func clicksInPlace(_ tab: DocumentTab, _ preview: MarkdownPreview, _ text: KiriTextView) async {
        let web = preview.webView
        // Not from a script.
        text.setSelectedRange(NSRange(location: 0, length: 0))
        _ = await pageJSON(web, """
            for (const p of document.querySelectorAll("p")) p.dispatchEvent(new MouseEvent("dblclick", { bubbles: true, clientX: 60, clientY: 60 }));
            return {};
            """)
        // On a link: it opens (twice, here only noted), and the preview stays.
        final class Opened { var count = 0 }
        let opened = Opened()
        let before = DocumentLink.openedForTests
        DocumentLink.openedForTests = { _ in opened.count += 1 }
        _ = await doubleClick("link", in: web)
        await settle(400)
        DocumentLink.openedForTests = before
        report(tab.showsTextPreview && text.selectedRange().location == 0 && opened.count > 0,
               "a double-click on a link, or one that a script makes, goes nowhere (\(tab.showsTextPreview), \(opened.count) opened)")

        let far = place(of: "word of its own: n70.")
        _ = await doubleClick("word", await count(before: "n70.", in: web), in: web)
        await untilPreview { !tab.showsTextPreview }
        await settle(400)
        report(!tab.showsTextPreview && tab.container.window != nil && isThere(text, far),
               "a double-click on a word in the preview shows the text there (at \(text.selectedRange()), expected \(far), shown \(!tab.showsTextPreview))")
    }

    /// How many `word` the page has before the one in the paragraph that
    /// ends with `end` (its last).
    private static func count(before end: String, in web: WKWebView) async -> Int {
        let found = await pageJSON(web, """
            const text = document.createTreeWalker(document.getElementById("kiri-page"), NodeFilter.SHOW_TEXT);
            let n = 0;
            while (text.nextNode()) {
              n += [...text.currentNode.data.matchAll(/\\bword\\b/g)].length;
              if (text.currentNode.data.endsWith("\(end)")) break;
            }
            return { n };
            """)
        return (found?["n"] as? Int ?? 1) - 1
    }

    private static func clicksBeside(_ tab: DocumentTab, _ preview: MarkdownPreview, _ text: KiriTextView) async {
        let web = preview.webView
        ScrollSync.isOnForTests = true
        tab.controller.scroll(toTopLine: 0)
        await settle(200)
        report(tab.window?.tabs.togglePreviewBeside(source: .menu) == true, "the preview shows beside the text")
        await untilPreview { tab.previewsBeside && web.window != nil && preview.isReady }
        await settle(800)
        guard let clip = text.enclosingScrollView?.contentView else { return report(false, "the text beside the preview") }
        func scrolled() async -> Double { await pageJSON(web, "return { y: window.scrollY };")?["y"] as? Double ?? -1 }

        // In sight on both sides: both stay.
        var word = place(of: "word** again")
        let top = clip.bounds.minY
        var page = await doubleClick("word", 5, in: web, scroll: false)
        await untilPreview { text.selectedRange().location == word }
        await settle(700)
        var after = await scrolled()
        report(isThere(text, word) && clip.bounds.minY == top && page == after,
               "beside the text, a double-click moves the caret to the word, and neither side scrolls (at \(text.selectedRange()), expected \(word), text \(top) → \(clip.bounds.minY), page \(page ?? -1) → \(after))")

        // Scrolled by hand, the text with it.
        word = place(of: "word of its own: n40.")
        page = await doubleClick("word", await count(before: "n40.", in: web), in: web)
        await untilPreview { text.selectedRange().location == word }
        await settle(700)
        after = await scrolled()
        report(isThere(text, word) && page == after,
               "and so further down, where the text followed the page (at \(text.selectedRange()), expected \(word), page \(page ?? -1) → \(after))")

        // Each side by itself: only the text goes there.
        ScrollSync.isOnForTests = false
        word = place(of: "word of its own: n85.")
        let away = text.visibleCharacters()?.range.contains(word) == false
        page = await doubleClick("word", await count(before: "n85.", in: web), in: web)
        await untilPreview { text.selectedRange().location == word }
        await settle(700)
        after = await scrolled()
        report(away && isThere(text, word) && page == after,
               "without Sync Scrolling, the text scrolls to a word out of sight, and the page stays (at \(text.selectedRange()), expected \(word), page \(page ?? -1) → \(after))")

        // The page of another text: the start of the block.
        preview.show(text: wordsText.replacingOccurrences(of: "Paragraph 85 has", with: "Paragraph 85 had"), file: tab.document.location, line: nil)
        await settle(700)
        _ = await doubleClick("word", await count(before: "n85.", in: web), in: web)
        word = place(of: "Paragraph 85 has")
        await untilPreview { text.selectedRange().location == word }
        report(isThere(text, word), "when the text is not the one of the page, the start of the block (at \(text.selectedRange()), expected \(word))")
        report(!tab.document.isDocumentEdited && text.string == wordsText, "none of it changed the file")
        tab.window?.tabs.endSplit()
        await settle(300)
    }
}
#endif
