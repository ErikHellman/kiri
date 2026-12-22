#if DEBUG || KIRI_SELFTEST
// swiftlint:disable force_unwrapping - in a self-test a nil is a failed test, and the crash says where
import AppKit
import KiriKit

/// Part of `-KiriSidebarTest` (and `-KiriBehaviorTest`), and two phases of
/// `-KiriRelaunchTest`: the folders that were open in the sidebar are open
/// again when their folder is (`FolderExpansion`). The rows are read from
/// the accessibility tree, so they are the ones on screen.
extension SelfTest {
    /// The rows of the sidebar in `window`, top to bottom: "sub ▾" for an
    /// open folder, "sub ▸" for a closed one, a file's name; two spaces
    /// more for each level.
    static func sidebarRows(of window: NSWindow) -> [String] {
        accessibilityElements(of: window)
            // (Below the top bar: the tabs have the files' names too.)
            .filter { $0.role == NSAccessibility.Role.button.rawValue && $0.frame.maxY < window.frame.maxY - 60 && $0.frame.minX < window.frame.minX + 60 }
            .sorted { $0.frame.maxY > $1.frame.maxY }
            .map { row in
                let parts = row.value.components(separatedBy: ", ")
                let level = parts.last.flatMap { $0.hasPrefix("level ") ? Int($0.dropFirst(6)) : nil } ?? 1
                let folder = row.name.hasSuffix(", folder")
                return String(repeating: "  ", count: level - 1) + (folder ? row.name.dropLast(8) + (parts.contains("expanded") ? " ▾" : " ▸") : row.name)
            }
    }

    /// Presses the row of the folder `name`, as a click does.
    private static func press(_ name: String, in window: NSWindow) async {
        accessibilityElements(of: window).first { $0.name == name + ", folder" }?.press()
        await settle(60)
    }

    private static func expansionFolder(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
        for name in ["alpha/one/deep.txt", "alpha/note.txt", "beta/b.txt", "gone/g.txt", "shut/inner/x.txt", "top.txt"] {
            let url = root.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("x\n".utf8).write(to: url)
        }
    }

    /// Opens `root` as `kiri <folder>` does: always a window of its own.
    private static func openForExpansion(_ root: URL) async -> (window: DocumentNSWindow, session: FolderSession)? {
        let before = Set(DocumentWindow.all.map { ObjectIdentifier($0) })
        KiriCLI.open(KiriCLI.Request(entries: [.folder(root)]))
        var found: DocumentNSWindow?
        _ = await wait {
            found = DocumentWindow.all.first { !before.contains(ObjectIdentifier($0)) && FolderSessions.session(for: $0)?.root.url == root }
            return found.map { !sidebarRows(of: $0).isEmpty } ?? false
        }
        guard let found, let session = FolderSessions.session(for: found) else { return nil }
        return (found, session)
    }

    private static func closeForExpansion(_ window: NSWindow) async {
        window.performClose(nil)
        _ = await wait { FolderSessions.session(for: window) == nil }
    }

    static func expansionStage(near original: NSWindow) async {
        guard original.occlusionState.contains(.visible) || UserDefaults.standard.bool(forKey: "KiriAssumeDrawn") else {
            print("SELFTEST SKIP the folders that open again in the sidebar (the window is covered or the screen locked: SwiftUI isn't updating it)")
            return
        }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-expansion-test-\(getpid())").standardizedFileURL
        let root = dir.appendingPathComponent("project").standardizedFileURL
        expansionFolder(root)
        let domain = Bundle.main.bundleIdentifier ?? ""
        func preferences() -> [String: Any] { UserDefaults.standard.persistentDomain(forName: domain) ?? [:] }
        let before = preferences()
        defer {
            FolderExpansion.selfTestDelay = nil
            setArgument(Prefs.reopenSubfoldersKey, plist: nil)
            try? FileManager.default.removeItem(at: dir)
        }
        await wakeAccessibility()
        await expansionReopens(root)
        await expansionWaits(root)
        await expansionInTwoWindows(root)
        await expansionOff(root)
        let after = preferences()
        report([FolderExpansion.key, Prefs.reopenSubfoldersKey].allSatisfy { (before[$0] as? NSObject) == (after[$0] as? NSObject) },
               "a test launch leaves the saved open folders and their setting as they were")
    }

