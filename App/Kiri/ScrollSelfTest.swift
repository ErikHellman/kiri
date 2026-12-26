#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit
import Synchronization

/// `-KiriScrollTest YES`: a long Markdown file, scrolled with the events of
/// a fast mouse wheel. The text on the screen moves as far as the wheel
/// asked, and never the other way: TextKit 2 only estimates the height of
/// text that it has not laid out, and what makes it lay out or forget text
/// away from the viewport shows as a jump. The window is over all others,
/// almost transparent, and lets the pointer through. Nothing is saved.
extension SelfTest {
    private static var scrollStarted = false

    static func scrollFlags(_ textView: NSTextView) -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriScrollTest") else { return false }
        guard !scrollStarted else { return true }
        scrollStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                await scrollStage()
                reportStayedInTheBackground()
                print("SELFTEST DONE scroll")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    /// A visible shift of the text that is no more than this (points) is not
    /// a failure: about three lines, where a fast wheel moves by thirty or more an event.
    private static let tolerance: CGFloat = 60

    static func scrollStage() async {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-scroll-test-\(getpid())")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        for animated in [true, false] {
            // TextKit 2 keeps the layout of at most 2,000 paragraphs, and
            // forgets all but the visible ones when there are more. Then a
            // fast scroll back can go too far, as in any text view. But the
            // text never goes the other way.
            guard let long = await page(base, "long", lines: 3000, animated) else { return }
            await long.waitForColors()
            check(await long.spin(down: true, lines: 60), "down a long file", animated)
            check(await long.spin(down: false, lines: 60), "back up", animated)
            await restChecks(long, "a long file")
            await long.close()

            // (A new file each time: what was once on the screen has its colors.)
            guard let short = await page(base, "short", lines: 1900, animated) else { return }
            await restChecks(short, "a shorter one")
            short.text.scrollToEndOfDocument(nil)
            await settle(700)
            let run = await short.spin(down: false, lines: 30)
            report(run.frames > 20 && run.shifts.isEmpty,
                   "up from the end, the text goes as far as the wheel asks\(how(animated)) (\(run.told), \(run.shifts.count) shifts of more than "
                       + "\(Int(tolerance)) pt\(run.shifts.isEmpty ? "" : ", from \(Int(run.shifts.min()!)) to \(Int(run.shifts.max()!)) pt"))")
            await caretChecks(short, animated)
            await short.close()
        }
    }

    private static func page(_ base: URL, _ name: String, lines: Int, _ animated: Bool) async -> ScrollPage? {
        let url = base.appendingPathComponent(name + (animated ? "" : "-still") + ".md")
        guard let page = await ScrollPage.open(url, lines: lines) else {
            report(false, "a long Markdown file opens")
            return nil
        }
        guard page.isDrawn else {
            print("SELFTEST SKIP scrolling (the screen is locked or the display asleep: the text isn't laid out)")
            return nil
        }
        if !animated { page.text.setAnimation(.none) }
        return page
    }

    private static func how(_ animated: Bool) -> String { animated ? "" : ", without typing animations" }

    private static func check(_ run: ScrollPage.Run, _ what: String, _ animated: Bool) {
        report(run.frames > 20 && run.back < tolerance,
               "\(what), the text never goes against the wheel\(how(animated)) (\(run.told), \(Int(run.back)) pt against it at most)")
    }

    /// The colors of the text out of sight come while the middle of the file
    /// is on the screen, which stays as it is.
    private static func restChecks(_ page: ScrollPage, _ name: String) async {
        await page.waitForColors()
        page.scroll(to: 0.5)
        await settle(100)
        let model = page.tab.model, markdown = model.language
        model.language = .plainText
        await settle(100)
        var colored = false
        SyntaxHighlighter.onColored = { _ in colored = true }
        model.language = markdown
        for _ in 0..<200 where !colored { await settle(5) }
        await settle(40)
        let early = page.hasAllColors, before = page.top
        SyntaxHighlighter.onColored = nil
        await page.waitForColors()
        await settle(200)
        let after = page.top
        let same = before.map { b in after.map { $0.offset == b.offset && abs($0.y - b.y) < 1 } ?? false } ?? false
        report(!early && page.hasAllColors, "at rest, all of \(name) gets its colors")
        report(same, "and the text on the screen stays where it is (\(before.map { "\($0)" } ?? "none") → \(after.map { "\($0)" } ?? "none"))")
        report(!page.tab.document.isDocumentEdited && page.text.undoManager?.canUndo != true, "colors are no edit, and nothing to undo")
    }

    /// A caret that was out of sight is where it belongs as soon as it is back.
    private static func caretChecks(_ page: ScrollPage, _ animated: Bool) async {
        let text = page.text, forced = KiriTextView.forceCaretActive
        KiriTextView.forceCaretActive = true
        defer { KiriTextView.forceCaretActive = forced }
        _ = page.window.makeFirstResponder(text)
        let place = (text.string as NSString).length / 3
        text.setSelectedRange(NSRange(location: place, length: 0))
        text.scrollRangeToVisible(text.selectedRange())
        await settle(200)
        func isRight() -> Bool {
            guard let shown = page.drawnCaret, let line = page.drawnLine, let caret = text.caretRect(), let current = text.currentLineRect() else { return false }
            return abs(shown.midY - caret.midY) < 1 && abs(line.midY - current.midY) < 1 && text.visibleRect.intersects(shown)
        }
        let at = page.scroll.contentView.bounds.minY
        if animated {
            report(isRight(), "the caret and its line show")
            page.scroll(to: 0.9)
            await settle(100)
            report(page.drawnCaret == nil && page.drawnLine == nil, "far away, neither is drawn")
            page.scroll(toPoint: at)
            text.layoutSubtreeIfNeeded()
            report(isRight(), "and back again both are at their place at once")
        }
        page.scroll(to: 0.9)
        await settle(100)
        text.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(300)
        let caret = text.caretRect() ?? .zero
        report(text.visibleRect.contains(NSPoint(x: caret.midX, y: caret.midY)) && (!animated || isRight()), "typing goes to a caret out of sight")
        text.undoManager?.undo()
        await page.waitForColors()
        report(page.hasAllColors, "after an edit the whole file has its colors again")

        // A code block that opens takes the headings after it, far away too.
        func isHeading(_ offset: Int) -> Bool {
            text.textStorage?.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor === SyntaxHighlighter.color(.heading)
        }
        let heading = (text.string as NSString).range(of: "\n# Section", options: .backwards).location + 3
        let was = isHeading(heading), fence = "\n~~~\n"
        text.insertText(fence, replacementRange: NSRange(location: 0, length: 0))
        await settle(100)
        let pauses = page.tab.controller.fillPauses
        await page.waitForColors()
        report(was && !isHeading(heading + fence.utf16.count), "a code block that opens at the top changes the colors at the end")
        // (New colors can change the height of the text, which is no scroll.)
        let more = page.tab.controller.fillPauses - pauses
        report(more <= 2, "the colors don't wait for themselves (\(more) pauses)")
    }

    /// The open file, and what its text did on the screen.
    private final class ScrollPage {
        let tab: DocumentTab
        let window: NSWindow
        var text: KiriTextView { tab.container.textView }
        var scroll: NSScrollView { tab.container.scrollView }

        /// What was on the screen after a frame.
        private struct Frame {
            /// Where the text is scrolled to.
            let origin: CGFloat
            /// The first paragraph laid out for the viewport: its place in
            /// the file and on the page.
            let first: Int, y: CGFloat
            /// How far the wheel asked to go until now.
            let asked: CGFloat
            let time: Double
        }
        private var frames: [Frame] = []
        private var asked: CGFloat = 0

        struct Run {
            var frames = 0, lines = 0, seconds = 0.0
            /// The text went on, or back, by more than the wheel asked, and stayed there.
            var shifts: [CGFloat] = []
            /// The farthest that the text went against the wheel from one frame to the next.
            var back: CGFloat = 0
            var told: String { "\(frames) frames, \(lines) lines in \(String(format: "%.1f", seconds)) s" }
        }

        init(tab: DocumentTab, window: NSWindow) {
            self.tab = tab
            self.window = window
        }

        static func open(_ url: URL, lines: Int) async -> ScrollPage? {
            try? Data(sample(lines: lines).utf8).write(to: url)
            let doc: NSDocument? = await withCheckedContinuation { c in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
            }
            guard let doc else { return nil }
            for _ in 0..<100 where DocumentWindow.tab(of: doc)?.window == nil { await settle(20) }
            guard let tab = DocumentWindow.tab(of: doc), let window = tab.window else { return nil }
            show(doc)
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            window.level = .floating
            window.setFrame(NSRect(x: 100, y: 80, width: 760, height: 860), display: true)
            window.orderFrontRegardless()
            let page = ScrollPage(tab: tab, window: window)
            for _ in 0..<100 where !page.isDrawn || !page.hasColors { await settle(10) }
            return page
        }

        var isDrawn: Bool { window.occlusionState.contains(.visible) && text.textLayoutManager?.textViewportLayoutController.viewportRange != nil }

        /// The first text has a color: the file was parsed.
        private var hasColors: Bool {
            text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor === SyntaxHighlighter.color(.heading)
        }
        var hasAllColors: Bool { tab.controller.hasAllColors }
        func waitForColors() async { for _ in 0..<250 where !hasAllColors { await settle(20) } }

        func scroll(to part: CGFloat) { scroll(toPoint: text.frame.height * part) }
        func scroll(toPoint y: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        /// The paragraph at the top of the screen, and how far from it.
        var top: (offset: Int, y: CGFloat)? {
            guard let tlm = text.textLayoutManager, let viewport = tlm.textViewportLayoutController.viewportRange else { return nil }
            let origin = scroll.contentView.bounds.minY - text.textContainerOrigin.y
            var top: (Int, CGFloat)?
            tlm.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
                guard fragment.layoutFragmentFrame.maxY > origin else { return true }
                top = (tlm.offset(from: tlm.documentRange.location, to: fragment.rangeInElement.location), fragment.layoutFragmentFrame.minY - origin)
                return false
            }
            return top
        }

        /// Where the caret and its line are drawn, nil where they are not.
        var drawnCaret: NSRect? { text.effects?.shownCaret }
        var drawnLine: NSRect? { text.effects?.shownLine }

        func close() async {
            tab.document.updateChangeCount(.changeCleared)
            closeTab(of: tab.document)
            await settle(300)
        }

        /// Turns the wheel until the end of the text (or its start), as one
        /// that spins freely, 120 events a second: a few lines an event, then
        /// up to `lines`, and slower again. (Evenly: the text may be an event
        /// behind the wheel, which a sudden step would show as a shift.)
        func spin(down: Bool, lines most: Double) async -> Run {
            frames = []
            asked = 0
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                MainActor.assumeIsolated { self.asked -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10) }
                return event
            }
            // After Core Animation's own observer, which commits a frame
            // (its order is 2,000,000): what is on the screen now.
            let wheel = Wheel()
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000) { _, _ in
                MainActor.assumeIsolated { if self.look(down: down) { wheel.stop() } }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            wheel.turn((0..<3000).compactMap { i in
                let lines = (most * (0.55 - 0.45 * cos(Double(i) / 120 * 2 * .pi))).rounded()
                return event(down ? -lines : lines)
            })
            while !wheel.hasStopped { await settle(20) }
            var seen = -1
            while seen != frames.count {
                seen = frames.count
                await settle(300)
            }
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            if let monitor { NSEvent.removeMonitor(monitor) }
            return measure(down: down)
        }

        /// Notes the frame; whether the text is at the end it goes to.
        private func look(down: Bool) -> Bool {
            guard let tlm = text.textLayoutManager, let viewport = tlm.textViewportLayoutController.viewportRange else { return false }
            let origin = scroll.contentView.bounds.minY
            var first: (Int, CGFloat)?
            tlm.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
                first = (tlm.offset(from: tlm.documentRange.location, to: fragment.rangeInElement.location), fragment.layoutFragmentFrame.minY)
                return false
            }
            if let first, frames.last.map({ $0.origin != origin || $0.y != first.1 || $0.first != first.0 }) ?? true {
                frames.append(Frame(origin: origin, first: first.0, y: first.1, asked: asked, time: CACurrentMediaTime()))
            }
            let end = text.frame.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom
            return down ? origin >= end - 1 : origin <= 1 - scroll.contentInsets.top
        }

        /// One event of a mouse wheel, `lines` up. (From a mouse event of
        /// the window: a new CGEvent knows of none.)
        private func event(_ lines: Double) -> NSEvent? {
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            guard let moved = NSEvent.mouseEvent(with: .mouseMoved, location: middle, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0),
                  let event = moved.cgEvent?.copy() else { return nil }
            event.type = .scrollWheel
            event.flags = []
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(lines))
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: lines)
            return NSEvent(cgEvent: event)
        }

        /// Where each paragraph is once the whole text is laid out, in a
        /// layout of its own: places on the screen are compared by it, which
        /// TextKit's estimates don't change.
        private func places() -> (y: [Int: CGFloat], height: CGFloat) {
            guard let storage = text.textStorage, let container = text.textContainer else { return ([:], 0) }
            let content = NSTextContentStorage(), tlm = NSTextLayoutManager()
            content.textStorage?.setAttributedString(storage)
            content.addTextLayoutManager(tlm)
            let copy = NSTextContainer(size: NSSize(width: container.size.width, height: 0))
            copy.lineFragmentPadding = container.lineFragmentPadding
            tlm.textContainer = copy
            tlm.usesFontLeading = text.textLayoutManager?.usesFontLeading ?? true
            var places: [Int: CGFloat] = [:], offset = 0, height: CGFloat = 0
            tlm.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
                places[offset] = fragment.layoutFragmentFrame.minY
                height = fragment.layoutFragmentFrame.maxY
                offset += content.offset(from: fragment.rangeInElement.location, to: fragment.rangeInElement.endLocation)
                return true
            }
            return (places, height)
        }

        /// Compares how far the text went with how far the wheel asked.
        /// Shifts are what stays: one frame that is late cancels out. Where
        /// more than a screen went by between two frames, because the Mac was
        /// busy, nothing that was on the screen is still there to compare.
        /// The first and the last screen don't count either: the wheel asks
        /// for more there than there is.
        private func measure(down: Bool) -> Run {
            var run = Run()
            let places = places(), screen = scroll.contentView.bounds.height
            var ahead: [CGFloat] = []
            var start: (at: CGFloat, time: Double)?, last: (at: CGFloat, asked: CGFloat)?
            for frame in frames {
                guard let y = places.y[frame.first] else { continue }
                let at = y + frame.origin - frame.y
                guard at > screen, at < places.height - 2 * screen else { continue }
                if let last {
                    let asked = (frame.asked - last.asked) * (down ? 1 : -1), went = (at - last.at) * (down ? 1 : -1)
                    run.back = max(run.back, -went)
                    ahead.append((ahead.last ?? 0) + (asked < screen ? went - asked : 0))
                }
                last = (at, frame.asked)
                let from = start ?? (at, frame.time)
                start = from
                run.seconds = frame.time - from.time
                run.lines = Int(abs(at - from.at) / 18)
            }
            run.frames = ahead.count
            let steady = ahead.indices.map { i in
                let near = ahead[max(0, i - 1)..<min(ahead.count, i + 2)].sorted()
                return near[near.count / 2]
            }
            let steps = zip(steady.dropFirst(), steady).map { $0 - $1 }
            run.shifts = steps.filter { abs($0) > tolerance }
            return run
        }

        /// Headings, paragraphs of one line and of many, lists, code and
        /// tables, the same in every run.
        private static func sample(lines count: Int) -> String {
            let words = ["scroll", "editor", "window", "layout", "wheel", "text", "viewport", "paragraph", "column", "reader",
                         "height", "**estimate**", "`preview`", "honey", "*theme*", "gutter", "line", "quick", "native"]
            var state: UInt32 = 7
            func next(_ low: Int, _ high: Int) -> Int {
                state = state &* 1_664_525 &+ 1_013_904_223
                return low + Int(state >> 16) % (high - low + 1)
            }
            func text(_ n: Int) -> String { (0..<n).map { _ in words[next(0, words.count - 1)] }.joined(separator: " ") }
            var lines: [String] = [], section = 0
            while lines.count < count {
                section += 1
                lines += ["\(String(repeating: "#", count: next(1, 3))) Section \(section) \(text(3))", ""]
                for _ in 0..<next(2, 4) {
                    switch next(0, 9) {
                    case 0...4: lines += [text(next(35, 120)) + ".", ""]
                    case 5, 6: lines += (0..<next(3, 8)).map { _ in "- \(text(next(4, 30)))" } + [""]
                    case 7, 8: lines += ["```swift"] + (0..<next(4, 14)).map { "    let value\($0) = measure(\($0)) // \(words[0])" } + ["```", ""]
                    default: lines += ["| Name | Note |", "|---|---|"] + (0..<next(3, 8)).map { _ in "| \(text(1)) | \(text(3)) |" } + [""]
                    }
                }
            }
            return lines.prefix(count).joined(separator: "\n") + "\n"
        }
    }

    /// Posts wheel events from a thread of its own, on time also when the
    /// main thread is busy, as a mouse does.
    private nonisolated final class Wheel: Sendable {
        private let ends = Atomic<Bool>(false), ended = Atomic<Bool>(false)

        var hasStopped: Bool { ended.load(ordering: .relaxed) }
        func stop() { ends.store(true, ordering: .relaxed) }

        /// AppKit takes posted events from any thread, but the SDK of Xcode 26
        /// says that only the main actor may call it. So the main actor looks
        /// the method up, and the thread calls it directly.
        private typealias Post = @convention(c) @Sendable (AnyObject, Selector, NSEvent, Bool) -> Void

        @MainActor func turn(_ list: [NSEvent]) {
            nonisolated(unsafe) let events = list
            let app = NSApplication.shared, selector = #selector(NSApplication.postEvent(_:atStart:))
            let post = unsafeBitCast(app.method(for: selector), to: Post.self)
            Thread.detachNewThread { [self] in
                var due = CACurrentMediaTime()
                for i in events.indices where !ends.load(ordering: .relaxed) {
                    nonisolated(unsafe) let event = events[i]
                    post(app, selector, event, false)
                    due += 1.0 / 120
                    let wait = due - CACurrentMediaTime()
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                }
                ended.store(true, ordering: .relaxed)
            }
        }
    }
}
#endif
