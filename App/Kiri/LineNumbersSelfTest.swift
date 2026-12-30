#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriLineNumbersTest YES` (and part of `-KiriBehaviorTest`): View ▸
/// Show Line Numbers, in a JSON file of the test's own. Without the numbers
/// the text has their room, the arrows of folding still work, and the text
/// stays where it was scrolled to. The setting is changed among the
/// launch's arguments, so nothing is saved.
extension SelfTest {
    static func lineNumbersStage(_ window: NSWindow) async {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-line-numbers-test-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let given = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.lineNumbersKey]
        let domain = Bundle.main.bundleIdentifier ?? ""
        let saved = UserDefaults.standard.persistentDomain(forName: domain)?[Prefs.lineNumbersKey] as? Bool
        defer {
            setArgument(Prefs.lineNumbersKey, plist: given)
            try? FileManager.default.removeItem(at: folder)
            window.makeKeyAndOrderFront(nil)
            FrontEditor.shared.selfTestMain(window)
        }
        setArgument(Prefs.lineNumbersKey, plist: true)

        // Long lines, so that they wrap at another place in another width.
        let words = (0..<40).map { "word\($0)" }.joined(separator: " ")
        let items = (0..<150).map { "  {\n    \"n\": \($0),\n    \"text\": \"\(words)\"\n  }" }
        guard let tab = await openLongText("[\n" + items.joined(separator: ",\n") + "\n]\n", "numbers.json", in: folder) else {
            report(false, "the line numbers test's file opens"); return
        }
        for _ in 0..<250 where tab.controller.folding?.regions.isEmpty != false { await settle(20) }
        let gutter = tab.container.gutter, scroll = tab.container.scrollView
        func menuState() -> NSControl.StateValue? {
            guard let main = NSApp.mainMenu else { return nil }
            FrontEditor.shared.selfTestMain(tab.window)
            updateMenu(main)
            return main.item(withTitle: "View")?.submenu?.items.first { $0.title == KiriCommands.lineNumbersTitle }?.state
        }
        func show(_ shows: Bool) async {
            setArgument(Prefs.lineNumbersKey, plist: shows)
            for _ in 0..<80 where gutter.showsNumbers != shows { await settle(25) }
            tab.container.layoutSubtreeIfNeeded()
            await settle(150)
        }
        func topLine() -> Int { tab.controller.currentPosition()?.topLine ?? -1 }

        let wide = gutter.frame.width
        report(gutter.showsNumbers && wide > 40 && menuState() == .on && inked(gutter),
               "the line numbers show, and View ▸ Show Line Numbers is on (\(wide) pt)")
        tab.controller.goTo(line: 300)
        await settle(200)
        let top = topLine()

        await show(false)
        let narrow = LineNumberGutter.margin + LineNumberGutter.foldWidth
        report(!gutter.showsNumbers && gutter.frame.width == narrow && scroll.frame.minX == narrow && menuState() == .off,
               "off, the text has their room (\(gutter.frame.width) pt, the text at \(scroll.frame.minX))")
        report(!inked(gutter), "and no number is drawn")
        report(top > 0 && topLine() == top, "the line at the top stays there (\(top), \(topLine()))")

        // The arrows of folding keep their place beside the text.
        if let folding = tab.controller.folding,
           let row = gutter.visibleRows().first(where: { folding.state(ofLine: $0.line) == .open }) {
            let arrow = NSPoint(x: gutter.bounds.width - 15, y: row.top + row.height / 2)
            report(gutter.foldLine(at: arrow) == row.line, "the arrows of folding are still there")
            folding.toggle(line: row.line)
            await settle(80)
            report(folding.state(ofLine: row.line) == .folded && inked(gutter), "and a folded line shows its arrow")
            folding.unfoldAll()
            await settle(80)
        } else {
            report(false, "a line that folds shows")
        }

        // A file that opens now has none from the start.
        if let other = await openLongText("one\ntwo\n", "other.txt", in: folder) {
            report(!other.container.gutter.showsNumbers && other.container.gutter.frame.width == LineNumberGutter.margin,
                   "a file opened now shows none (\(other.container.gutter.frame.width) pt)")
            closeTab(of: other.document)
            await settle(100)
        } else {
            report(false, "a second file opens")
        }
        SelfTest.show(tab.document)
        await settle(200)

        let before = topLine()
        await show(true)
        report(gutter.showsNumbers && gutter.frame.width == wide && menuState() == .on && inked(gutter),
               "on again, the numbers are back (\(gutter.frame.width) pt)")
        report(topLine() == before, "and the line at the top stays there (\(before), \(topLine()))")
        closeTab(of: tab.document)
        await settle(100)
        report(UserDefaults.standard.persistentDomain(forName: domain)?[Prefs.lineNumbersKey] as? Bool == saved,
               "the setting is not saved")
    }

    /// Something is drawn in `view`.
    private static func inked(_ view: NSView) -> Bool {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 { return true }
        }
        return false
    }
}
#endif
