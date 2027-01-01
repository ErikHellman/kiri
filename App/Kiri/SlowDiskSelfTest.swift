#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriSlowDiskTest YES`, with the library of `scripts/test-slow-disk.sh`:
/// files in a folder where each question to the disk takes 0.3 s. Another
/// tab, a move of the caret and news of a change on disk ask nothing on the
/// main thread, nor does a change in a preview, and a save holds it
/// only for the questions of AppKit before it writes. No text is lost in such
/// a save, whatever comes meanwhile.
/// -KiriSlowDiskFolder <folder> puts the files there: on a network volume.
extension SelfTest {
    private static var slowDiskStarted = false

    static func slowDiskFlags() -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriSlowDiskTest") else { return false }
        guard !slowDiskStarted else { return true }
        slowDiskStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            Task { @MainActor in
                let parent = UserDefaults.standard.string(forKey: "KiriSlowDiskFolder") ?? NSTemporaryDirectory()
                let folder = URL(fileURLWithPath: parent).appendingPathComponent("kiri-slow-disk-\(getpid())")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let disk = SlowDisk() { await slowDiskStage(folder, disk) } else {
                    report(false, "the library of scripts/test-slow-disk.sh is loaded")
                }
                try? FileManager.default.removeItem(at: folder)
                reportStayedInTheBackground()
                print("SELFTEST DONE slow disk")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    /// What the main thread asked the disk.
    private struct Held {
        let calls: Int
        /// Those that Kiri's own code asked, and not AppKit for itself.
        let own: Int
        /// The longest time that nothing else got a turn, in seconds.
        let longest: Double
    }

    /// The longest time between two turns of the main run loop.
    private final class Turns {
        private(set) var longest = 0.0
        private var last = CACurrentMediaTime()

        func next() {
            let now = CACurrentMediaTime()
            longest = max(longest, now - last)
            last = now
        }
    }

    /// The functions of `scripts/slow-disk.c`.
    private struct SlowDisk {
        typealias Set = @convention(c) (Int32) -> Void
        typealias Count = @convention(c) () -> Int32
        private let set: Set
        private let count: Count
        private let countOwn: Count

        init?() {
            // (RTLD_DEFAULT, which Swift doesn't import.)
            let all = UnsafeMutableRawPointer(bitPattern: -2)
            guard let set = dlsym(all, "kiri_slow_disk_set"), let count = dlsym(all, "kiri_slow_disk_main_calls"),
                  let own = dlsym(all, "kiri_slow_disk_own_calls") else { return nil }
            self.set = unsafeBitCast(set, to: Set.self)
            self.count = unsafeBitCast(count, to: Count.self)
            countOwn = unsafeBitCast(own, to: Count.self)
        }

        /// Each question takes this long from now on.
        func hold(_ milliseconds: Int32) { set(milliseconds) }

        /// What `work` asks on the main thread while the disk is slow, and
        /// the longest time that nothing else got a turn there.
        func during(_ seconds: Double, _ work: () -> Void) async -> Held {
            let turns = Turns()
            let timer = Timer(timeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { turns.next() } }
            RunLoop.main.add(timer, forMode: .common)
            set(300)
            work()
            turns.next()
            try? await Task.sleep(for: .seconds(seconds))
            turns.next()
            timer.invalidate()
            let held = Held(calls: Int(count()), own: Int(countOwn()), longest: turns.longest)
            set(0)
            return held
        }
    }

    private static func slowDiskStage(_ folder: URL, _ disk: SlowDisk) async {
        guard let first = await openLongText("{ \"tea\": 1 }\n", "first.json", in: folder),
              let second = await openLongText("one\ntwo\n", "second.txt", in: folder),
              let window = first.window, window === second.window, let url = second.document.fileURL else {
            return report(false, "two files open in tabs of one window")
        }
        await settle(1500)
        func say(_ result: Held) -> String { "\(result.calls) calls, \(result.own) of them Kiri's own, \(Int(result.longest * 1000)) ms" }

        var result = await disk.during(1.5) { window.tabs.select(first.id) }
        report(result.calls == 0, "another tab asks the disk nothing on the main thread (\(say(result)))")
        result = await disk.during(1.5) { window.tabs.select(second.id) }
        report(result.calls == 0, "nor does the tab before it (\(say(result)))")

        let text = second.container.textView, doc = second.document
        _ = window.makeFirstResponder(text)
        result = await disk.during(1.5) { text.setSelectedRange(NSRange(location: 4, length: 0)) }
        report(result.calls == 0, "nor does a move of the caret, when its place is noted (\(say(result)))")

        result = await disk.during(2) { doc.presentedItemDidChange() }
        // (AppKit asks for the name, the tags and the permissions of the file,
        // before Kiri hears of the change: 7 questions on macOS 27.)
        report(result.own == 0 && result.calls <= 8, "news of the file that is none makes only AppKit ask (\(say(result)))")
        try? Data("three\n".utf8).write(to: url)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        for _ in 0..<150 where text.string != "three\n" { await settle(20) }
        report(text.string == "three\n" && !doc.isDocumentEdited, "a real change is taken up")

        // (Kiri knows of a disk that isn't a network volume that it is slow
        // when a file there was saved. The window keeps note of both files.)
        first.container.textView.insertText(" ", replacementRange: NSRange(location: 0, length: 0))
        await settle(50)
        _ = await disk.during(0.5) { first.document.save(nil) }
        for _ in 0..<500 where first.document.isWriting { await settle(20) }

        await slowDiskSaves(second, disk, url, say)
        await slowDiskPreview(folder, disk, say)
    }

    /// A change of the text that a preview shows, with its first diagram:
    /// Mermaid is read from the app, whose disk can be slow too.
    private static func slowDiskPreview(_ folder: URL, _ disk: SlowDisk, _ say: (Held) -> String) async {
        guard let tab = await openLongText("# Title\n\nText.\n", "diagram.md", in: folder) else { return report(false, "a Markdown file opens") }
        tab.setTextPreview(true)
        for _ in 0..<400 where tab.markdownPreview?.isReady != true { await settle(20) }
        guard let preview = tab.markdownPreview, preview.isReady else { return report(false, "its preview shows") }
        let text = "# Title\n\n```mermaid\ngraph TD\n  A --> B\n```\n"
        let result = await disk.during(3) { preview.show(text: text, file: tab.document.fileURL, line: nil) }
        report(result.own == 0, "a change in a preview, with its first diagram, asks the disk nothing on the main thread (\(say(result)))")
        func drawn() async -> Int? {
            await pageJSON(preview.webView, "return { drawn: document.querySelectorAll('figure.mermaid.drawn > svg').length };")?["drawn"] as? Int
        }
        var count = await drawn()
        for _ in 0..<100 where count != 1 {
            await settle(100)
            count = await drawn()
        }
        report(count == 1, "and it is drawn")

        guard let page = await openLongText("<p>Text</p>\n", "page.html", in: folder) else { return report(false, "an HTML file opens") }
        page.setTextPreview(true)
        for _ in 0..<400 where page.textPreview?.isReady != true { await settle(20) }
        guard let shown = page.textPreview as? HTMLPreview, shown.isReady else { return report(false, "its preview shows") }
        let change = await disk.during(2) { shown.show(text: "<p>Changed</p>\n", file: page.document.fileURL, line: nil, ready: nil) }
        report(change.own == 0, "a change in the preview of an HTML file asks nothing there either (\(say(change)))")
    }

    private static func slowDiskSaves(_ tab: DocumentTab, _ disk: SlowDisk, _ url: URL, _ say: (Held) -> String) async {
        let text = tab.container.textView, doc = tab.document
        func type(_ letters: String) { text.insertText(letters, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        func onDisk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        let isLocal = (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
        report(doc.isOnSlowDisk == !isLocal, isLocal ? "a file on the disk of this Mac is not on a slow one" : "a file on a network volume is on a slow disk")
        type("a")
        await settle(50)
        var result = await disk.during(1) { doc.save(nil) }
        for _ in 0..<500 where doc.isWriting { await settle(20) }
        report(onDisk() == "athree\n" && !doc.isDocumentEdited && doc.isOnSlowDisk, "a save that takes long says that the disk is slow (\(say(result)))")

        let held = result.longest
        type("b")
        await settle(50)
        result = await disk.during(8) {
            doc.save(nil)
            pressKey("c", in: tab.window)
        }
        for _ in 0..<500 where doc.isWriting { await settle(20) }
        // (On a network volume the first save was in the background too: no
        // more than the questions of AppKit, at 0.3 s each.)
        report(result.longest < (isLocal ? held / 2 : Double(result.calls) * 0.3 + 0.5), "the next one holds the app up for much less (\(say(result)))")
        // (AppKit asks if the file changed before it writes, and for its new
        // date, name and tags after that.)
        report(result.own == 0, "and only for what AppKit asks (\(say(result)))")
        report(onDisk() == "abthree\n" && text.string == "abcthree\n" && doc.isDocumentEdited,
               "it has the text of the moment of the save, and what came after is a change (“\(onDisk().prefix(12))”)")
        doc.save(nil)
        for _ in 0..<500 where doc.isWriting || doc.isDocumentEdited { await settle(20) }
        report(onDisk() == "abcthree\n" && !doc.isDocumentEdited, "the save after it has that too")

        type("d")
        await settle(50)
        _ = await disk.during(0.1) { doc.save(nil) }
        for _ in 0..<500 where doc.isWriting { await settle(20) }
        await settle(500)
        report(onDisk() == "abcdthree\n" && text.string == "abcdthree\n" && !doc.isDocumentEdited && text.undoManager?.canUndo == true,
               "the document's own save is no news to it: the undo steps stay")
        await slowDiskSafety(tab, disk, url)
    }

    /// What must not get lost while a save on a slow disk is written.
    private static func slowDiskSafety(_ tab: DocumentTab, _ disk: SlowDisk, _ url: URL) async {
        let text = tab.container.textView, doc = tab.document
        guard let fileType = doc.fileType else { return report(false, "the file has a type") }
        func type(_ letters: String) { text.insertText(letters, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        func onDisk(_ file: URL? = nil) -> String { (try? String(contentsOf: file ?? url, encoding: .utf8)) ?? "" }
        func save(to target: URL? = nil, _ operation: NSDocument.SaveOperationType = .saveOperation, meanwhile: () -> Void = {})
            async -> (error: Error?, inBackground: Bool) {
            var error: Error?, finished = false
            disk.hold(100)
            doc.save(to: target ?? url, ofType: fileType, for: operation) {
                error = $0
                finished = true
            }
            let inBackground = !finished
            meanwhile()
            for _ in 0..<1000 where !finished { await settle(20) }
            disk.hold(0)
            await settle(50)
            return (error, inBackground && finished)
        }
        let start = text.string
        chmod(url.path, 0o700)
        _ = "kept".withCString { setxattr(url.path, "se.hellsoft.kiri.test", $0, 4, 0, 0) }
        await settle(500)

        type("1")
        await settle(20)
        var saved = await save { pressKey("2", in: tab.window) }
        // (The recovery copy has it, or is to be written.)
        let isKept = doc.hasUnautosavedChanges || doc.autosavedContentsFileURL.map { onDisk($0) } == text.string
        report(saved.error == nil && saved.inBackground && !onDisk().contains("12") && onDisk().contains("1") && doc.isDocumentEdited && isKept,
               "a letter typed during a slow save is a change that isn't saved")
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
        report(mode == 0o700 && getxattr(url.path, "se.hellsoft.kiri.test", nil, 0, 0, 0) == 4,
               "the file keeps its permissions and attributes (\(mode.map { String($0, radix: 8) } ?? "none"))")
        text.undoManager?.undo()
        await settle(20)
        report(!doc.isDocumentEdited && text.string == onDisk(), "undo takes it away: the document is as it was saved")
        text.undoManager?.undo()
        await settle(20)
        report(doc.isDocumentEdited && text.string == start, "undo goes on before the save, which is a change")
        saved = await save()
        report(saved.error == nil && onDisk() == start && !doc.isDocumentEdited, "and saves")
        text.undoManager?.redo()
        await settle(20)

        await slowDiskKeys(tab, disk, onDisk)

        // Two saves, with a letter typed between them.
        var isFirstDone = false
        disk.hold(100)
        doc.save(to: url, ofType: fileType, for: .saveOperation) { _ in isFirstDone = true }
        type("3")
        saved = await save()
        report(isFirstDone && saved.error == nil && onDisk() == text.string && !doc.isDocumentEdited, "a save during a slow save has all of the text")

        // Text that doesn't fit its encoding, and a folder nobody can write to.
        let before = onDisk()
        doc.setEncoding(.windowsLatin1)
        type("漢")
        await settle(20)
        saved = await save()
        report(saved.error != nil && onDisk() == before && doc.isDocumentEdited && text.string.contains("漢"), "a slow save that fails leaves the file and the changes")
        doc.setEncoding(.utf8)
        let locked = url.deletingLastPathComponent().appendingPathComponent("locked")
        try? FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        chmod(locked.path, 0o500)
        if access(locked.path, W_OK) != 0 {
            saved = await save(to: locked.appendingPathComponent("no.txt"), .saveToOperation)
            report(saved.error != nil && doc.isDocumentEdited, "a slow save where nothing can be written says so")
        } else { print("SELFTEST SKIP a folder nobody can write to (this volume has no permissions)") }
        chmod(locked.path, 0o700)

        // Save As, and a tab that is closed with ⌘W during a save.
        let other = url.deletingLastPathComponent().appendingPathComponent("other.txt")
        saved = await save(to: other, .saveAsOperation) { pressKey("4", in: tab.window) }
        report(saved.error == nil && doc.fileURL?.lastPathComponent == "other.txt" && onDisk(other).contains("漢") && !onDisk(other).contains("漢4")
               && onDisk() == before && doc.isDocumentEdited, "what is typed during a slow Save As is a change of the new file")
        // (The first save there finds that this place is slow too.)
        saved = await save(to: other)
        report(saved.error == nil && doc.isOnSlowDisk && !doc.isDocumentEdited, "the new file is known to be on a slow disk")
        type("7")
        await settle(20)
        disk.hold(100)
        doc.save(to: other, ofType: fileType, for: .saveOperation) { _ in }
        pressKey("x", in: tab.window)
        var closed: Bool?
        DocumentWindow.close(tab) { closed = $0 }
        for _ in 0..<1000 where closed == nil && tab.window?.attachedSheet == nil { await settle(20) }
        let asked = tab.window?.attachedSheet != nil && !doc.isWriting && !onDisk(other).contains("x")
        disk.hold(0)
        press("Cancel", in: tab.window?.attachedSheet)
        for _ in 0..<100 where closed == nil { await settle(20) }
        report(asked && closed == false && doc.isDocumentEdited && text.string.contains("x"), "a tab with a letter typed during the save asks, after the save")
        await settle(500)
        let last = text.string
        disk.hold(100)
        doc.save(to: other, ofType: fileType, for: .saveOperation) { _ in }
        closed = nil
        DocumentWindow.close(tab) { closed = $0 }
        // (⌘W twice.)
        DocumentWindow.close(tab)
        for _ in 0..<1000 where closed == nil && tab.window?.attachedSheet == nil { await settle(20) }
        disk.hold(0)
        report(closed == true && onDisk(other) == last, "a tab that is closed during a slow save closes without a question, and its text is in the file")
    }

    /// A recovery copy, which takes the attributes of the file, and a save,
    /// each with a key pressed at another moment of it. (Pressed, not
    /// inserted: AppKit ends an undo step, which is the change, with an event.)
    private static func slowDiskKeys(_ tab: DocumentTab, _ disk: SlowDisk, _ onDisk: (URL?) -> String) async {
        let text = tab.container.textView, doc = tab.document
        guard let url = doc.fileURL, let type = doc.fileType else { return report(false, "the file has a place") }
        var wrong: [String] = [], own = 0
        for delay in [0, 30, 100, 200, 400] {
            for isCopy in [true, false] {
                pressKey("5", in: tab.window)
                await settle(100)
                // (AppKit's own copy, five seconds after an edit, comes first.)
                for _ in 0..<1000 where doc.isWriting { await settle(20) }
                if isCopy, !doc.hasUnautosavedChanges { pressKey("5", in: tab.window); await settle(100) }
                let known = text.string
                var isDone = false
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { pressKey("6", in: tab.window) }
                let held = await disk.during(0.5) {
                    if isCopy { doc.autosave(withImplicitCancellability: false) { isDone = $0 == nil } } else {
                        doc.save(to: url, ofType: type, for: .saveOperation) { isDone = $0 == nil }
                    }
                }
                own += held.own
                for _ in 0..<1000 where !isDone || text.string == known { await settle(20) }
                await settle(50)
                let copy = doc.autosavedContentsFileURL, written = onDisk(isCopy ? copy : nil), now = text.string
                // (Pressed before the text was taken, the key is in it.)
                let isRight = isDone && now.utf16.count == known.utf16.count + 1 && (written == known || written == now)
                let isCounted = isCopy ? doc.hasUnautosavedChanges : doc.isDocumentEdited
                if !isRight || isCounted != (written != now) { wrong.append("\(isCopy ? "copy" : "save") \(delay) ms: \(written.debugDescription) \(now.debugDescription) \(isCounted)") }
                if isCopy, let copy {
                    let stamp = KeptCopies.Stamp(on: copy)
                    if stamp?.modified != doc.fileModificationDate?.timeIntervalSinceReferenceDate || stamp?.size != onDisk(nil).utf8.count { wrong.append("stamp \(delay)") }
                }
            }
        }
        report(wrong.isEmpty, "a key pressed at any moment of a recovery copy or a save is in it, or still to be written (\(wrong.joined(separator: ", ")))")
        report(own == 0, "and only AppKit asked the disk")
    }

    private static func press(_ title: String, in window: NSWindow?) {
        func button(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            return view.subviews.lazy.compactMap { button($0) }.first
        }
        window?.contentView.flatMap { button($0) }?.performClick(nil)
    }
}
#endif
