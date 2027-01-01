#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriBlameTest YES` (and part of `-KiriBehaviorTest`): git blame, in a
/// repository of the test's own in the temporary folder. View ▸ Git Blame
/// is on only for a file in a repository and on ⌃⌘B; the column shows
/// each line's author and email left of the line numbers, the lines it
/// touches as not committed while typing and git's answer once it pauses;
/// the card for the caret's line (⌥⌃⌘B) and for the line under the
/// pointer, with the whole message, gone with Escape; a file git has no
/// commit of is all new; each tab has its own; nothing is written to the
/// saved preferences.
extension SelfTest {
    static func blameStage(_ window: NSWindow) async {
        guard let git = GitRunner.executable() else {
            print("SELFTEST SKIP git blame: no git on this Mac")
            fflush(stdout)
            return
        }
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-blame-test-\(getpid())")
        try? fm.removeItem(at: base)
        let repo = base.appendingPathComponent("repo")
        try? fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []

        /// git in the test's repository, with nobody's settings and a fixed author.
        @discardableResult
        func run(_ args: [String], author: String = "Ada Lovelace", email: String = "ada@example.com",
                 date: String = "2026-01-02T10:00:00+0100") -> Bool {
            let p = Process()
            p.executableURL = git
            p.arguments = ["-C", repo.path, "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + args
            var env = ProcessInfo.processInfo.environment
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"
            env["GIT_CONFIG_NOSYSTEM"] = "1"
            env["GIT_AUTHOR_NAME"] = author
            env["GIT_AUTHOR_EMAIL"] = email
            env["GIT_AUTHOR_DATE"] = date
            env["GIT_COMMITTER_NAME"] = author
            env["GIT_COMMITTER_EMAIL"] = email
            env["GIT_COMMITTER_DATE"] = date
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
        let file = write("blame.txt", "first line\nsecond line\nthird line\n")
        let made = run(["init", "-q"]) && run(["add", "blame.txt"]) && run(["commit", "-q", "-m", "Start the file"])
        _ = write("blame.txt", "first line\nsecond line, changed by Bob\nthird line\n")
        let changed = made && run(["commit", "-q", "-am", "Change the second line\n\nWith a body that the card shows."],
                                  author: "Bob Builder", email: "bob@example.com", date: "2026-03-04T15:30:00+0000")
        let untracked = write("new.txt", "not\nin git\n")
        let outside = write("outside.txt", "no repository\n", in: base)
        guard changed else { report(false, "the blame test's repository is made"); return }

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
        /// A key, through the menu bar as a key press goes.
        func press(_ modifiers: NSEvent.ModifierFlags, in window: NSWindow?) async -> Bool {
            guard let main = NSApp.mainMenu, let window else { return false }
            updateMenu(main)
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "\u{02}",
                                           charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11) else { return false }
            let handled = main.performKeyEquivalent(with: e)
            await settle(100)
            return handled
        }
        func authors(_ tab: DocumentTab) -> [String] {
            guard let blame = tab.controller.blame?.blame else { return [] }
            return (0..<blame.lineCount).map { blame.commit(forLine: $0)?.isUncommitted == true ? "-" : blame.commit(forLine: $0)?.author ?? "?" }
        }

        // Off, and only for a file in a repository.
        guard let tab = await open(file), let blame = tab.controller.blame else { report(false, "the blame test's file opens"); return }
        // (SwiftUI brings the menu item up to date a turn after the model.)
        let ready = await wait { tab.model.blameAvailable && menuItem(KiriCommands.gitBlameTitle)?.isEnabled == true }
        let toggle = menuItem(KiriCommands.gitBlameTitle)
        report(ready && toggle?.isEnabled == true && toggle?.state == .off && toggle?.keyEquivalent == "b"
               && toggle?.keyEquivalentModifierMask == [.control, .command],
               "View ▸ Git Blame is on for a file in a git repository, off to begin with, on ⌃⌘B")
        report(!tab.model.showsBlame && tab.container.blameGutter.isHidden && tab.container.gutter.frame.minX == 0,
               "no blame column until it is asked for")

        // ⌃⌘B: the column, with each line's author.
        let pressed = await press([.control, .command], in: tab.window)
        let loaded = await wait { authors(tab) == ["Ada Lovelace", "Bob Builder", "Ada Lovelace"] }
        report(pressed && tab.model.showsBlame && loaded, "⌃⌘B shows who last changed each line (\(authors(tab)))")
        await settle(100)
        let column = tab.container.blameGutter.frame
        report(!tab.container.blameGutter.isHidden && column.minX == 0 && column.width >= 72
               && tab.container.gutter.frame.minX == column.maxX,
               "the column is left of the line numbers (\(Int(column.width)) pt)")
        report(column.width <= tab.container.bounds.width * 0.3 + 1, "the column leaves the text most of the editor")
        let commit = blame.blame?.commit(forLine: 1)
        report(commit?.label == "Bob Builder <bob@example.com>" && commit?.summary == "Change the second line"
               && commit?.date == ISO8601DateFormatter().date(from: "2026-03-04T15:30:00Z"),
               "a line's commit has its author, email, date and summary (\(commit?.label ?? "none"))")
        report(menuItem(KiriCommands.gitBlameTitle)?.state == .on, "the menu item is ticked")
        var buttonName: String?
        if let window = tab.window { buttonName = await blameButton(in: window) }
        report(buttonName == "Hide Git Blame", "the top bar's button says it hides the blame (\(buttonName ?? "none"))")

        // Typing: the lines touched are new at once, the others stay where
        // they go, and git has the last word once typing pauses.
        let tv = tab.container.textView
        let original = tv.string
        func undoAll() {
            var n = 0
            while tv.string != original, tab.document.undoManager?.canUndo == true, n < 6 {
                tab.document.undoManager?.undo()
                n += 1
            }
        }
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertText("new ", replacementRange: tv.selectedRange())
        report(authors(tab) == ["-", "Bob Builder", "Ada Lovelace"], "a line being typed in is not committed yet, at once")
        undoAll()
        let undone = await wait { authors(tab) == ["Ada Lovelace", "Bob Builder", "Ada Lovelace"] }
        report(undone && tv.string == original, "undone, git is asked again once typing pauses and the line is the commit's (\(authors(tab)))")
        tv.setSelectedRange(NSRange(location: ("first line" as NSString).length, length: 0))
        tv.insertText("\nan added line", replacementRange: tv.selectedRange())
        report(authors(tab) == ["-", "-", "Bob Builder", "Ada Lovelace"], "a line added moves the ones after it")
        let agreed = await wait { authors(tab) == ["Ada Lovelace", "-", "Bob Builder", "Ada Lovelace"] }
        report(agreed, "git's answer: only the added line is new (\(authors(tab)))")
        undoAll()
        _ = await wait { authors(tab) == ["Ada Lovelace", "Bob Builder", "Ada Lovelace"] }

        // The card: for the caret's line on ⌥⌃⌘B, with the whole message.
        tv.setSelectedRange(NSRange(location: ("first line\n" as NSString).length, length: 0))
        await settle(50)
        // (With motion, whatever Settings ▸ Appearance ▸ Motion says outside the test.)
        let motionBefore = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.motionKey] as? String
        setArgument(Prefs.motionKey, HoneyMotionLevel.full.rawValue)
        // (Slower, so the steps can be seen between two looks.)
        setArgument("KiriBlameCardSlow", "5")
        let cardKey = await press([.option, .control, .command], in: tab.window)
        let shown = await wait { blame.card.isShown }
        let first = blame.card.shownSize
        // (The sizes are where the animations go, not where they are.)
        report(shown && first.width == blame.card.fullSize.width && first.height < blame.card.fullSize.height / 2,
               "the card opens as a box of the name and email, growing sideways first (\(Int(first.width)) × \(Int(first.height)) of \(Int(blame.card.fullSize.width)) × \(Int(blame.card.fullSize.height)))")
        let opened = await wait(5) { blame.card.shownSize == blame.card.fullSize }
        setArgument("KiriBlameCardSlow", nil)
        report(opened, "then down to all of it")
        report(cardKey && shown && blame.card.content?.commit.author == "Bob Builder",
               "⌥⌃⌘B shows the caret's line's commit in a card (\(blame.card.content?.commit.author ?? "none"))")
        let whole = await wait { blame.card.content?.message?.contains("With a body that the card shows.") == true }
        report(whole, "the card has the commit's whole message")
        let text = blame.card.content.map { BlameCardContent(commit: $0.commit, message: $0.message).spoken } ?? ""
        report(text.contains("bob@example.com") && text.contains(commit?.shortHash ?? "?"), "the card's name, email and commit for VoiceOver")
        tv.cancelOperation(nil)
        report(!blame.card.isShown, "Escape closes the card")
        // Motion off: open at once.
        setArgument(Prefs.motionKey, HoneyMotionLevel.off.rawValue)
        _ = await press([.option, .control, .command], in: tab.window)
        _ = await wait { blame.card.isShown }
        report(blame.card.shownSize == blame.card.fullSize, "with Motion off the card is open at once")
        tv.cancelOperation(nil)
        setArgument(Prefs.motionKey, motionBefore)
        report(tab.model.showsBlame, "and leaves the column")

        // The pointer resting on a line.
        let gutter = tab.container.blameGutter
        if let rect = gutter.rect(ofLine: 0) {
            gutter.pointer(at: NSPoint(x: rect.midX, y: rect.midY))
            report(!blame.card.isShown, "the card waits for the pointer to rest")
            let hovered = await wait(2) { blame.card.isShown }
            report(hovered && blame.card.content?.commit.author == "Ada Lovelace", "the pointer resting on a line shows its card")
            if let second = gutter.rect(ofLine: 1) {
                gutter.pointer(at: NSPoint(x: second.midX, y: second.midY))
                report(blame.card.content?.commit.author == "Bob Builder", "moving to the next line shows its card at once")
            }
            gutter.pointerLeft()
            report(!blame.card.isShown, "the card goes when the pointer leaves")
        } else {
            report(false, "the first line shows in the column")
        }

        // Each tab has its own; a file git doesn't know is all new.
        guard let second = await open(untracked) else { report(false, "the untracked file opens"); return }
        _ = await wait { second.model.blameAvailable }
        report(second.model.blameAvailable && !second.model.showsBlame && tab.model.showsBlame,
               "another tab has blame off while the first has it on")
        second.controller.blame?.setShown(true)
        let fresh = await wait { authors(second) == ["-", "-"] }
        report(fresh, "a file git has no commit of is all not committed (\(authors(second)))")
        await close(second)

        guard let third = await open(outside) else { report(false, "the file outside a repository opens"); return }
        _ = await wait(1) { third.model.blameAvailable }
        var noButton = false
        if let window = third.window { noButton = await blameButton(in: window) == nil }
        report(!third.model.blameAvailable && menuItem(KiriCommands.gitBlameTitle)?.isEnabled == false
               && menuItem(KiriCommands.blameLineTitle)?.isEnabled == false && noButton,
               "no git blame for a file outside a repository")
        await close(third)

        // Off again.
        show(tab.document)
        _ = await wait { isShowing(tab.document) }
        blame.setShown(false)
        report(!tab.model.showsBlame && tab.container.blameGutter.isHidden && blame.blame == nil, "turned off, the column goes")
        await close(tab)
        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore,
               "git blame writes nothing to the saved preferences")
        window.orderFront(nil)
    }

    /// The name of the top bar's Git Blame button, if it shows.
    private static func blameButton(in window: NSWindow) async -> String? {
        await wakeAccessibility()
        return accessibilityElements(of: window).first { $0.name == "Show Git Blame" || $0.name == "Hide Git Blame" }?.name
    }
}

#endif
