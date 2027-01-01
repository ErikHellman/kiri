// swiftlint:disable force_unwrapping - a test may trap
#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriRemoteTest YES -KiriRemoteFolder <folder>`: files on a host, against
/// the private ssh server of `scripts/test-sshd.sh` (which
/// `scripts/test-remote.sh` starts and stops). The host is this Mac, so the
/// test sees and changes the host's files directly. `-KiriRemoteStage <name>`
/// runs one stage alone; `password` and `quit` run only so, since they need
/// a launch of their own.
extension SelfTest {
    private static var folder: URL { RemoteHosts.testFolder! }
    private static var files: URL { folder.appendingPathComponent("files", isDirectory: true) }

    static func remoteStages(_ window: NSWindow) async {
        guard RemoteHosts.testFolder != nil else { report(false, "-KiriRemoteFolder is missing"); quit(); return }
        if let state = UserDefaults.standard.string(forKey: "KiriRemoteShow") { await show(state, window); return }
        let only = UserDefaults.standard.string(forKey: "KiriRemoteStage")
        let stages: [(String, () async -> Void)] = [
            ("open", remoteOpen), ("save", remoteSave), ("conflict", remoteConflict), ("lost", remoteLost),
            ("recovery", remoteRecovery), ("close", remoteClose), ("restore", remoteRestore), ("signin", remoteSignIn),
            ("panel", remotePanel), ("cli", remoteCommandLine), ("folder", remoteFolder), ("links", remoteLinks), ("folder-restore", remoteFolderRestore), ("sudo", remoteSudo), ("log", remoteLog),
        ]
        for (name, stage) in stages where only == nil || only == name { await stage() }
        if only == "password" { await remotePassword() }
        RemoteSecrets.selfTestClean()
        reportStayedInTheBackground()
        if only == "quit" { await remoteQuit(); return }
        print("SELFTEST DONE remote")
        fflush(stdout)
        quit()
    }

    /// -KiriRemoteShow <state>: brings one state up and leaves it, for a
    /// picture, and prints the number of its window: `hosts` and `panel` (Open
    /// Remote), `signin`, `hostkey`, `folder`, `sudo`, `refused`, `idle`, `log`.
    private static func show(_ state: String, _ first: NSWindow) async {
        var window: NSWindow? = first
        switch state {
        case "hosts", "panel":
            makeTree()
            let palette = DocumentWindow.front?.tabs.selectedTab?.model.palette
            palette?.toggleRemote()
            if state == "panel" {
                palette?.text = "kiri-second:" + files.path + "/tree/"
                _ = await wait(8) { (palette?.rows.count ?? 0) > 3 }
            }
        case "signin", "hostkey":
            put("notes.md", "# Notes\n")
            let doc = await openRemote(place("notes.md", on: state == "signin" ? "kiri-locked" : "kiri-unknown"))
            _ = await question()
            window = documentTab(of: doc)?.window
        case "folder":
            makeTree()
            guard let (new, session) = await openFolder(place("tree")) else { return }
            _ = await wait(8) { session.remote?.phase == .ready }
            if let src = session.node(at: place("tree/src").url) { session.toggle(src) }
            put("tree/src/main.swift", "import Foundation\n\n/// Says hello from the host.\nfunc greet(_ name: String) -> String {\n    \"Hello, \\(name)!\"\n}\n\nprint(greet(\"hive\"))\n")
            SidebarOpen.open(place("tree/src/main.swift").url, keep: true, from: new)
            window = new
        case "sudo", "refused":
            inSecret { try? Data("# Who lives in the hive\nbees = 40000\nqueen = 1\n".utf8).write(to: $0.appendingPathComponent("hive.conf")) }
            let doc = await openRemote(RemoteLocation(host: "kiri-test", path: folder.path + "/secret/hive.conf")!)
            _ = await wait(8) { failure(of: doc) != nil }
            if state == "sudo" {
                FileManager.default.createFile(atPath: folder.path + "/sudo-free", contents: nil)
                doc?.remote?.load(elevated: true)
            }
            window = documentTab(of: doc)?.window
        case "idle":
            let url = place("notes.md").url
            (NSDocumentController.shared as? KiriDocumentController)?.reopensQuietly(url)
            let doc = await openRemote(place("notes.md"))
            window = documentTab(of: doc)?.window
        case "log":
            put("bee.log", (1...240_000).map { "2026-12-22 10:\($0 % 60):00 bee \($0) came home with \($0 % 7) loads of pollen" }.joined(separator: "\n"))
            KiriDocument.largeFileThresholdForTests = 1 << 20
            let doc = await openRemote(place("bee.log"))
            _ = await wait(8) { doc?.remote?.isReady == true }
            window = documentTab(of: doc)?.window
        default: break
        }
        await settle(1500)
        print("SHOW \(window?.windowNumber ?? 0) \(window?.attachedSheet?.windowNumber ?? 0)")
        fflush(stdout)
    }

    // MARK: Helpers

    private static func place(_ name: String, on host: String = "kiri-test") -> RemoteLocation {
        RemoteLocation(host: host, path: files.path + "/" + name)!
    }

    @discardableResult
    private static func put(_ name: String, _ text: String) -> URL {
        let url = files.appendingPathComponent(name)
        try? Data(text.utf8).write(to: url)
        return url
    }

    private static func onHost(_ name: String) -> String? { try? String(contentsOf: files.appendingPathComponent(name), encoding: .utf8) }

