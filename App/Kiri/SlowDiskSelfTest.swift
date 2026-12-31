#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriSlowDiskTest YES`, with the library of `scripts/test-slow-disk.sh`:
/// files in a folder where each question to the disk takes 0.3 s. Another
/// tab, a move of the caret and news of a change on disk ask nothing on the
/// main thread, and a save holds it only for the questions of AppKit before
/// it writes.
extension SelfTest {
    private static var slowDiskStarted = false

    static func slowDiskFlags() -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriSlowDiskTest") else { return false }
        guard !slowDiskStarted else { return true }
        slowDiskStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            Task { @MainActor in
                let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-slow-disk-\(getpid())")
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

    /// The functions of `scripts/slow-disk.c`.
    private struct SlowDisk {
        typealias Set = @convention(c) (Int32) -> Void
        typealias Count = @convention(c) () -> Int32
        private let set: Set
        private let count: Count

        init?() {
            // (RTLD_DEFAULT, which Swift doesn't import.)
            let all = UnsafeMutableRawPointer(bitPattern: -2)
            guard let set = dlsym(all, "kiri_slow_disk_set"), let count = dlsym(all, "kiri_slow_disk_main_calls") else { return nil }
            self.set = unsafeBitCast(set, to: Set.self)
            self.count = unsafeBitCast(count, to: Count.self)
        }

        /// What `work` asks on the main thread while the disk is slow, and
        /// the longest time that nothing else got a turn there.
        func during(_ seconds: Double, _ work: () -> Void) async -> (calls: Int, longest: Double) {
            var longest = 0.0, last = CACurrentMediaTime()
            let beat = {
                let now = CACurrentMediaTime()
                longest = max(longest, now - last)
                last = now
            }
            let timer = Timer(timeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { beat() } }
            RunLoop.main.add(timer, forMode: .common)
            set(300)
            work()
            beat()
            try? await Task.sleep(for: .seconds(seconds))
            beat()
            timer.invalidate()
            let calls = Int(count())
            set(0)
            return (calls, longest)
        }
    }

    private static func slowDiskStage(_ folder: URL, _ disk: SlowDisk) async {
        guard let first = await openLongText("{ \"tea\": 1 }\n", "first.json", in: folder),
              let second = await openLongText("one\ntwo\n", "second.txt", in: folder),
              let window = first.window, window === second.window, let url = second.document.fileURL else {
            return report(false, "two files open in tabs of one window")
        }
        await settle(1500)
        func say(_ result: (calls: Int, longest: Double)) -> String { "\(result.calls) calls, \(Int(result.longest * 1000)) ms" }

        var result = await disk.during(1.5) { window.tabs.select(first.id) }
        report(result.calls == 0, "another tab asks the disk nothing on the main thread (\(say(result)))")
        result = await disk.during(1.5) { window.tabs.select(second.id) }
        report(result.calls == 0, "nor does the tab before it (\(say(result)))")

        let text = second.container.textView, doc = second.document
        _ = window.makeFirstResponder(text)
        result = await disk.during(1.5) { text.setSelectedRange(NSRange(location: 4, length: 0)) }
        report(result.calls == 0, "nor does a move of the caret, when its place is noted (\(say(result)))")

        result = await disk.during(2) { doc.presentedItemDidChange() }
        report(result.calls == 0, "nor does news of the file that is none (\(say(result)))")
        try? Data("three\n".utf8).write(to: url)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        for _ in 0..<150 where text.string != "three\n" { await settle(20) }
        report(text.string == "three\n" && !doc.isDocumentEdited, "a real change is taken up")

        await slowDiskSaves(second, disk, url, say)
    }

    private static func slowDiskSaves(_ tab: DocumentTab, _ disk: SlowDisk, _ url: URL, _ say: ((calls: Int, longest: Double)) -> String) async {
        let text = tab.container.textView, doc = tab.document
        func type(_ letters: String) { text.insertText(letters, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        func onDisk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        report(!doc.isOnSlowDisk, "a file on the disk of this Mac is not on a slow one")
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
            type("c")
        }
        for _ in 0..<500 where doc.isWriting { await settle(20) }
        report(result.longest < held / 2, "the next one holds the app up for much less (\(say(result)))")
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
        doc.close()
    }
}
#endif
