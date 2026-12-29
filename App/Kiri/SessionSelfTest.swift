#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// The phases `session-…` of `-KiriRelaunchTest`: a quit with All tabs, and
/// the launch after it (`SessionQuit`, `TabRestoration`, `KeptCopies`).
/// `scripts/test-session.sh` runs them, each pair in a copy of the app of
/// its own, with its files in `-KiriSessionFolder <folder>`:
///
/// - `keep-quit` / `keep-check`: two windows with unsaved text in files and
///   untitled documents, a language and a caret, piped text and a stream.
///   `event-…` is the same with the quit that macOS sends, `direct-…` with
///   a plain `terminate`, which the safety list has to make good. After
///   `lost-quit` the script deletes the saved windows of macOS.
/// - `changed-check`, `deleted-check` (after `files-quit`): the script
///   changed, or deleted, the files in between.
/// - `unreadable-quit` / `unreadable-check` (twice, the second time with
///   `-KiriSessionReadable YES`) / `unreadable-end`: a copy that can't be
///   read is tried again at each launch, and is back once it can be.
/// - `ask-quit` / `ask-check`: what still asks, and Cancel.
/// - `slow-quit` / `slow-check`: slow copies, the panel, and its Cancel.
/// - `long-quit` / `long-check`: a text that is written off the main thread.
/// - `format-quit` / `format-check`: what Format Document changed, with a
///   quit in the same moment.
/// - `open-check` (after `files-quit`): Kiri starts with a file.
/// - `last-quit` / `last-check`, `nothing-quit` / `nothing-check`: the other
///   two choices ask as before.
/// - `settings`: the choice, its migration, and what macOS is told.
/// - `host-quit` / `host-check`: files on the private host of
///   `scripts/test-sshd.sh`, one of them opened with sudo.
extension SelfTest {
    private static var folder: URL { URL(fileURLWithPath: UserDefaults.standard.string(forKey: "KiriSessionFolder") ?? "/nowhere") }
    private static var allDocuments: [KiriDocument] { NSDocumentController.shared.documents.compactMap { $0 as? KiriDocument } }
    private static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    private static func onDisk(_ name: String) -> String? { try? String(contentsOf: file(name), encoding: .utf8) }
    private static func document(_ name: String) -> KiriDocument? { allDocuments.first { $0.place?.lastPathComponent == name } }
    private static func text(_ document: KiriDocument?) -> String? { editorText(of: document)?.string }

    /// The document of a file, or an untitled one, that has `start` at its head.
    private static func document(starting start: String) -> KiriDocument? { allDocuments.first { $0.text.hasPrefix(start) } }