    private static func openRemote(_ location: RemoteLocation) async -> KiriDocument? {
        let doc: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: location.url, display: true) { d, _, _ in c.resume(returning: d) }
        }
        _ = await wait { documentTab(of: doc)?.window != nil }
        return doc as? KiriDocument
    }

    /// Opens a file and waits until its text is here.
    private static func openReady(_ name: String, on host: String = "kiri-test") async -> KiriDocument? {
        let doc = await openRemote(place(name, on: host))
        _ = await wait(8) { doc?.remote?.isReady == true }
        await settle()
        return doc
    }

    private static func isOpen(_ doc: NSDocument?) -> Bool { NSDocumentController.shared.documents.contains { $0 === doc } }

    private static func insert(_ text: String, in doc: KiriDocument?) async {
        guard let doc, let view = editorText(of: doc) else { return }
        show(doc)
        view.window?.makeFirstResponder(view)
        view.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        await settle()
    }

    /// Types as a person does, where the caret is: with keys, so that what is
    /// typed joins the undo step of what was typed before.
    private static func typeInText(_ text: String, _ window: NSWindow) async {
        for character in text {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: String(character),
                                            charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0) { NSApp.postEvent(e, atStart: false) }
            }
        }
        await settle(200)
    }

    private static func failure(of doc: KiriDocument?) -> RemoteFile.Failure? {
        if case .failed(let failure)? = doc?.remote?.phase { failure } else { nil }
    }

    /// The question that shows, once it does.
    private static func question(_ seconds: Double = 8) async -> RemoteQuestion? {
        _ = await wait(seconds) { RemoteQuestions.shared.current != nil }
        await settle()
        return RemoteQuestions.shared.current
    }

    private static func answer(_ text: String?, remember: Bool = false) {
        guard let question = RemoteQuestions.shared.current else { return }
        question.remember = remember
        RemoteQuestions.shared.answer(question, text)
    }

    /// Discards what is in `doc` and closes it.
    private static func drop(_ doc: KiriDocument?) async {
        doc?.close()
        _ = await wait { !isOpen(doc) }
    }

    // MARK: Stages

    private static func remoteOpen() async {
        put("greeter.swift", "import Foundation\n\nlet greeting = \"hello\"\n")
        let location = place("greeter.swift")
        let doc = await openRemote(location)
        let tab = documentTab(of: doc)
        report(doc?.fileURL == nil && doc?.remote?.location == location && tab != nil,
               "a remote file has its tab at once, and no file on this Mac (\(String(describing: doc?.remote?.phase)))")
        report(editorText(of: doc)?.isEditable == false, "nothing can be typed until the file is here")
        let ready = await wait(8) { doc?.remote?.isReady == true }
        await settle(150)
        report(ready && editorText(of: doc)?.string == onHost("greeter.swift") && editorText(of: doc)?.isEditable == true,
               "its text is in the editor, to edit (\(String(describing: doc?.remote?.phase)))")
        report(doc?.isDocumentEdited == false && tab?.model.language.name == "Swift", "it is unedited, and its language is known (\(tab?.model.language.name ?? "none"))")
        let shown = tab?.window?.tabs.tabs.first { $0.id == tab?.id }
        report(shown?.title == "greeter.swift" && shown?.detail == "kiri-test" && shown?.tooltip == location.description,
               "the tab names the host (\(shown?.title ?? "") · \(shown?.detail ?? "none"), \(shown?.tooltip ?? "none"))")
        report(RemoteRecents.entries.first?.url == location.url && RecentDocuments.shared.urls.first == location.url
               && RecentDocuments.titles([location.url]) == ["greeter.swift — kiri-test"], "it is the newest recent file")
        let again = await openRemote(location)
        report(again === doc, "opened again, it is the same tab")

        // Not there: new, like a path on this Mac.
        try? FileManager.default.removeItem(at: files.appendingPathComponent("new.txt"))
        let new = await openReady("new.txt")
        report(new?.remote?.isNew == true && editorText(of: new)?.string.isEmpty == true && onHost("new.txt") == nil, "a file that is not there opens empty, and is not made yet")
        await insert("first\n", in: new)
        new?.save(nil)
        let made = await wait { onHost("new.txt") == "first\n" && new?.isDocumentEdited == false }
        report(made, "the first save makes it")

        let nowhere = await openRemote(place("no/such/folder.txt"))
        _ = await wait(8) { failure(of: nowhere) != nil }
        report(failure(of: nowhere)?.title == "“folder.txt” is not there" && failure(of: nowhere)?.canRetry == true, "a folder that is not there is said (\(failure(of: nowhere)?.text ?? "nothing"))")

        try? Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]).write(to: files.appendingPathComponent("picture.png"))
        let picture = await openRemote(place("picture.png"))
        _ = await wait(8) { failure(of: picture) != nil }
        report(failure(of: picture)?.title == "“picture.png” can’t be shown here" && failure(of: picture)?.canRetry == false, "a picture is refused, with a word about it")

        let nobody = await openRemote(place("greeter.swift", on: "kiri-nobody"))
        _ = await wait(8) { failure(of: nobody) != nil }
        report(failure(of: nobody)?.title == "Kiri could not connect to kiri-nobody" && failure(of: nobody)?.canRetry == true,
               "a host that does not answer is said, in ssh’s words (\(failure(of: nobody)?.text ?? "nothing"))")

        let home = await openRemote(RemoteLocation(host: "kiri-test", path: "~/no-such-file-of-kiri-\(getpid())")!)
        _ = await wait(8) { home?.remote?.isReady == true }
        report(home?.remote?.location.path == NSHomeDirectory() + "/no-such-file-of-kiri-\(getpid())", "~ is the home folder of the account (\(home?.remote?.location.path ?? "none"))")
        for doc in [doc, new, nowhere, picture, nobody, home] { await drop(doc) }
    }

    private static func remoteSave() async {
        let url = put("run.sh", "#!/bin/sh\r\necho hi\r\n")
        try? FileManager.default.setAttributes([.posixPermissions: 0o751], ofItemAtPath: url.path)
        try? FileManager.default.removeItem(at: files.appendingPathComponent("link.sh"))
        try? FileManager.default.createSymbolicLink(at: files.appendingPathComponent("link.sh"), withDestinationURL: url)
        func inode() -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int }
        let before = inode()
        let doc = await openReady("link.sh")
        report(doc?.remote?.location.name == "run.sh", "a link opens the real file (\(doc?.remote?.location.description ?? "none"))")
        await insert("# edited\n", in: doc)
        report(doc?.isDocumentEdited == true, "an edit marks it edited")
        doc?.save(nil)
        report(doc?.isDocumentEdited == true, "it stays marked until the host has the text")
        let saved = await wait { doc?.isDocumentEdited == false }
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
        report(saved && onHost("run.sh") == "# edited\r\n#!/bin/sh\r\necho hi\r\n", "⌘S sends it, with its line endings")
        report(mode == 0o751 && inode() == before && (try? FileManager.default.destinationOfSymbolicLink(atPath: files.path + "/link.sh")) != nil,
               "the file keeps its mode, stays the same file, and the link stays a link")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: files.path))?.filter { $0.contains("kiri") } ?? []
        report(left.isEmpty, "nothing is left beside it (\(left))")

        // Typed while a save is on its way.
        await insert("a", in: doc)
        var answers: [Bool] = []
        doc?.remote?.save { answers.append($0) }
        await insert("b", in: doc)
        _ = await wait { !answers.isEmpty }
        await settle(500)
        report(answers == [true] && doc?.isDocumentEdited == true && onHost("run.sh")?.hasPrefix("a# edited") == true,
               "what is typed while a save is on its way is not sent, and is unsaved (\(answers), \(onHost("run.sh")?.prefix(4) ?? ""))")
        // ⌘S again before the first is done.
        RemoteFile.selfTestDelay = .milliseconds(500)
        answers = []
        doc?.remote?.save { answers.append($0) }
        await insert("c", in: doc)
        doc?.remote?.save { answers.append($0) }
        await insert("d", in: doc)
        _ = await wait { answers.count == 2 }
        await settle(500)
        report(answers == [true, true] && doc?.isDocumentEdited == true && onHost("run.sh")?.hasPrefix("cba# edited") == true,
               "a second ⌘S sends what was typed before it (\(answers), \(onHost("run.sh")?.prefix(5) ?? ""))")
        answers = []
        doc?.remote?.save { answers.append($0) }
        await insert("-", in: doc)
        doc?.remote?.save { answers.append($0) }
        _ = await wait { answers.count == 2 }
        await settle(300)
        report(answers == [true, true] && doc?.isDocumentEdited == false && onHost("run.sh")?.hasPrefix("-dcba# edited") == true,
               "after it, with nothing typed since, nothing is unsaved (\(onHost("run.sh")?.prefix(6) ?? ""), edited \(doc?.isDocumentEdited == true))")
        // The second fails: the host has the first text, and undoing to it
        // (and no further) leaves nothing unsaved.
        answers = []
        await insert("1", in: doc)
        doc?.remote?.save {
            answers.append($0)
            try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        }
        await insert("2", in: doc)
        doc?.remote?.save { answers.append($0) }
        _ = await wait { answers.count == 2 || documentTab(of: doc)?.window?.attachedSheet != nil }
        let failed = documentTab(of: doc)?.window?.attachedSheet != nil
        if failed, let window = documentTab(of: doc)?.window { await press("Cancel", on: window) }
        await settle(200)
        let after = doc?.isDocumentEdited
        doc?.undoManager?.undo()
        await settle()
        let undone = doc?.isDocumentEdited
        doc?.undoManager?.undo()
        await settle()
        report(failed && after == true && undone == false && doc?.isDocumentEdited == true && answers == [true, false],
               "when the second fails, what the first saved is still known (\(failed), \(String(describing: after)), \(String(describing: undone)), \(answers))")
        try? FileManager.default.setAttributes([.posixPermissions: 0o751], ofItemAtPath: url.path)
        doc?.undoManager?.redo()
        await settle()

        // Save, from the question of a tab that closes.
        answers = []
        doc?.remote?.save(closing: true) { answers.append($0) }
        await insert("e", in: doc)
        _ = await wait { !answers.isEmpty }
        report(answers == [true] && doc?.isDocumentEdited == false && onHost("run.sh")?.hasPrefix("e1-dcba# edited") == true,
               "a tab that closes waits until the host has everything (\(answers), \(onHost("run.sh")?.prefix(7) ?? ""))")

        RemoteFile.selfTestDelay = nil

        // Typed on at the caret after a save: a change of its own, though it
        // would join the undo step of what was typed before.
        func typedOnAfterASave(_ what: String) async {
            guard let doc, let view = editorText(of: doc), let window = view.window else { report(false, what); return }
            show(doc)
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            await typeInText("cd", window)
            doc.save(nil)
            _ = await wait { !doc.isDocumentEdited }
            await typeInText("ef", window)
            report(view.string.hasPrefix("cdef") && doc.isDocumentEdited, "\(what) (\(view.string.prefix(4)), edited \(doc.isDocumentEdited))")
            doc.save(nil)
            _ = await wait { !doc.isDocumentEdited }
        }
        await typedOnAfterASave("what is typed on after a save is an unsaved change")

        // Save As: a file on this Mac from here on.
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-remote-as-\(getpid()).sh")
        defer { try? FileManager.default.removeItem(at: local) }
        let error: Error? = await withCheckedContinuation { c in
            doc?.save(to: local, ofType: doc?.fileType ?? "public.plain-text", for: .saveAsOperation) { c.resume(returning: $0) }
        }
        await settle(150)
        let detail = documentTab(of: doc)?.window?.tabs.tabs.first { $0.id == documentTab(of: doc)?.id }
        report(error == nil && doc?.remote == nil && doc?.fileURL == local && detail?.detail == nil && doc?.displayName?.hasPrefix("kiri-remote-as-") == true,
               "Save As makes it a file on this Mac (\(doc?.displayName ?? "none"), \(detail?.detail ?? "no host"))")
        await typedOnAfterASave("and so it is in a file on this Mac")
        await drop(doc)
    }

    private static func remoteConflict() async {
        put("conf.txt", "one\n")
        let doc = await openReady("conf.txt")
        guard let doc, let window = documentTab(of: doc)?.window else { report(false, "a file for the conflict checks"); return }
        await insert("mine ", in: doc)
        put("conf.txt", "two\n") // the same size, and perhaps the same second
        doc.save(nil)
        var sheet = await sheet(on: window)
        report(texts(in: sheet?.contentView).contains("“conf.txt” has changed on kiri-test") && onHost("conf.txt") == "two\n",
               "a file that changed on the host is not saved over without asking (\(texts(in: sheet?.contentView)))")
        await press("Cancel", on: window)
        report(doc.isDocumentEdited && onHost("conf.txt") == "two\n", "Cancel leaves both as they are")
        doc.save(nil)
        sheet = await self.sheet(on: window)
        await press("Reload", on: window)
        let reloaded = await wait { editorText(of: doc)?.string == "two\n" }
        report(reloaded && !doc.isDocumentEdited, "Reload takes the host’s text")
        await insert("mine ", in: doc)
        put("conf.txt", "three\n")
        doc.save(nil)
        sheet = await self.sheet(on: window)
        await press("Save Anyway", on: window)
        let over = await wait { onHost("conf.txt") == "mine two\n" && !doc.isDocumentEdited }
        report(over, "Save Anyway saves over it")

        // Kiri comes forward: what changed on the host is taken up.
        put("conf.txt", "from the host\n")
        RemoteHosts.checkForChanges()
        let taken = await wait { editorText(of: doc)?.string == "from the host\n" }
        report(taken && !doc.isDocumentEdited, "an unedited document takes up what changed on the host")
        await insert("mine ", in: doc)
        put("conf.txt", "again from the host\n")
        RemoteHosts.checkForChanges()
        await settle(500)
        report(editorText(of: doc)?.string == "mine from the host\n", "an edited one is left alone")
        doc.remote?.reload()
        _ = await wait { !doc.isDocumentEdited }
        // Typed between the question to the host and its answer.
        put("conf.txt", "once more from the host\n")
        RemoteHosts.checkForChanges()
        editorText(of: doc)?.insertText("quick ", replacementRange: NSRange(location: 0, length: 0))
        await settle(700)
        report(editorText(of: doc)?.string == "quick again from the host\n", "what is typed while the host is asked stays (\(editorText(of: doc)?.string ?? "none"))")
        put("conf.txt", "again from the host\n")
        doc.remote?.reload()
        _ = await wait { !doc.isDocumentEdited }
        doc.undoManager?.removeAllActions()

        // Revert.
        await insert("x", in: doc)
        doc.revertToSaved(nil)
        sheet = await self.sheet(on: window)
        let asked = texts(in: sheet?.contentView)
        await press("Revert", on: window)
        let back = await wait { editorText(of: doc)?.string == "again from the host\n" && !doc.isDocumentEdited }
        report(back, "Revert to Saved asks, and reads the file from the host (\(asked.first ?? "nothing asked"))")
        await drop(doc)
    }

    private static func setPort(_ broken: Bool) {
        let config = folder.appendingPathComponent("ssh_config")
        guard var text = try? String(contentsOf: config, encoding: .utf8) else { return }
        if broken { text = text.replacingOccurrences(of: "HostName 127.0.0.1", with: "HostName 127.0.0.1\n  ProxyCommand /usr/bin/false") } else {
            text = text.replacingOccurrences(of: "\n  ProxyCommand /usr/bin/false", with: "")
        }
        try? text.write(to: config, atomically: true, encoding: .utf8)
    }

    private static func remoteLost() async {
        put("lost.txt", "one\n")
        let doc = await openReady("lost.txt")
        guard let doc, let host = doc.remote?.host, let window = documentTab(of: doc)?.window else { report(false, "a file for the lost connection"); return }
        report(host.isConnected, "the host is connected")
        // The connection goes, and comes back by itself at the next save.
        await host.connection.disconnect()
        let noticed = await wait { !host.isConnected }
        report(noticed && doc.remote?.isReady == true && editorText(of: doc)?.isEditable == true, "without the connection the text stays, to edit")
        await insert("a ", in: doc)
        doc.save(nil)
        let saved = await wait(8) { onHost("lost.txt") == "a one\n" && !doc.isDocumentEdited }
        report(saved, "the next save connects again")

        // The host is out of reach.
        setPort(true)
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }
        await insert("b ", in: doc)
        doc.save(nil)
        let sheet = await self.sheet(on: window)
        report(texts(in: sheet?.contentView).contains("“lost.txt” was not saved on kiri-test") && buttons(in: sheet?.contentView).contains { $0.title == "Try Again" }
               && doc.isDocumentEdited, "a save that can’t reach the host says so (\(texts(in: sheet?.contentView)))")
        setPort(false)
        await press("Try Again", on: window)
        let retried = await wait(8) { onHost("lost.txt") == "b a one\n" && !doc.isDocumentEdited }
        report(retried, "Try Again connects and saves")
        await drop(doc)
    }

    private static func remoteRecovery() async {
        put("recover.txt", "one\n")
        let doc = await openReady("recover.txt")
        guard let doc else { report(false, "a file for the recovery check"); return }
        await insert("unsaved ", in: doc)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            doc.autosave(withImplicitCancellability: false) { _ in c.resume() }
        }
        let copy = doc.autosavedContentsFileURL
        report(copy.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "unsaved one\n" && onHost("recover.txt") == "one\n" && doc.isDocumentEdited,
               "unsaved text has a recovery copy on this Mac (\(copy?.lastPathComponent ?? "none"))")
        guard let copy else { await drop(doc); return }
        if let view = editorText(of: doc), let window = view.window {
            // Typed on at the caret: the next copy has that too.
            show(doc)
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            await typeInText("ab", window)
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in doc.autosave(withImplicitCancellability: false) { _ in c.resume() } }
            await typeInText("cd", window)
            report(doc.hasUnautosavedChanges, "what is typed on after a recovery copy gets into the next one")
            view.insertText("", replacementRange: NSRange(location: 0, length: 4))
            await settle(200)
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in doc.autosave(withImplicitCancellability: false) { _ in c.resume() } }
        }
        // Reverted: what was discarded is not to come back.
        let other = await openReady("recover.txt", on: "kiri-second")
        await insert("discarded ", in: other)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            if let other { other.autosave(withImplicitCancellability: false) { _ in c.resume() } } else { c.resume() }
        }
        let discarded = other?.autosavedContentsFileURL
        other?.remote?.reload()
        _ = await wait { other?.isDocumentEdited == false }
        await settle(200)
        report(discarded.map { !FileManager.default.fileExists(atPath: $0.path) } == true && other?.autosavedContentsFileURL == nil, "Revert deletes the recovery copy")
        await drop(other)
        // As after a crash: the document is gone, its copy isn't.
        let kept = copy.deletingLastPathComponent().appendingPathComponent("kept-\(getpid()).txt")
        try? FileManager.default.copyItem(at: copy, to: kept)
        await drop(doc)
        report(!FileManager.default.fileExists(atPath: copy.path), "closing without saving deletes the copy")
        let back: KiriDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.reopenDocument(for: nil, withContentsOf: kept, display: true) { d, _, _ in c.resume(returning: d as? KiriDocument) }
        }
        _ = await wait { documentTab(of: back)?.window != nil }
        await settle(150)
        report(back?.remote?.location == place("recover.txt") && back?.isDocumentEdited == true && editorText(of: back)?.string == "unsaved one\n"
               && back?.displayName == "recover.txt", "a recovery copy comes back as the file on its host, unsaved (\(back?.displayName ?? "none"))")
        back?.save(nil)
        let saved = await wait(8) { onHost("recover.txt") == "unsaved one\n" && back?.isDocumentEdited == false }
        report(saved && !FileManager.default.fileExists(atPath: kept.path), "it saves to the host, and the copy goes")
        await drop(back)
        try? FileManager.default.removeItem(at: kept)
    }

    private static func remoteClose() async {
        put("close.txt", "one\n")
        var doc = await openReady("close.txt")
        guard let window = documentTab(of: doc)?.window else { report(false, "a file for the close checks"); return }
        await insert("a ", in: doc)
        closeTab(of: doc)
        let sheet = await self.sheet(on: window)
        report(texts(in: sheet?.contentView).contains("Do you want to save the changes made to the document “close.txt”?")
               && buttons(in: sheet?.contentView).map(\.title).sorted() == ["Cancel", "Don’t Save", "Save"], "closing asks in the words of a local file")
        await press("Cancel", on: window)
        await settle(200)
        report(isOpen(doc) && onHost("close.txt") == "one\n", "Cancel keeps the tab")
        closeTab(of: doc)
        _ = await self.sheet(on: window)
        await press("Save", on: window)
        let closed = await wait { !isOpen(doc) }
        report(closed && onHost("close.txt") == "a one\n", "Save closes it once the host has the text")

        doc = await openReady("close.txt")
        guard let window = documentTab(of: doc)?.window else { return }
        await insert("b ", in: doc)
        closeTab(of: doc)
        _ = await self.sheet(on: window)
        await press("Don’t Save", on: window)
        let discarded = await wait { !isOpen(doc) }
        report(discarded && onHost("close.txt") == "a one\n", "Don’t Save closes it and leaves the host’s file")

        // Closed right after ⌘S.
        doc = await openReady("close.txt")
        guard let window = documentTab(of: doc)?.window else { return }
        await insert("c ", in: doc)
        doc?.save(nil)
        closeTab(of: doc)
        let gone = await wait { !isOpen(doc) }
        report(gone && window.attachedSheet == nil && onHost("close.txt") == "c a one\n", "closed while a save is on its way, it waits for it and asks nothing")
    }

    private static func remoteRestore() async {
        put("one.txt", "one\n")
        put("two.txt", "two\n")
        let one = await openReady("one.txt")
        guard let window = documentTab(of: one)?.window else { report(false, "a file for the restore checks"); return }
        let item = LastOpened.item(of: window)
        report(item?.file == place("one.txt").url && LastOpened.Item(plist: item?.plist) == item, "the last file is kept by its place on the host (\(item?.plist ?? [:]))")
        let two = await openReady("two.txt")
        let records = documentTab(of: two)?.window.map { TabRestoration.records(of: $0.tabs) }?.filter { $0["remote"] != nil } ?? []
        report(records.count == 2, "a window keeps its remote tabs for the next launch (\(records.count))")
        let host = one!.remote!.host
        await drop(one)
        await drop(two)
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }

        // The next launch: the tab is back, and nothing connects.
        if let item { LastOpened.open(item) }
        _ = await wait { NSDocumentController.shared.document(for: place("one.txt").url) != nil }
        let back = NSDocumentController.shared.document(for: place("one.txt").url) as? KiriDocument
        await settle(500)
        report(back?.remote?.phase == .idle && !host.isConnected, "after a relaunch the tab is back, without a connection (\(String(describing: back?.remote?.phase)))")
        // The other tabs of a window that AppKit restores.
        if let window = documentTab(of: back)?.window {
            var shown = records.first!
            shown["selected"] = true
            var rest = records.last!
            rest["selected"] = false
            TabRestoration.restore([shown, rest], in: window)
            await settle(300)
            let other = NSDocumentController.shared.document(for: place("two.txt").url) as? KiriDocument
            report(other?.remote?.phase == .idle && !host.isConnected, "the others come back the same way")
            if let tab = documentTab(of: other) { window.tabs.select(tab.id) }
            let ready = await wait(8) { other?.remote?.isReady == true }
            report(ready && editorText(of: other)?.string == "two\n" && back?.remote?.phase == .idle, "a tab that is selected connects")
            await drop(other)
        }
        await drop(back)
    }

    private static func remoteSignIn() async {
        put("locked.txt", "honey\n")
        // (ssh names it by its real path: /private/tmp.)
        let key = RemoteSecrets.Key(account: "passphrase /private" + folder.path + "/locked_key")
        let doc = await openRemote(place("locked.txt", on: "kiri-locked"))
        var asked = await question()
        report(asked?.title == "Unlock your key" && asked?.canBeRemembered == true && asked?.again == false && documentTab(of: doc)?.window?.attachedSheet != nil,
               "a locked key asks for its passphrase in a sheet (\(asked?.explanation ?? "no question"))")
        answer("wrong")
        asked = await question()
        report(asked?.again == true, "a wrong one is asked for again (\(asked?.wrong ?? "no question"))")
        answer("honey comb", remember: true)
        var ready = await wait(8) { doc?.remote?.isReady == true }
        report(ready && editorText(of: doc)?.string == "honey\n", "the right one opens the file")
        let kept = await wait { RemoteSecrets.inKeychain(key) == "honey comb" }
        report(kept, "Remember keeps it in the Keychain")

        // As after a relaunch.
        let host = doc!.remote!.host
        let firstDoc = doc
        func again(_ doc: KiriDocument? = nil) async {
            let doc = doc ?? firstDoc
            await drop(doc)
            await host.connection.disconnect()
            _ = await wait { !host.isConnected }
            RemoteSecrets.selfTestForgetMemory()
        }
        await again()
        let second = await openRemote(place("locked.txt", on: "kiri-locked"))
        ready = await wait(8) { second?.remote?.isReady == true || RemoteQuestions.shared.current != nil }
        report(second?.remote?.isReady == true && RemoteQuestions.shared.current == nil, "the next time nothing is asked")
        await drop(second)
        await again()

        // What is kept is no longer right.
        RemoteSecrets.keep("stale", for: key, inKeychain: true)
        _ = await wait { RemoteSecrets.inKeychain(key) == "stale" }
        RemoteSecrets.selfTestForgetMemory()
        let third = await openRemote(place("locked.txt", on: "kiri-locked"))
        asked = await question()
        let deleted = await wait { RemoteSecrets.inKeychain(key) == nil }
        report(asked?.again == true && deleted, "a kept passphrase that fails is deleted, and asked for")
        answer(nil)
        let idle = await wait(8) { third?.remote?.phase == .idle }
        report(idle && RemoteQuestions.shared.current == nil, "Cancel gives up, with the tab still there (\(String(describing: third?.remote?.phase)))")
        await drop(third)

        // By way of another host with the same key: two ssh ask, one after
        // the other, and the person is asked once.
        await again(third)
        let behind = await openRemote(place("locked.txt", on: "kiri-behind"))
        _ = await question()
        answer("wrong")
        asked = await question()
        let askedAgain = asked?.again == true
        answer("honey comb", remember: true)
        await settle(100)
        ready = await wait(8) { behind?.remote?.isReady == true || RemoteQuestions.shared.current != nil }
        report(askedAgain && behind?.remote?.isReady == true && RemoteQuestions.shared.current == nil,
               "behind a jump host with the same key the passphrase is asked for once (\(RemoteQuestions.shared.current?.wrong ?? "no question"))")
        if RemoteQuestions.shared.current != nil { answer(nil) }
        let keptOnce = await wait { RemoteSecrets.inKeychain(key) == "honey comb" }
        let behindHost = behind!.remote!.host
        await drop(behind)
        await behindHost.connection.disconnect()
        _ = await wait { !behindHost.isConnected }
        RemoteSecrets.selfTestForgetMemory()
        let behindAgain = await openRemote(place("locked.txt", on: "kiri-behind"))
        ready = await wait(8) { behindAgain?.remote?.isReady == true || RemoteQuestions.shared.current != nil }
        report(keptOnce && behindAgain?.remote?.isReady == true && RemoteSecrets.inKeychain(key) == "honey comb", "it is kept, and the next time nothing is asked")
        if RemoteQuestions.shared.current != nil { answer(nil) }
        await drop(behindAgain)
        await behindHost.connection.disconnect()
        RemoteSecrets.forget(key)
        _ = await wait { RemoteSecrets.inKeychain(key) == nil }

        // Wrong each time: ssh goes on to the next key, which gets in.
        await again(third)
        let fourth = await openRemote(place("locked.txt", on: "kiri-locked"))
        for text in ["one", "two", "three"] {
            _ = await question()
            answer(text, remember: true)
            await settle(100)
        }
        ready = await wait(8) { fourth?.remote?.isReady == true }
        await settle(500)
        let wrongKept = RemoteSecrets.inKeychain(key)
        await drop(fourth)
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }
        let fifth = await openRemote(place("locked.txt", on: "kiri-locked"))
        asked = await question()
        report(ready && wrongKept == nil && asked?.again == false, "a wrong passphrase is not kept when another key got in (\(wrongKept ?? "nothing kept"), asked \(asked != nil))")
        answer(nil)
        _ = await wait(8) { fifth?.remote?.phase == .idle }
        await drop(fifth)

        // A host that is new to this Mac.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("known_hosts_new"))
        let known = { try? String(contentsOf: folder.appendingPathComponent("known_hosts_new"), encoding: .utf8) }
        let unknown = await openRemote(place("locked.txt", on: "kiri-unknown"))
        asked = await question()
        var fingerprint: String?
        if case .hostKey(let print)? = asked?.prompt?.kind { fingerprint = print }
        report(fingerprint?.hasPrefix("SHA256:") == true && asked?.canBeRemembered == false && asked?.title == "Connect to kiri-unknown?",
               "a new host shows the fingerprint of its key (\(fingerprint ?? "none"))")
        answer(nil)
        _ = await wait(8) { unknown?.remote?.phase == .idle }
        report(known() == nil, "Cancel trusts nothing")
        unknown?.remote?.load()
        _ = await question()
        answer("yes")
        ready = await wait(8) { unknown?.remote?.isReady == true }
        report(ready && known() != nil, "Connect trusts it, and opens the file")
        await drop(unknown)

        let changed = await openRemote(place("locked.txt", on: "kiri-changed"))
        _ = await wait(8) { failure(of: changed) != nil }
        report(failure(of: changed)?.title == "The key of kiri-changed has changed" && failure(of: changed)?.detail?.contains("SHA256:") == true
               && RemoteQuestions.shared.current == nil, "a changed key is refused, in ssh’s words, with no way around it")
        await drop(changed)
    }

    /// With `-KiriRemoteSSH <folder>/fake-ssh`.
    private static func remotePassword() async {
        put("password.txt", "sweet\n")
        let key = RemoteSecrets.Key(account: "password bee@hive")
        let doc = await openRemote(place("password.txt"))
        var asked = await question()
        report(asked?.title == "Sign in to kiri-test" && asked?.canBeRemembered == true && asked?.explanation.contains("bee@hive") == true,
               "a password is asked for in a sheet (\(asked?.explanation ?? "no question"))")
        answer("vinegar", remember: true)
        asked = await question()
        report(asked?.again == true && RemoteSecrets.inKeychain(key) == nil, "a wrong one is asked for again, and not kept")
        answer("honey", remember: true)
        asked = await question()
        report(asked?.prompt?.kind == .code && asked?.canBeRemembered == false && asked?.explanation.contains("Verification code") == true,
               "a one-time code is asked for, with no Remember (\(asked?.explanation ?? "no question"))")
        answer("123456", remember: true)
        let ready = await wait(8) { doc?.remote?.isReady == true }
        report(ready && editorText(of: doc)?.string == "sweet\n", "both open the file")
        let kept = await wait { RemoteSecrets.inKeychain(key) == "honey" }
        report(kept, "the password is in the Keychain")

        let host = doc!.remote!.host
        await drop(doc)
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }
        let second = await openRemote(place("password.txt"))
        asked = await question()
        report(asked?.prompt?.kind == .code, "the next time only the code is asked for")
        // A host asks for both again, and doesn't say which was wrong.
        answer("000000")
        asked = await question()
        await settle(200)
        report(asked?.canBeRemembered == true && asked?.again == false && RemoteSecrets.inKeychain(key) == "honey", "a wrong code doesn't take the password from the Keychain")
        answer("honey")
        asked = await question()
        report(asked?.prompt?.kind == .code, "and the code is asked for again")
        answer(nil)
        let idle = await wait(8) { second?.remote?.phase == .idle }
        report(idle && RemoteSecrets.inKeychain(key) == "honey", "Cancel at the code keeps the password")
        await drop(second)
    }

    private static func remotePanel() async {
        try? FileManager.default.createDirectory(at: files.appendingPathComponent("site"), withIntermediateDirectories: true)
        put("site/index.html", "<p>\n")
        put("panel.txt", "panel\n")
        guard let window = DocumentWindow.front ?? DocumentWindow.all.first, let palette = window.tabs.selectedTab?.model.palette else {
            report(false, "a window for the panel"); return
        }
        palette.toggleRemote()
        let hosts = await wait { palette.rows.contains { $0.title == "kiri-second" } }
        report(palette.isOpen && palette.kind == .remote && hosts, "Open Remote lists the hosts of the ssh configuration (\(palette.rows.prefix(8).map(\.title)))")
        palette.text = "second"
        report(palette.selectedRow?.title == "kiri-second", "a few letters find a host")
        palette.commit()
        report(palette.isOpen && palette.text == "kiri-second:~/", "choosing it goes on to its home folder (\(palette.text))")
        palette.text = "kiri-second:" + files.path + "/"
        let listed = await wait(8) { palette.rows.contains { $0.title == "panel.txt" } }
        report(listed && palette.rows.first?.title == "Open this folder" && palette.rows.dropFirst().first?.title == "site",
               "a folder shows what is in it, folders first (\(palette.rows.prefix(4).map(\.title)))")
        palette.text = "kiri-second:" + files.path + "/si"
        palette.commit()
        let inside = await wait(8) { palette.rows.contains { $0.title == "index.html" } }
        report(inside && palette.text == "kiri-second:" + files.path + "/site/", "Return on a folder goes into it")
        palette.text = "kiri-second:" + files.path + "/panel"
        let found = await wait(8) { palette.selectedRow?.title == "panel.txt" }
        palette.commit()
        let location = place("panel.txt", on: "kiri-second")
        let opened = await wait(8) { (NSDocumentController.shared.document(for: location.url) as? KiriDocument)?.remote?.isReady == true }
        report(found && opened && !palette.isOpen, "Return on a file opens it")
        palette.toggleRemote()
        report(RemoteRecents.hosts.first == "kiri-second" && palette.rows.first?.title == "kiri-second", "the host used last comes first")
        palette.text = "kiri-nobody:/etc/"
        let problem = await wait(8) { palette.emptyMessage != nil }
        report(problem && palette.remoteStatus == nil, "a host that does not answer is said in the panel (\(palette.emptyMessage ?? "nothing"))")
        palette.text = "-oProxyCommand=x"
        report(palette.rows.isEmpty, "an option is no host")
        palette.cancel()
        report(!palette.isOpen, "Escape closes it")
        await drop(NSDocumentController.shared.document(for: location.url) as? KiriDocument)
        let combo = ShortcutStore.shared.shortcut(.openRemote)
        report(combo?.key == "o" && combo?.modifiers == [.option, .command], "Open Remote… is on ⌥⌘O")
    }

    private static func remoteCommandLine() async {
        put("lines.txt", (1...50).map { "line \($0)" }.joined(separator: "\n"))
        let text = "kiri 1\nwindow front\nremote 12 3 \(place("lines.txt").description)\nremote 0 0 -oProxyCommand=x:/etc\n"
        guard let request = KiriCLI.Request(parsing: text) else { report(false, "a request with a remote file is read"); return }
        report(request.entries == [.remote(place("lines.txt"), line: 12, column: 3)], "a request names a remote file, and no option of ssh")
        KiriCLI.open(request)
        _ = await wait(8) { (NSDocumentController.shared.document(for: place("lines.txt").url) as? KiriDocument)?.remote?.isReady == true }
        await settle(300)
        let doc = NSDocumentController.shared.document(for: place("lines.txt").url) as? KiriDocument
        let model = documentTab(of: doc)?.model
        report(model?.line == 12 && model?.column == 3, "kiri host:/path:12:3 goes to the line (\(model?.line ?? 0):\(model?.column ?? 0))")

        // kiri -w for a file that is open already, by a path that only the
        // host can tell is the same: "way/.." is not where the link is.
        let manager = FileManager.default
        try? manager.createDirectory(at: files.appendingPathComponent("far/deep"), withIntermediateDirectories: true)
        try? manager.createSymbolicLink(atPath: files.path + "/way", withDestinationPath: "far/deep")
        put("far/lines.txt", "far\n")
        // (By its real path, which /tmp is not.)
        let far = await openRemote(RemoteLocation(host: "kiri-test", path: "/private" + place("far/lines.txt").path)!)
        _ = await wait(8) { far?.remote?.isReady == true }
        try? manager.createDirectory(at: KiriCLI.requestDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let marker = KiriCLI.requestDirectory.appendingPathComponent("selftest-\(getpid()).wait")
        manager.createFile(atPath: marker.path, contents: nil)
        KiriCLI.open(KiriCLI.Request(waitMarker: marker, entries: [.remote(place("way/../lines.txt"), line: 0, column: 0)]))
        let count = NSDocumentController.shared.documents.count
        _ = await wait(3) { NSDocumentController.shared.documents.count > count }
        let alone = await wait(8) { NSDocumentController.shared.documents.count { ($0 as? KiriDocument)?.remote?.location.name == "lines.txt" } == 2 }
        await settle(500)
        let waits = far.map { Waits.shared.isWaiting(on: $0) } ?? false
        report(alone && waits && manager.fileExists(atPath: marker.path) && editorText(of: far)?.string == "far\n",
               "kiri -w waits for a file that is open already by another path (one tab \(alone), waits \(waits))")
        await drop(far)
        let over = await wait { !manager.fileExists(atPath: marker.path) }
        report(over, "until its tab closes")
        try? manager.removeItem(at: marker)
        await drop(doc)
    }

    // MARK: Folders

    private static func names(_ session: FolderSession) -> [String] { session.visibleRows().map(\.node.name) }

    /// Fills `files/tree`: what the folder stages show.
    private static func makeTree() {
        let manager = FileManager.default
        try? manager.removeItem(at: files.appendingPathComponent("tree"))
        for name in ["tree/src/deep/er", "tree/docs", "tree/node_modules/x", "tree/.git", "tree/locked"] {
            try? manager.createDirectory(at: files.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        put("tree/README.md", "# Read me\n")
        put("tree/a10.txt", "ten\n")
        put("tree/a2.txt", "two\n")
        put("tree/src/main.swift", "print(1)\n")
        put("tree/src/deep/er/needle.txt", "found\n")
        put("tree/src/it's a \"name\".txt", "quoted\n")
        put("tree/node_modules/x/needle.js", "x\n")
        try? manager.setAttributes([.posixPermissions: 0], ofItemAtPath: files.path + "/tree/locked")
    }

    private static func openFolder(_ location: RemoteLocation) async -> (window: DocumentNSWindow, session: FolderSession)? {
        KiriCLI.open(KiriCLI.Request(entries: [.folder(location.folderURL)]))
        func found() -> DocumentNSWindow? {
            DocumentWindow.all.first { FolderSessions.session(for: $0)?.root.url == location.url }
        }
        _ = await wait { found() != nil }
        guard let window = found(), let session = FolderSessions.session(for: window) else { return nil }
        return (window, session)
    }

    /// Symbolic links on the host: the same rule as on this Mac.
    private static func remoteLinks() async {
        makeTree()
        try? FileManager.default.createDirectory(at: files.appendingPathComponent("outside"), withIntermediateDirectories: true)
        put("outside/shared.md", "# Shared\n")
        let links = ["tree/readme-link.md": "README.md", "tree/out.md": "../outside/shared.md", "tree/gone.md": "nothing.md",
                     "tree/er": "src/deep/er", "tree/elsewhere": "../outside"]
        for (name, target) in links {
            try? FileManager.default.createSymbolicLink(atPath: files.path + "/" + name, withDestinationPath: target)
        }
        var notices: [LinkNotice] = [], saysOpen = true
        func took() -> [LinkNotice] { defer { notices = [] }; return notices }
        SymbolicLinks.askedForTests = { notices.append($0); return saysOpen }
        defer { SymbolicLinks.askedForTests = nil }
        func document(_ name: String) -> KiriDocument? {
            NSDocumentController.shared.documents.lazy.compactMap { $0 as? KiriDocument }.first { $0.remote?.location.name == name }
        }
        let location = place("tree")
        guard let (window, session) = await openFolder(location), let remote = session.remote,
              await wait(8, until: { remote.phase == .ready }) else { return report(false, "a folder with links on a host") }
        func child(_ name: String) -> URL { location.child(name)!.url }
        let node = session.node(at: child("er"))
        report(session.node(at: child("out.md"))?.isLink == true && node?.isLink == true && node?.isDirectory == false
            && session.node(at: child("README.md"))?.isLink == false, "the tree knows the links of a host")
        let words = ["readme-link.md", "er", "gone.md"].map { session.links.targets[child($0)]?.words(from: session.links.root, home: "") }
        report(words[0] == "Symbolic link to README.md" && words[1] == "Symbolic link to src/deep/er" && words[2]?.hasPrefix("Broken symbolic link to ") == true,
               "and where they lead (\(words.map { $0 ?? "none" }))")

        SidebarOpen.open(child("readme-link.md"), keep: true, from: window)
        let inside = await wait(8) { document("README.md")?.remote?.isReady == true }
        report(inside && document("README.md")?.remote?.location == location.child("README.md") && took().isEmpty, "a link in the folder opens its file at once")
        saysOpen = false
        SidebarOpen.open(child("out.md"), keep: false, from: window)
        _ = await wait(8) { !notices.isEmpty }
        let asked = took()
        report(asked.first?.title == "Open “shared.md” from outside this folder?" && asked.first?.path.hasSuffix("/outside/shared.md") == true
            && asked.first?.path.hasPrefix(location.hostName + ":") == true && document("shared.md") == nil,
               "one that leads out asks, with the host and the path (\(asked.map { [$0.title, $0.path] }), \(location.hostName), open \(document("shared.md") != nil))")
        saysOpen = true
        SidebarOpen.open(child("out.md"), keep: true, from: window)
        let outside = await wait(8) { document("shared.md")?.remote?.isReady == true }
        report(outside && took().count == 1, "and opens the real file, once asked")
        await insert("New. ", in: document("shared.md"))
        document("shared.md")?.save(nil)
        let saved = await wait(8) { onHost("outside/shared.md")?.hasPrefix("New. ") == true && document("shared.md")?.isDocumentEdited == false }
        report(saved && (try? FileManager.default.destinationOfSymbolicLink(atPath: files.path + "/tree/out.md")) == "../outside/shared.md", "a save keeps the link")
        await drop(document("shared.md"))
        SidebarOpen.open(child("gone.md"), keep: false, from: window)
        _ = await wait(8) { !notices.isEmpty }
        report(took().first?.asks == false && !FileManager.default.fileExists(atPath: files.path + "/tree/nothing.md"), "a broken link is told")
        SidebarOpen.open(child("er"), keep: false, from: window)
        let shown = await wait(8) { session.cursor == location.child("src/deep/er")?.url }
        report(shown && took().isEmpty && session.expanded.contains(child("src")), "a link to a folder in the tree opens the tree down to it")

        // By name, as `kiri host:/path` does.
        let count = window.tabs.list.count
        KiriCLI.open(KiriCLI.Request(entries: [.remote(place("tree/gone.md"), line: 0, column: 0)]), in: window)
        _ = await wait(8) { !notices.isEmpty }
        await settle(300)
        report(took().first?.asks == false && window.tabs.list.count == count, "by name, a broken link is told, and its tab goes")
        saysOpen = false
        KiriCLI.open(KiriCLI.Request(entries: [.remote(place("tree/out.md"), line: 0, column: 0)]), in: window)
        _ = await wait(8) { !notices.isEmpty }
        await settle(300)
        report(took().first?.asks == true && window.tabs.list.count == count, "on Cancel, too")
        saysOpen = true
        KiriCLI.open(KiriCLI.Request(entries: [.remote(place("tree/out.md"), line: 0, column: 0)]), in: window)
        let named = await wait(8) { document("shared.md")?.remote?.isReady == true }
        report(named && took().count == 1, "and on Open its tab is that of the real file")
        await drop(document("shared.md"))
        await drop(document("README.md"))
        window.performClose(nil)
        await settle(300)
    }

    private static func remoteFolder() async {
        // Its window closes while the host is asked: the answer is nobody's.
        makeTree()
        var closing: FolderSession? = FolderSession(root: place("tree").url)
        weak let left = closing
        closing?.remote?.load()
        closing = nil
        let freed = await wait { left == nil }
        report(freed, "a folder that closes while it is read is let go")

        makeTree()
        let location = place("tree")
        guard let (window, session) = await openFolder(location), let remote = session.remote else { report(false, "a folder on a host opens a folder window"); return }
        report(window.tabs.folder === session && remote.phase != .idle, "a folder on a host has its window at once (\(remote.phase))")
        let ready = await wait(8) { remote.phase == .ready }
        report(ready && names(session) == ["docs", "locked", "src", "a2.txt", "a10.txt", "README.md"], "its rows are what is there, as in a local folder (\(names(session)), \(remote.phase))")
        report(session.name == "tree" && RemoteRecents.entries.first?.url == location.folderURL && KiriDocumentController.isFolder(location.folderURL),
               "it is a recent folder (\(RemoteRecents.entries.first?.url.absoluteString ?? "none"))")

        // Opening rows.
        guard let src = session.node(at: location.child("src")!.url), let locked = session.node(at: location.child("locked")!.url) else { report(false, "the rows are there"); return }
        session.toggle(src)
        let expanded = await wait { names(session).contains("main.swift") }
        report(expanded && names(session).contains("it's a \"name\".txt"), "a folder opens to what is in it (\(names(session)))")
        session.toggle(locked)
        let refused = await wait { locked.problem != nil }
        report(refused && remote.phase == .ready, "one that can’t be read says why (\(locked.problem ?? "nothing"))")
        session.toggle(locked)
        session.toggle(src)
        await remoteFolderStates(window, session, location)
        session.toggle(src)

        // Files.
        let main = location.child("src")!.child("main.swift")!
        SidebarOpen.open(main.url, keep: false, from: window)
        func document(_ place: RemoteLocation) -> KiriDocument? { NSDocumentController.shared.document(for: place.url) as? KiriDocument }
        let shown = await wait(8) { document(main)?.remote?.isReady == true }
        report(shown && documentTab(of: document(main))?.window === window && window.tabs.openFiles[main.url]?.preview == true,
               "a click shows a file in the preview tab (\(String(describing: window.tabs.openFiles[main.url])))")
        let odd = location.child("src")!.child("it's a \"name\".txt")!
        SidebarOpen.open(odd.url, keep: true, from: window)
        let oddShown = await wait(8) { document(odd)?.remote?.isReady == true }
        report(oddShown && editorText(of: document(odd))?.string == "quoted\n" && document(main) == nil && window.tabs.openFiles[odd.url]?.preview == false,
               "a double-click keeps the next one in its place")
        await insert("x", in: document(odd))
        report(window.tabs.openFiles[odd.url]?.edited == true, "an edited file has its dot in the sidebar")
        document(odd)?.save(nil)
        _ = await wait { document(odd)?.isDocumentEdited == false }

        // Made on the host meanwhile.
        put("tree/made.txt", "made\n")
        RemoteHosts.checkForChanges()
        let noticed = await wait { names(session).contains("made.txt") }
        report(noticed && names(session).contains("main.swift"), "Kiri coming forward reads the folders again, and open ones stay open")
        try? FileManager.default.removeItem(at: files.appendingPathComponent("tree/made.txt"))
        session.refresh()
        let gone = await wait { !names(session).contains("made.txt") }
        report(gone, "Refresh drops what is gone")

        await remotePreviewAnswers(window, location)
        await remoteNames(window, session, location)
        await remoteFind(window, session, location)

        // Menus have nothing of the Finder.
        let menu = SidebarMenu.groups(for: .file(main.url), session: session, window: window).flatMap { $0 }
        report(!menu.contains { $0.title == SidebarMenu.reveal } && menu.contains { $0.title == SidebarMenu.rename && $0.enabled }, "the menu has no Reveal in Finder (\(menu.map(\.title)))")
        menu.first { $0.title == SidebarMenu.copyPath }?.action()
        let path = SidebarFiles.pasteboard.string(forType: .string)
        menu.first { $0.title == SidebarMenu.copyRelativePath }?.action()
        let relative = SidebarFiles.pasteboard.string(forType: .string)
        report(path == main.path && relative == "src/main.swift", "Copy Path gives the path on the host (\(path ?? "none"), \(relative ?? "none"))")

        // `kiri host:/folder`, not known to be one.
        let docs = location.child("docs")!
        KiriCLI.open(KiriCLI.Request(newWindow: true, entries: [.remote(docs, line: 0, column: 0)]))
        let turned = await wait(8) { FolderSessions.remote.contains { $0.location == docs && $0.phase == .ready } }
        let new = DocumentWindow.all.first { FolderSessions.session(for: $0)?.root.url == docs.url }
        report(turned && new?.tabs.list.count == 1 && new?.tabs.selectedTab?.document.remote == nil && document(docs) == nil,
               "a path that turns out to be a folder becomes a folder window (\(new?.tabs.list.count ?? 0) tabs)")
        new?.performClose(nil)

        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.path + "/tree/locked")
        for doc in window.tabs.list.map(\.document) { await drop(doc) }
        _ = await wait { FolderSessions.session(for: window) == nil }
    }

    /// The preview's notice, while the preview tab goes from file to file:
    /// Accept is for one file on the host, not for the next.
    private static func remotePreviewAnswers(_ window: DocumentNSWindow, _ location: RemoteLocation) async {
        // (127.0.0.1:9: nothing listens there, and nothing leaves this Mac.)
        put("tree/docs/one.md", "# One\n\n![remote](http://127.0.0.1:9/one.png)\n")
        put("tree/docs/two.md", "# Two\n\n![remote](http://127.0.0.1:9/two.png)\n")
        MarkdownPreview.policyForTests = .ask
        MarkdownPreview.forgetAnswersForTests()
        defer {
            MarkdownPreview.policyForTests = nil
            MarkdownPreview.forgetAnswersForTests()
            for name in ["one.md", "two.md"] { try? FileManager.default.removeItem(at: files.appendingPathComponent("tree/docs/" + name)) }
        }
        /// Shows `name` in the preview tab, as a click in the sidebar does.
        func open(_ name: String) async -> DocumentTab? {
            let place = location.child("docs")!.child(name)!
            SidebarOpen.open(place.url, keep: false, from: window)
            func document() -> KiriDocument? { NSDocumentController.shared.document(for: place.url) as? KiriDocument }
            _ = await wait(8) { document()?.remote?.isReady == true }
            return documentTab(of: document())
        }
        /// Whether the page shows the file with the heading `title`, and may
        /// load from the internet. Nil: it doesn't show it.
        func lets(_ tab: DocumentTab, _ title: String) async -> Bool? {
            for _ in 0..<60 {
                if let web = tab.markdownPreview?.webView, let page = await pageJSON(web, """
                    const meta = document.querySelector('meta[http-equiv="Content-Security-Policy"]');
                    return { title: document.querySelector('h1')?.textContent ?? '', policy: meta ? meta.content : 'http' };
                    """), page["title"] as? String == title {
                    return (page["policy"] as? String ?? "http").contains("http")
                }
                await settle(50)
            }
            return nil
        }

        guard let tab = await open("one.md") else { report(false, "a Markdown file on a host opens"); return }
        tab.setTextPreview(true)
        let asked = await wait { tab.previewNotice?.remote == true }
        let before = await lets(tab, "One")
        report(asked && before == false, "a preview of a file on a host holds back a picture from the internet (\(String(describing: before)))")
        tab.answerPreviewNotice(accept: true)
        let accepted = await wait { tab.previewNotice == nil }
        await settle(300)
        let after = await lets(tab, "One")
        report(accepted && after == true, "Accept lets it load (\(String(describing: after)))")

        let next = await open("two.md")
        let second = await lets(tab, "Two")
        let asksAgain = await wait { tab.previewNotice?.remote == true }
        report(next === tab && tab.showsTextPreview && second == false && asksAgain,
               "the next file in the same tab asks for itself (\(String(describing: second)), notice \(asksAgain))")
        _ = await open("one.md")
        let back = await lets(tab, "One")
        report(back == true && tab.previewNotice == nil, "the first one keeps its answer (\(String(describing: back)))")
        await drop(tab.document)
    }

    /// New File… and Rename….
    private static func remoteNames(_ window: DocumentNSWindow, _ session: FolderSession, _ location: RemoteLocation) async {
        session.beginNewFile(in: location.url, in: window)
        session.commitEdit("a2.txt")
        let taken = await wait { session.editProblem != nil }
        report(taken && session.editing != nil && onHost("tree/a2.txt") == "two\n", "a name that is taken is refused (\(session.editProblem ?? "nothing"))")
        session.commitEdit("a/b")
        report(session.editProblem?.contains("have / in it") == true, "a name with a slash is refused")
        session.commitEdit("new file.txt")
        let new = location.child("new file.txt")!
        let made = await wait(8) { (NSDocumentController.shared.document(for: new.url) as? KiriDocument)?.remote?.isReady == true && names(session).contains("new file.txt") }
        report(made && onHost("tree/new file.txt")?.isEmpty == true && session.editing == nil && session.cursor == new.url, "New File… makes it on the host and opens it")

        let doc = NSDocumentController.shared.document(for: new.url) as? KiriDocument
        await insert("kept ", in: doc)
        session.beginRename(new.url, in: window)
        session.commitEdit("README.md")
        let clash = await wait { session.editProblem != nil }
        report(clash && onHost("tree/README.md") == "# Read me\n", "Rename… never replaces a file")
        session.commitEdit("renamed.swift")
        let renamed = location.child("renamed.swift")!
        let moved = await wait { doc?.remote?.location == renamed && names(session).contains("renamed.swift") }
        report(moved && onHost("tree/new file.txt") == nil && !names(session).contains("new file.txt") && doc?.isDocumentEdited == true && doc?.displayName == "renamed.swift",
               "Rename… renames it, and its tab follows with its unsaved text (\(doc?.displayName ?? "none"))")
        doc?.save(nil)
        let saved = await wait { onHost("tree/renamed.swift") == "kept " && doc?.isDocumentEdited == false }
        report(saved && onHost("tree/new file.txt") == nil, "it saves under the new name")
        await drop(doc)

        // Refused by the host.
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: files.path + "/tree/docs")
        session.beginNewFile(in: location.child("docs")!.url, in: window)
        session.commitEdit("no.txt")
        let refused = await wait { session.editProblem != nil }
        report(refused && session.editing != nil, "what the host refuses is said at the field (\(session.editProblem ?? "nothing"))")
        session.cancelEdit()
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.path + "/tree/docs")
    }

    /// Find in the sidebar and in the palette.
    private static func remoteFind(_ window: DocumentNSWindow, _ session: FolderSession, _ location: RemoteLocation) async {
        let needle = location.child("src")!.child("deep")!.child("er")!.child("needle.txt")!
        session.find.open(in: window)
        session.find.query = "needle"
        let found = await wait(8) { session.cursor == needle.url && names(session).contains("needle.txt") }
        report(found && session.find.found.count == 1, "find opens the folders above a match, and skips node_modules (\(session.find.label), \(session.cursor?.lastPathComponent ?? "none"))")
        session.find.commit()
        report(session.index.paths.contains("src/it's a \"name\".txt") && !session.index.paths.contains { $0.hasPrefix(".git") }, "the files are found by a command on the host (\(session.index.paths.count))")
        guard let host = session.remote?.host, let client = try? await host.files(),
              let walked = try? await RemoteScripts.walk(location.path, on: client, limit: 100, skipping: FolderIndex.skippedFolders, files: FolderIndex.skippedFiles) else {
            report(false, "the walk over SFTP"); return
        }
        report(walked.paths == session.index.paths, "without commands on the host, a walk finds the same")
        let palette = window.tabs.selectedTab?.model.palette
        palette?.toggle()
        palette?.text = "needle"
        let listed = await wait { palette?.selectedRow?.title == "needle.txt" }
        palette?.commit()
        let opened = await wait(8) { (NSDocumentController.shared.document(for: needle.url) as? KiriDocument)?.remote?.isReady == true }
        report(listed && opened, "the command palette finds and opens it (\(palette?.rows.prefix(3).map(\.title) ?? []))")
        await drop(NSDocumentController.shared.document(for: needle.url) as? KiriDocument)
    }

    /// The next launch, and a folder whose host is out of reach.
    /// What the sidebar has on screen under folders that take a while.
    private static func remoteFolderStates(_ window: NSWindow, _ session: FolderSession, _ location: RemoteLocation) async {
        window.makeKeyAndOrderFront(nil)
        await wakeAccessibility()
        func lines() -> [String] {
            accessibilityElements(of: window).flatMap { [$0.name, $0.value] }.filter { !$0.isEmpty }
        }
        func readings() -> Int { Set(accessibilityElements(of: window).filter { $0.name == "Reading…" || $0.value == "Reading…" }.map(\.frame.minY)).count }
        func shows(_ name: String) -> Bool { lines().contains { $0.hasPrefix(name) } }
        RemoteTree.selfTestDelay = .milliseconds(700)
        defer { RemoteTree.selfTestDelay = nil }

        let docs = location.child("docs")!, sub = docs.child("sub")!, unread = docs.child("unread")!
        try? FileManager.default.createDirectory(at: files.appendingPathComponent("tree/docs/sub"), withIntermediateDirectories: true)
        put("tree/docs/sub/leaf.txt", "leaf\n")
        try? FileManager.default.createDirectory(at: files.appendingPathComponent("tree/docs/unread"), withIntermediateDirectories: true)
        put("tree/docs/unread/seed.txt", "seed\n")
        guard let node = session.node(at: docs.url) else { report(false, "a folder for the states"); return }
        session.toggle(node)
        let first = await wait { readings() == 1 }
        report(first, "a folder that takes a while says that it is being read (\(readings()))")
        _ = await wait { node.hasRead }
        await settle(300)
        report(shows("sub") && readings() == 0, "that goes once its rows are there (\(readings()) left)")
        guard let inner = session.node(at: sub.url) else { report(false, "a folder in it"); return }
        session.toggle(inner)
        let second = await wait { readings() == 1 }
        _ = await wait { inner.hasRead }
        await settle(300)
        report(second && shows("leaf.txt") && readings() == 0, "in a folder in it, too (\(second), \(readings()) left)")

        // New File… opens a closed folder, which has not been read yet.
        guard let fresh = session.node(at: unread.url), !fresh.hasRead else { report(false, "a folder that has not been read"); return }
        session.beginNewFile(in: unread.url, in: window)
        let fourth = await wait(0.6) { readings() == 1 }
        _ = await wait { fresh.hasRead }
        await settle(300)
        report(fourth && shows("seed.txt") && readings() == 0 && session.editing == .newFile(in: unread.url),
               "New File… in a folder that has not been read says that it is being read, until its rows are there (\(fourth), \(readings()) left)")
        session.cancelEdit()

        // One that can't be read, and then can.
        guard let locked = session.node(at: location.child("locked")!.url) else { report(false, "the locked folder"); return }
        locked.problem = nil
        session.toggle(locked)
        let third = await wait { readings() == 1 }
        _ = await wait { locked.problem != nil }
        await settle(300)
        let why = locked.problem ?? "no reason"
        report(third && shows(why) && readings() == 0, "one that can’t be read shows why in its place (\(third), \(readings()) left, \(why))")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.path + "/tree/locked")
        put("tree/locked/open.txt", "open\n")
        session.refresh()
        _ = await wait { locked.hasRead }
        await settle(300)
        report(shows("open.txt") && !shows(why), "the reason goes when Refresh can read it")

        try? FileManager.default.removeItem(at: files.appendingPathComponent("tree/locked/open.txt"))
        try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: files.path + "/tree/locked")
        try? FileManager.default.removeItem(at: files.appendingPathComponent("tree/docs/sub"))
        try? FileManager.default.removeItem(at: files.appendingPathComponent("tree/docs/unread"))
        for node in [inner, fresh, node, locked] { session.toggle(node) }
        RemoteTree.selfTestDelay = nil
        session.refresh()
        await settle(500)
    }

    private static func remoteFolderRestore() async {
        makeTree()
        let location = place("tree")
        guard let (window, session) = await openFolder(location), let host = session.remote?.host else { report(false, "a folder for the restore checks"); return }
        _ = await wait(8) { session.remote?.phase == .ready }
        SidebarOpen.open(location.child("README.md")!.url, keep: true, from: window)
        _ = await wait(8) { (NSDocumentController.shared.document(for: location.child("README.md")!.url) as? KiriDocument)?.remote?.isReady == true }
        let item = LastOpened.item(of: window)
        report(item?.folder?.remote == location && LastOpened.Item(plist: item?.plist) == item, "the last folder is kept by its place on the host (\(item?.plist ?? [:]))")
        for doc in window.tabs.list.map(\.document) { await drop(doc) }
        _ = await wait { FolderSessions.session(for: window) == nil }
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }

        if let item { LastOpened.open(item) }
        _ = await wait { FolderSessions.remote.contains { $0.location == location } }
        await settle(600)
        guard let tree = FolderSessions.remote.first(where: { $0.location == location }),
              let back = DocumentWindow.all.first(where: { FolderSessions.session(for: $0)?.remote === tree }) else { report(false, "after a relaunch the folder window is back"); return }
        report(tree.phase == .idle && !host.isConnected, "after a relaunch the folder window is back, without a connection (\(tree.phase))")
        setPort(true)
        tree.load()
        _ = await wait(8) { if case .failed = tree.phase { true } else { false } }
        if case .failed(let why) = tree.phase { report(why.title == "Kiri could not connect to kiri-test", "a host out of reach is said in the sidebar (\(why.title): \(why.text))") } else { report(false, "a host out of reach is said in the sidebar (\(tree.phase))") }
        setPort(false)
        tree.load()
        let ready = await wait(8) { tree.phase == .ready }
        report(ready, "Try Again reads it")
        let doc = NSDocumentController.shared.document(for: location.child("README.md")!.url) as? KiriDocument
        let along = await wait(8) { doc?.remote?.isReady == true }
        report(along, "the tab beside it connects with it (\(String(describing: doc?.remote?.phase)))")

        // Refresh, when the host has gone: what is there stays, and it says why.
        setPort(true)
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }
        let before = names(FolderSessions.session(for: back)!)
        tree.checkForChanges()
        await settle(300)
        report(back.attachedSheet == nil, "nothing is said when nobody asked")
        FolderSessions.session(for: back)?.refresh()
        let sheet = await self.sheet(on: back)
        report(texts(in: sheet?.contentView).contains("“tree” could not be read again") && names(FolderSessions.session(for: back)!) == before && tree.phase == .ready,
               "Refresh says that the host is out of reach, and the rows stay (\(texts(in: sheet?.contentView)))")
        setPort(false)
        if sheet != nil { await press("OK", on: back) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.path + "/tree/locked")
        for doc in back.tabs.list.map(\.document) { await drop(doc) }
        await remoteExpansion()
    }

    /// The folder window of `location` closes, its host is let go, and it is
    /// back as after a relaunch.
    private static func relaunchFolder(_ window: DocumentNSWindow, _ location: RemoteLocation) async -> (window: DocumentNSWindow, session: FolderSession)? {
        let host = RemoteHosts.host(of: location)
        for doc in window.tabs.list.map(\.document) { await drop(doc) }
        _ = await wait { FolderSessions.session(for: window) == nil }
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }
        RemoteSecrets.selfTestForgetMemory()
        LastOpened.open(LastOpened.Item(folder: location.folderURL))
        func found() -> DocumentNSWindow? { DocumentWindow.all.first { FolderSessions.session(for: $0)?.root.url == location.url } }
        _ = await wait { found() != nil }
        await settle(400)
        guard let back = found(), let session = FolderSessions.session(for: back) else { return nil }
        return (back, session)
    }

    /// The folders that were open open again (`FolderExpansion`).
    private static func remoteExpansion() async {
        makeTree()
        defer {
            RemoteTree.selfTestDelay = nil
            setPort(false)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.path + "/tree/locked")
        }
        let many = (10..<22).map { "many\($0)" }
        for name in many {
            try? FileManager.default.createDirectory(at: files.appendingPathComponent("tree/" + name), withIntermediateDirectories: true)
            put("tree/\(name)/in-\(name).txt", "in\n")
        }
        let location = place("tree")
        // A window that closes while they are being read: no more are (which
        // could connect to the host again).
        FolderExpansion.selfTestSave(["src", "src/deep", "src/deep/er"], for: location.url)
        RemoteTree.selfTestDelay = .milliseconds(300)
        guard let (closing, left) = await openFolder(location) else { report(false, "a folder to close"); return }
        _ = await wait(8) { left.expanded.count == 1 }
        for doc in closing.tabs.list.map(\.document) { await drop(doc) }
        await settle(1200)
        report(left.expansion.pending.contains("src/deep/er"),
               "a window that closes meanwhile reads no more folders (\(left.expanded.count) open, \(left.expansion.pending.sorted()))")
        RemoteTree.selfTestDelay = nil
        FolderExpansion.selfTestSave([], for: location.url)

        guard let (window, session) = await openFolder(location), let host = session.remote?.host else { report(false, "a folder for its open folders"); return }
        _ = await wait(8) { session.remote?.phase == .ready }
        for path in many + ["src", "docs", "locked", "src/deep", "src/deep/er"] {
            _ = await wait { session.node(at: location.child(path)!.url) != nil }
            if let node = session.node(at: location.child(path)!.url) { session.toggle(node) }
        }
        _ = await wait(8) { names(session).contains("needle.txt") && names(session).filter { $0.hasPrefix("in-") }.count == 12 }
        // Closed with what is open in it.
        if let deep = session.node(at: location.child("src/deep")!.url) { session.toggle(deep) }
        let all = ["docs", "locked"] + many + ["src", "src/deep/er"]
        guard var (back, again) = await relaunchFolder(window, location), var tree = again.remote else { report(false, "the folder is back"); return }
        report(FolderExpansion.selfTestSaved(location.url) == all, "the open folders of a host are saved (\(FolderExpansion.selfTestSaved(location.url)))")
        report(tree.phase == .idle && !host.isConnected && again.expanded.isEmpty, "after a relaunch nothing is read, and there is no connection (\(tree.phase))")

        // One window that never connected has nothing to say.
        guard let next = await relaunchFolder(back, location), next.session.remote != nil else { report(false, "the folder is back again"); return }
        (back, again) = next
        tree = again.remote!
        report(FolderExpansion.selfTestSaved(location.url) == all, "a window that never connected leaves what is saved as it was")

        // Gone meanwhile, and one the host refuses.
        try? FileManager.default.removeItem(at: files.appendingPathComponent("tree/many21"))
        FolderExpansion.selfTestMostReads = 0
        RemoteTree.selfTestDelay = .milliseconds(250)
        back.makeKeyAndOrderFront(nil)
        await wakeAccessibility()
        tree.load()
        _ = await wait(8) { tree.phase == .ready }
        report(again.expanded.isEmpty && names(again).contains("many10") && !names(again).contains("many21"), "once connected, the folder itself shows at once (\(again.expanded.count) open)")
        var readingLines = 0, unread = 0
        let open = await wait(8) {
            readingLines += accessibilityElements(of: back).filter { $0.name == "Reading…" || $0.value == "Reading…" }.count
            unread += again.visibleRows().filter { again.expanded.contains($0.node.url) && !$0.node.hasRead }.count
            return again.expanded.count == 13 && again.expansion.pending == ["locked", "src/deep/er"]
        }
        let most = FolderExpansion.selfTestMostReads
        report(open && readingLines == 0 && unread == 0, "then its open folders open, each with its rows (\(again.expanded.count) open, waiting \(again.expansion.pending.sorted()), “Reading…” seen \(readingLines) times)")
        report(most == 8, "no more than 8 are read at a time (\(most))")
        if back.occlusionState.contains(.visible) || UserDefaults.standard.bool(forKey: "KiriAssumeDrawn") {
            let rows = sidebarRows(of: back)
            report(rows.prefix(3) == ["docs ▾", "locked ▸", "many10 ▾"] && rows.contains("  in-many20.txt") && rows.contains("src ▾") && rows.contains("  deep ▸"),
                   "and they are on screen (\(rows))")
        } else {
            print("SELFTEST SKIP the rows of the open folders on a host (the window is covered or the screen locked: SwiftUI isn't updating it)")
        }
        RemoteTree.selfTestDelay = nil
        if let locked = again.node(at: location.child("locked")!.url) {
            again.toggle(locked)
            _ = await wait { !locked.isReading }
            report(locked.problem != nil && again.expanded.contains(locked.url), "one that the host refuses stays closed, and says why when it is opened (\(locked.problem ?? "nothing"))")
            again.toggle(locked)
        }
        if let deep = again.node(at: location.child("src/deep")!.url) { again.toggle(deep) }
        let inner = await wait { names(again).contains("needle.txt") }
        report(inner && again.expansion.pending.isEmpty, "a folder in a closed one opens with it (\(again.expansion.pending.sorted()))")

        // The connection is lost after the folder itself was read.
        guard let lost = await relaunchFolder(back, location), lost.session.remote != nil else { report(false, "the folder is back for a lost connection"); return }
        (back, again) = lost
        tree = again.remote!
        let kept = FolderExpansion.selfTestSaved(location.url)
        report(!kept.contains("locked") && !kept.contains("many21") && kept.contains("src/deep"), "what was closed or is gone is not saved (\(kept))")
        tree.load()
        RemoteTree.selfTestDelay = .milliseconds(600)
        _ = await wait(8) { tree.phase == .ready }
        setPort(true)
        await host.connection.disconnect()
        await settle(1500)
        report(again.expanded.isEmpty && again.expansion.pending == Set(kept) && again.visibleRows().allSatisfy { $0.node.problem == nil },
               "when the connection is lost, the folders stay closed and are kept (\(again.expanded.count) open, \(again.expansion.pending.count) waiting)")
        setPort(false)
        RemoteTree.selfTestDelay = nil
        again.refresh()
        let after = await wait(8) { again.expanded.count == kept.count && again.expansion.pending.isEmpty }
        report(after && names(again).contains("needle.txt"), "they open when the folder is read again (\(again.expanded.count) of \(kept.count))")
        for doc in back.tabs.list.map(\.document) { await drop(doc) }
        await remoteExpansionOff(location)
        await remoteExpansionCancel()
        setArgument(Prefs.reopenSubfoldersKey, plist: nil)
    }

    /// Settings ▸ Editor ▸ Reopen subfolders, off.
    private static func remoteExpansionOff(_ location: RemoteLocation) async {
        FolderExpansion.turn(on: false)
        // (A list that is there all the same shows that nobody looks.)
        FolderExpansion.selfTestSave(["docs", "src"], for: location.url)
        guard let (window, session) = await openFolder(location) else { report(false, "a folder with the setting off"); return }
        _ = await wait(8) { session.remote?.phase == .ready }
        await settle(700)
        let unread = session.root.children.filter(\.isDirectory).allSatisfy { !$0.hasRead && !$0.isReading }
        report(session.expanded.isEmpty && unread && !session.root.children.isEmpty, "with Reopen subfolders off, only the folder itself is read on a host (\(session.expanded.count) open)")
        if let docs = session.node(at: location.child("docs")!.url) { session.toggle(docs) }
        await settle(1300)
        report(session.expanded.count == 1 && FolderExpansion.selfTestSaved(location.url) == ["docs", "src"], "a folder opens by hand, and nothing is saved for the host")
        for doc in window.tabs.list.map(\.document) { await drop(doc) }

        // Off while they are being read.
        FolderExpansion.turn(on: true)
        FolderExpansion.selfTestSave(["docs", "src", "src/deep"], for: location.url)
        RemoteTree.selfTestDelay = .milliseconds(600)
        defer { RemoteTree.selfTestDelay = nil }
        guard let (other, busy) = await openFolder(location) else { report(false, "a folder to turn it off in"); return }
        let reading = await wait(8) { busy.root.children.contains { $0.isReading } }
        FolderExpansion.turn(on: false)
        await settle(1500)
        report(reading && busy.expanded.isEmpty && busy.expansion.pending.isEmpty && FolderExpansion.selfTestSaved(location.url).isEmpty,
               "off while they are being read, none opens, and the list is gone (\(reading), \(busy.expanded.count) open)")
        for doc in other.tabs.list.map(\.document) { await drop(doc) }
        FolderExpansion.turn(on: true)
    }

    /// Cancel at the question of a host, while the folders are being read.
    private static func remoteExpansionCancel() async {
        let location = place("tree", on: "kiri-locked")
        FolderExpansion.selfTestSave(["src", "docs", "src/deep"], for: location.url)
        guard let (window, _) = await openFolder(location), await question() != nil else { report(false, "a host that asks, for a folder"); return }
        answer(nil)
        guard let (back, session) = await relaunchFolder(window, location), let tree = session.remote else { report(false, "the folder of a host that asks is back"); return }
        report(FolderExpansion.selfTestSaved(location.url) == ["docs", "src", "src/deep"], "Cancel before anything was read changes nothing that is saved")
        RemoteTree.selfTestDelay = .milliseconds(500)
        tree.load()
        _ = await question()
        answer("honey comb")
        _ = await wait(8) { tree.phase == .ready }
        RemoteSecrets.selfTestForgetMemory()
        await tree.host.connection.disconnect()
        let asked = await question() != nil
        answer(nil)
        await settle(1500)
        report(asked && session.expanded.isEmpty && session.expansion.pending == ["docs", "src", "src/deep"] && RemoteQuestions.shared.current == nil,
               "Cancel leaves the folders closed and kept, and nothing asks again (asked \(asked), \(session.expanded.count) open, \(session.expansion.pending.sorted()) waiting, question \(RemoteQuestions.shared.current != nil))")
        RemoteTree.selfTestDelay = nil
        session.refresh()
        _ = await question()
        answer("honey comb")
        let open = await wait(8) { session.expanded.count == 3 }
        report(open && names(session).contains("main.swift"), "they open once the person signs in (\(session.expanded.count) open)")

        // With the setting off, Cancel closes a folder opened by hand, too.
        FolderExpansion.turn(on: false)
        let stay = session.expanded.count == 3
        // (One that was never read: the rows of one that was stay.)
        RemoteSecrets.selfTestForgetMemory()
        await tree.host.connection.disconnect()
        if let many = session.node(at: location.child("many10")!.url), !many.hasRead { session.toggle(many) }
        let opened = session.expanded.count == 4
        let again = await question() != nil
        answer(nil)
        let shut = await wait { session.expanded.count == 3 }
        report(stay && opened && again && shut && session.expansion.pending.isEmpty,
               "turned off, the open folders stay, and one that is opened by hand closes again at Cancel (\(stay), \(opened), \(again), \(session.expanded.count) open)")
        FolderExpansion.turn(on: true)
        RemoteSecrets.selfTestForgetMemory()
        for doc in back.tabs.list.map(\.document) { await drop(doc) }
        await tree.host.connection.disconnect()
    }

    // MARK: sudo

    private static var sudoLog: [String] {
        ((try? String(contentsOf: folder.appendingPathComponent("sudo.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Looks into `secret/`, which only the made-up sudo opens.
    private static func inSecret<T>(_ body: (URL) -> T) -> T {
        let secret = folder.appendingPathComponent("secret", isDirectory: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: secret.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path) }
        return body(secret)
    }

    private static func remoteSudo() async {
        inSecret { try? Data("honey = 1\n".utf8).write(to: $0.appendingPathComponent("hive.conf")) }
        let location = RemoteLocation(host: "kiri-test", path: folder.path + "/secret/hive.conf")!
        func text() -> String? { inSecret { try? String(contentsOf: $0.appendingPathComponent("hive.conf"), encoding: .utf8) } }

        // Reading.
        let doc = await openRemote(location)
        _ = await wait(8) { failure(of: doc) != nil }
        report(failure(of: doc)?.offersSudo == true && sudoLog.isEmpty, "a file the account may not read offers sudo, and sudo is not tried by itself (\(failure(of: doc)?.title ?? "none"))")
        doc?.remote?.load(elevated: true)
        var asked = await question()
        report(asked?.prompt == nil && asked?.canBeRemembered == true && asked?.title.contains("sudo") == true, "Open with sudo asks for the password (\(asked?.title ?? "no question"))")
        answer("wasps")
        asked = await question()
        report(asked?.again == true, "a wrong one is asked for again (\(asked?.wrong ?? "no question"))")
        answer("bees")
        let ready = await wait(8) { doc?.remote?.isReady == true }
        await settle(150)
        report(ready && editorText(of: doc)?.string == "honey = 1\n", "the right one opens the file (\(String(describing: doc?.remote?.phase)))")
        let tab = documentTab(of: doc)?.window?.tabs.tabs.first { $0.id == documentTab(of: doc)?.id }
        report(tab?.detail?.hasSuffix("sudo") == true, "its tab says sudo (\(tab?.detail ?? "none"), \(tab?.tooltip ?? "none"))")

        // Nothing of it on this Mac.
        await insert("wax = 2\n", in: doc)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            guard let doc else { c.resume(); return }
            doc.autosave(withImplicitCancellability: false) { _ in c.resume() }
        }
        report(doc?.autosavedContentsFileURL == nil && doc?.isDocumentEdited == true, "its unsaved text has no recovery copy (\(doc?.autosavedContentsFileURL?.path ?? "none"))")
        doc?.save(nil)
        let saved = await wait(8) { doc?.isDocumentEdited == false }
        report(saved && text() == "wax = 2\nhoney = 1\n" && RemoteQuestions.shared.current == nil, "⌘S saves it with sudo, without another question")
        let left = inSecret { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
        report(left == ["hive.conf"], "nothing is left beside it (\(left))")

        // The channel is for that file only.
        put("plain.txt", "plain\n")
        let before = sudoLog.count
        let plain = await openReady("plain.txt")
        await insert("a ", in: plain)
        plain?.save(nil)
        _ = await wait { plain?.isDocumentEdited == false }
        report(plain?.remote?.isElevated == false && sudoLog.count == before, "another file of the host does without sudo")

        // Writing: a file that may be read and not written.
        let url = put("readonly.conf", "one\n")
        try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let locked = await openReady("readonly.conf")
        await insert("two ", in: locked)
        locked?.save(nil)
        guard let window = documentTab(of: locked)?.window else { report(false, "a file for Save with sudo"); return }
        let sheet = await self.sheet(on: window)
        let titles = buttons(in: sheet?.contentView).map(\.title)
        report(titles.contains("Save with sudo") && onHost("readonly.conf") == "one\n" && locked?.isDocumentEdited == true, "a save the host refuses offers sudo (\(titles))")
        await press("Cancel", on: window)
        report(locked?.remote?.isElevated == false && locked?.isDocumentEdited == true, "Cancel leaves the text unsaved, and no sudo")
        // (The stand-in runs as this account: it can write once the mode allows it, as root always can.)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        locked?.save(nil)
        _ = await self.sheet(on: window)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        await press("Save with sudo", on: window)
        let through = await wait(8) { onHost("readonly.conf") == "two one\n" && locked?.isDocumentEdited == false }
        report(through && locked?.remote?.isElevated == true && locked?.remote?.needsSudoToRead == false, "Save with sudo saves it")

        // Cancel, and a host whose sudo asks nothing.
        let host = doc!.remote!.host
        for doc in [doc, plain, locked] { await drop(doc) }
        await host.connection.disconnect()
        _ = await wait { !host.isConnected }
        RemoteSecrets.selfTestForgetMemory()
        let again = await openRemote(location)
        _ = await wait(8) { failure(of: again) != nil }
        again?.remote?.load(elevated: true)
        _ = await question()
        answer(nil)
        let idle = await wait(8) { again?.remote?.phase == .idle }
        report(idle && again?.remote?.isElevated == false && host.isConnected, "Cancel at the password gives up, and the connection stays")
        FileManager.default.createFile(atPath: folder.path + "/sudo-free", contents: nil)
        again?.remote?.load(elevated: true)
        let free = await wait(8) { again?.remote?.isReady == true }
        report(free && RemoteQuestions.shared.current == nil, "a sudo that needs no password asks for none (\(String(describing: again?.remote?.phase)))")
        try? FileManager.default.removeItem(atPath: folder.path + "/sudo-free")
        await drop(again)
    }

    // MARK: Logs

    private static var copies: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: RemoteCopy.folder.path)) ?? []).filter { $0.hasPrefix("log-\(getpid())-") }
    }

    /// Adds to a log on the host, as what writes it does.
    private static func append(_ text: String, to url: URL) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }

    private static func lastLine(of viewer: LargeFileViewer?) -> String? {
        guard let file = viewer?.file else { return nil }
        // (The one before the empty line that a last line break makes.)
        return file.lines(max(0, file.lineCount - 2)..<max(1, file.lineCount - 1)).first
    }

    private static func remoteLog() async {
        // 60 MB: 1 000 000 lines of 60 bytes.
        let url = files.appendingPathComponent("big.log")
        let count = 1_000_000
        var text = Data(capacity: count * 60)
        for i in 1...count { text.append(Data((String(format: "%08d ", i) + String(repeating: "x", count: 50) + "\n").utf8)) }
        try? text.write(to: url)
        func line(_ i: Int) -> String { String(format: "%08d ", i) + String(repeating: "x", count: 50) }
        let location = place("big.log")
        let doc = await openRemote(location)
        let ready = await wait(10) { doc?.remote?.isReady == true && doc?.largeViewer?.file.isIndexed == true }
        await settle(300)
        guard let doc, let remote = doc.remote, let log = remote.log, let viewer = doc.largeViewer else {
            report(false, "a large file on a host opens in the viewer (\(String(describing: doc?.remote?.phase)))"); return
        }
        let shown = viewer.file.lineCount - 1
        report(ready && !log.isWhole && log.state == .following && viewer.file.size <= RemoteLog.part && viewer.file.size > RemoteLog.part - 100,
               "a file of 60 MB shows its last 10 MB (\(viewer.file.size) bytes, \(shown) lines)")
        report(viewer.file.lines(0..<1).first == line(count - shown + 1) && lastLine(of: viewer) == line(count), "from the start of a line to the end (\(viewer.file.lines(0..<1).first?.prefix(8) ?? "none"))")
        report(viewer.view.isAtEnd && doc.isReadOnly && editorText(of: doc)?.string.isEmpty == true, "it opens at its end, read-only")
        let attributes = copies.first.flatMap { try? FileManager.default.attributesOfItem(atPath: RemoteCopy.folder.path + "/" + $0) }
        let folderMode = (try? FileManager.default.attributesOfItem(atPath: RemoteCopy.folder.path))?[.posixPermissions] as? Int
        report(copies.count == 1 && attributes?[.posixPermissions] as? Int == 0o600 && folderMode == 0o700, "what is here of it only this account can read (\(copies.count))")

        append("a new line\n", to: url)
        var followed = await wait(5) { lastLine(of: viewer) == "a new line" }
        await settle(200)
        report(followed && viewer.view.isAtEnd, "a line that is added shows, and the view stays at the end")

        // Rotated by renaming, then written anew.
        try? FileManager.default.moveItem(at: url, to: files.appendingPathComponent("big.log.1"))
        put("big.log", "after the rotation\n")
        followed = await wait(8) { lastLine(of: viewer) == "after the rotation" }
        report(followed, "a rotated log is followed to its new file (\(lastLine(of: viewer)?.prefix(24) ?? "none"))")
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.moveItem(at: files.appendingPathComponent("big.log.1"), to: url)
        _ = await wait(8) { lastLine(of: viewer) == "a new line" }

        // All of it.
        // (A line of the file that is there now, not of one before the rotation.)
        let mark = viewer.file.lineCount - 5000
        viewer.view.goTo(line: mark, column: 0)
        let at = viewer.file.lines(mark..<(mark + 1)).first
        log.start(whole: true)
        report(log.progress != nil, "Load Whole File says how far it is")
        log.giveUp()
        await settle(300)
        report(log.progress == nil && !log.isWhole && log.state == .following && copies.count == 1, "Cancel keeps the end of the file, still followed (\(copies.count))")
        log.start(whole: true)
        let whole = await wait(30) { log.isWhole && doc.largeViewer?.file.isIndexed == true }
        await settle(500)
        report(whole && doc.largeViewer === viewer && viewer.file.lines(0..<1).first == line(1) && viewer.file.size >= count * 60, "Load Whole File loads all of it (\(viewer.file.size) bytes)")
        let place = viewer.view.place
        report(at != nil && viewer.file.lines(place.caret.line..<(place.caret.line + 1)).first == at, "the caret stays on its line (\(place.caret.line + 1))")
        report(copies.count == 1, "the copy before is deleted (\(copies.count))")
        append("one more\n", to: url)
        followed = await wait(5) { lastLine(of: viewer) == "one more" }
        report(followed, "it goes on following")

        // It is cut while it loads.
        let start = Data(text.prefix(20_000 * 60))
        RemoteLog.selfTestBeforeReading = { try? start.write(to: url) }
        log.start(whole: true)
        let ended = await wait(12) { log.progress == nil }
        RemoteLog.selfTestBeforeReading = nil
        await settle(300)
        report(ended && log.isWhole && log.state == .following && viewer.file.size == 20_000 * 60, "Load Whole File ends when the file gets shorter meanwhile (\(viewer.file.size) bytes, \(log.progress ?? -1))")
        log.giveUp()
        append("one more\n", to: url)
        _ = await wait(5) { lastLine(of: viewer) == "one more" }

        // The connection goes.
        await remote.host.connection.disconnect()
        let lost = await wait(5) { if case .lost = log.state { true } else { false } }
        report(lost && lastLine(of: viewer) == "one more", "without the connection what is here stays, and the bar says so (\(log.state))")
        append("meanwhile\n", to: url)
        log.startAgain()
        followed = await wait(30) { log.state == .following && lastLine(of: viewer) == "meanwhile" }
        report(followed && log.isWhole, "Try Again connects, and has what came meanwhile")
        await drop(doc)
        await settle(300)
        report(copies.isEmpty, "closing the tab deletes the copy (\(copies))")
        try? FileManager.default.removeItem(at: url)
        await remoteFollow()
    }

    /// View ▸ Follow File, of a file that the editor shows too; and what is no log.
    private static func remoteFollow() async {
        let url = put("small.log", "one\ntwo\n")
        let doc = await openReady("small.log")
        guard let doc, let remote = doc.remote else { report(false, "a small log"); return }
        await insert("x", in: doc)
        remote.setFollowing(true)
        let window = documentTab(of: doc)?.window
        let sheet = await self.sheet(on: window!)
        report(remote.log == nil && texts(in: sheet?.contentView).contains("Save “small.log” before you follow it"), "a file with unsaved changes is not followed, and says why")
        await press("OK", on: window!)
        doc.undoManager?.undo()
        remote.reload()
        _ = await wait { !doc.isDocumentEdited }
        remote.setFollowing(true)
        var ready = await wait(8) { remote.isReady && doc.largeViewer != nil }
        await settle(300)
        report(ready && remote.log?.isWhole == true && doc.isReadOnly && doc.largeViewer?.file.lineCount == 3, "Follow File shows a small file read-only, all of it (\(doc.largeViewer?.file.lineCount ?? 0) lines)")
        append("three\n", to: url)
        let followed = await wait(5) { lastLine(of: doc.largeViewer) == "three" }
        report(followed, "and follows it")
        remote.setFollowing(false)
        ready = await wait(8) { remote.isReady && doc.largeViewer == nil }
        await settle(200)
        report(ready && editorText(of: doc)?.string == "one\ntwo\nthree\n" && editorText(of: doc)?.isEditable == true && copies.isEmpty, "off again, its text is in the editor (\(copies.count))")
        await insert("zero\n", in: doc)
        doc.save(nil)
        let saved = await wait { onHost("small.log")?.hasPrefix("zero\none") == true && !doc.isDocumentEdited }
        report(saved, "and saves")
        await drop(doc)

        // Line 3 of the part that is here, by name.
        KiriDocument.largeFileThresholdForTests = 4
        KiriCLI.open(KiriCLI.Request(entries: [.remote(place("small.log"), line: 3, column: 1)]))
        func log() -> KiriDocument? { NSDocumentController.shared.document(for: place("small.log").url) as? KiriDocument }
        _ = await wait(8) { log()?.remote?.isReady == true }
        await settle(400)
        report(log()?.remote?.log != nil && log()?.remote?.canFollow == false && log()?.largeViewer?.view.place.caret.line == 2,
               "kiri host:/log:3 goes to a line of the part that is here (\((log()?.largeViewer?.view.place.caret.line ?? -1) + 1))")
        await drop(log())
        try? Data([1, 2, 0, 4, 5, 6, 7, 8, 9]).write(to: files.appendingPathComponent("binary.bin"))
        let binary = await openRemote(place("binary.bin"))
        _ = await wait(8) { failure(of: binary) != nil }
        report(failure(of: binary)?.title == "“binary.bin” is not text", "a large file that is no text is refused (\(failure(of: binary)?.title ?? "none"))")
        await drop(binary)

        // With sudo.
        inSecret { try? Data("secret one\n".utf8).write(to: $0.appendingPathComponent("secure.log")) }
        let secret = await openRemote(RemoteLocation(host: "kiri-test", path: folder.path + "/secret/secure.log")!)
        _ = await wait(8) { failure(of: secret) != nil }
        FileManager.default.createFile(atPath: folder.path + "/sudo-free", contents: nil)
        secret?.remote?.load(elevated: true)
        ready = await wait(8) { secret?.remote?.isReady == true }
        await settle(300)
        report(ready && lastLine(of: secret?.largeViewer) == "secret one", "a log that needs sudo is followed with it (\(String(describing: secret?.remote?.phase)))")
        await drop(secret)
        try? FileManager.default.removeItem(atPath: folder.path + "/sudo-free")
        KiriDocument.largeFileThresholdForTests = nil

        // Left behind by a Kiri that is gone. (No process has this number.)
        let left = RemoteCopy.folder.appendingPathComponent("log-99999999-left")
        try? Data("x".utf8).write(to: left)
        RemoteCopy.clean()
        report(!FileManager.default.fileExists(atPath: left.path) && copies.isEmpty, "copies that a crash left are deleted")
    }

    /// Quits with unsaved text: the question, Save, and the host has the
    /// text before Kiri is gone. The last check prints as Kiri ends.
    private static func remoteQuit() async {
        put("quit.txt", "one\n")
        let doc = await openReady("quit.txt")
        await insert("last ", in: doc)
        let window = documentTab(of: doc)?.window
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                report(onHost("quit.txt") == "last one\n", "quitting saves to the host before Kiri is gone (\(onHost("quit.txt") ?? "no file"))")
                print("SELFTEST DONE remote")
                fflush(stdout)
            }
        }
        // (AppKit asks in a run loop of its own, where only timers get a turn.)
        var pressed = false
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !pressed, let sheet = window?.attachedSheet, let save = buttons(in: sheet.contentView).first(where: { $0.title == "Save" }) else { return }
                pressed = true
                save.performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        NSApp.terminate(nil)
    }
}
#endif
