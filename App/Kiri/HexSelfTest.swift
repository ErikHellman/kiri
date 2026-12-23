#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

extension SelfTest {
    /// Screenshot helper: `-KiriHexSelect <from>:<to>`, `-KiriFind <word>`
    /// and `-KiriHexType <digits>` on a file that opens in hex; with
    /// `-KiriHex YES` any other file is put in hex first.
    static func hexShown(_ tab: DocumentTab) {
        let defaults = UserDefaults.standard
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let view = tab.hexViewer?.view else { return }
            if let digits = defaults.string(forKey: "KiriHexType") {
                HexAnswer.enableEditing = true
                tab.document.enableHexEditing()
                view.insertText(digits)
            }
            if let ends = defaults.string(forKey: "KiriHexSelect")?.split(separator: ":").compactMap({ Int($0) }), ends.count == 2 {
                view.select(ends[0]..<ends[1])
            }
            if let query = defaults.string(forKey: "KiriFind") {
                tab.model.find.board = NSPasteboard.withUniqueName()
                tab.model.find.show()
                tab.model.find.query = query
            }
        }
    }

    /// The hex view (`HexView`): a file that is no text opens in it, any
    /// other file goes there and back; bytes are read-only until the person
    /// agrees; typed and pasted bytes overwrite, are undone, found and
    /// saved without the file ever being half written; and a recovery copy
    /// comes back in hex. `-KiriHexTest YES` runs these.
    static func hexStage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-hex-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        HexView.board = NSPasteboard.withUniqueName()
        HexAnswer.said = nil

        await hexOpening(in: folder)
        await hexEditing(in: folder)
        await hexSwitching(in: folder)
        await hexRecovery(in: folder)
    }

    private static func file(_ name: String, _ bytes: [UInt8], in folder: URL) -> URL {
        let url = folder.appendingPathComponent(name)
        try? Data(bytes).write(to: url)
        return url
    }

    private static func open(_ url: URL) async -> KiriDocument? {
        let document: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        await settle(250)
        return document
    }

    private static func save(_ document: KiriDocument) async -> Bool {
        let observer = SaveObserver()
        let saved: Bool = await withCheckedContinuation { done in observer.save(document) { done.resume(returning: $0) } }
        withExtendedLifetime(observer) {}
        await settle(100)
        return saved
    }

    private static func bytes(_ url: URL) -> [UInt8] { (try? Data(contentsOf: url)).map(Array.init) ?? [] }

    /// Bytes that are no text, 300 rows of them, with a word in them.
    private static var sample: [UInt8] {
        var bytes = (0..<4800).map { UInt8(truncatingIfNeeded: $0 &* 7) }
        bytes.replaceSubrange(4000..<4004, with: Array("Kiri".utf8))
        bytes.replaceSubrange(100..<104, with: Array("KIRI".utf8))
        return bytes
    }

    /// Opening, reading, finding and going to an offset.
    private static func hexOpening(in folder: URL) async {
        let url = file("data.bin", sample, in: folder)
        guard let document = await open(url), let tab = DocumentWindow.tab(of: document), let view = tab.hexViewer?.view else {
            report(false, "a file that is no text opens in hex"); return
        }
        let model = tab.model, find = model.find
        report(view.window != nil && tab.container.superview == nil && document.isReadOnly && !document.isDocumentEdited && document.hexOnly,
               "a file that is no text opens in hex, read-only")
        report(model.hexStatus == HexStatus(offset: 0, selected: 0, size: 4800, isEditing: false), "the status bar says where it is (\(model.hexStatus?.position ?? "-"))")
        document.setHex(false)
        report(document.hex != nil, "it has no other view to go to")

        // Reading: the keys, and what is copied.
        view.moveRight(nil); view.moveDown(nil)
        report(view.caret == view.row.bytes + 1, "the arrows go by a byte and by a row (\(view.caret))")
        view.select(100..<104)
        view.copyAsText(nil)
        let text = HexView.board.string(forType: .string)
        view.copy(nil)
        report(text == "KIRI" && HexView.board.string(forType: .string) == "4B 49 52 49", "bytes are copied as text and in hex")
        view.insertText("F")
        report(!document.isDocumentEdited && view.file.bytes(100..<101) == [0x4B], "typing does nothing before editing is enabled")

        // Find: text in either case, then bytes.
        find.board = NSPasteboard.withUniqueName()
        view.moveToBeginningOfDocument(nil)
        find.show()
        find.query = "kiri"
        for _ in 0..<100 where find.isSearching { await settle(20) }
        report(find.label == "1 of 2" && view.caret == 100, "find finds text in the bytes (\(find.label), \(view.caret))")
        find.step(forward: true)
        report(view.caret == 4000 && find.label == "2 of 2", "and goes to the next match (\(view.caret))")
        find.queryIsBytes = true
        find.query = "4b 69"
        for _ in 0..<100 where find.isSearching { await settle(20) }
        report(find.label == "1 of 1" || find.label == "1 match", "find finds bytes written in hex (\(find.label))")
        find.query = "4b xx"
        await settle(100)
        report(find.label == "Not hex", "and says when they aren't (\(find.label))")
        find.close()
        report(view.window?.firstResponder === view, "the keyboard goes back to the bytes")

        // Go to Offset, in hex and in decimal; Escape goes back.
        let before = view.caret
        model.goToLine.open()
        model.palette.text = ":0x100"
        report(model.palette.lineStatus?.text == "Go to offset 0x100 (256)", "Go to Offset takes hex (\(model.palette.lineStatus?.text ?? "-"))")
        model.palette.cancel()
        report(view.caret == before, "Escape goes back to where it was")
        model.goToLine.open()
        model.palette.text = ":256"
        model.palette.commit()
        report(view.caret == 256, "Return goes to the offset (\(view.caret))")
        model.goToLine.open()
        model.palette.text = ":4800"
        report(model.palette.lineStatus?.isProblem == true, "an offset past the end is refused")
        model.palette.cancel()

        // Something else changes the file: the bytes follow.
        try? Data([1, 0, 2]).write(to: url)
        document.presentedItemDidChange()
        await settle(300)
        report(view.file.size == 3 && model.hexStatus?.size == 3 && view.caret <= 2, "a change on disk shows (\(view.file.size))")
        document.close()
        await settle(100)
    }

    /// Changing bytes: typed, pasted, undone and saved.
    private static func hexEditing(in folder: URL) async {
        let original = sample
        let url = file("edit.bin", original, in: folder)
        guard let document = await open(url), let tab = DocumentWindow.tab(of: document), let view = tab.hexViewer?.view,
              let undo = document.undoManager else { report(false, "a file to edit in hex"); return }
        HexAnswer.enableEditing = false
        document.enableHexEditing()
        report(!document.canEditHex && document.isReadOnly, "Cancel on the warning keeps the bytes read-only")
        HexAnswer.enableEditing = true
        document.enableHexEditing()
        report(document.canEditHex && tab.model.hexStatus?.isEditing == true, "the warning lets the bytes be changed")

        view.select(16..<16)
        view.insertText("A"); view.insertText("b"); view.insertText("0"); view.insertText("1")
        await settle(50)
        report(view.file.bytes(16..<18) == [0xAB, 0x01] && view.caret == 18 && document.isDocumentEdited, "digits overwrite bytes")
        report(view.file.changes(in: 0..<100).count == 2 && bytes(url) == original, "changed bytes are marked, and the file isn't touched")
        undo.undo()
        await settle(50)
        report(view.file.bytes(0..<4800) == original && !document.isDocumentEdited, "one Undo takes back what was typed")
        undo.redo()
        await settle(50)
        report(view.file.bytes(16..<18) == [0xAB, 0x01] && document.isDocumentEdited, "Redo puts it back")

        // The text column, and past what is there.
        view.insertTab(nil)
        view.select(4798..<4798)
        view.insertText("é")
        report(Array(view.file.bytes(4798..<4800)) == Array("é".utf8), "text goes in as UTF-8")
        view.insertText("xy")
        report(view.file.size == 4800 && view.file.bytes(4798..<4800) == Array("é".utf8), "and the file never gets longer")
        view.insertTab(nil)

        // Paste: bytes in hex, all of them or none.
        HexView.board.clearContents()
        HexView.board.setString("DE AD BE EF", forType: .string)
        view.select(32..<32)
        view.paste(nil)
        report(view.file.bytes(32..<36) == [0xDE, 0xAD, 0xBE, 0xEF], "bytes in hex are pasted")
        view.select(4797..<4797)
        HexAnswer.said = nil
        view.paste(nil)
        report(HexAnswer.said != nil && view.file.bytes(4797..<4798) == [original[4797]], "a paste that doesn't fit changes nothing, and says so")
        await settle(50)

        // Saved: the file has the changes, and is another file (it was
        // swapped in whole, not written over).
        let expected = view.file.bytes(0..<4800)
        let inode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        let saved = await save(document)
        let after = try? FileManager.default.attributesOfItem(atPath: url.path)
        report(saved && bytes(url) == expected && !document.isDocumentEdited, "Save writes the bytes (\(saved))")
        report(after?[.systemFileNumber] as? Int != inode, "in one step, never half of them")
        report(after?[.posixPermissions] as? Int == 0o755, "a program stays one that can run (\(String(after?[.posixPermissions] as? Int ?? 0, radix: 8)))")
        report(view.file.changes(in: 0..<4800).isEmpty, "nothing is marked as changed after a save")
        view.select(0..<0)
        view.insertText("77")
        await settle(50)
        report(document.isDocumentEdited, "typing after a save is a change again")
        undo.undo(); undo.undo()
        await settle(50)
        report(view.file.bytes(32..<36) == Array(original[32..<36]) && document.isDocumentEdited, "Undo goes back past the save")

        // Revert reads the file again.
        if let type = document.fileType { try? document.revert(toContentsOf: url, ofType: type) }
        await settle(50)
        report(view.file.bytes(0..<4800) == expected && !document.isDocumentEdited && document.canEditHex, "Revert goes back to the file")

        // The file got longer under unsaved changes: Save refuses to write.
        view.insertText("99")
        await settle(50)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data([1, 2, 3]))
            try? handle.close()
        }
        let refused = (try? view.file.write(to: folder.appendingPathComponent("copy.bin"))) == nil
        report(refused, "changes don't go into a file of another length")
        document.updateChangeCount(.changeCleared)
        document.close()
        await settle(100)
    }

    /// From text to hex and back, and from a picture.
    private static func hexSwitching(in folder: URL) async {
        let url = file("notes.md", Array("# Title\n\nSome text\n".utf8), in: folder)
        guard let document = await open(url), let tab = DocumentWindow.tab(of: document), let textView = tab.controller.textView else {
            report(false, "a text file opens"); return
        }
        report(document.hex == nil && document.holdsText && document.canShowHex, "a text file opens as text")
        textView.setSelectedRange(NSRange(location: 9, length: 0))
        textView.insertText("New ", replacementRange: textView.selectedRange())
        await settle(50)
        HexAnswer.saveFirst = false
        document.setHex(true)
        report(document.hex == nil && document.isDocumentEdited, "Cancel on the question about unsaved text stays in the text")
        HexAnswer.saveFirst = true
        document.setHex(true)
        await settle(300)
        guard let view = tab.hexViewer?.view else { report(false, "a text file shows in hex"); return }
        report(view.window != nil && bytes(url) == Array("# Title\n\nNew Some text\n".utf8) && view.file.size == 23 && !document.isDocumentEdited,
               "a text file is saved and shows in hex")
        tab.controller.shiftLines(right: true)
        tab.controller.toggleComment()
        await settle(50)
        report(!document.isDocumentEdited && document.text.isEmpty, "commands for text do nothing in hex")
        HexAnswer.enableEditing = true
        document.enableHexEditing()
        view.insertTab(nil)
        view.select(2..<2)
        view.insertText("t")
        await settle(50)
        document.setHex(false)
        await settle(300)
        report(document.hex == nil && document.text == "# title\n\nNew Some text\n" && tab.hexViewer == nil && textView.window != nil
               && !document.isDocumentEdited, "going back saves, and shows the text with the change (\(document.text.prefix(8)))")
        report(textView.selectedRange().location == 13 && tab.model.language.id == "markdown", "at the caret's place, in its language (\(textView.selectedRange().location), \(tab.model.language.id))")
        textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        await settle(50)
        report(document.isDocumentEdited && !document.isReadOnly, "and the text can be edited again")
        document.updateChangeCount(.changeCleared)
        document.close()

        // Text that is none any more after a change, until it is mended.
        let text = file("plain.txt", Array("plain".utf8), in: folder)
        guard let plain = await open(text), let plainTab = DocumentWindow.tab(of: plain) else { report(false, "a text file opens"); return }
        plain.setHex(true)
        plain.enableHexEditing()
        plainTab.hexViewer?.view.insertText("00")
        await settle(50)
        HexAnswer.said = nil
        plain.setHex(false)
        await settle(300)
        report(plain.hex != nil && HexAnswer.said != nil && plain.canEditHex && plainTab.hexViewer?.view.window != nil,
               "a file that is no text any more stays in hex, and it says why")
        plainTab.hexViewer?.view.select(0..<0)
        plainTab.hexViewer?.view.insertText("50")
        await settle(50)
        plain.setHex(false)
        await settle(300)
        report(plain.hex == nil && plain.text == "Plain" && plainTab.container.window != nil, "mended, it shows as text again (\(plain.text))")
        plain.close()

        // A picture.
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let png = file("dot.png", picture?.representation(using: .png, properties: [:]).map(Array.init) ?? [], in: folder)
        guard let image = await open(png), let imageTab = DocumentWindow.tab(of: image) else { report(false, "a picture opens"); return }
        image.setHex(true)
        await settle(150)
        report(imageTab.hexViewer?.view.window != nil && imageTab.mediaViewer == nil && imageTab.model.mediaStatus == nil, "a picture shows in hex")
        image.setHex(false)
        await settle(300)
        report(image.hex == nil && image.media != nil && imageTab.mediaViewer?.view.window != nil, "and as a picture again")
        image.close()
        await settle(100)
    }

    /// The recovery copy: it has the changes, and opens in hex.
    private static func hexRecovery(in folder: URL) async {
        let url = file("crash.dat", sample, in: folder)
        guard let document = await open(url), let view = DocumentWindow.tab(of: document)?.hexViewer?.view else {
            report(false, "a file for the recovery copy"); return
        }
        document.enableHexEditing()
        view.insertText("FF")
        await settle(50)
        let failed: Error? = await withCheckedContinuation { done in
            document.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
        }
        guard failed == nil, let copy = document.autosavedContentsFileURL else { report(false, "changed bytes have a recovery copy"); return }
        report(bytes(copy).first == 0xFF && bytes(url).first == 0, "changed bytes have a recovery copy, and the file isn't touched")
        view.insertText("EE")
        await settle(50)
        report(document.hasUnautosavedChanges, "what is typed after it is a change too")
        // As AppKit opens it after a crash.
        let again = file("again.dat", bytes(copy), in: RecoveryCopies.folder)
        _ = copy.withUnsafeFileSystemRepresentation { from in
            again.withUnsafeFileSystemRepresentation { to in copyfile(from, to, nil, copyfile_flags_t(COPYFILE_XATTR)) }
        }
        let back = try? KiriDocument(for: url, withContentsOf: again, ofType: document.fileType ?? "public.data")
        report(back?.canEditHex == true && back?.hex?.bytes(0..<1) == [0xFF] && back?.isDocumentEdited == true, "it comes back in hex, with its changes unsaved")
        try? FileManager.default.removeItem(at: again)
        document.updateChangeCount(.changeCleared)
        back?.updateChangeCount(.changeCleared)
        back?.close()
        document.close()
        await settle(100)
    }
}
#endif