    static func sessionPhase(_ phase: String) async -> Bool {
        let name = String(phase.dropFirst("session-".count))
        switch name {
        case "keep-quit", "lost-quit": await sessionSetUp(); leave(phase) { pressQuit() }
        case "event-quit":
            await sessionSetUp()
            // (The script sends the event now.)
            leave(phase) { FileManager.default.createFile(atPath: file("ready").path, contents: nil) }
        case "direct-quit": await sessionSetUp(); leave(phase) { NSApp.terminate(nil) }
        case "keep-check", "event-check": await sessionCheck(whole: true); return false
        case "lost-check", "direct-check": await sessionCheck(whole: false); return false
        case "files-quit":
            let docs = await openFiles(["one.txt", "two.txt", "three.txt"])
            for doc in docs.prefix(2) { await type("typed ", in: doc) }
            show(docs.first)
            leave(phase) { pressQuit() }
        case "unreadable-quit":
            let docs = await openFiles(["one.txt", "two.txt"])
            for doc in docs { await type("typed ", in: doc) }
            show(docs.first)
            whenLeaving { setCopies(readable: false) }
            leave(phase) { pressQuit() }
        case "unreadable-crash":
            // The list is empty: only AppKit knows the copies.
            let docs = await openFiles(["one.txt", "two.txt"])
            for doc in docs { await type("typed ", in: doc) }
            _ = await until(15) { docs.allSatisfy { $0.autosavedContentsFileURL != nil && !$0.hasUnautosavedChanges } }
            await settle(500)
            let copy = docs.first?.autosavedContentsFileURL
            if let copy { try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: copy.path) }
            report(copy != nil && KeptCopies.entries.isEmpty, "two texts have a recovery copy, one of them is made unreadable, and now the app is killed")
            print("SELFTEST DONE relaunch \(phase)")
            fflush(stdout)
            kill(getpid(), SIGKILL)
        case "unreadable-check": await unreadableCheck(phase)
        case "unreadable-end":
            _ = await until { document(starting: "typed one") != nil && document(starting: "typed two") != nil }
            await settle(1000)
            let texts = allDocuments.map(\.text).filter { $0.hasPrefix("typed") }.sorted()
            report(texts == ["typed one\n", "typed two\n"] && KeptCopies.entries.isEmpty && document(starting: "typed one")?.place?.lastPathComponent == "one.txt",
                   "readable again, the text is back at its file, once, and the list is empty (\(allDocuments.map(\.text)), \(KeptCopies.entries.count) on the list)")
            return false
        case "changed-check": await changedCheck(); return false
        case "deleted-check": await deletedCheck(); return false
        case "open-check": await openCheck(); return false
        case "ask-quit": await askQuit(phase)
        case "ask-check": await askCheck(); return false
        case "slow-quit": await slowQuit(phase)
        case "slow-check":
            _ = await until { allDocuments.count == 6 }
            await settle(500)
            let texts = Set(allDocuments.map(\.text))
            report(texts == Set((1...6).map { "slow \($0)" }), "after the quit with the panel every text is back (\(texts.sorted()))")
            return false
        case "long-quit":
            let docs = await openFiles(["one.txt"])
            await type(String(repeating: "0123456789abcde\n", count: 300_000), in: docs.first)
            await type("end of typing ", in: docs.first)
            report((docs.first?.textLength ?? 0) > 4 << 20, "a text of \(docs.first?.textLength ?? 0) characters is unsaved")
            leave(phase) { pressQuit() }
        case "long-check":
            _ = await until(10) { document("one.txt")?.isDocumentEdited == true }
            let text = document("one.txt")?.text ?? ""
            report(text.hasPrefix("end of typing 0123456789abcde\n") && text.hasSuffix("one\n") && text.utf16.count == 4_800_018,
                   "a long text that is written off the main thread is back whole (\(text.utf16.count) characters)")
            return false
        case "format-quit": await formatQuit(phase)
        case "format-check": await formatCheck(); return false
        case "last-quit", "nothing-quit":
            ReopenAtLaunch.choice = name == "last-quit" ? .last : .nothing
            let docs = await openFiles(["one.txt"])
            await type("typed ", in: docs.first)
            let asked = await quitAsks("Cancel")
            report(asked.first != nil && document("one.txt")?.text == "typed one\n", "with \(ReopenAtLaunch.choice.label), a quit asks as before, and Cancel keeps Kiri open (\(asked))")
            answerWith("Don’t Save", count: 1)
            leave(phase) { pressQuit() }
        case "last-check", "nothing-check":
            await settle(1500)
            let names = allDocuments.map { "\($0.place?.lastPathComponent ?? "untitled")\($0.isDocumentEdited ? "*" : "")" }
            report(names == [name == "last-check" ? "one.txt" : "untitled"] && ReopenAtLaunch.choice == (name == "last-check" ? .last : .nothing),
                   "and the next launch has \(name == "last-check" ? "the last file" : "an empty document"), without the text that was let go (\(names))")
            return false
        case "settings": settingsCheck(); return false
        case "host-quit": await hostQuit(phase)
        case "host-check": await hostCheck(); return false
        default: report(false, "session phase “\(name)”"); return false
        }
        return true
    }

    // MARK: Tools

    private static func until(_ seconds: Double = 6, _ done: () -> Bool) async -> Bool {
        let clock = ContinuousClock(), start = clock.now
        while clock.now - start < .seconds(seconds) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    /// Ends the phase and quits, without closing anything first.
    private static func leave(_ phase: String, _ quit: () -> Void) {
        print("SELFTEST DONE relaunch \(phase)")
        fflush(stdout)
        quit()
    }

    /// Kiri ▸ Quit, as its menu item runs.
    private static func pressQuit() {
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.title == MenuCommands.quitTitle && $0.keyEquivalent == "q" }) else {
            report(false, "Kiri ▸ Quit is in the menu, with ⌘Q")
            exit(1)
        }
        menu.performActionForItem(at: index)
    }

    private static func openFiles(_ names: [String]) async -> [KiriDocument] {
        for name in names where onDisk(name) == nil { try? Data((name.split(separator: ".")[0] + "\n").utf8).write(to: file(name)) }
        await withCheckedContinuation { c in
            KiriCLI.open(KiriCLI.Request(entries: names.map { .file(file($0), line: 0, column: 0) })) { c.resume() }
        }
        _ = await until { names.allSatisfy { documentTab(of: document($0)) != nil } }
        return names.compactMap { document($0) }
    }

    private static func untitled(_ text: String, newWindow: Bool = false) async -> KiriDocument? {
        if newWindow { WindowPlacement.next = .init() }
        guard let document = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? KiriDocument else { return nil }
        _ = await until { documentTab(of: document) != nil }
        await type(text, in: document)
        return document
    }

    private static func type(_ text: String, in document: KiriDocument?) async {
        guard let document, let editor = editorText(of: document) else { report(false, "a document to type in"); return }
        show(document)
        editor.window?.makeFirstResponder(editor)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        await settle()
    }

    /// The question on any window, or an alert.
    private static var question: NSWindow? { NSApp.modalWindow ?? DocumentWindow.all.lazy.compactMap(\.attachedSheet).first }

    /// Presses `title` in the next `count` questions, whenever they come.
    /// (A timer: AppKit may be waiting in a loop of its own.)
    private static func answerWith(_ title: String, count: Int, then: (@MainActor ([String]) -> Void)? = nil) {
        var left = count
        var texts: [String] = []
        var last: NSWindow?
        let timer = Timer(timeInterval: 0.1, repeats: true) { timer in
            nonisolated(unsafe) let timer = timer
            MainActor.assumeIsolated {
                guard let sheet = question, sheet !== last, let button = buttons(in: sheet.contentView).first(where: { $0.title == title }) else { return }
                last = sheet
                left -= 1
                texts.append(SelfTest.texts(in: sheet.contentView).first ?? "?")
                button.performClick(nil)
                if left == 0 { timer.invalidate(); then?(texts) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Kiri ▸ Quit: what is asked, answered with `title` the first time.
    private static func quitAsks(_ title: String) async -> [String] {
        var asked: [String]?
        answerWith(title, count: 1) { asked = $0 }
        pressQuit()
        _ = await until(4) { asked != nil && question == nil }
        await settle(300)
        return asked ?? []
    }

    // MARK: Keeping everything

    private static let caret = 25

    private static func sessionSetUp() async {
        report(ReopenAtLaunch.choice == .allTabs, "All tabs is the choice of a Kiri that is new")
        let docs = await openFiles(["one.txt", "two.txt", "three.txt"])
        // An empty document was there first: it goes.
        for doc in allDocuments where doc.isUntouched { doc.close() }
        await type("typed ", in: docs.first)
        let plain = await untitled("select 1\n" + String(repeating: "line\n", count: 10))
        if let tab = documentTab(of: plain), let sql = Language.with(id: "sql") {
            tab.choose(sql)
            tab.container.textView.setSelectedRange(NSRange(location: caret, length: 0))
        }
        KiriCLI.open(KiriCLI.Request(entries: [.untitled]))
        await settle(200)
        for doc in allDocuments where doc.isUntouched { doc.close() }
        // Text from `kiri -`, which counts as saved.
        _ = KiriDocument.openUntitled(text: "piped\n")
        // Input that goes on, which no launch can bring back.
        let requests = KiriCLI.requestDirectory.appendingPathComponent("session-\(getpid())")
        try? FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
        let stream = requests.appendingPathComponent("stream.log")
        try? Data("log\n".utf8).write(to: stream)
        await withCheckedContinuation { c in KiriCLI.open(KiriCLI.Request(entries: [.stream(stream)])) { c.resume() } }
        // Another window, with its own.
        _ = await untitled("second window\n", newWindow: true)
        await settle(300)
        let count = DocumentWindow.all.count
        show(docs.dropFirst().first)
        await settle(300)
        try? Data(tabNames().joined(separator: "\n").utf8).write(to: file("tabs"))
        report(count == 2 && allDocuments.count == 7, "two windows with seven tabs, four of them with text that is nowhere else (\(count) windows, \(allDocuments.count) tabs)")
    }

    /// Every window's tabs, but for the stream.
    private static func tabNames() -> [String] {
        DocumentWindow.all.map { window in
            documents(in: window).map { $0.place?.lastPathComponent ?? String($0.text.prefix(5)) }.filter { $0 != "stream.log" }.joined(separator: ", ")
        }.sorted()
    }

    /// - Parameter whole: macOS brings the windows back as they were. False
    ///   when it has lost or not recorded something: then it is about the text.
    private static func sessionCheck(whole: Bool) async {
        _ = await until { allDocuments.count >= (whole ? 6 : 4) && document(starting: "second window") != nil && document(starting: "piped") != nil }
        await settle(800)
        let windows = DocumentWindow.all.map { documents(in: $0).map { $0.place?.lastPathComponent ?? String($0.text.prefix(6)) } }
        let one = document("one.txt"), sql = document(starting: "select 1"), piped = document(starting: "piped"), second = document(starting: "second window")
        report(text(one) == "typed one\n" && one?.isDocumentEdited == true && onDisk("one.txt") == "one\n",
               "the unsaved text of a file is back in its tab, and the file is as it was saved (\(text(one) ?? "none"))")
        report(sql?.isDocumentEdited == true && piped != nil && second?.isDocumentEdited == true, "untitled documents are back, also of another window and what was piped in (\(windows))")
        report(Set(allDocuments.map(\.text)).count == allDocuments.count && !allDocuments.contains { $0.place?.lastPathComponent == "stream.log" },
               "each once, and no input that went on (\(windows))")
        if whole {
            report(windows.count == 2 && tabNames().joined(separator: "\n") == onDisk("tabs") && isShowing(document("two.txt")),
                   "in their two windows, in their order, with the same tab in front (\(windows))")
            let tab = documentTab(of: sql)
            report(tab?.model.language.id == "sql" && tab?.container.textView.selectedRange().location == caret,
                   "an untitled document has the language that was picked, and the caret where it was (\(tab?.model.language.id ?? "none"), \(tab?.container.textView.selectedRange().location ?? -1))")
        } else {
            report(!allDocuments.contains(where: \.isUntouched) && !allDocuments.contains { $0.text.contains("another app") },
                   "without an empty document in their place, and without the copy of another app (\(windows))")
        }
        // Saving is as always: the file was not changed by anything else.
        one?.save(nil)
        let saved = await until { onDisk("one.txt") == "typed one\n" && one?.isDocumentEdited == false }
        report(saved && question == nil, "Save writes the file, without a question")
    }

    // MARK: Format Document

    private static let oneLine = #"{"name":"one","list":[1,{"a":2}]}"# + "\n"
    private static let laidOut = "{\n    \"name\": \"one\",\n    \"list\": [\n        1,\n        {\n            \"a\": 2\n        }\n    ]\n}\n"

    private static func format(_ document: KiriDocument?) async {
        guard let document, let controller = documentTab(of: document)?.controller else { report(false, "a document to format"); return }
        controller.formatText()
        await controller.formatting?.value
    }

    private static func formatQuit(_ phase: String) async {
        let files = ["undone.json": oneLine, "ends.json": laidOut, "data.json": oneLine]
        for (name, text) in files { try? Data(text.utf8).write(to: file(name)) }
        try? Data("root = true\n[*.json]\nindent_style = space\nindent_size = 4\nend_of_line = crlf\n".utf8).write(to: file(".editorconfig"))
        _ = await openFiles(["undone.json", "ends.json", "data.json"])
        let new = await untitled(oneLine)
        for document in [document("undone.json"), document("ends.json"), new] {
            show(document)
            await settle()
            await format(document)
            await settle()
        }
        let undone = document("undone.json")
        report(undone?.isDocumentEdited == true, "Format Document makes the file unsaved")
        show(undone)
        undone?.undoManager?.undo()
        await settle()
        report(undone?.text == oneLine && undone?.isDocumentEdited == false, "and one undo makes it saved again (\(undone?.text ?? "-"))")
        report(document("ends.json")?.isDocumentEdited == true && document("ends.json")?.lineEnding == .crlf, "new line endings alone are unsaved too")
        report(new.map { $0.text != oneLine && $0.isDocumentEdited } == true,
               "an untitled document is laid out, and unsaved (\(new?.text ?? "-"), copy current: \(new?.hasUnautosavedChanges == false))")
        let data = document("data.json")
        show(data)
        await settle()
        await format(data)
        // At once: before the event that tells the document it is edited.
        report(data?.text != oneLine, "a file is laid out in the moment of the quit (edited: \(data?.isDocumentEdited == true))")
        leave(phase) { pressQuit() }
    }

    private static func formatCheck() async {
        _ = await until { document("data.json")?.isDocumentEdited == true && allDocuments.count == 4 }
        await settle(500)
        report(allDocuments.count == 4, "the four tabs are back (\(allDocuments.map { $0.place?.lastPathComponent ?? "untitled" }))")
        for name in ["data.json", "ends.json"] {
            let document = document(name), before = name == "data.json" ? oneLine : laidOut
            report(document?.text == laidOut && document?.lineEnding == .crlf && document?.isDocumentEdited == true && onDisk(name) == before,
                   "\(name) is back laid out and unsaved, with its line endings, and the file is as it was (\(document?.lineEnding as Any), edited \(document?.isDocumentEdited == true), \(document?.text ?? "-"))")
        }
        let undone = document("undone.json")
        report(undone?.text == oneLine && undone?.isDocumentEdited == false, "the file whose format was undone is back as saved")
        let new = allDocuments.first { $0.place == nil }
        report(new.map { $0.text != oneLine && $0.text.contains("\n") && $0.text.hasPrefix("{\n") } == true && new?.isDocumentEdited == true,
               "the untitled document is back laid out and unsaved (\(new?.text ?? "-"))")
        guard let data = document("data.json") else { return }
        show(data)
        data.save(nil)
        _ = await until { !data.isDocumentEdited }
        report(onDisk("data.json") == laidOut.replacingOccurrences(of: "\n", with: "\r\n"), "Save writes it, with its line endings")
    }

    // MARK: A copy that can't be read

    /// Runs `action` as Kiri ends, once the list is written.
    private static func whenLeaving(_ action: @escaping @MainActor () -> Void) {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                action()
                fflush(stdout)
            }
        }
    }

    /// The copy of one.txt on the list.
    private static var listed: [URL] { KeptCopies.entries.filter { $0.file?.lastPathComponent == "one.txt" }.map(\.copy) }

    private static func setCopies(readable: Bool) {
        let copies = listed
        for copy in copies { try? FileManager.default.setAttributes([.posixPermissions: readable ? 0o600 : 0], ofItemAtPath: copy.path) }
        report(copies.count == 1 && FileManager.default.isReadableFile(atPath: copies[0].path) == readable,
               "after the quit the copy is on the list, once, and is made \(readable ? "readable" : "unreadable") (\(copies.count))")
    }

    private static func unreadableCheck(_ phase: String) async {
        _ = await until { document(starting: "typed two") != nil }
        await settle(1500)
        let texts = allDocuments.map(\.text)
        report(question == nil && texts.filter { $0 == "typed two\n" }.count == 1 && !texts.contains("typed one\n") && allDocuments.count <= 2,
               "a copy that can't be read brings no alert and no tab of its own, and the other text is back (\(texts), \(question.map { "\(SelfTest.texts(in: $0.contentView))" } ?? "no question"))")
        report(listed.count == 1 && KeptCopies.entries.count == 1, "only that copy is still on the list (\(KeptCopies.entries.map(\.copy.lastPathComponent)))")
        let readable = UserDefaults.standard.bool(forKey: "KiriSessionReadable")
        whenLeaving {
            if readable { setCopies(readable: true) } else { report(listed.count == 1, "and the next quit leaves it there (\(listed.count))") }
        }
        leave(phase) { pressQuit() }
    }

    // MARK: Files that changed

    private static func changedCheck() async {
        _ = await until { allDocuments.count == 3 }
        await settle(500)
        for name in ["one.txt", "two.txt"] {
            guard let doc = document(name), let window = documentTab(of: doc)?.window else { report(false, "\(name) is back"); continue }
            let mine = text(doc)
            show(doc)
            await settle(200)
            doc.save(nil)
            let asked = await until(3) { window.attachedSheet != nil }
            let titles = buttons(in: window.attachedSheet?.contentView).map(\.title)
            report(mine?.hasPrefix("typed ") == true && asked && onDisk(name) == "changed outside\n",
                   "\(name) was changed while Kiri was closed: the unsaved text is back, and Save asks first (\(mine ?? "none"), \(titles))")
            if let first = buttons(in: window.attachedSheet?.contentView).first(where: { $0.title.contains("Save Anyway") || $0.title == "Save" }) {
                first.performClick(nil)
                let saved = await until { onDisk(name) == mine }
                report(saved, "and writes it, told to")
            } else if asked { report(false, "the question lets one save (\(titles))") }
            await settle(300)
        }
    }

    private static func deletedCheck() async {
        _ = await until { document(starting: "typed two") != nil && document(starting: "typed one") != nil }
        await settle(500)
        let names = allDocuments.map { "\($0.place?.lastPathComponent ?? "untitled")\($0.isDocumentEdited ? "*" : "")" }
        report(document(starting: "typed one")?.isDocumentEdited == true && document(starting: "typed two")?.isDocumentEdited == true && allDocuments.count == 3,
               "the files are gone, and their unsaved text is back, of the tab that showed and of another (\(names))")
        for start in ["typed one", "typed two"] {
            guard let doc = document(starting: start), let name = doc.place?.lastPathComponent, let window = documentTab(of: doc)?.window else {
                report(false, "\(start) still knows its file"); continue
            }
            show(doc)
            await settle(200)
            doc.save(nil)
            let made = await until(3) { onDisk(name)?.hasPrefix(start) == true || window.attachedSheet != nil }
            report(made && (onDisk(name) != nil || window.attachedSheet != nil),
                   "Save makes \(name) again (\(onDisk(name) ?? "not there"), \(texts(in: window.attachedSheet?.contentView)))")
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
    }

    /// Started with four.txt, the session comes back beside it.
    private static func openCheck() async {
        _ = await until { allDocuments.count == 4 }
        await settle(1200)
        let names = DocumentWindow.all.map { documents(in: $0).map { $0.place?.lastPathComponent ?? "untitled" } }
        let front = shownDocument(in: DocumentWindow.front)?.place?.lastPathComponent
        report(allDocuments.count == 4 && DocumentWindow.all.count == 1 && text(document("one.txt")) == "typed one\n" && front == "four.txt",
               "started with a file, the session is back too, and the file is a tab of its window, in front (\(names), front \(front ?? "none"))")
    }

    // MARK: Questions

    private static func askQuit(_ phase: String) async {
        let docs = await openFiles(["one.txt", "two.txt"])
        guard docs.count == 2 else { report(false, "two files open"); return }
        for doc in allDocuments where doc.isUntouched { doc.close() }
        await type("typed ", in: docs[0])

        // A file that `kiri -w` waits for.
        let marker = KiriCLI.requestDirectory.appendingPathComponent("session-\(getpid()).wait")
        try? FileManager.default.createDirectory(at: KiriCLI.requestDirectory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: marker.path, contents: nil)
        await openWaiting(file("message.txt"), marker)
        await type("typed ", in: document("message.txt"))
        var asked = await quitAsks("Cancel")
        report(asked.first?.contains("message.txt") == true && allDocuments.count == 3 && FileManager.default.fileExists(atPath: marker.path) && docs[0].text == "typed one\n",
               "a quit asks about a file that kiri -w waits for, and Cancel keeps Kiri, its tabs and the wait (\(asked))")
        document("message.txt")?.close()

        // Bytes of a file that is too large for a recovery copy.
        KiriDocument.largestRecoveredFile = 4
        try? Data(repeating: 0, count: 64).write(to: file("bytes.bin"))
        _ = await openFiles(["bytes.bin"])
        let bytes = document("bytes.bin")
        bytes?.hexEditing = true
        _ = bytes?.overwriteHex(at: 0, with: [9])
        await settle(200)
        let unsaved = bytes?.isDocumentEdited == true
        // (Its own autosave says there is nothing left to write.)
        await withCheckedContinuation { c in
            guard let bytes else { c.resume(); return }
            bytes.autosave(withImplicitCancellability: false) { _ in c.resume() }
        }
        asked = await quitAsks("Cancel")
        report(unsaved && asked.first?.contains("bytes.bin") == true && bytes?.autosavedContentsFileURL == nil,
               "and about bytes that are too many for a copy, also after an autosave (\(asked))")
        bytes?.close()
        KiriDocument.largestRecoveredFile = 50 << 20

        // A copy that can't be written.
        await type("more ", in: docs[1])
        SessionQuit.selfTestFails = { $0 === docs[1] }
        asked = await quitAsks("Cancel")
        report(asked.count == 1 && asked.first?.contains("two.txt") == true && docs[1].text == "more two\n" && !SessionQuit.keeping,
               "and about a document whose copy failed (\(asked))")
        // Closing asks as always, and it is deleted with its copy.
        // (A file: the question for an untitled document is the save panel,
        // whose buttons are in another process.)
        let extra = await openFiles(["extra.txt"]).first
        await type("closed ", in: extra)
        closeTab(of: extra)
        _ = await until { question != nil }
        let copy = extra?.autosavedContentsFileURL
        let titles = buttons(in: question?.contentView).map(\.title)
        buttons(in: question?.contentView).first { $0.title == "Don’t Save" }?.performClick(nil)
        _ = await until { question == nil && allDocuments.count == 2 }
        report(titles.count > 1 && allDocuments.count == 2 && copy.map { FileManager.default.fileExists(atPath: $0.path) } != true,
               "after a quit that was stopped, closing a tab asks and closes it (\(titles))")
        // Now it quits: the one that failed is let go, the other kept.
        answerWith("Don’t Save", count: 1)
        leave(phase) { pressQuit() }
    }

    private static func openWaiting(_ url: URL, _ marker: URL) async {
        try? Data("message\n".utf8).write(to: url)
        await withCheckedContinuation { c in
            KiriCLI.open(KiriCLI.Request(waitMarker: marker, entries: [.file(url, line: 0, column: 0)])) { c.resume() }
        }
        _ = await until { documentTab(of: document("message.txt")) != nil }
    }

    private static func askCheck() async {
        _ = await until { allDocuments.count == 2 }
        await settle(500)
        report(allDocuments.count == 2 && document("one.txt")?.text == "typed one\n" && document("two.txt")?.text == "two\n" && document("two.txt")?.isDocumentEdited == false,
               "what was kept is back, and what was let go is as in its file (\(allDocuments.map(\.text)))")
    }

    // MARK: The panel

    private static func slowQuit(_ phase: String) async {
        for i in 1...6 { _ = await untitled("slow \(i)") }
        for doc in allDocuments where doc.isUntouched { doc.close() }
        SessionQuit.selfTestDelay = 0.3
        let clock = ContinuousClock(), start = clock.now
        pressQuit()
        await settle(250)
        let early = SessionQuit.selfTestPanel != nil
        let showed = await until(3) { SessionQuit.selfTestPanel?.selfTestWindow.isVisible == true }
        let after = clock.now - start
        await settle(500)
        let panel = SessionQuit.selfTestPanel, window = panel?.selfTestWindow
        let done = panel?.progress.done ?? 0, total = panel?.progress.total ?? 0
        report(!early && showed && total == 6 && done > 0 && done < 6,
               "copies that take long show the panel, half a second into it (\(after.formatted(.units(allowed: [.milliseconds]))), \(done) of \(total))")
        if let window, let png = WindowShot.windowServerImage(of: window).flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }) {
            try? png.write(to: file("panel.png"))
        }
        // Its Cancel, by the key.
        if let window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
            if !window.performKeyEquivalent(with: event) { panel?.cancel() }
        }
        await settle(800)
        let texts = allDocuments.map(\.text).sorted()
        report(SessionQuit.selfTestPanel == nil && window?.isVisible != true && !SessionQuit.keeping && texts == (1...6).map { "slow \($0)" } && allDocuments.allSatisfy(\.isDocumentEdited),
               "Cancel stops the quit: the panel is gone, and Kiri has every tab with its text (\(texts))")
        let written = allDocuments.compactMap(\.autosavedContentsFileURL).map { ((try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date) }
        SessionQuit.selfTestDelay = 0.05
        // A copy that is up to date is not written again.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                let now = allDocuments.compactMap(\.autosavedContentsFileURL).map { ((try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date) }
                report(now.count == 6 && written.compactMap(\.self).allSatisfy { now.contains($0) }, "a copy that is up to date is not written again (\(written.count) were, of \(now.count))")
                fflush(stdout)
            }
        }
        leave(phase) { pressQuit() }
    }

    // MARK: Settings

    private static func settingsCheck() {
        let defaults = UserDefaults.standard
        func own() -> Bool? {
            CFPreferencesCopyValue(ReopenAtLaunch.windowsKey as CFString, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool
        }
        func migrated(_ was: Bool?, macOSKeeps: Bool) -> String {
            defaults.removeObject(forKey: Prefs.reopenKey)
            if let was { defaults.set(was, forKey: Prefs.reopenSwitchKey) } else { defaults.removeObject(forKey: Prefs.reopenSwitchKey) }
            defaults.set(macOSKeeps, forKey: ReopenAtLaunch.windowsKey)
            ReopenAtLaunch.start()
            return "\(ReopenAtLaunch.choice.rawValue) \(own().map { "\($0)" } ?? "-")\(defaults.object(forKey: Prefs.reopenSwitchKey) == nil ? "" : " left")"
        }
        let results = [migrated(nil, macOSKeeps: false), migrated(true, macOSKeeps: false), migrated(false, macOSKeeps: false), migrated(false, macOSKeeps: true)]
        report(results == ["allTabs true", "allTabs true", "nothing false", "allTabs true"],
               "the switch of before becomes All tabs, or Nothing when it was off, unless macOS kept the windows (\(results))")
        var told: [Bool?] = []
        for choice in [ReopenAtLaunch.last, .nothing, .allTabs] {
            ReopenAtLaunch.choice = choice
            told.append(own())
        }
        report(told == [false, false, true] && ReopenAtLaunch.keepsSession, "macOS keeps Kiri's windows with All tabs only (\(told.map { $0.map { "\($0)" } ?? "-" }))")
        ReopenAtLaunch.choice = .last
        ReopenAtLaunch.start()
        report(ReopenAtLaunch.choice == .last, "a choice that was made stays")
        defaults.removeObject(forKey: Prefs.reopenKey)
    }

    // MARK: Files on a host

    private static func location(_ path: String) -> RemoteLocation? {
        UserDefaults.standard.string(forKey: "KiriRemoteFolder").flatMap { RemoteLocation("kiri-test:\($0)/\(path)") }
    }

    private static func openOnHost(_ path: String, elevated: Bool = false) async -> KiriDocument? {
        guard let location = location(path) else { return nil }
        let doc: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: location.url, display: true) { d, _, _ in c.resume(returning: d) }
        }
        let remote = (doc as? KiriDocument)?.remote
        if elevated {
            _ = await until(10) { if case .failed? = remote?.phase { true } else { false } }
            remote?.load(elevated: true)
        }
        _ = await until(10) { remote?.isReady == true }
        await settle()
        return doc as? KiriDocument
    }

    private static func hostQuit(_ phase: String) async {
        let plain = await openOnHost("files/plain.txt"), other = await openOnHost("files/other.txt"), secret = await openOnHost("secret/secret.txt", elevated: true)
        for doc in allDocuments where doc.isUntouched { doc.close() }
        guard plain?.remote?.isReady == true, other?.remote?.isReady == true, secret?.remote?.needsSudoToRead == true else {
            report(false, "files of the host open, one with sudo (\(allDocuments.map { "\($0.remote.map { "\($0.phase)" } ?? "-")" }))"); return
        }
        await type("typed ", in: plain)
        await type("private ", in: secret)
        let asked = await quitAsks("Cancel")
        report(asked.first?.contains("secret.txt") == true && secret?.autosavedContentsFileURL == nil,
               "a quit asks about a file that was opened with sudo, and writes nothing of it (\(asked))")
        show(plain)
        answerWith("Don’t Save", count: 1)
        leave(phase) { pressQuit() }
    }

    private static func hostCheck() async {
        _ = await until { allDocuments.count == 3 }
        await settle(1500)
        let plain = document("plain.txt"), other = document("other.txt"), secret = document("secret.txt")
        let states = allDocuments.map { "\($0.place?.lastPathComponent ?? "untitled") \($0.remote.map { "\($0.phase)" } ?? "-")" }
        report(text(plain) == "typed plain\n" && plain?.isDocumentEdited == true, "the unsaved text of a file on a host is back (\(text(plain) ?? "none"))")
        report(allDocuments.count == 3 && other?.remote?.phase == .idle && secret?.remote?.phase == .idle && secret?.text.isEmpty == true && plain?.remote?.host.isConnected == false,
               "the others are back in their tabs, and nothing connects (\(states))")
        if let tab = documentTab(of: other) { tab.window?.tabs.select(tab.id) }
        let loaded = await until(10) { other?.remote?.isReady == true }
        report(loaded && text(other) == "other\n", "selected, one connects and shows")
    }
}
#endif
