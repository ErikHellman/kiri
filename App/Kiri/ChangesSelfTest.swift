#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriChangesTest YES` (and part of `-KiriBehaviorTest`): the gutter's
/// marks of the lines changed since the last commit, in a repository of the
/// test's own in the temporary folder. A committed file opens with none;
/// typing marks a changed, an added and a deleted line at once; View ▸ Next
/// and Previous Change go round them; Show Change (⌥⌃⌘C) and a click on a
/// mark open the peek with the lines as committed, gone with Escape;
/// Revert puts a change back as one edit Undo takes back; View ▸ Git
/// Changes turns them off; an untracked file and one outside a repository
/// have none; nothing is written to the saved preferences.
extension SelfTest {
    static func changesStage(_ window: NSWindow) async {
        guard let git = GitRunner.executable() else {
            print("SELFTEST SKIP git changes: no git on this Mac")
            fflush(stdout)
            return
        }
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-changes-test-\(getpid())")
        try? fm.removeItem(at: base)
        let repo = base.appendingPathComponent("repo")
        try? fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []

        @discardableResult
        func run(_ args: [String]) -> Bool {
            let p = Process()
            p.executableURL = git
            p.arguments = ["-C", repo.path, "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + args
            var env = ProcessInfo.processInfo.environment
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"
            env["GIT_CONFIG_NOSYSTEM"] = "1"
            for key in ["GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"] { env[key] = "Ada Lovelace" }
            for key in ["GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"] { env[key] = "ada@example.com" }
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
        func write(_ name: String, _ text: String, in folder: URL? = nil) -> URL {
            let url = (folder ?? repo).appendingPathComponent(name)
            try? Data(text.utf8).write(to: url)
            return url
        }
        let committed = "one\ntwo\nthree\nfour\nfive\n"
        // (Committed with CRLF line endings, as a Windows checkout has them:
        // the line endings alone are no change.)
        let file = write("changes.txt", committed.replacingOccurrences(of: "\n", with: "\r\n"))
        let made = run(["init", "-q"]) && run(["add", "changes.txt"]) && run(["commit", "-q", "-m", "Start"])
        let untracked = write("new.txt", "not\nin git\n")
        let outside = write("outside.txt", "no repository\n", in: base)
        guard made else { report(false, "the changes test's repository is made"); return }

        func wait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
            let clock = ContinuousClock()
            let start = clock.now
            while clock.now - start < .seconds(seconds) {
                if done() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return done()
        }
        func open(_ url: URL) async -> DocumentTab? {
            let doc: NSDocument? = await withCheckedContinuation { c in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
            }
            guard let doc else { return nil }
            var found: DocumentTab?
            _ = await wait {
                found = DocumentWindow.tab(of: doc)
                return found?.window != nil && isShowing(doc) && found?.container.bounds.height ?? 0 > 0
            }
            return found
        }
        func close(_ tab: DocumentTab) async {
            let doc = tab.document
            doc.updateChangeCount(.changeCleared)
            closeTab(of: doc)
            _ = await wait { !NSDocumentController.shared.documents.contains { $0 === doc } }
        }
        func menuItem(_ title: String) -> NSMenuItem? {
            guard let main = NSApp.mainMenu else { return nil }
            updateMenu(main)
            return main.item(withTitle: "View")?.submenu?.items.first { $0.title == title }
        }
        /// ⌥⌃⌘C, through the menu bar as a key press goes.
        func pressShowChange(in window: NSWindow?) async -> Bool {
            guard let main = NSApp.mainMenu, let window else { return false }
            updateMenu(main)
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .control, .command],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{03}",
                                           charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8) else { return false }
            let handled = main.performKeyEquivalent(with: e)
            await settle(100)
            return handled
        }
        func kinds(_ tab: DocumentTab) -> [String] {
            tab.controller.gitChanges?.changes?.changes.map(\.kind.rawValue) ?? ["none"]
        }

        // A committed file, as committed: no marks.
        guard let tab = await open(file), let changes = tab.controller.gitChanges else {
            report(false, "the changes test's file opens")
            return
        }
        let loaded = await wait { changes.changes != nil }
        report(loaded && changes.changes?.isEmpty == true && !tab.model.hasGitChanges,
               "a file as committed has no change marks, CRLF in the commit or not (\(kinds(tab)))")
        let toggle = menuItem(KiriCommands.gitChangesTitle)
        report(toggle?.state == .on && menuItem(KiriCommands.nextChangeTitle)?.isEnabled == false,
               "View ▸ Git Changes is on, and Next Change is off with nothing changed")
        let next = menuItem(KiriCommands.nextChangeTitle), previous = menuItem(KiriCommands.previousChangeTitle)
        report(next?.keyEquivalentModifierMask.isSuperset(of: [.option, .control]) == true
               && previous?.keyEquivalentModifierMask.isSuperset(of: [.option, .control]) == true
               && next?.keyEquivalent == String(UnicodeScalar(NSDownArrowFunctionKey).map(Character.init) ?? " ")
               && previous?.keyEquivalent == String(UnicodeScalar(NSUpArrowFunctionKey).map(Character.init) ?? " "),
               "Next and Previous Change are on ⌃⌥↓ and ⌃⌥↑")

        // Typing marks the lines at once.
        let tv = tab.container.textView
        let original = tv.string
        func edit(_ range: NSRange, _ text: String) {
            tv.setSelectedRange(range)
            tv.insertText(text, replacementRange: range)
        }
        let ns = { tv.string as NSString }
        edit(ns().range(of: "two"), "TWO")
        await settle(50)
        report(kinds(tab) == ["modified"] && tab.model.hasGitChanges, "a line typed in is marked changed at once (\(kinds(tab)))")
        edit(NSRange(location: NSMaxRange(ns().range(of: "three")), length: 0), "\nadded")
        edit(ns().range(of: "five\n"), "")
        await settle(50)
        report(kinds(tab) == ["modified", "added", "deleted"], "an added line and a deleted one are marked (\(kinds(tab)))")
        let gutter = tab.container.gutter
        report(gutter.changes == changes.changes, "the line numbers' gutter draws them")

        // From change to change.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        await settle(30)
        var lines: [Int] = []
        for _ in 0..<4 {
            changes.goToChange(next: true)
            await settle(30)
            lines.append(tab.model.line)
        }
        report(lines == [2, 4, 5, 2], "Next Change goes down through the changes and round to the first (\(lines))")
        changes.goToChange(next: false)
        await settle(30)
        report(tab.model.line == 5, "Previous Change goes round to the last, a deletion on the line above it (line \(tab.model.line))")

        // The peek: ⌥⌃⌘C for the caret's change.
        tv.setSelectedRange(NSRange(location: ns().range(of: "TWO").location, length: 0))
        await settle(30)
        let motionBefore = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.motionKey] as? String
        setArgument(Prefs.motionKey, HoneyMotionLevel.off.rawValue)
        let pressed = await pressShowChange(in: tab.window)
        let peek = changes.peek
        report(pressed && peek.isShown && peek.change?.kind == .modified && peek.model.content?.original == ["two"]
               && gutter.peekChange == peek.change,
               "⌥⌃⌘C shows the caret's change with the line as committed (\(peek.model.content?.original ?? []))")
        report(peek.frame.height > 40 && peek.frame.width > 200, "the peek has room for its lines (\(Int(peek.frame.width)) × \(Int(peek.frame.height)))")
        report(peek.model.content?.title == "Changed: line 2" && peek.model.content?.position == 1 && peek.model.content?.count == 3,
               "it says which lines changed, and which change of how many (\(peek.model.content?.title ?? "none"))")
        report(peek.model.content?.spoken.contains("two") == true, "VoiceOver hears the line as committed")
        changes.goToChange(next: true)
        await settle(30)
        report(peek.isShown && peek.change?.kind == .added && tab.model.line == 4, "Next Change moves the peek to the next change")
        tv.cancelOperation(nil)
        report(!peek.isShown && gutter.peekChange == nil, "Escape closes the peek")

