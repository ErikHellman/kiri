#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit

/// A CSV file as a table (`TablePreview`): `-KiriTableTest YES`, in a launch
/// with any small file. It makes CSV files of its own in the temporary
/// directory and opens them in a folder window. `docs/TESTING.md` lists
/// what it checks.
extension SelfTest {
    private static var tableStarted = false

    /// Also, in a launch with a CSV file, for pictures and for measuring:
    /// `-KiriTablePreview YES` shows it as a table and stays, and prints
    /// how long that took; `-KiriTableSort <column>` or `<column>:down`
    /// sorts by a column (1 is the first), `-KiriTableLine <n>` puts line n
    /// at the top, `-KiriTableSelect <n>` selects the first n rows, and
    /// `-KiriTableQuit YES` quits after that.
    static func tableFlags(_ textView: NSTextView) -> Bool {
        let defaults = UserDefaults.standard
        let test = defaults.bool(forKey: "KiriTableTest")
        guard test || defaults.bool(forKey: "KiriTablePreview") else { return false }
        guard !tableStarted else { return true }
        tableStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let window = textView.window as? DocumentNSWindow else { report(false, "a window for the table"); quit(); return }
            FrontEditor.shared.selfTestMain(window)
            Task { @MainActor in
                if test {
                    await tableStage(window)
                    reportStayedInTheBackground()
                    print("SELFTEST DONE table")
                    fflush(stdout)
                    quit()
                } else if let tab = window.tabs.selectedTab {
                    await tablePicture(tab)
                    if defaults.bool(forKey: "KiriTableQuit") { quit() }
                }
            }
        }
        return true
    }

    private static func tablePicture(_ tab: DocumentTab) async {
        let defaults = UserDefaults.standard, clock = ContinuousClock()
        func wait(_ done: () -> Bool) async {
            for _ in 0..<20_000 where !done() { try? await Task.sleep(for: .milliseconds(1)) }
        }
        func milliseconds(_ start: ContinuousClock.Instant) -> Int { Int((clock.now - start) / .milliseconds(1)) }
        var start = clock.now
        tab.setTextPreview(true)
        let blocked = milliseconds(start)
        await wait { tab.tablePreview?.isReady == true }
        guard let preview = tab.tablePreview, preview.isReady, let content = preview.content else {
            print("SELFTEST info no table")
            return
        }
        preview.table.displayIfNeeded()
        print("SELFTEST info table of \(content.rowCount) rows and \(content.columnCount) columns shown in \(milliseconds(start)) ms, the main thread busy for \(blocked) ms at first")
        let sort = (defaults.string(forKey: "KiriTableSort") ?? "").split(separator: ":")
        if let column = sort.first.flatMap({ Int($0) }) {
            for _ in 0..<(sort.count > 1 ? 2 : 1) {
                start = clock.now
                preview.sortClicked(column - 1)
                await wait { preview.isSettled }
                preview.table.displayIfNeeded()
                print("SELFTEST info sorted by column \(column) in \(milliseconds(start)) ms")
            }
        }
        if let line = defaults.string(forKey: "KiriTableLine").flatMap({ Int($0) }) { preview.table.scroll(toLine: line) }
        if let count = defaults.string(forKey: "KiriTableSelect").flatMap({ Int($0) }) {
            preview.table.body.select(IndexSet(integersIn: 0..<min(count, content.rowCount)))
        }
        fflush(stdout)
    }

    // MARK: The files

    private static let people = """
        Name,City,Age,Note
        Örjan,Oslo,41,"two
        lines"
        anna,Berlin,7,plain
        Bo,,1234,"say ""hi""\"
        Cecilia,Lima,-3
        item10,Rome,9,x,more
        item2,Rome,,"tab\there"

        """

    private static var tableFiles: [String: String] {
        let long = (1...400).map { row in (1...30).map { "r\(row)c\($0)" }.joined(separator: ",") }
        let wide = (0...60).map { row in (1...3_000).map { "\(row)x\($0)" }.joined(separator: ",") }
        return ["people.csv": people, "prices.csv": "Produkt;Pris\nBröd;1.234,50\nMjölk;12,5\nOst;99\n",
                "long.csv": ((1...30).map { "Column \($0)" }.joined(separator: ",") + "\n") + long.joined(separator: "\n") + "\n",
                "wide.csv": wide.joined(separator: "\n"), "broken.csv": "a,b\n1,\"open\n2,x\n", "tabs.tsv": "a\tb\n1\t2\n",
                "notes.md": "# Notes\n\nWords.\n"]
    }

    // MARK: The stage

    static func tableStage(_ original: NSWindow) async {
        let domain = Bundle.main.bundleIdentifier ?? "se.hellsoft.kiri"
        let before = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-table-test-\(getpid())").standardizedFileURL
        let root = dir.appendingPathComponent("tables")
        try? FileManager.default.removeItem(at: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, text) in tableFiles { try? text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        guard let window = await openFolderWindow(root) else { report(false, "a folder window opens for the table checks"); return }
        let f = SplitFixture(root: root.standardizedFileURL, window: window)
        let board = NSPasteboard.withUniqueName()
        TablePreview.pasteboardForTests = board
        FrontEditor.shared.selfTestMain(window)
        defer {
            TablePreview.pasteboardForTests = nil
            board.releaseGlobally()
            for tab in f.tabs.list { tab.document.updateChangeCount(.changeCleared) }
            window.performClose(nil)
            original.orderFront(nil)
            FrontEditor.shared.selfTestMain(original)
        }
        await settle(300)
        await switchChecks(f)
        if let people = f.tab("people.csv"), let preview = people.tablePreview {
            await sortChecks(f, preview)
            await selectionChecks(f, preview, board)
            await columnChecks(f, preview)
            await choiceChecks(f, people, preview)
            await leavingChecks(f, people, preview)
        } else {
            report(false, "the table of people.csv for the other checks")
        }
        await placeChecks(f)
        await besideChecks(f)
        await otherFileChecks(f)
        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == before,
               "the table writes nothing to the saved preferences")
    }

    private static func pressPreview(_ f: SplitFixture) async -> Bool {
        await f.press("\u{10}", unmodified: "p", [.control, .command], code: 35)
    }

    /// The table shows in the editor's place, and all work on it is done.
    private static func shown(_ f: SplitFixture, _ tab: DocumentTab) async -> Bool {
        await f.wait(5) { tab.tablePreview?.isReady == true && tab.tablePreview!.isSettled && tab.tablePreview!.table.superview === f.window.editorSlot }
    }

    /// The first cells of the rows, top to bottom.
    private static func column(_ column: Int, _ preview: TablePreview) -> [String] {
        guard let content = preview.content else { return [] }
        return (0..<content.rowCount).map { row in
            content.table.cell(column, ofRecord: content.record(ofRow: row)).map { content.table.text(of: $0) } ?? ""
        }
    }

    private static func lineNumbers(_ preview: TablePreview) -> [Int] {
        guard let content = preview.content else { return [] }
        return (0..<content.rowCount).map { content.line(ofRow: $0) }
    }

    private static func mouse(_ type: NSEvent.EventType, _ view: NSView, _ point: NSPoint, clicks: Int = 1,
                              _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0,
                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    private static func clickHeader(_ f: SplitFixture, _ preview: TablePreview, _ column: Int) async {
        let header = preview.table.header, frame = header.frame(ofColumn: column)
        header.mouseDown(with: mouse(.leftMouseDown, header, NSPoint(x: frame.midX, y: frame.midY)))
        header.mouseUp(with: mouse(.leftMouseUp, header, NSPoint(x: frame.midX, y: frame.midY)))
        _ = await f.wait { preview.isSettled }
    }

    private static func headerElement(_ preview: TablePreview, _ column: Int) -> TableColumnElement? {
        let all = preview.table.header.accessibilityChildren() as? [TableColumnElement] ?? []
        return all.indices.contains(column) ? all[column] : nil
    }

    // MARK: The checks

    /// ⌃⌘P and back, what shows, and the status bar.
    private static func switchChecks(_ f: SplitFixture) async {
        await f.open("people.csv")
        guard let tab = f.tab("people.csv") else { report(false, "people.csv opens"); return }
        report(!tab.showsTextPreview && tab.container.superview === f.window.editorSlot && tab.tablePreview == nil,
               "a CSV file opens as text, and no table is made for it")
        let item = f.menuItem("Table Preview")
        report(item?.isEnabled == true && item?.keyEquivalent == "p" && item?.keyEquivalentModifierMask == [.control, .command],
               "View ▸ Table Preview is on for a CSV file, on ⌃⌘P (\(item?.isEnabled ?? false))")
        let pressed = await pressPreview(f)
        let ready = await shown(f, tab)
        guard let preview = tab.tablePreview else { report(false, "⌃⌘P shows the table (pressed \(pressed))"); return }
        report(pressed && ready && tab.showsTextPreview && tab.container.superview == nil && f.window.firstResponder === preview.table.body,
               "⌃⌘P shows the table in the editor's place, with the keyboard (pressed \(pressed), ready \(ready))")
        report(f.menuItem("Table Preview")?.state == .on, "the menu item is ticked while the table shows")
        report(preview.content?.names == ["Name", "City", "Age", "Note"] && preview.content?.rowCount == 6 && preview.content?.columnCount == 5,
               "the first row is the header, and rows with too few or too many cells show (\(preview.content?.names ?? []), \(preview.content?.rowCount ?? -1) rows, \(preview.content?.columnCount ?? -1) columns)")
        report(lineNumbers(preview) == [2, 4, 5, 6, 7, 8], "each row has its line in the file, past a cell with two lines (\(lineNumbers(preview)))")
        report(tab.model.tableStatus == TableStatus(rows: 6, separator: .comma, hasHeader: true) && tab.model.tableStatus?.rowsText == "6 rows",
               "the status bar has the separator and the rows (\(String(describing: tab.model.tableStatus)))")
        report(preview.content?.formats.map(\.isNumeric).prefix(4) == [false, false, true, false], "a column with only numbers is one (it aligns right)")
        _ = await pressPreview(f)
        await settle(200)
        report(!tab.showsTextPreview && tab.container.superview === f.window.editorSlot && tab.model.tableStatus == nil
               && f.window.firstResponder === tab.container.textView && !tab.document.isDocumentEdited,
               "⌃⌘P again brings the text, its status bar and the keyboard back, the file unchanged")
        _ = await pressPreview(f)
        _ = await shown(f, tab)
    }

    /// A click on a header sorts up, then down, then not.
    private static func sortChecks(_ f: SplitFixture, _ preview: TablePreview) async {
        await clickHeader(f, preview, 2)
        report(column(2, preview) == ["-3", "7", "9", "41", "1234", ""], "a click on a header sorts ascending, by number, the empty cell last (\(column(2, preview)))")
        report(lineNumbers(preview) == [6, 4, 7, 2, 5, 8], "the line numbers go with their rows (\(lineNumbers(preview)))")
        report(headerElement(preview, 2)?.accessibilityLabel() == "Age" && headerElement(preview, 2)?.accessibilityValue() as? String == "Sorted ascending"
               && headerElement(preview, 2)?.accessibilitySortDirection() == .ascending
               && headerElement(preview, 0)?.accessibilityValue() as? String == "Not sorted",
               "VoiceOver reads the sort in the header (\(headerElement(preview, 2)?.accessibilityValue() ?? "-"))")
        await clickHeader(f, preview, 2)
        report(column(2, preview) == ["1234", "41", "9", "7", "-3", ""], "a second click sorts descending, the empty cell still last (\(column(2, preview)))")
        await clickHeader(f, preview, 2)
        report(preview.sort == nil && lineNumbers(preview) == [2, 4, 5, 6, 7, 8], "a third click brings the order of the file back (\(lineNumbers(preview)))")
        _ = headerElement(preview, 0)?.accessibilityPerformPress()
        _ = await f.wait { preview.isSettled }
        report(column(0, preview) == ["anna", "Bo", "Cecilia", "item2", "item10", "Örjan"], "a press from VoiceOver sorts text as the Finder does (\(column(0, preview)))")
        await clickHeader(f, preview, 1)
        report(column(0, preview) == ["anna", "Cecilia", "Örjan", "item10", "item2", "Bo"],
               "another column takes the sort over, and equal rows keep the order of the file (\(column(0, preview)))")
        // There and back: the sort stays.
        _ = await pressPreview(f)
        _ = await pressPreview(f)
        _ = await f.wait { preview.isSettled && preview.table.superview != nil }
        report(preview.sort == TableSort(column: 1) && column(0, preview).first == "anna", "the sort stays when the text was shown in between")
        preview.sortClicked(1)
        preview.sortClicked(1)
        _ = await f.wait { preview.isSettled }
    }

    /// Rows selected with the mouse and the keyboard, copied, and spoken.
    private static func selectionChecks(_ f: SplitFixture, _ preview: TablePreview, _ board: NSPasteboard) async {
        let body = preview.table.body
        func point(_ row: Int, _ column: Int = 0) -> NSPoint {
            NSPoint(x: preview.table.edges[column] + 5, y: body.frame(ofRow: row).midY)
        }
        func click(_ row: Int, _ modifiers: NSEvent.ModifierFlags = []) { body.mouseDown(with: mouse(.leftMouseDown, body, point(row), modifiers)) }
        func key(_ code: UInt16, _ character: Int, _ modifiers: NSEvent.ModifierFlags = []) {
            let text = String(UnicodeScalar(character)!)
            body.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers.union([.function, .numericPad]), timestamp: 0,
                                                windowNumber: f.window.windowNumber, context: nil, characters: text,
                                                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        }
        click(1)
        report(body.selection == [1], "a click selects a row")
        click(3, .shift)
        report(body.selection == [1, 2, 3], "a ⇧-click selects up to a row")
        click(2, .command)
        report(body.selection == [1, 3], "a ⌘-click takes a row out")
        click(0)
        key(125, NSDownArrowFunctionKey)
        report(body.selection == [1], "↓ selects the next row (\(body.selection.map { $0 }))")
        key(126, NSUpArrowFunctionKey, .shift)
        report(body.selection == [0, 1], "⇧↑ selects the one before as well (\(body.selection.map { $0 }))")
        preview.sortClicked(2)
        _ = await f.wait { preview.isSettled }
        report(body.selection == [1, 3], "a sort keeps the same rows selected, where they are now (\(body.selection.map { $0 }))")
        report(body.validateMenuItem(NSMenuItem(title: "", action: #selector(TableBody.copy(_:)), keyEquivalent: "")), "Copy is on with rows selected")
        body.copy(nil)
        report(board.string(forType: .string) == "anna\tBerlin\t7\tplain\nÖrjan\tOslo\t41\t\"two\nlines\"",
               "Copy puts the rows on the pasteboard as they show, with tabs, and quotes where a cell needs them (\(board.string(forType: .string) ?? "-"))")
        preview.sortClicked(2)
        preview.sortClicked(2)
        _ = await f.wait { preview.isSettled }
        let menu = body.menu(for: mouse(.rightMouseDown, body, point(2, 3)))
        report(menu?.items.map(\.title) == ["Copy Row", "Copy Cell"] && body.selection == [2],
               "a right-click selects its row and has Copy Row and Copy Cell (\(menu?.items.map(\.title) ?? []))")
        menu?.performActionForItem(at: 1)
        report(board.string(forType: .string) == "say \"hi\"", "Copy Cell copies the cell without its quotes (\(board.string(forType: .string) ?? "-"))")
        body.selectAll(nil)
        report(body.selection.count == 6, "Select All selects each row")
        report(body.toolTip(at: point(0, 3)) == "two\nlines", "the tooltip of a cell with two lines has both")
        let rows = body.accessibilityRows() as? [TableRowElement] ?? []
        report(rows.count == 6 && rows.first?.accessibilityLabel() == "Line 2. Name: Örjan. City: Oslo. Age: 41. Note: two…",
               "VoiceOver reads a row with the names of its columns (\(rows.first?.accessibilityLabel() ?? "-"))")
        body.select([])
    }

    /// Columns made wider with their edge, and the text size.
    private static func columnChecks(_ f: SplitFixture, _ preview: TablePreview) async {
        // (The person's own text size may be another.)
        setArgument(Prefs.textScaleKey, plist: 1.0)
        preview.restyle()
        let table = preview.table, header = table.header
        let frame = header.frame(ofColumn: 0), before = table.width(ofColumn: 0), edge = NSPoint(x: frame.maxX - 1, y: frame.midY)
        header.mouseDown(with: mouse(.leftMouseDown, header, edge))
        header.mouseDragged(with: mouse(.leftMouseDragged, header, NSPoint(x: edge.x + 70, y: edge.y)))
        header.mouseUp(with: mouse(.leftMouseUp, header, NSPoint(x: edge.x + 70, y: edge.y)))
        report(abs(table.width(ofColumn: 0) - before - 70) <= 1 && preview.sort == nil,
               "a drag on a column's edge makes it wider, and doesn't sort (\(before) → \(table.width(ofColumn: 0)))")
        let wide = NSPoint(x: header.frame(ofColumn: 0).maxX - 1, y: frame.midY)
        header.mouseDown(with: mouse(.leftMouseDown, header, wide, clicks: 2))
        _ = await f.wait { preview.isSettled }
        report(abs(table.width(ofColumn: 0) - before) <= 1, "a double-click there makes it fit its cells again (\(table.width(ofColumn: 0)))")
        let height = table.style.rowHeight
        setArgument(Prefs.textScaleKey, plist: 1.5)
        preview.restyle()
        report(table.style.rowHeight > height * 1.3 && table.width(ofColumn: 0) > before * 1.4, "the table follows the text size (rows \(height) → \(table.style.rowHeight) pt)")
        setArgument(Prefs.textScaleKey, plist: 1.0)
        preview.restyle()
    }

    /// The separator and the header, chosen in the status bar.
    private static func choiceChecks(_ f: SplitFixture, _ tab: DocumentTab, _ preview: TablePreview) async {
        preview.setHasHeader(false)
        _ = await f.wait { preview.isSettled }
        report(preview.content?.rowCount == 7 && preview.content?.title(ofColumn: 0) == "A" && tab.model.tableStatus?.hasHeader == false,
               "with First Row Is Header off, the first row is a row and the columns have letters (\(preview.content?.rowCount ?? -1) rows)")
        preview.setHasHeader(true)
        preview.setSeparator(.semicolon)
        _ = await f.wait { preview.isSettled }
        report(preview.content?.columnCount == 1 && tab.model.tableStatus?.separator == .semicolon, "another separator reads the text again (\(preview.content?.columnCount ?? -1) column)")
        preview.setSeparator(.comma)
        _ = await f.wait { preview.isSettled }
        report(preview.content?.columnCount == 5 && !tab.document.isDocumentEdited && tab.container.textView.string == people,
               "and back, the file and its text unchanged")
    }

    /// Find, Go to Line, an edit and another language show the text.
    private static func leavingChecks(_ f: SplitFixture, _ tab: DocumentTab, _ preview: TablePreview) async {
        func again() async { if !tab.showsTextPreview { tab.setTextPreview(true) }; _ = await shown(f, tab) }
        EditAction.find(.show)
        await settle(200)
        report(!tab.showsTextPreview && tab.model.find.isOpen, "Find shows the text")
        tab.model.find.close()
        await again()
        tab.model.goToLine.open()
        _ = await f.wait { !tab.showsTextPreview }
        report(!tab.showsTextPreview && tab.model.goToLine.isOpen, "Go to Line shows the text")
        tab.model.palette.close(focusEditor: true)
        let text = tab.container.textView
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.insertText("X", replacementRange: NSRange(location: 0, length: 0))
        await again()
        tab.document.undoManager?.undo()
        await settle(200)
        report(!tab.showsTextPreview && text.string == people, "an edit by a command (Undo) shows the text that it changed")
        await again()
        tab.model.language = .plainText
        tab.previewLanguageChanged()
        await settle(300)
        report(!tab.showsTextPreview && f.menuItem("Table Preview") == nil, "another language leaves the table (\(tab.showsTextPreview), \(f.menuItem("Table Preview")?.isEnabled ?? false))")
        tab.model.language = .csv
        _ = preview
    }

    /// Switching keeps the place, both ways, also with a sort.
    private static func placeChecks(_ f: SplitFixture) async {
        await f.open("long.csv")
        guard let tab = f.tab("long.csv") else { report(false, "long.csv opens"); return }
        func top() -> Int { (tab.controller.currentPosition()?.topLine ?? -1) + 1 }
        tab.controller.scroll(toTopLine: 149)
        await settle(200)
        let text = top()
        tab.setTextPreview(true)
        guard await shown(f, tab), let preview = tab.tablePreview else { report(false, "the table of long.csv shows"); return }
        report(preview.topLine == text && abs(text - 150) <= 1, "the table opens at the line at the top of the text (text \(text), table \(preview.topLine))")
        tab.setTextPreview(false)
        await settle(200)
        report(top() == text, "there and back without scrolling leaves the text where it was (\(top()))")
        tab.setTextPreview(true)
        _ = await shown(f, tab)
        preview.table.scroll(toLine: 300)
        tab.setTextPreview(false)
        await settle(200)
        report(abs(top() - 300) <= 1, "the text comes back at the row at the top of the table (\(top()))")
        tab.setTextPreview(true)
        _ = await shown(f, tab)
        // r399, r400 … r39: down by the name of the first column.
        preview.sortClicked(0)
        preview.sortClicked(0)
        _ = await f.wait { preview.isSettled }
        preview.table.scrollTo(row: 10, x: 0)
        let line = preview.content?.line(ofRow: 10) ?? -1
        tab.setTextPreview(false)
        await settle(200)
        report(abs(top() - line) <= 1 && line == 391, "also in a sorted table (line \(line), text \(top()))")
        tab.setTextPreview(true)
        _ = await shown(f, tab)
        report(preview.table.topRow == 10, "and back to that row (\(preview.table.topRow))")
        // The header stays, and goes sideways with the rows.
        preview.table.scrollTo(row: 100, x: preview.table.edges[4])
        report(preview.table.header.frame.minY == 0 && abs(preview.table.header.frame(ofColumn: 4).minX - preview.table.scroll.frame.minX) < 1,
               "the header stays at the top and over its columns when the rows scroll")
        preview.table.body.moveRight(nil)
        report(abs(preview.table.scroll.contentView.bounds.minX - preview.table.edges[5]) < 1, "→ scrolls to the next column")
    }

    /// Preview to the Side: the table follows typing.
    private static func besideChecks(_ f: SplitFixture) async {
        await f.open("prices.csv")
        guard let tab = f.tab("prices.csv") else { report(false, "prices.csv opens"); return }
        _ = await f.press("\u{10}", unmodified: "p", [.option, .control, .command], code: 35)
        let ready = await f.wait(6) {
            guard let table = tab.tablePreview?.table else { return false }
            return f.tabs.beside == .preview && f.tabs.panels.contains { $0.preview && f.window.slot(identity: $0.slot) === table.superview }
        }
        guard ready, let preview = tab.tablePreview else { report(false, "⌥⌃⌘P shows the table beside the text (\(f.layout))"); return }
        report(f.layout == "prices.csv* | prices.csv (preview)" && tab.model.tableStatus == nil,
               "⌥⌃⌘P shows the table beside the text, whose status bar stays (\(f.layout))")
        preview.sortClicked(1)
        _ = await f.wait { preview.isSettled }
        report(preview.content?.table.separator == .semicolon && column(1, preview) == ["12,5", "99", "1.234,50"],
               "semicolons are found, and decimal commas sort as numbers (\(column(1, preview)))")
        let text = tab.container.textView
        func type(_ new: String, at location: Int) { text.insertText(new, replacementRange: NSRange(location: location, length: 0)) }
        type("Te;50\n", at: (text.string as NSString).length)
        let followed = await f.wait { preview.isSettled && preview.content?.rowCount == 4 }
        report(followed && column(1, preview) == ["12,5", "50", "99", "1.234,50"] && preview.sort == TableSort(column: 1),
               "the table follows what is typed, still sorted (\(column(1, preview)))")
        type("Mitt ", at: 0)
        _ = await f.wait { preview.isSettled && preview.content?.names.first == "Mitt Produkt" }
        report(preview.sort == nil && preview.content?.sort == nil, "another header ends the sort (\(preview.content?.names ?? []))")
        f.tabs.focus(.right)
        await settle(150)
        report(f.window.firstResponder === preview.table.body, "⌥⌘→ moves the keyboard into the table")
        f.tabs.endSplit()
        await settle(200)
        tab.document.updateChangeCount(.changeCleared)
    }

    /// The preview tab going from file to file, a quote that never closes,
    /// tabs as the separator, and very many columns.
    private static func otherFileChecks(_ f: SplitFixture) async {
        await f.open("tabs.tsv", keep: false)
        guard let tab = f.tab("tabs.tsv"), tab.preview else { report(false, "tabs.tsv opens in the preview tab"); return }
        tab.setTextPreview(true)
        _ = await shown(f, tab)
        report(tab.tablePreview?.content?.table.separator == .tab && tab.tablePreview?.content?.columnCount == 2, "a .tsv file shows as a table, its tabs found")
        await f.open("broken.csv", keep: false)
        _ = await f.wait { tab.tablePreview?.content?.names == ["a", "b"] && tab.tablePreview!.isSettled && tab.tableNotice != nil }
        report(tab.showsTextPreview && tab.tableNotice?.contains("line 2") == true && tab.tablePreview?.content?.rowCount == 2,
               "the next CSV file stays a table; a quote that never closes is plain text, and the notice names its line (\(tab.tableNotice ?? "-"))")
        await f.open("notes.md", keep: false)
        await settle(300)
        report(tab.document.fileURL?.lastPathComponent == "notes.md" && !tab.showsTextPreview && tab.container.superview === f.window.editorSlot
               && tab.model.tableStatus == nil, "a Markdown file that takes the tab shows its text")
        await f.open("wide.csv")
        guard let wide = f.tab("wide.csv") else { report(false, "wide.csv opens"); return }
        let clock = ContinuousClock(), start = clock.now
        wide.setTextPreview(true)
        let ready = await shown(f, wide)
        wide.tablePreview?.table.displayIfNeeded()
        let time = clock.now - start
        report(ready && wide.tablePreview?.content?.columnCount == 3_000 && time < .seconds(1), "3,000 columns show in less than a second (\(time))")
        wide.setTextPreview(false)
    }
}
#endif