    private static func expansionReopens(_ root: URL) async {
        guard let (window, _) = await openForExpansion(root) else { report(false, "a folder window for the open folders"); return }
        let closed = ["alpha ▸", "beta ▸", "gone ▸", "shut ▸", "top.txt"]
        let first = await wait { sidebarRows(of: window) == closed }
        report(first, "a folder nobody has opened before starts with its folders closed (\(sidebarRows(of: window)))")
        for name in ["alpha", "one", "beta", "gone", "shut", "inner", "shut"] { await press(name, in: window) }
        let left = ["alpha ▾", "  one ▾", "    deep.txt", "  note.txt", "beta ▾", "  b.txt", "gone ▾", "  g.txt", "shut ▸", "top.txt"]
        _ = await wait { sidebarRows(of: window) == left }
        report(FolderExpansion.selfTestSaved(root).isEmpty, "nothing is saved in the moment after a change")
        let soon = await wait(3) { !FolderExpansion.selfTestSaved(root).isEmpty }
        report(soon && FolderExpansion.selfTestSaved(root) == ["alpha", "beta", "gone", "alpha/one", "shut/inner"],
               "a second later the open folders are, with one in a closed folder (\(FolderExpansion.selfTestSaved(root)))")
        await closeForExpansion(window)

        // One is gone when the folder opens again.
        try? FileManager.default.removeItem(at: root.appendingPathComponent("gone"))
        FolderExpansion.selfTestDelay = .milliseconds(500)
        guard let (again, session) = await openForExpansion(root) else { report(false, "the folder opens again"); return }
        let top = sidebarRows(of: again)
        report(top == ["alpha ▸", "beta ▸", "shut ▸", "top.txt"], "the top of the folder shows first, before the folders in it have been read (\(top))")
        var seen: [[String]] = []
        let open = ["alpha ▾", "  one ▾", "    deep.txt", "  note.txt", "beta ▾", "  b.txt", "shut ▸", "top.txt"]
        let back = await wait {
            let now = sidebarRows(of: again)
            if seen.last != now { seen.append(now) }
            return now == open
        }
        report(back && seen.count <= 2, "then the folders that were open open, all at once; one that was deleted is left out without a word (\(sidebarRows(of: again)); \(seen.count) states, sheet \(again.attachedSheet != nil))")
        report(session.expansion.pending == ["shut/inner"], "one in a closed folder waits (\(session.expansion.pending.sorted()))")
        FolderExpansion.selfTestDelay = nil
        await press("shut", in: again)
        let inner = await wait { sidebarRows(of: again).suffix(4) == ["shut ▾", "  inner ▾", "    x.txt", "top.txt"] }
        report(inner && session.expansion.pending.isEmpty, "and opens with it (\(sidebarRows(of: again).suffix(4)))")
        await closeForExpansion(again)
        report(FolderExpansion.selfTestSaved(root) == ["alpha", "beta", "shut", "alpha/one", "shut/inner"],
               "closing the window saves at once, without the folder that is gone (\(FolderExpansion.selfTestSaved(root)))")
    }

