#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit
import SwiftUI

/// What the sidebar does while a check looks: the rows SwiftUI makes or
/// draws again, and the time the tree takes to read folders of this Mac.
enum SidebarProbe {
    /// How often each row was made or drawn again. Nil: nobody counts.
    static var drawn: [URL: Int]?
    static var reading = Duration.zero

    static func draw(_ url: URL) { drawn?[url, default: 0] += 1 }

    static func read<T>(_ work: () -> T) -> T {
        let clock = ContinuousClock(), start = clock.now
        defer { reading += clock.now - start }
        return work()
    }
}

/// How long the main thread is busy at a time, asked every other
/// millisecond from a thread of its own.
private nonisolated final class SidebarBlockWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isRunning = true
    private var longest = Duration.zero
    /// All that were longer than a frame, together.
    private var total = Duration.zero
    private var lastBusy = ContinuousClock.now
    /// When the question that waits for its answer was asked.
    private var asked: ContinuousClock.Instant?

    init() {
        let thread = Thread { [self] in
            let clock = ContinuousClock()
            while lock.withLock({ isRunning }) {
                let start = clock.now, answered = DispatchSemaphore(value: 0)
                lock.withLock { asked = start }
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let end = clock.now
                lock.withLock {
                    asked = nil
                    longest = max(longest, end - start)
                    if end - start > .milliseconds(17) {
                        total += end - start
                        lastBusy = end
                    }
                }
                usleep(2000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// How long there has been no long block. (The main thread that asks may
    /// have just come out of one, whose end this doesn't know of yet.)
    var quietFor: Duration {
        lock.withLock {
            let now = ContinuousClock.now
            if let asked, now - asked > .milliseconds(17) { return .zero }
            return now - lastBusy
        }
    }

    func stop() -> (longest: Duration, total: Duration) {
        lock.withLock {
            isRunning = false
            return (longest, total)
        }
    }
}

/// `-KiriSidebarRowsTest YES`: the sidebar with a folder of 5 000 files and
/// with 100 open folders. The checks count the rows that are made; the
/// times are for a person to read (in a Release build), and fail nothing.
extension SelfTest {
    private struct Cost {
        var longest = Duration.zero, total = Duration.zero, reading = Duration.zero
        var drawn: [URL: Int] = [:]
        /// The rows made or drawn again, and how often in all.
        var rows: Int { drawn.count }
        var draws: Int { drawn.values.reduce(0, +) }
    }

    private static func ms(_ time: Duration) -> String { String(format: "%.1f ms", Double(time.components.attoseconds) / 1e15 + Double(time.components.seconds) * 1000) }

    /// What `work` costs, up to when the main thread has been quiet for a while.
    private static func cost(quiet: Duration = .milliseconds(400), _ work: () async -> Void) async -> Cost {
        SidebarProbe.drawn = [:]
        SidebarProbe.reading = .zero
        let watch = SidebarBlockWatch(), start = ContinuousClock.now
        await work()
        while watch.quietFor < quiet, ContinuousClock.now - start < .seconds(60) { try? await Task.sleep(for: .milliseconds(20)) }
        let (longest, total) = watch.stop()
        let cost = Cost(longest: longest, total: total, reading: SidebarProbe.reading, drawn: SidebarProbe.drawn ?? [:])
        SidebarProbe.drawn = nil
        return cost
    }

    private static func say(_ what: String, _ cost: Cost) {
        print("SELFTEST INFO \(what): longest block \(ms(cost.longest)), all blocks \(ms(cost.total)), reading and sorting \(ms(cost.reading)), \(cost.rows) rows made or drawn, \(cost.draws) times")
        fflush(stdout)
    }

    private static func openRows(_ root: URL) async -> (window: DocumentNSWindow, session: FolderSession)? {
        let before = Set(DocumentWindow.all.map { ObjectIdentifier($0) })
        KiriCLI.open(KiriCLI.Request(entries: [.folder(root)]))
        var found: DocumentNSWindow?
        _ = await wait {
            found = DocumentWindow.all.first { !before.contains(ObjectIdentifier($0)) && FolderSessions.session(for: $0)?.root.url == root }
            return found != nil
        }
        guard let found, let session = FolderSessions.session(for: found) else { return nil }
        return (found, session)
    }

    static func sidebarRowsStage() async {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-rows-test-\(getpid())").standardizedFileURL
        defer {
            FolderExpansion.selfTestDelay = nil
            FolderSidebar.drawsAsKey = false
            try? FileManager.default.removeItem(at: dir)
        }
        func write(_ folder: String, _ count: Int) {
            let url = dir.appendingPathComponent(folder)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for i in 0..<count {
                let name = String(format: "file-%05d.", i) + ["swift", "txt", "md", "json"][i % 4]
                FileManager.default.createFile(atPath: url.appendingPathComponent(name).path, contents: nil)
            }
        }
        write("large/big", 5000)
        write("large", 5)
        // Every file has a git mark (`FolderGit`): the counts are with them.
        let large = dir.appendingPathComponent("large")
        let hasGit = runGit(["init", "-q"], in: large) && runGit(["add", "."], in: large)
        if !hasGit { print("SELFTEST SKIP the git marks of 5000 files: no git on this Mac") }
        for i in 0..<100 { write(String(format: "many/folder-%03d", i), 20) }

        let big = dir.appendingPathComponent("large/big").standardizedFileURL
        for _ in 0..<3 {
            let clock = ContinuousClock(), start = clock.now
            let count = FileNode.contents(of: big)?.count ?? 0
            print("SELFTEST INFO reading and sorting \(count) files, the disk's cache warm: \(ms(clock.now - start))")
        }
        await changesOfManyFolders(dir.appendingPathComponent("many").standardizedFileURL)
        await rowsOfManyFolders(dir.appendingPathComponent("many").standardizedFileURL)
        await rowsOfOneFolder(dir.appendingPathComponent("large").standardizedFileURL, big)
    }

    /// SwiftUI draws only a window that shows; the counts mean nothing
    /// otherwise. Another app's window could cover this one at any time: so
    /// it goes above them all, where nobody sees it, and takes no pointer
    /// (a row under the pointer is drawn again, too).
    private static func isDrawn(_ window: NSWindow) async -> Bool {
        func shows() -> Bool { window.occlusionState.contains(.visible) }
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.level = .floating
        window.orderFrontRegardless()
        _ = await wait(2, until: shows)
        await settle(500)
        let drawn = shows() || UserDefaults.standard.bool(forKey: "KiriAssumeDrawn")
        if !drawn { print("SELFTEST SKIP the rows of the sidebar (the screen is locked or the display asleep: SwiftUI isn't updating it)") }
        return drawn
    }

    /// The most rows that may be made for a list that shows in `window`.
    private static func most(in window: NSWindow) -> Int { Int(window.frame.height / 27) * 3 }

    /// A checkout or a build beside the window: 10 batches of 20 000 changed
    /// folders, as the watcher gets them. The main thread must join them,
    /// read no folder itself and still show what is new.
    private static func changesOfManyFolders(_ root: URL) async {
        guard let (window, session) = await openRows(root) else { report(false, "a folder window for many changes"); return }
        for node in session.root.children.prefix(10) { session.toggle(node) }
        let first = session.root.children[0], closed = session.root.children[1]
        _ = session.visibleRows()
        session.toggle(closed)
        let sibling = session.root.children[2]
        await settle(1000)
        let folders = (0..<20_000).map { "\(root.path)/generated/folder-\($0)/" } + [first.url.path + "/", closed.url.path + "/"]
        let new = [first.url, closed.url].map { $0.appendingPathComponent("new.txt") }
        for url in new { try? Data("new\n".utf8).write(to: url) }
        defer { for url in new { try? FileManager.default.removeItem(at: url) } }
        let changed = session.selfTestChanged, before = session.selfTestRounds, reads = SidebarProbe.reading
        let watch = SidebarBlockWatch()
        await Task.detached { for _ in 0..<10 { changed(folders) } }.value
        let followed = await wait(5) { session.visibleRows().contains { $0.node.url == new[0] } }
        let blocked = watch.stop(), rounds = session.selfTestRounds - before
        print("SELFTEST INFO 10 batches of 20000 changed folders: \(rounds) rounds, the longest block of the main thread \(ms(blocked.longest)), all blocks \(ms(blocked.total))")
        // (FSEvents adds a round or two of its own for the new files.)
        report(followed && rounds > 0 && SidebarProbe.reading == reads,
               "200 000 changed folders show the new file of an open one, and the main thread reads no folder (\(rounds) rounds, \(ms(SidebarProbe.reading - reads)))")
        report(!closed.hasRead && sibling.hasRead && session.root.children[2] === sibling,
               "a changed folder that is closed is read when it opens, and one with no change stays as it is")
        session.toggle(closed)
        report(session.visibleRows().contains { $0.node.url == new[1] }, "the closed one opens with its new file")

        // Batches that come while the main thread is busy are one round.
        await settle(1500)
        let busyBefore = session.selfTestRounds, generation = session.generation
        let sent = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            for _ in 0..<20 { changed([first.url.path + "/"]) }
            sent.signal()
        }
        holdMain(until: sent)
        await settle(1000)
        let joined = session.selfTestRounds - busyBefore
        report(joined == 1 && session.generation == generation,
               "20 batches that come while the main thread is busy are followed at once, and no row is made again for a folder with the same files (\(joined) rounds)")
        window.performClose(nil)
        _ = await wait { FolderSessions.session(for: window) == nil }
    }

    private static func holdMain(until done: DispatchSemaphore) { _ = done.wait(timeout: .now() + 5) }

    /// 100 folders of 20 files, which open again as after a relaunch.
    private static func rowsOfManyFolders(_ root: URL) async {
        FolderExpansion.selfTestSave((0..<100).map { String(format: "folder-%03d", $0) }, for: root)
        FolderExpansion.selfTestDelay = .seconds(6)
        guard let (window, session) = await openRows(root) else { report(false, "a folder window with 100 folders"); return }
        guard await isDrawn(window) else { return }
        await settle(500)
        let closed = session.expanded.isEmpty
        let opened = await cost { _ = await wait(12) { session.expanded.count == 100 } }
        say("100 folders of 20 files open", opened)
        report(closed && session.expanded.count == 100 && opened.rows > 0 && opened.rows <= most(in: window),
               "100 folders that open make only the rows near those that show (\(opened.rows) of 2100, at most \(most(in: window)); closed at first \(closed), \(session.expanded.count) open)")
        FolderExpansion.selfTestDelay = nil
        window.performClose(nil)
        _ = await wait { FolderSessions.session(for: window) == nil }
    }

    /// A folder of 5 000 files: it opens, the keyboard goes through it, find
    /// goes to its end, and it closes.
    private static func rowsOfOneFolder(_ root: URL, _ big: URL) async {
        guard let (window, session) = await openRows(root), let node = session.root.children.first(where: { $0.url == big }),
              let model = FrontEditor.shared.editor(in: window) else { report(false, "a folder window with 5 000 files"); return }
        await settle(1000)
        guard await isDrawn(window) else { return }
        let most = most(in: window), quick = HoneyMotion(HoneyAppearance(), systemReduced: false).quick
        // The keyboard's ring shows as in the key window.
        FolderSidebar.drawsAsKey = true
        model.sidebarFocusRequest += 1
        _ = await wait(2) { model.sidebarHasFocus }
        session.cursor = big
        await settle(300)

        // (As a click on its row does.)
        let opened = await cost { withAnimation(quick) { session.toggle(node) } }
        say("a folder of 5000 files opens", opened)
        report(opened.rows > 0 && opened.rows <= most, "a folder of 5000 files makes only the rows near those that show (\(opened.rows), at most \(most))")

        // Git's answer: every row of 5 000 files gets its mark, or loses it.
        if let marks = session.git, GitRunner.executable() != nil {
            let marked = await wait(10) { marks.mark(of: node) == .added }
            let cleared = await cost {
                await Task.detached { _ = runGit(["commit", "-q", "-m", "All"], in: root) }.value
                _ = await wait(10) { marks.status?.isEmpty == true }
            }
            say("the git marks of 5000 files go", cleared)
            let gone = marks.status?.isEmpty == true
            let back = await cost {
                // The commit is taken back, and its files are new again.
                await Task.detached { _ = runGit(["update-ref", "-d", "HEAD"], in: root) }.value
                _ = await wait(10) { marks.mark(of: node) == .added }
            }
            say("the git marks of 5000 files come", back)
            report(marked && gone && marks.mark(of: node) == .added && cleared.rows <= most && back.rows <= most,
                   "git marks of 5000 files draw only the rows near those that show (\(cleared.rows) when they go, \(back.rows) when they come, at most \(most); \(marked) \(gone))")
        }

        // ↓: one row loses the keyboard's ring and one gets it. (The first
        // of them stay in view.)
        let from = session.cursor
        var keys: [Cost] = []
        for _ in 0..<20 {
            keys.append(await cost(quiet: .milliseconds(200)) { await typeKeys("\u{F701}", in: window, anywhere: true) })
        }
        let moved = session.cursor == node.children[19].url && from == big
        let bySpeed = keys.sorted { $0.longest < $1.longest }
        say("↓, the slowest of 20", bySpeed.last!)
        say("↓, the middle one", bySpeed[10])
        print("SELFTEST INFO ↓, rows drawn by each of 20: \(keys.map(\.draws))")
        report(moved && keys.prefix(10).allSatisfy { $0.rows == 2 }, "↓ draws the two rows that change, and no other (\(keys.map(\.rows)))")

        // Find goes to a file near the end.
        let find = session.find!
        let target = node.children[4990].url
        find.open(in: window)
        _ = await wait(4) { session.index.hasRead }
        await settle(500)
        let found = await cost {
            find.query = target.deletingPathExtension().lastPathComponent
            _ = await wait(4) { session.cursor == target }
        }
        say("find goes to row 4990", found)
        let foundShows = shows(4991, in: window)
        find.commit()
        await settle(500)
        report(session.cursor == target && foundShows && found.rows <= most * 4, "find goes to a file near the end and makes only the rows near it (\(found.rows), at most \(most * 4); it shows \(foundShows))")
        let up = await cost(quiet: .milliseconds(200)) { await typeKeys("\u{F700}", in: window, anywhere: true) }
        say("↑ there", up)
        let home = await cost { await typeKeys("\u{F729}", in: window, anywhere: true) }
        say("Home", home)
        let homeShows = shows(0, in: window)
        let end = await cost { await typeKeys("\u{F72B}", in: window, anywhere: true) }
        say("End", end)
        let endShows = shows(session.visibleRows().count - 1, in: window)
        // (The list scrolls through some of the rows between.)
        report(up.rows <= most && home.rows <= most * 4 && end.rows <= most * 4 && homeShows && endShows,
               "↑, Home and End make only the rows near where they go (\(up.rows), \(home.rows), \(end.rows); the first shows \(homeShows), the last \(endShows))")
        // One after another, too: each jump gets there.
        var missed: [String] = []
        for round in 1...6 {
            for (key, row, name) in [("\u{F729}", 0, "Home"), ("\u{F72B}", session.visibleRows().count - 1, "End")] {
                await typeKeys(key, in: window, anywhere: true)
                if !(await wait(1) { shows(row, in: window) }) { missed.append("\(name) \(round)") }
            }
        }
        report(missed.isEmpty, "Home and End, six times in turn, always scroll the list there (missed: \(missed))")

        // The list is where the keyboard is: read as VoiceOver reads it.
        session.cursor = target
        await settle(600)
        await wakeAccessibility()
        let shown = sidebarRows(of: window).map { $0.trimmingCharacters(in: .whitespaces) }
        report(shown.contains(target.lastPathComponent), "the row of the file near the end shows (\(shown.count) rows, \(shown.first ?? "none") to \(shown.last ?? "none"))")

        session.cursor = big
        await settle(600)
        let closed = await cost { withAnimation(quick) { session.toggle(node) } }
        say("the folder closes", closed)
        report(closed.rows <= most, "the folder closes and makes no row it doesn't show (\(closed.rows))")

        // Find opens the closed folder and goes to a file far down in it.
        // (⌘F goes to the match of the last query.)
        let revealed = await cost {
            find.open(in: window)
            _ = await wait(4) { session.cursor == target }
        }
        say("find opens the folder and goes to row 4990", revealed)
        let revealedShows = shows(4991, in: window)
        report(session.expanded.contains(big) && session.cursor == target && revealedShows && revealed.rows <= most * 4,
               "find opens the closed folder at a file near its end (\(revealed.rows) rows, at most \(most * 4); it shows \(revealedShows))")
        find.commit()
        window.performClose(nil)
        _ = await wait { FolderSessions.session(for: window) == nil }
    }

    /// Whether the list has scrolled row `index` into view, by where it is:
    /// each row is 26 pt high, with 1 pt between them.
    private static func shows(_ index: Int, in window: NSWindow) -> Bool {
        func lists(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { $0.documentView is NSTextView ? [] : [$0] } ?? view.subviews.flatMap(lists)
        }
        // (The sidebar's is the one at the left edge.)
        let left = window.contentView.map(lists)?.min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        guard let left, let document = left.documentView else { return false }
        let visible = left.documentVisibleRect
        let y = document.isFlipped ? Double(index) * 27 : document.frame.height - Double(index) * 27 - 26
        return visible.minY <= y + 1 && visible.maxY >= y + 25
    }
}
#endif
