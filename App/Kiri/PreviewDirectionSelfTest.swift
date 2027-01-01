#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import KiriMarkdown
import WebKit

extension SelfTest {
    /// Each kind of block in Hebrew, and some in English between them.
    private static let hebrewText = """
        ---
        title: מדריך לגינה
        author: Dana
        ---

        # גינה קטנה

        הפקודה `git add .` שומרת את Kiri, **ואחר כך** ממשיכה (סוף). נִקּוּד גם.

        English stays at the left, with one שלום in it.

        - פריט ראשון
          - פריט בתוך פריט
        - English (item).

        - [ ] משימה פתוחה
        - [x] משימה גמורה

        > ציטוט קצר

        > [!NOTE]
        > הערה חשובה

        | שם | גיל |
        |---|---|
        | דנה | 31 |

        ```swift
        let name = "שלום" // הערה
        ```


        """ + (1...90).map { "פסקה \($0) עם מילה, ועוד מילה משלה: n\($0).\n" }.joined(separator: "\n")

    /// Hebrew in the Markdown preview: a block starts at the side of its
    /// first letter, with its bullet, task box, border and first column; code
    /// stays from left to right; and the boxes, a double-click on a word and
    /// Sync Scrolling work as in any other text. In a tab of the test's own.
    static func previewDirectionStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-preview-direction-\(getpid())")
        let url = folder.appendingPathComponent("hebrew.md")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(hebrewText.utf8).write(to: url)
        defer {
            ScrollSync.isOnForTests = nil
            try? FileManager.default.removeItem(at: folder)
        }
        guard let document = await openPreviewForTest(url), let tab = DocumentWindow.tab(of: document) else {
            return report(false, "a Hebrew Markdown file")
        }
        tab.setTextPreview(true)
        await untilPreview { tab.markdownPreview?.isReady == true && tab.markdownPreview?.webView.window != nil }
        guard let preview = tab.markdownPreview, let text = tab.controller.textView else {
            return report(false, "the preview of a Hebrew file")
        }
        await sidesOfBlocks(preview.webView)
        await codeInHebrew(preview.webView)
        await hebrewBox(preview.webView)
        let words = await wrongWords(of: preview, text: hebrewText)
        report(words.told > 150 && words.wrong.isEmpty, "each word of a Hebrew page is in the text where the page says (\(words.told) words, wrong: \(words.wrong.prefix(5)))")
        await hebrewBeside(tab, preview, text)
        report(!document.isDocumentEdited && text.string == hebrewText, "the preview of a Hebrew file changes nothing in it")
        tab.window?.tabs.close(tab.id)
        await settle(300)
        await hebrewMail(folder)
    }

    /// The lines of a mail as text: each has its own side, as in the editor.
    private static func hebrewMail(_ folder: URL) async {
        let url = folder.appendingPathComponent("hebrew.eml")
        let mail = "From: Dana <dana@example.com>\nSubject: Garden\nContent-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: 8bit\n\nשלום לך\nHello there\n123\n\n> ציטוט\n"
        try? Data(mail.utf8).write(to: url)
        guard let document = await openPreviewForTest(url), let tab = DocumentWindow.tab(of: document) else {
            return report(false, "a Hebrew mail")
        }
        tab.setTextPreview(true)
        await untilPreview { tab.markdownPreview?.isReady == true && tab.markdownPreview?.webView.window != nil }
        guard let web = tab.markdownPreview?.webView else { return report(false, "the preview of a Hebrew mail") }
        let found = await pageJSON(web, places + """
            const lines = page.querySelector(".mail-text .lines"), quote = page.querySelector(".mail-text blockquote");
            return { hebrew: side(lines, "שלום"), english: side(lines, "Hello"), digits: side(lines, "123"),
                     quote: getComputedStyle(quote).borderRightWidth };
            """) ?? [:]
        report(["hebrew": "right", "english": "left", "digits": "left", "quote": "3px"].allSatisfy { found[$0.key] as? String == $0.value },
               "each line of a mail starts at the side of its first letter (\(found))")
        tab.window?.tabs.close(tab.id)
        await settle(300)
    }

    /// For the scripts here: a block by its words, and where a part of it is.
    private static let places = """
        const page = document.getElementById("kiri-page");
        const block = (tag, words) => [...page.querySelectorAll(tag)].find((el) => el.textContent.includes(words));
        const at = (el, words) => {
          const tree = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
          while (tree.nextNode()) {
            const i = tree.currentNode.data.indexOf(words);
            if (i < 0) continue;
            const range = document.createRange();
            range.setStart(tree.currentNode, i);
            range.setEnd(tree.currentNode, i + words.length);
            return range.getBoundingClientRect();
          }
          return null;
        };
        /* The side of its column that the start of \\`words\\` is at. */
        const side = (el, words) => {
          const style = getComputedStyle(el), box = el.getBoundingClientRect(), r = at(el, words);
          const left = box.left + parseFloat(style.paddingLeft) + parseFloat(style.borderLeftWidth);
          const right = box.right - parseFloat(style.paddingRight) - parseFloat(style.borderRightWidth);
          return Math.abs(r.left - left) < 2 ? "left" : Math.abs(r.right - right) < 2 ? "right" : `${r.left - left} ${right - r.right}`;
        };
        """.replacingOccurrences(of: "\\`", with: "`")

    private static func sidesOfBlocks(_ web: WKWebView) async {
        let found = await pageJSON(web, places + """
            const border = (el) => { const s = getComputedStyle(el); return [s.borderLeftWidth, s.borderRightWidth].join(" "); };
            const item = block("li > p", "פריט ראשון"), inner = block("li li > p", "בתוך"), other = block("li > p", "English");
            const quote = block("blockquote", "ציטוט"), note = page.querySelector(".alert");
            const cells = [...page.querySelectorAll(".table th")].map((el) => el.getBoundingClientRect().left);
            return {
              heading: side(block("h1", "גינה"), "גינה"), text: side(block("p", "הפקודה"), "הפקודה"),
              english: side(block("p", "English stays"), "English"),
              item: side(item, "פריט"), inner: side(inner, "פריט"), other: side(other, "."),
              bullet: getComputedStyle(other).direction, order: at(other, "English").left < at(other, ".").left,
              indent: page.getBoundingClientRect().right - item.getBoundingClientRect().right > 20
                && inner.getBoundingClientRect().right < item.getBoundingClientRect().right - 10
                && Math.abs(inner.getBoundingClientRect().left - item.getBoundingClientRect().left) < 1,
              quote: border(quote), note: border(note), title: side(note.querySelector("p:not(.alert-title)"), "הערה"),
              table: side(block("td", "דנה"), "דנה"), columns: cells.length === 2 && cells[0] > cells[1],
              value: side(block(".front-matter td", "מדריך"), "מדריך"), author: side(block(".front-matter td", "Dana"), "Dana"),
            };
            """) ?? [:]
        func all(_ names: [String], _ value: String) -> Bool { names.allSatisfy { found[$0] as? String == value } }
        report(all(["heading", "text", "item", "inner", "title", "table", "value"], "right") && all(["english", "author"], "left"),
               "each block of the preview starts at the side of its first letter (\(found))")
        report(all(["other"], "right") && found["indent"] as? Bool == true
                   && found["bullet"] as? String == "rtl" && found["order"] as? Bool == true,
               "the items of a Hebrew list, and of a list in it, go in from the right, an English one too (\(found))")
        report(all(["quote", "note"], "0px 3px") && found["columns"] as? Bool == true,
               "a quote and an alert have their line at the right, and a table its first column (\(found))")
    }

    private static func codeInHebrew(_ web: WKWebView) async {
        let found = await pageJSON(web, places + """
            const p = block("p", "הפקודה"), code = p.querySelector("code"), swift = page.querySelector(".code pre code");
            const order = (el, words) => words.map((w) => at(el, w).left).every((x, i, all) => i === 0 || all[i - 1] < x);
            return { inline: order(code, ["git", "add", "."]), before: at(p, "הפקודה").left > at(p, "שומרת").right,
                     block: order(swift, ["let", "name", "=", "שלום", "//", "הערה"]), side: side(swift.parentElement, "let"),
                     tokens: [".syn-string", ".syn-comment"].every((c) => swift.querySelector(c) !== null) };
            """) ?? [:]
        report(["inline", "before", "block", "tokens"].allSatisfy { found[$0] as? Bool == true } && found["side"] as? String == "left",
               "code runs from left to right, in a Hebrew sentence and with Hebrew strings and comments (\(found))")
    }

    /// The box of a task is where it shows: a click there ticks it.
    private static func hebrewBox(_ web: WKWebView) async {
        let found = await pageJSON(web, places + """
            const task = block("li.task", "פתוחה"), check = task.querySelector(".check");
            check.scrollIntoView({ block: "center" });
            const r = check.getBoundingClientRect(), words = at(task, "משימה");
            const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
            hit.click();
            const ticked = task.classList.contains("done");
            hit.click();
            return { right: r.left >= words.right && r.left - words.right < 20, hit: hit === check, ticked, back: !task.classList.contains("done") };
            """) ?? [:]
        report(["right", "hit", "ticked", "back"].allSatisfy { found[$0] as? Bool == true },
               "the box of a Hebrew task is at the right of its words, and a click ticks it (\(found))")
    }

    private static func hebrewBeside(_ tab: DocumentTab, _ preview: MarkdownPreview, _ text: KiriTextView) async {
        ScrollSync.isOnForTests = true
        report(tab.window?.tabs.togglePreviewBeside(source: .menu) == true, "the preview shows beside a Hebrew text")
        await untilPreview { tab.previewsBeside && preview.webView.window != nil && preview.isReady }
        await settle(600)
        let lines = hebrewText.components(separatedBy: "\n")
        let wanted = (lines.firstIndex { $0.hasPrefix("פסקה 40 ") } ?? 0) + 1
        tab.controller.scroll(toTopLine: wanted - 1)
        await untilPreview { abs(preview.topLine - wanted) <= 2 }
        report(abs(preview.topLine - wanted) <= 2, "a Hebrew page follows its text to line \(wanted) (at \(preview.topLine))")

        // (The paragraphs have "מילה" twice each; the last one of the 42nd.)
        let place = (hebrewText as NSString).range(of: "מילה משלה: n42.").location
        _ = await doubleClick("מילה", 2 * 42 - 1, in: preview.webView, scroll: false)
        await untilPreview { text.selectedRange().location == place }
        report(isThere(text, place), "a double-click on a Hebrew word moves the caret to it (at \(text.selectedRange()), expected \(place))")
        tab.window?.tabs.endSplit()
        await settle(300)
    }
}
#endif
