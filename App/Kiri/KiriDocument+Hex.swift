import AppKit
import KiriKit

/// Bytes that were put over others, and those that were there: what Undo
/// puts back.
final class HexOverwrite {
    let start: Int
    var old: [UInt8]

    init(start: Int, old: [UInt8]) {
        self.start = start
        self.old = old
    }

    var end: Int { start + old.count }
}

/// What the hex view asks before it goes on.
private enum HexQuestion { case saveFirst, enableEditing }

#if DEBUG || KIRI_SELFTEST
/// The answers the self-tests give to the hex view's questions, instead of
/// its alerts. Nil asks.
enum HexAnswer {
    static var enableEditing: Bool?
    static var saveFirst: Bool?
    /// What was said last (`sayHexProblem`).
    static var said: String?
}
#endif

/// A document that shows its file's bytes (`KiriDocument.hex`): going there
/// and back, changing bytes, and saving them.
extension KiriDocument {
    /// The file can show in hex: any file on this Mac. (Not one on a host,
    /// and not what is piped into Kiri, which can be read only once.)
    var canShowHex: Bool {
        guard let fileURL, remote == nil else { return false }
        return (NSDocumentController.shared as? KiriDocumentController)?.isStream(fileURL) != true
    }

    /// The file is a program or library, whether its symbols or its bytes show.
    var isProgram: Bool {
        if case .program? = hex == nil ? media?.kind : hexCameFrom { return true }
        return false
    }

    /// The bytes can be changed.
    var canEditHex: Bool { hex != nil && hexEditing }

    /// View ▸ Hex: the file's bytes, or what the file shows otherwise.
    /// Both are read from the disk, so unsaved changes are saved first, if
    /// the person agrees.
    /// - Parameter range: bytes to select, going there.
    func setHex(_ on: Bool, selecting range: Range<Int>? = nil) {
        guard on != (hex != nil) else {
            if on, let range { hexViewer?.view.select(range) }
            return
        }
        guard on ? canShowHex : !hexOnly else { NSSound.beep(); return }
        pdf?.commitTyping()
        endTyping()
        if isDocumentEdited {
            saveFirst(toHex: on) { [self] in setHex(on, selecting: range) }
        } else if on {
            goToHex(selecting: range)
        } else {
            goBackFromHex()
        }
    }

    private func goToHex(selecting range: Range<Int>?) {
        guard let fileURL else { return }
        do {
            let file = try HexFile(url: fileURL)
            editor?.rememberPosition()
            hexEditing = false
            hexOnly = false
            hexTarget = range
            hexCameFrom = media?.kind
            becomeHex(file)
            undoManager?.removeAllActions()
        } catch {
            presentError(error)
        }
    }

    private func goBackFromHex() {
        guard let hex, let fileURL, let fileType else { return }
        let wasEditing = hexEditing
        leaveHex()
        do {
            try read(from: fileURL, ofType: fileType)
        } catch {
            becomeHex(hex)
            presentError(error)
            return
        }
        guard self.hex == nil else {
            // It is no text, and nothing a viewer shows: hex again.
            hexEditing = wasEditing
            hexViewer?.publish()
            sayHexProblem("“\(displayName ?? "")” can only be shown in hex.",
                          "It isn’t text, and Kiri has no viewer for this kind of file.")
            return
        }
        hexEditing = false
        undoManager?.removeAllActions()
        updateChangeCount(.changeCleared)
        fileModificationDate = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        DocumentWindow.tab(of: self)?.hexClosed()
    }

    /// Asks to save before the file is read from the disk as something else.
    private func saveFirst(toHex: Bool, then: @escaping () -> Void) {
        ask("Do you want to save the changes to “\(displayName ?? "")” first?",
            toHex ? "Hex shows the file as it is on disk." : "The file is read from the disk again when hex closes.",
            button: "Save", as: .saveFirst) { [self] in
            // (The observer keeps itself until the save is done.)
            let observer = SaveObserver()
            observer.save(self) { saved in
                withExtendedLifetime(observer) { if saved { then() } }
            }
        }
    }

    /// Lets the bytes be changed, once the person has read what that can
    /// do. Asked once each time a file opens.
    func enableHexEditing() {
        guard let hex, !hexEditing else { return }
        var text = "One wrong byte can make a file impossible to open. You type over the bytes that are there; none can be "
            + "added or removed. The file itself changes when you save it, and Undo takes a change back."
        if ProgramHead.isMachO(hex.bytes(0..<8)) {
            text += "\n\nThis is a program or library. A change breaks its signature, and macOS may then refuse to run it."
        }
        ask("Do you want to edit the bytes of “\(displayName ?? "")”?", text, button: "Enable Editing",
            as: .enableEditing) { [self] in
            guard self.hex != nil else { return }
            hexEditing = true
            hexViewer?.publish()
            editor?.focus()
        }
    }

