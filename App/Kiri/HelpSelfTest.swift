#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import KiriMarkdown
import WebKit

extension SelfTest {
    private static var startedHelp = false

    /// Debug flags of the help (`HelpWindow`), read when an editor comes up.
    ///
    /// - `-KiriShowHelp <article>`: the window with that article (or `YES`
    ///   for none), for a picture of it.
    /// - `-KiriHelpTest YES`: `helpStage` alone.
    static func helpFlags(_ textView: NSTextView) -> Bool {
        let defaults = UserDefaults.standard
        if let article = defaults.string(forKey: "KiriShowHelp"), !startedHelp {
            startedHelp = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { HelpWindow.show(article == "YES" ? nil : article) }
            return true
        }
        if defaults.bool(forKey: "KiriHelpTest"), !startedHelp {
            startedHelp = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let window = textView.window as? DocumentNSWindow, let model = FrontEditor.shared.editor(in: window) else {
                    report(false, "a window for the help checks"); quit(); return
                }
                FrontEditor.shared.selfTestMain(window)
                Task { @MainActor in
                    await helpStage(window, model: model, textView: textView)
                    reportStayedInTheBackground()
                    print("SELFTEST DONE help")
                    fflush(stdout)
                    quit()
                }
            }
            return true
        }
        return false
    }

    private static func helpWait(until done: () async -> Bool) async -> Bool {
        for _ in 0..<160 {
            if await done() { return true }
            await settle(25)
        }
        return await done()
    }

    private static func helpWindow() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == HelpWindow.windowID && $0.isVisible }
    }

    /// The web view of the article, and the text that its page shows.
    private static func helpPage() -> WKWebView? {
        func find(_ view: NSView?) -> WKWebView? {
            guard let view else { return nil }
            return view as? WKWebView ?? view.subviews.lazy.compactMap(find).first
        }
        return find(helpWindow()?.contentView)
    }

    private static func helpText() async -> String {
        guard let page = helpPage() else { return "" }
        return await withCheckedContinuation { done in
            page.evaluateJavaScript("document.body ? document.body.innerText : ''", in: nil, in: .defaultClient) { result in
                done.resume(returning: (try? result.get()) as? String ?? "")
            }
        }
    }

    /// Help ▸ Kiri Help: the articles, the search, the keys in the text, the
    /// button that runs the command, the palette after `?`, the search of
    /// the Help menu, and what the usage analytics get.
    static func helpStage(_ window: DocumentNSWindow, model: EditorModel, textView: NSTextView) async {
        var sent: [[String: Any]] = []
        Telemetry.helpSearchForTests = { sent.append($0) }
        defer { Telemetry.helpSearchForTests = nil }

        report(!HelpLibrary.shared.isLoaded, "the articles are not read at launch")
        await helpWindowStage(window, model: model, sent: { sent })
        sent = []
        await helpPaletteStage(model, sent: { sent })
        await helpMenuStage()
    }

    private static func helpWindowStage(_ document: DocumentNSWindow, model editor: EditorModel, sent: () -> [[String: Any]]) async {
        guard let main = NSApp.mainMenu else { return report(false, "a menu bar") }
        updateMenu(main)
        guard let menu = main.items.compactMap(\.submenu).first(where: { $0.items.contains { $0.title == KiriCommands.helpTitle } }),
              let item = menu.items.firstIndex(where: { !$0.isSeparatorItem && !$0.isHidden }) else {
            return report(false, "Help ▸ Kiri Help is in the menu bar")
        }
        report(menu.items[item].title == KiriCommands.helpTitle, "Kiri Help is first in the Help menu (\(menu.items[item].title))")
        menu.performActionForItem(at: item)
        guard await helpWait(until: { helpWindow() != nil && HelpLibrary.shared.isLoaded }), let model = HelpWindow.model else {
            return report(false, "Help ▸ Kiri Help opens the window")
        }
        let library = HelpLibrary.shared
        report(library.articles.count >= 63 && library.book?.sections.count ?? 0 >= 5,
               "the app has the articles (\(library.articles.count) in \(library.book?.sections.count ?? 0) sections)")
        let unknown = library.articles.flatMap { article in
            (article.namedCommands + [article.command].compactMap(\.self)).filter { HelpCommands.html($0) == nil }
        }
        report(unknown.isEmpty, "every command that an article names is one of Kiri's (\(unknown))")
        report(helpPage() == nil, "no web view before an article is open")

        // Typing, ↓, Return.
        await settle(300)
        guard let window = helpWindow() else { return }
        report((window.firstResponder as? NSTextView)?.isFieldEditor == true, "the search field has the keyboard")
        await typeKeys("multiple cursors", in: window)
        report(model.query == "multiple cursors" && model.found.articles.first?.id == "multi-caret" && model.highlighted == "multi-caret",
               "typing “multiple cursors” finds its article (\(model.query), \(model.found.articles.map(\.id)))")
        await typeKeys("\r", in: window)
        let opened = await helpWait(until: { await helpText().contains("Add a caret on more than one line") })
        report(opened && model.article == "multi-caret", "Return opens it")
        let text = await helpText()
        let key = HelpCommands.key(.addCaretBelow)?.glyphs ?? "?"
        report(text.contains("Press \(key)") && !text.contains("{"), "the text has the keys that Kiri has now (\(key))")
        report(text.contains("See also"), "it links to other articles")
        let first = sent()
        report(first.count == 1 && first[0]["query"] as? String == "multiple cursors" && first[0]["article"] as? String == "multi-caret"
               && first[0]["position"] as? Int == 1 && first[0]["place"] as? String == "window",
               "the search is counted one time, with the article (\(first))")

        // A link in the page to another article.
        _ = try? await helpPage()?.evaluateJavaScript("document.querySelector('.see-also a').click()", in: nil, contentWorld: .defaultClient)
        let linked = await helpWait(until: { model.article != "multi-caret" })
        report(linked && model.article == library.book?["multi-caret"]?.related.first, "a link opens the other article (\(model.article ?? "-"))")

        // A command without a key is named by its menu.
        model.open("split")
        _ = await helpWait(until: { await helpText().contains("side") })
        report(await helpText().contains("View ▸ Swap Sides"), "a command without a key is named by its place in the menus")

        // The button.
        let wrapped = UserDefaults.standard.object(forKey: Prefs.wrapLinesKey) as? Bool ?? true
        model.open("multi-caret")
        let caretsBefore = editor.controller?.textView?.carets.several?.carets.count ?? 1
        model.run(.addCaretBelow)
        let ran = await helpWait(until: { (editor.controller?.textView?.carets.several?.carets.count ?? 1) > caretsBefore })
        report(ran && model.note == nil, "the article's button runs the command in the document window")
        editor.controller?.textView?.carets.collapse()
        report(wrapped == (UserDefaults.standard.object(forKey: Prefs.wrapLinesKey) as? Bool ?? true), "no setting changed")
        model.run(.highlightText)
        report(await helpWait(until: { model.note != nil }), "a command that is off for this file says so")

        // A search that is given up, and what is never sent.
        let before = sent().count
        model.query = "print on paper"
        model.query = ""
        report(sent().count == before + 1 && sent().last?["article"] == nil, "a search that is given up is counted without an article (\(sent().last ?? [:]))")
        model.query = "me@example.com"
        model.query = ""
        model.query = "/Users/me/secret.txt"
        model.query = ""
        report(sent().count == before + 1, "an address and a path are not counted")

        // Escape clears, then closes.
        window.makeKeyAndOrderFront(nil)
        model.query = "wrap"
        await settle(200)
        await typeKeys("\u{1b}", in: window, anywhere: true)
        report(await helpWait(until: { model.query.isEmpty }) && helpWindow() != nil, "Escape takes the search away first")
        await typeKeys("\u{1b}", in: window, anywhere: true)
        report(await helpWait(until: { helpWindow() == nil }) && HelpWindow.model == nil, "Escape closes the help")
    }

    private static func helpPaletteStage(_ editor: EditorModel, sent: () -> [[String: Any]]) async {
        func ids(_ palette: PaletteController) -> [String] { palette.rows.map(\.id) }
        let palette = editor.palette
        palette.open(with: "?")
        report(palette.mode == .help && palette.rows.count == HelpLibrary.shared.articles.count, "“?” in the palette lists every article (\(palette.rows.count))")
        palette.text = "?save as root"
        report(ids(palette).contains("help:remote-save") && palette.rows.allSatisfy { $0.id.hasPrefix("help:") },
               "“?save as root” finds articles only (\(ids(palette).prefix(3)))")
        palette.text = "wrap long lines"
        let rows = palette.rows
        let help = rows.filter { $0.id.hasPrefix("help:") }
        report((1...PaletteController.helpRowLimit).contains(help.count) && rows.suffix(help.count).map(\.id) == help.map(\.id),
               "without “?” the best articles are below the rest (\(ids(palette)))")
        report(sent().count == 1 && sent().first?["query"] as? String == "save as root" && sent().first?["place"] as? String == "palette",
               "only the text after “?” is counted (\(sent()))")
        if let row = help.first {
            palette.run(row)
            report(await helpWait(until: { helpWindow() != nil }) && HelpWindow.model?.article == String(row.id.dropFirst(5)) && !palette.isOpen,
                   "an article in the palette opens in the help window")
            report(sent().count == 1, "a search of files and commands is never sent")
            helpWindow()?.close()
        }
        palette.close()
    }

    private static func helpMenuStage() async {
        let search = HelpMenuSearch()
        var items: [Any]?
        search.searchForItems(withSearch: "dark mode", resultLimit: 10) { items = $0 }
        _ = await helpWait(until: { items != nil })
        let titles = (items ?? []).map { search.localizedTitles(forItem: $0).first ?? "" }
        report(titles.first == HelpLibrary.shared.book?["theme"]?.title, "the search of the Help menu finds articles (\(titles))")
        if let item = items?.first {
            search.performAction(forItem: item)
            report(await helpWait(until: { HelpWindow.model?.article == "theme" }), "and opens one")
            helpWindow()?.close()
        }
        report(await helpWait(until: { HelpWindow.model == nil }), "the help window is taken apart when it closes")
    }
}
#endif