        // A click on a mark.
        let rows = gutter.visibleRows()
        if let row = rows.first(where: { $0.line == 3 }) {
            let point = NSPoint(x: gutter.bounds.width / 2, y: row.top + row.height / 2)
            let clicked = gutter.change(at: point)
            report(clicked?.kind == .added, "the whole row of the line numbers is the added line's target")
            if let clicked { gutter.onChangeClicked?(clicked) }
            report(peek.isShown && peek.change?.kind == .added && peek.model.content?.original.isEmpty == true,
                   "clicking a mark opens its peek")
        } else {
            report(false, "the added line shows in the gutter")
        }

        // Revert: one edit Undo takes back.
        peek.onRevert?()
        await settle(50)
        report(!tv.string.contains("added") && kinds(tab) == ["modified", "deleted"] && !peek.isShown,
               "Revert takes the added line out (\(kinds(tab)))")
        report(tab.document.isDocumentEdited, "the document has the revert to save")
        tab.document.undoManager?.undo()
        await settle(50)
        report(tv.string.contains("added") && kinds(tab) == ["modified", "added", "deleted"], "Undo puts it back (\(kinds(tab)))")
        report(tab.document.undoManager?.redoActionName == "Revert Change", "the undo is named Revert Change")

        // Each of them back, with the menu's Revert Change.
        for _ in 0..<3 {
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            changes.goToChange(next: true)
            await settle(20)
            changes.revertAtCaret()
            await settle(30)
        }
        report(tv.string == original && changes.changes?.isEmpty == true && !tab.model.hasGitChanges,
               "Revert Change on each puts the text back as committed")

        // Motion: the peek is there at once with Motion off, and comes in
        // with it on (its text readable all the while).
        edit(ns().range(of: "one"), "ONE")
        await settle(30)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        changes.togglePeekAtCaret()
        report(peek.isShown, "Show Change on a changed line opens its peek")
        changes.togglePeekAtCaret()
        report(!peek.isShown, "and again closes it")
        setArgument(Prefs.motionKey, motionBefore)

        // Off for every file, and on again.
        setArgument(Prefs.gitChangesKey, plist: false)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        report(changes.changes == nil && gutter.changes == nil && !tab.model.hasGitChanges, "View ▸ Git Changes off takes the marks away")
        setArgument(Prefs.gitChangesKey, plist: nil)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        let back = await wait { kinds(tab) == ["modified"] }
        report(back, "and on, they come back (\(kinds(tab)))")

        // None for a file git doesn't have, or outside a repository.
        for (url, what) in [(untracked, "an untracked file"), (outside, "a file outside a repository")] {
            guard let other = await open(url) else { report(false, "\(what) opens"); continue }
            await settle(800)
            report(other.controller.gitChanges?.changes == nil && !other.model.hasGitChanges
                   && menuItem(KiriCommands.showChangeTitle)?.isEnabled == false, "no change marks for \(what)")
            await close(other)
        }

        show(tab.document)
        _ = await wait { isShowing(tab.document) }
        await close(tab)
        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore,
               "the change marks write nothing to the saved preferences")
        window.orderFront(nil)
    }
}

#endif
