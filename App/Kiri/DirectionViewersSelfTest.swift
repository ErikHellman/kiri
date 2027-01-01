#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit

/// The rest of `-KiriTextDirectionTest YES` (`DirectionSelfTest.swift`):
/// Hebrew and Arabic in the viewer of large files and in the table of a CSV
/// file. What is drawn is checked too: where the ink of a line or a cell is.
extension SelfTest {
    private static let largeHebrew: String = {
        let long = String(repeating: "מילה ועוד אחת ", count: 40) + "סוףהשורה"
        let lines = ["שלום עולם, זה טקסט קצר", "Hello world", "123 مرحبا بالعالم", "שלום Kiri עולם (סוף)", long, ""]
        return lines.joined(separator: "\n") + "\n" + (0..<400).map { "שורה קצרה \($0)\n" }.joined()
    }()

    private static func openLarge(_ text: String, _ name: String, in folder: URL) async -> (DocumentTab, LargeFileView)? {
        guard let tab = await openLongText(text, name, in: folder), let view = tab.largeViewer?.view else {
            report(false, "\(name) opens in the viewer of large files")
            return nil
        }
        for _ in 0..<100 where view.file.lineCount < 300 { await settle(20) }
        view.window?.makeFirstResponder(view)
        return (tab, view)
    }

    /// "R" for a line that ends at the right edge of its room, "L" for one that starts at the left.
    private static func sides(_ view: LargeFileView, _ lines: Range<Int>) -> String {
        let edges = view.edgesForTests
        return lines.map { line in
            let ends = view.endsForTests(line)
            return ends.allSatisfy { abs($0.right - edges.right) < 0.01 } ? "R" : ends.allSatisfy { abs($0.left - edges.left) < 0.01 } ? "L" : "?"
        }.joined()
    }