    /// A question on the document's window, with `button` and Cancel.
    private func ask(_ message: String, _ text: String, button: String, as question: HexQuestion, then: @escaping @MainActor () -> Void) {
        #if DEBUG || KIRI_SELFTEST
        if let answer = question == .saveFirst ? HexAnswer.saveFirst : HexAnswer.enableEditing {
            if answer { then() }
            return
        }
        #endif
        guard let window = windowForSheet else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            // (After the sheet has gone: a save may show one of its own.)
            DispatchQueue.main.async { MainActor.assumeIsolated { then() } }
        }
    }

    /// Says why something can't be done with the bytes.
    func sayHexProblem(_ message: String, _ text: String) {
        #if DEBUG || KIRI_SELFTEST
        HexAnswer.said = message
        if SelfTest.isTestLaunch { return }
        #endif
        guard let window = windowForSheet else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    func takeHexTarget() -> Range<Int>? {
        defer { hexTarget = nil }
        return hexTarget
    }

    // MARK: Changing bytes

    /// Puts `new` over the bytes from `offset` on, as an undo step.
    /// - Parameter typing: it goes on from what was typed just before, in
    ///   the same step.
    func overwriteHex(at offset: Int, with new: [UInt8], typing: Bool = false, actionName: String = "Typing") -> Bool {
        guard canEditHex, let hex, let old = hex.overwrite(at: offset, with: new) else { return false }
        // Unsaved changes, so no longer a preview.
        PreviewTabs.keep(self)
        // (Other bytes may make another kind of file: it can be looked at again.)
        hexOnly = false
        if typing, let run = hexTyping, (run.start...run.end).contains(offset) {
            // (The second digit of a byte is typed over the first.)
            let known = run.end - offset
            if old.count > known { run.old += old[known...] }
        } else {
            let run = HexOverwrite(start: offset, old: old)
            hexTyping = typing ? run : nil
            registerUndo(run, actionName)
        }
        hexViewer?.view.bytesChanged(offset..<(offset + new.count), select: false)
        return true
    }

    /// The caret was moved: what is typed next is another undo step.
    func endHexTyping() { hexTyping = nil }

    private func registerUndo(_ run: HexOverwrite, _ actionName: String) {
        undoManager?.registerUndo(withTarget: self) { document in
            MainActor.assumeIsolated { document.undo(run, actionName) }
        }
        undoManager?.setActionName(actionName)
    }

    private func undo(_ run: HexOverwrite, _ actionName: String) {
        hexTyping = nil
        guard let hex, let now = hex.overwrite(at: run.start, with: run.old) else { return }
        registerUndo(HexOverwrite(start: run.start, old: now), actionName)
        hexViewer?.view.bytesChanged(run.start..<run.end, select: true)
    }

    // MARK: Saving

    /// Writes the bytes to `url`, where AppKit wants the new file (or the
    /// recovery copy).
    func write(_ hex: HexFile, to url: URL, isRecoveryCopy: Bool) throws {
        do {
            try hex.write(to: url)
        } catch HexFile.Failure.sizeChanged {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "The file is no longer as long as it was when its bytes were read.",
                NSLocalizedRecoverySuggestionErrorKey: "Something else has changed it. Use File ▸ Revert to Saved to read it again.",
            ])
        } catch HexFile.Failure.notWritten(let code) {
            throw CocoaError(code == ENOSPC ? .fileWriteOutOfSpace : .fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        if isRecoveryCopy {
            setxattr(url.path, Self.hexAttribute, "1", 1, 0, 0)
        } else {
            // (The bytes may come from a recovery copy, marks and all.)
            removexattr(url.path, Self.hexAttribute, 0)
        }
    }

    /// The file has the changes: they are part of it from here on.
    func hexSaved() {
        guard hex != nil, let fileURL, let new = try? HexFile(url: fileURL) else { return }
        becomeHex(new)
    }

    /// The attribute of a recovery copy that says it is of a file in hex.
    private static let hexAttribute = "se.hellsoft.kiri.hex"

    /// The file at `url` is a recovery copy of one that was changed in hex.
    /// Only Kiri's own copies are asked: a file from anywhere else says nothing.
    func isHexCopy(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            == RecoveryCopies.folder.standardizedFileURL.resolvingSymlinksInPath()
            && getxattr(url.path, Self.hexAttribute, nil, 0, 0, 0) > 0
    }
}

extension DocumentTab {
    /// The file shows as what it is again: its text where it was before.
    func hexClosed() {
        documentChangedKind()
        guard document.holdsText else { return }
        // (A language picked by hand stays.)
        if model.language == .plainText {
            model.language = document.detectedLanguage
            controller.setLanguage(model.language)
        }
        controller.restorePosition()
        openOnPreview()
        controller.focus()
    }
}
