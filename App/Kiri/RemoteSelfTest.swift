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
        let only = UserDefaults.standard.string(forKey: "KiriRemoteStage")
        let stages: [(String, () async -> Void)] = [
            ("open", remoteOpen), ("save", remoteSave), ("conflict", remoteConflict), ("lost", remoteLost),
            ("recovery", remoteRecovery), ("close", remoteClose), ("restore", remoteRestore), ("signin", remoteSignIn),
            ("panel", remotePanel), ("cli", remoteCommandLine),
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
        report(answers == [true] && doc?.isDocumentEdited == false && onHost("run.sh")?.hasPrefix("ba# edited") == true,
               "what is typed while a save is on its way is saved too (\(answers), \(onHost("run.sh")?.prefix(4) ?? ""))")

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
        func again() async {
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
        await drop(doc)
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