    private static func mouse(_ type: NSEvent.EventType, _ view: NSView, _ point: NSPoint, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    private static func selectedText(_ view: LargeFileView) -> String { String(decoding: view.file.read(view.selectedBytes), as: UTF8.self) }

    /// The left and the right end of what is drawn in `rect` of `view`, besides its background.
    private static func ink(_ view: NSView, _ rect: NSRect) -> ClosedRange<CGFloat>? {
        guard let picture = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: picture)
        let scale = CGFloat(picture.pixelsWide) / rect.width
        func color(_ x: Int, _ y: Int) -> [CGFloat] {
            guard let c = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [0, 0, 0, 0] }
            return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
        }
        let plain = color(0, 0)
        let columns = (0..<picture.pixelsWide).filter { x in
            (0..<picture.pixelsHigh).contains { y in zip(color(x, y), plain).contains { abs($0 - $1) > 0.25 } }
        }
        guard let first = columns.first, let last = columns.last else { return nil }
        return (rect.minX + CGFloat(first) / scale)...(rect.minX + CGFloat(last + 1) / scale)
    }

    // MARK: Large files

    static func directionInLargeFiles(_ folder: URL) async {
        LargeFileAnswer.forTests = .readOnly
        KiriDocument.largeFileThresholdForTests = 4096
        setArgument(Prefs.wrapLinesKey, plist: true)
        defer {
            LargeFileAnswer.forTests = nil
            KiriDocument.largeFileThresholdForTests = nil
            setArgument(Prefs.wrapLinesKey, plist: true)
        }
        await largeFileWraps(folder)
        await largeFileWithoutWrapping(folder)

        // Code, by the name of the file.
        let json = "{\n  \"שלום\": \"עולם\",\n\"א\": [\n" + String(repeating: "\"שורה\",\n", count: 400) + "1]}\n"
        guard let (tab, view) = await openLarge(json, "large.json", in: folder) else { return }
        report(sides(view, 0..<4) == "LLLL", "in a large JSON file every line is at the left (\(sides(view, 0..<4)))")
        closeTab(of: tab.document)
        await settle(60)
    }

    private static func largeFileWraps(_ folder: URL) async {
        guard let (tab, view) = await openLarge(largeHebrew, "large.txt", in: folder) else { return }
        report(view.wraps && view.endsForTests(4).count > 2 && sides(view, 0..<7) == "RLRRRLR",
               "a large text has each line, and all that it wraps to, at the side of its first letter (\(sides(view, 0..<7)))")
        let lines = largeHebrew.components(separatedBy: "\n")
        let edges = view.edgesForTests
        func row(_ line: Int) -> CGFloat { view.pointForTests(LargePosition(line: line, column: 0))!.y }
        let drawn = [0, 1].map { ink(view, NSRect(x: edges.left - 3, y: row($0) - 7, width: edges.right - edges.left + 6, height: 14)) }
        let ends = [0, 1].map { view.endsForTests($0)[0] }
        report(zip(drawn, ends).allSatisfy { ink, ends in ink.map { abs($0.lowerBound - ends.left) < 4 && abs($0.upperBound - ends.right) < 4 } ?? false },
               "they are drawn there (\(drawn), \(ends))")
        // (The spaces that a visual line ends with hang over its left end.)
        let below = ink(view, NSRect(x: edges.left - 3, y: row(4) - 7, width: edges.right - edges.left + 6, height: 14))
        report(below.map { abs($0.upperBound - edges.right) < 3 } ?? false, "and so is a line that wraps (\(String(describing: below)) of \(edges))")

        // Clicks, drags and double-clicks.
        let wrong = [0, 2, 3].flatMap { line in
            (0..<lines[line].utf16.count).filter { column in
                // (A place between two directions is in two places.)
                let p = LargePosition(line: line, column: column)
                return view.positionForTests(at: view.pointForTests(p)!) != p && !(line == 3 && [5, 9, 10].contains(column)) && !(line == 2 && column <= 4)
            }.map { "\(line):\($0)" }
        }
        report(wrong.isEmpty, "a click is at the character that it is on (wrong: \(wrong))")
        let length = lines[0].utf16.count
        report(view.positionForTests(at: NSPoint(x: edges.right + 8, y: row(0))).column == 0
               && view.positionForTests(at: NSPoint(x: edges.left + 8, y: row(0))).column == length,
               "right of a Hebrew line is its start, and left of it its end")
        let word = (lines[0] as NSString).range(of: "עולם"), place = view.piecesForTests(0, word.location..<NSMaxRange(word))
        report(place.count == 1 && place[0].upperBound - place[0].lowerBound > 15, "a Hebrew word is in one place, as wide as it is (\(place))")
        var clicked: [String] = []
        for x in [place[0].lowerBound + 1, (place[0].lowerBound + place[0].upperBound) / 2, place[0].upperBound - 1] {
            view.mouseDown(with: mouse(.leftMouseDown, view, NSPoint(x: x, y: row(0)), clicks: 2))
            clicked.append(selectedText(view))
        }
        report(clicked == ["עולם", "עולם", "עולם"], "a double-click on any part of a Hebrew word selects it (\(clicked))")
        let hello = view.piecesForTests(1, 0..<5)[0]
        view.mouseDown(with: mouse(.leftMouseDown, view, NSPoint(x: hello.upperBound - 1, y: row(1)), clicks: 2))
        report(selectedText(view) == "Hello", "and on the end of an English one too (\(selectedText(view)))")
        view.mouseDown(with: mouse(.leftMouseDown, view, NSPoint(x: place[0].upperBound, y: row(0))))
        view.mouseDragged(with: mouse(.leftMouseDragged, view, NSPoint(x: place[0].lowerBound, y: row(0))))
        report(selectedText(view) == "עולם" && view.selectedForTests(0) == place, "a drag to the left selects what it goes over (\(selectedText(view)), \(view.selectedForTests(0)))")

        // Both directions in a line.
        let mixed = lines[3] as NSString
        func pieces(_ what: String) -> [ClosedRange<CGFloat>] {
            let range = mixed.range(of: what)
            return view.piecesForTests(3, range.location..<NSMaxRange(range))
        }
        let latin = pieces("Kiri"), before = pieces("שלום"), after = pieces("עולם")
        report([latin, before, after].allSatisfy { $0.count == 1 && $0[0].upperBound - $0[0].lowerBound > 15 }
               && after[0].upperBound <= latin[0].lowerBound && latin[0].upperBound <= before[0].lowerBound,
               "the words of both directions are in their places (\(before), \(latin), \(after))")
        report(pieces("ום Ki").count == 2 && pieces("שלום Kiri עולם (סוף)").count == 1, "a selection over both is in two pieces, and the whole line in one (\(pieces("ום Ki")))")
        view.setSelection(anchor: LargePosition(line: 0, column: 0), caret: LargePosition(line: 2, column: 0))
        let whole = [0, 1].map { (view.selectedForTests($0), view.endsForTests($0)[0]) }
        report(whole[0].0.first!.lowerBound < whole[0].1.left - 5 && whole[1].0.last!.upperBound > whole[1].1.right + 5,
               "the end of a line that is selected shows at its end: at the left of a Hebrew one")
        let find = tab.model.find
        find.board = NSPasteboard.withUniqueName()
        find.show()
        find.query = "Kiri"
        for _ in 0..<200 where find.isSearching { await settle(20) }
        await settle(80)
        find.step(forward: true)
        let marks = view.marksForTests(3)
        report(view.caret.line == 3 && marks.last?.isCurrent == true && marks.allSatisfy { $0.pieces == latin }, "find marks the word where it is (\(marks), \(latin))")
        find.close()
        report(selectedText(view) == "Kiri" && view.selectedForTests(3) == latin, "and it is selected when find closes (\(selectedText(view)))")

        // ← goes left.
        let start = LargePosition(line: 0, column: 0)
        view.setSelection(anchor: start, caret: start)
        view.moveLeft(nil)
        let left = view.caret.column
        view.moveToLeftEndOfLine(nil)
        let end = view.caret.column
        view.moveToRightEndOfLine(nil)
        report(left == 1 && end == length && view.caret == start, "← and ⌘← go to the left in a Hebrew line (\(left), \(end))")
        view.goTo(line: 1, column: 2)
        view.moveLeft(nil)
        report(view.caret.column == 1, "and in an English one")

        // The choice.
        view.goTo(line: 200, column: 0)
        let top = Int(view.topLine)
        await chooseDirection(.leftToRight, in: tab)
        report(sides(view, 0..<7) == "LLLLLLL", "View ▸ Text Direction works there: Left to Right (\(sides(view, 0..<7)))")
        await chooseDirection(.rightToLeft, in: tab)
        report(sides(view, 0..<7).allSatisfy { $0 == "R" } && Int(view.topLine) == top, "Right to Left, and the line at the top stays (\(sides(view, 0..<7)), \(view.topLine))")
        closeTab(of: tab.document)
        await settle(100)
        guard let (again, view) = await openLarge(largeHebrew, "large.txt", in: folder) else { return }
        report(again.model.direction == .rightToLeft && sides(view, 0..<2) == "RR", "a large file keeps its direction")
        let tabs = again.window!.tabs, records = TabRestoration.records(of: tabs)
        await chooseDirection(.automatic, in: again)
        report(sides(view, 0..<2) == "RL" && TabRestoration.records(of: tabs).allSatisfy { $0["direction"] == nil }, "Automatic again is kept as well")
        TabRestoration.restore(records.filter { $0["selected"] as? Bool == true }, in: again.window!)
        await settle(80)
        report(again.model.direction == .rightToLeft && sides(view, 0..<2) == "RR", "a window that comes back has the direction of its large file (\(again.model.direction), \(sides(view, 0..<2)))")
        await chooseDirection(.automatic, in: again)
        closeTab(of: again.document)
        await settle(100)
    }

    private static func largeFileWithoutWrapping(_ folder: URL) async {
        setArgument(Prefs.wrapLinesKey, plist: false)
        guard let (tab, view) = await openLarge(largeHebrew, "large.txt", in: folder) else { return }
        report(tab.model.direction == .automatic && !view.wraps && sides(view, 0..<7) == "LLLLLLL",
               "without wrapping, every line of a large file starts at the left edge (\(sides(view, 0..<7)))")
        await chooseDirection(.rightToLeft, in: tab)
        report(sides(view, 0..<7) == "RRRRRRR", "with Right to Left at the right edge (\(sides(view, 0..<7)))")
        let long = largeHebrew.components(separatedBy: "\n")[4].utf16.count
        view.goTo(line: 4, column: 0)
        view.moveToEndOfLine(nil)
        let end = view.pointForTests(LargePosition(line: 4, column: long))!, edges = view.edgesForTests
        report(end.x > edges.left - 2 && end.x < edges.right, "the end of a long line comes in sight (\(end.x) in \(edges))")
        view.moveToBeginningOfLine(nil)
        report(sides(view, 0..<7) == "RRRRRRR", "and its start again, at the right edge (\(view.endsForTests(4)))")
        func wheel(_ dx: Int32) {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) else { return }
            view.scrollWheel(with: event)
        }
        wheel(40)
        let moved = view.endsForTests(4)[0].right - edges.right
        wheel(-90)
        report(moved == 40 && view.endsForTests(4)[0].right == edges.right, "the wheel scrolls it to the right, and back to the edge and no further (\(moved))")
        await chooseDirection(.automatic, in: tab)
        report(sides(view, 0..<7) == "LLLLLLL", "Automatic again, at the left")
        closeTab(of: tab.document)
        await settle(60)
    }

    // MARK: Tables

    static func directionInTables(_ folder: URL) async {
        let text = "שם,City,Age\nדנה לוי,חיפה,31\nDana Levi-Cohen Montgomery,Haifa,9\n\"(נועה)\",\"" + String(repeating: "רחוב ארוך מאוד ", count: 30) + "\",12\n"
        guard let tab = await openLongText(text, "people.csv", in: folder) else { return report(false, "a Hebrew table opens") }
        tab.setTextPreview(true)
        for _ in 0..<250 where tab.tablePreview?.isReady != true || tab.tablePreview?.table.window == nil { await settle(20) }
        guard let table = tab.tablePreview?.table, let content = table.content else { return report(false, "the table of a Hebrew file") }
        await settle(200)
        table.layoutSubtreeIfNeeded()
        let padding = TableMeasure.padding * table.style.scale
        func side(_ view: NSView, _ column: Int, _ y: ClosedRange<CGFloat>, end: CGFloat) -> String {
            // (Without the lines of the grid.)
            let x = table.edges[column], width = end - x - 4
            guard let ink = ink(view, NSRect(x: x + 2, y: y.lowerBound, width: width, height: y.upperBound - y.lowerBound)) else { return "-" }
            let isLeft = abs(ink.lowerBound - x - padding) < 4, isRight = abs(end - ink.upperBound - padding) < 4
            return isLeft && isRight ? "B" : isLeft ? "L" : isRight ? "R" : "?"
        }
        let height = table.style.rowHeight
        let cells = (0..<content.rowCount).map { row in
            (0..<3).map { side(table.body, $0, (CGFloat(row) * height + 2)...(CGFloat(row + 1) * height - 3), end: table.edges[$0 + 1]) }.joined()
        }
        report(cells.count == 3 && cells[0] == "RRR" && cells[1].hasSuffix("LR") && !cells[1].hasPrefix("R") && cells[2].first == "R" && ["R", "B"].contains(cells[2].dropFirst().first),
               "a Hebrew cell is at the right of its column, and the columns keep their order (\(cells))")
        let titles = (0..<2).map { column -> (left: CGFloat, right: CGFloat) in
            let header = table.header, frame = header.frame(ofColumn: column), end = header.button(ofColumn: column).minX
            guard let ink = ink(header, NSRect(x: frame.minX + 1, y: 4, width: end - frame.minX - 1, height: frame.height - 8)) else { return (-1, -1) }
            return (ink.lowerBound - frame.minX, end - ink.upperBound)
        }
        let gap = TableMeasure.buttonGap * table.style.scale
        report(abs(titles[0].right - gap) < 4 && titles[0].left > padding + 4 && abs(titles[1].left - padding) < 4, "and so is a Hebrew title (\(titles))")
        closeTab(of: tab.document)
        await settle(60)
    }
}
#endif
