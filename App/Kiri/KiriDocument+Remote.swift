import AppKit
import KiriKit
import UniformTypeIdentifiers

/// A document whose file is on a host (`RemoteFile`). AppKit knows of no
/// file, so what it does for one is done here: saving, Revert, the question
/// about unsaved changes, and what a recovery copy is of.
extension KiriDocument {
    /// The document of the file at `location`, not read yet.
    convenience init(remote location: RemoteLocation) {
        self.init()
        fileType = UTType.plainText.identifier
        becomeRemote(location)
    }

    func becomeRemote(_ location: RemoteLocation) {
        remote = RemoteFile(location, document: self)
        editor?.load(self)
    }

    /// Saved as a file on this Mac.
    func leaveRemote() {
        remote = nil
    }

    // MARK: Loading

    /// The text arrived: for the first time, or anew because the file has
    /// changed on the host or the person reverts.
    func takeRemote(_ text: TextFile) {
        let first = !remoteWasLoaded
        remoteWasLoaded = true
        if first, remoteIsOpenAlready() { return }
        if !first { editor?.rememberPosition() }
        take(text)
        if !first { editor?.restorePosition() }
        undoManager?.removeAllActions()
        updateChangeCount(.changeCleared)
        // (What was discarded is not to come back after a crash.)
        if !first { dropRecoveryCopy() }
        DocumentWindow.tab(of: self)?.remoteTextArrived(first: first)
        if first, let place { NSDocumentController.shared.noteNewRecentDocumentURL(place) }
        // (`Telemetry` doesn't count files on hosts; this stays on the Mac.)
        if first { FeedbackAsk.shared.fileOpened() }
    }

    /// It was asked for by another path ("~/x"), and is open already: the tab
    /// that has it shows, and this one closes.
    func remoteIsOpenAlready() -> Bool {
        guard let remote, let other = NSDocumentController.shared.documents.first(where: {
            $0 !== self && ($0 as? KiriDocument)?.remote?.location == remote.location
        }) else { return false }
        Waits.shared.handOver(from: self, to: other)
        close()
        other.showWindows()
        return true
    }

    /// What was asked for is a folder: a window shows it in its sidebar.
    /// This document's own, if there is nothing else in it, else a new one.
    func remoteIsFolder(_ location: RemoteLocation) {
        let window = DocumentWindow.window(of: self)
        let session = FolderSession(root: location.url)
        if let window, window.tabs.list.count == 1, FolderSessions.session(for: window) == nil {
            leaveRemote()
            editor?.load(self)
            editor?.setUntitled(true)
            FolderSessions.set(session, for: window)
            remoteLooksChanged()
        } else {
            WindowPlacement.next = .init(folder: session)
            let new = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
            WindowPlacement.next = nil
            if let new { Waits.shared.handOver(from: self, to: new) }
            close()
        }
        session.remote?.load()
    }

    // MARK: Saving

    /// The host has the text of the save that `token` was taken for.
    /// (Nil when a later text is being sent already.)
    /// - Parameter isNew: the save made the file.
    func remoteSaved(_ token: Any?, isNew: Bool) {
        if let token { updateChangeCount(withToken: token, for: .saveOperation) }
        if !isDocumentEdited { dropRecoveryCopy() }
        PreviewTabs.keep(self)
        remoteLooksChanged()
        if isNew, let folder = remote?.location.parent.url {
            for tree in FolderSessions.remote { tree.folderChanged(folder) }
        }
    }

    /// The tab strip shows what it says of the document anew.
    func remoteLooksChanged() {
        guard let window = DocumentWindow.window(of: self) else { return }
        window.tabs.setNeedsRefresh()
        if window.tabs.document === self { window.isDocumentEdited = isDocumentEdited }
    }

    func presentRemoteError(_ error: Error) {
        guard let window = windowForSheet else { return }
        presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
    }

    /// Its tab comes forward, for a sheet about it.
    func showForQuestion() {
        guard let tab = DocumentWindow.tab(of: self), let window = tab.window else { return }
        window.tabs.select(tab)
        window.makeKeyAndOrderFront(nil)
    }

    func revertRemote() {
        guard let remote, remote.isReady, let window = windowForSheet else { return }
        let alert = NSAlert()
        alert.messageText = "Do you want to go back to “\(remote.location.name)” as it is on \(remote.host.shortName)?"
        alert.informativeText = "Your unsaved changes will be lost."
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { remote.reload() } }
    }

    /// The question AppKit asks for a file on this Mac. (For a document
    /// without one it would save at once, without asking.) A yes to Save
    /// waits until the host has the text.
    func canCloseRemote(_ answer: @escaping (Bool) -> Void) {
        guard let remote, let window = windowForSheet else { answer(true); return }
        if remote.isSavingEverything {
            remote.whenSaved(answer)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to the document “\(remote.location.name)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        let discard = alert.addButton(withTitle: "Don’t Save")
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn: remote.save(closing: true, answer)
            case .alertSecondButtonReturn: answer(true)
            default: answer(false)
            }
        }
    }

    // MARK: Recovery copies

    /// The attribute of a recovery copy that says what file on a host it is of.
    private static let attribute = "se.hellsoft.kiri.remote"

    /// Everything in the changes is saved: the copy goes.
    func dropRecoveryCopy() {
        guard let copy = autosavedContentsFileURL else { return }
        autosavedContentsFileURL = nil
        try? FileManager.default.removeItem(at: copy)
    }

    /// Notes on the recovery copy which file it is of, and which version.
    func markRecoveryCopy(_ url: URL) {
        guard let remote else { return }
        var record = ["url": remote.location.url.absoluteString]
        if let version = remote.version {
            record["size"] = version.attributes?.size.map { String($0) } ?? ""
            record["modified"] = version.attributes?.modified.map { String($0) } ?? ""
        }
        guard let data = try? JSONEncoder().encode(record) else { return }
        _ = data.withUnsafeBytes { setxattr(url.path, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
    }

    /// The document comes back from the recovery copy at `url`: if that is
    /// of a file on a host, the document is that file again. Only Kiri's
    /// own copies are asked: a file from anywhere else says nothing.
    func recoverRemote(from url: URL) {
        guard url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
                == RecoveryCopies.folder.standardizedFileURL.resolvingSymlinksInPath() else { return }
        var data = Data(count: 16 << 10)
        let count = data.withUnsafeMutableBytes { getxattr(url.path, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
        guard count > 0, let record = try? JSONDecoder().decode([String: String].self, from: data.prefix(count)),
              let location = record["url"].flatMap(URL.init(string:)).flatMap(RemoteLocation.init(url:)) else { return }
        // (Without a version in the record, what it was isn't known.)
        var version: RemoteVersion?
        if let size = record["size"], let modified = record["modified"] {
            let attributes = SFTPAttributes(size: UInt64(size), modified: UInt32(modified))
            version = size.isEmpty ? .missing : RemoteVersion(attributes: attributes)
        }
        remote = RemoteFile(location, recovered: version, document: self)
        remoteWasLoaded = true
    }
}

extension DocumentTab {
    /// The text of a file on a host is here.
    func remoteTextArrived(first: Bool) {
        guard first else { return }
        let language = document.detectedLanguage
        if model.language != language { model.language = language }
        controller.setLanguage(language)
        controller.restorePosition()
        openOnPreview()
        arrive()
    }
}