    /// What happens while the folders are being read: the person opens and
    /// closes, finds, makes a file and refreshes, and files change on disk.
    private static func expansionWaits(_ root: URL) async {
        FolderExpansion.selfTestDelay = .milliseconds(900)
        guard let (window, session) = await openForExpansion(root) else { report(false, "a folder window for changes meanwhile"); return }
        await settle(200)
        // (Read already, and not here yet: the change comes too early for the tree.)
        try? Data("x\n".utf8).write(to: root.appendingPathComponent("beta/late.txt"))
        await press("alpha", in: window)
        await press("alpha", in: window)
        let rows = sidebarRows(of: window)
        report(rows.first == "alpha ▸" && rows.contains("beta ▸"), "a folder is opened and closed before the others open (\(rows))")
        let done = await wait { sidebarRows(of: window) == ["alpha ▸", "beta ▾", "  b.txt", "  late.txt", "shut ▾", "  inner ▾", "    x.txt", "top.txt"] }
        report(done, "it stays closed, the others open, and a file made on disk meanwhile is there (\(sidebarRows(of: window)))")
        await closeForExpansion(window)
        report(FolderExpansion.selfTestSaved(root) == ["beta", "shut", "alpha/one", "shut/inner"], "and it is saved closed (\(FolderExpansion.selfTestSaved(root)))")

        // Find, New File… and Refresh before the folders are open.
        guard let (other, busy) = await openForExpansion(root) else { report(false, "a folder window for find meanwhile"); return }
        busy.refresh()
        let beta = busy.root.children.first { $0.name == "beta" }!
        busy.beginNewFile(in: beta.url, in: other)
        let field = busy.editing == .newFile(in: beta.url) && busy.expanded.contains(beta.url)
        busy.cancelEdit()
        busy.find.open(in: other)
        busy.find.query = "deep"
        let deep = root.appendingPathComponent("alpha/one/deep.txt").standardizedFileURL
        let found = await wait { busy.cursor == deep && busy.expanded.count >= 3 }
        busy.find.commit()
        // (Find can be faster than the reading of the saved list, too.)
        let early = busy.expanded.map(\.lastPathComponent).sorted()
        report(field && found && early == ["alpha", "beta", "one"], "New File… and find open folders before the others are open (field \(field), found \(found), \(early) open)")
        let all = ["alpha ▾", "  one ▾", "    deep.txt", "  note.txt", "beta ▾", "  b.txt", "  late.txt", "shut ▾", "  inner ▾", "    x.txt", "top.txt"]
        let whole = await wait { sidebarRows(of: other) == all }
        report(whole && busy.expansion.pending.isEmpty, "and those open too, also after Refresh (\(sidebarRows(of: other)))")
        FolderExpansion.selfTestDelay = nil
        busy.refresh()
        await settle(200)
        report(sidebarRows(of: other) == all, "Refresh leaves them open")
        report(session !== busy, "each window has its own open folders")
        await closeForExpansion(other)
    }

    private static func expansionInTwoWindows(_ root: URL) async {
        FolderExpansion.selfTestSave(["alpha", "beta"], for: root)
        guard let (one, first) = await openForExpansion(root), let (two, second) = await openForExpansion(root) else { report(false, "two windows on one folder"); return }
        _ = await wait { first.expanded.count == 2 && second.expanded.count == 2 }
        await press("beta", in: one)
        await press("alpha", in: two)
        _ = await wait { sidebarRows(of: one).contains("beta ▸") && sidebarRows(of: two).contains("alpha ▸") }
        report(sidebarRows(of: one).contains("alpha ▾") && sidebarRows(of: one).contains("beta ▸") && sidebarRows(of: two).contains("alpha ▸") && sidebarRows(of: two).contains("beta ▾"),
               "two windows on a folder each keep their own open folders (\(sidebarRows(of: one)), \(sidebarRows(of: two)))")
        _ = await wait(3) { FolderExpansion.selfTestSaved(root) == ["beta"] }
        await closeForExpansion(two)
        await closeForExpansion(one)
        report(FolderExpansion.selfTestSaved(root) == ["beta"], "the last change in either is what is saved, whichever closes last (\(FolderExpansion.selfTestSaved(root)))")
    }

    /// Settings ▸ Editor ▸ Reopen subfolders, off and on again.
    private static func expansionOff(_ root: URL) async {
        let closed = ["alpha ▸", "beta ▸", "shut ▸", "top.txt"]
        FolderExpansion.selfTestSave(["alpha", "beta"], for: root)
        FolderExpansion.turn(on: false)
        report(FolderExpansion.selfTestSaved(root).isEmpty, "turning Reopen subfolders off forgets the open folders")

        // (A list that is there all the same shows that nobody looks.)
        FolderExpansion.selfTestSave(["alpha", "beta"], for: root)
        guard let (window, session) = await openForExpansion(root) else { report(false, "a folder window with the setting off"); return }
        await settle(700)
        let unread = session.root.children.filter(\.isDirectory).allSatisfy { !$0.hasRead }
        report(sidebarRows(of: window) == closed && unread && session.expansion.pending.isEmpty,
               "with it off a folder opens with its folders closed, and none of them is read (\(sidebarRows(of: window)), \(unread))")
        await press("beta", in: window)
        let byHand = await wait { sidebarRows(of: window).starts(with: ["alpha ▸", "beta ▾"]) }
        await settle(1300)
        report(byHand && FolderExpansion.selfTestSaved(root) == ["alpha", "beta"], "a folder opens by hand, and nothing is saved")

        FolderExpansion.turn(on: false)
        FolderExpansion.turn(on: true)
        let saved = await wait { FolderExpansion.selfTestSaved(root) == ["beta"] }
        report(saved && session.expanded.count == 1, "on again, what is open in a window is saved, and nothing opens by itself (\(FolderExpansion.selfTestSaved(root)))")
        await closeForExpansion(window)

        // Off while the folders are being read.
        FolderExpansion.selfTestSave(["alpha", "alpha/one", "shut/inner"], for: root)
        FolderExpansion.selfTestDelay = .milliseconds(900)
        guard let (other, busy) = await openForExpansion(root) else { report(false, "a folder window to turn it off in"); return }
        let waited = await wait { !busy.expansion.pending.isEmpty }
        FolderExpansion.turn(on: false)
        await settle(1300)
        FolderExpansion.selfTestDelay = nil
        report(waited && sidebarRows(of: other) == closed && busy.expansion.pending.isEmpty,
               "off while the folders are being read, none of them opens (\(waited), \(sidebarRows(of: other)))")
        await press("shut", in: other)
        let alone = await wait { sidebarRows(of: other).contains("  inner ▸") }
        await closeForExpansion(other)
        report(alone && FolderExpansion.selfTestSaved(root).isEmpty, "a folder that is opened then opens alone, and closing the window saves nothing")
        FolderExpansion.turn(on: true)
    }

    // MARK: The relaunch

    private static let relaunchFolder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-expansion-relaunch").standardizedFileURL

    static func folderQuit() async {
        let root = relaunchFolder, before = DocumentWindow.all
        expansionFolder(root)
        await wakeAccessibility()
        guard let (window, session) = await openForExpansion(root) else { report(false, "a folder window to quit with"); return }
        for other in before { other.performClose(nil) }
        for name in ["alpha", "one", "shut", "inner", "shut"] {
            if let node = session.visibleRows().first(where: { $0.node.name == name })?.node { session.toggle(node) }
        }
        window.invalidateRestorableState()
        report(session.expanded.count == 3, "quitting right after three folders were opened, one in a folder closed again (\(sidebarRows(of: window)))")
    }

    static func folderCheck() async {
        defer { try? FileManager.default.removeItem(at: relaunchFolder) }
        _ = await pauseForRelaunch { DocumentWindow.all.contains { FolderSessions.session(for: $0) != nil } }
        await wakeAccessibility()
        let folders = DocumentWindow.all.filter { FolderSessions.session(for: $0) != nil }
        guard folders.count == 1, let window = folders.first, let session = FolderSessions.session(for: window) else {
            report(false, "the folder window is back (\(folders.count))"); return
        }
        let open = ["alpha ▾", "  one ▾", "    deep.txt", "  note.txt", "beta ▸", "gone ▸", "shut ▸", "top.txt"]
        let back = await pauseForRelaunch { sidebarRows(of: window) == open }
        if back || window.occlusionState.contains(.visible) {
            report(back, "after a relaunch the folder window is back with its folders open (\(sidebarRows(of: window)))")
        } else {
            print("SELFTEST SKIP the open folders after a relaunch (the window is covered or the screen locked: SwiftUI isn't updating it)")
        }
        report(session.expansion.pending == ["shut/inner"], "and the one in a closed folder waits (\(session.expansion.pending.sorted()))")
    }

    private static func pauseForRelaunch(until done: () -> Bool) async -> Bool { await wait(6, until: done) }
}
#endif
