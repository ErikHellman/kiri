#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import UniformTypeIdentifiers

/// `-KiriClosedFilesTest YES`: a file that closes leaves the memory, with
/// its text: closed with its tab's close button, replaced in the preview
/// tab, or closed with its window. The test holds the documents weakly, and
/// a function of its own opens each one, so that the test keeps none.
extension SelfTest {
    private static var closedFilesStarted = false

    static func closedFilesFlags() -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriClosedFilesTest") else { return false }
        guard !closedFilesStarted else { return true }
        closedFilesStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            Task { @MainActor in
                let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-closed-files-test-\(getpid())")
                    .resolvingSymlinksInPath()
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                await closedTabs(folder)
                await closedPreviews(folder)
                await closedWindow(folder)
                try? FileManager.default.removeItem(at: folder)
                reportStayedInTheBackground()
                print("SELFTEST DONE closed files")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    /// An open file, held weakly.
    private struct OpenFile {
        let name: String
        weak var document: KiriDocument?
        weak var storage: NSTextStorage?
        var isGone: Bool { document == nil && storage == nil }
    }

    private static func closedFile(_ name: String, in folder: URL) -> URL {
        let url = folder.appendingPathComponent(name)
        let lines = 1...(url.pathExtension == "json" ? 500 : 2000)
        let text = switch url.pathExtension {
        case "csv": lines.map { "\($0),name \($0),\($0 * 7)" }.joined(separator: "\n")
        case "json": "{\n" + lines.map { "  \"bee \($0)\": {\n    \"flowers\": \($0)\n  }" }.joined(separator: ",\n") + "\n}"
        case "md": lines.map { $0 % 20 == 1 ? "# Part \($0)\n" : "Some *words* of line \($0).\n" }.joined(separator: "\n")
        default: lines.map { "line \($0) of \(name)" }.joined(separator: "\n")
        }
        if url.pathExtension == "png" {
            _ = writeImage(to: url, type: .png, frames: [.systemRed])
        } else {
            try? Data((text + "\n").utf8).write(to: url)
        }
        return url
    }

    /// Opens the file `name` in a tab, and does `then` with it.
    private static func openForClosing(_ name: String, in folder: URL, then: (DocumentTab) async -> Void = { _ in }) async -> OpenFile {
        let url = closedFile(name, in: folder)
        let document: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        for _ in 0..<100 where document.flatMap({ DocumentWindow.tab(of: $0) })?.window == nil { await settle(20) }
        guard let document, let tab = DocumentWindow.tab(of: document) else {
            report(false, "\(name) opens")
            return OpenFile(name: name)
        }
        await settle(300)
        await then(tab)
        return OpenFile(name: name, document: document, storage: tab.container.textView.textStorage)
    }

    /// Whether `files` have left the memory, and which have not.
    private static func reportGone(_ files: [OpenFile], _ what: String, in folder: URL) async {
        // macOS keeps the views that showed last, until others take their place.
        let last = await openForClosing("last.txt", in: folder)
        closeTab(of: last.document)
        for _ in 0..<200 where !files.allSatisfy(\.isGone) { await settle(100) }
        for file in files {
            let kept = [file.document == nil ? nil : "the document", file.storage == nil ? nil : "the text of the editor"].compactMap { $0 }
            report(kept.isEmpty, "\(what): \(file.name) leaves the memory\(kept.isEmpty ? "" : " (kept: \(kept.joined(separator: ", ")))")")
        }
    }

    private static func closedTabs(_ folder: URL) async {
        var files: [OpenFile] = []
        files.append(await openForClosing("plain.txt", in: folder))
        files.append(await openForClosing("edited.txt", in: folder) { tab in
            tab.container.textView.insertText("typed ", replacementRange: NSRange(location: 0, length: 0))
            await settle(100)
            let observer = SaveObserver()
            let saved: Bool = await withCheckedContinuation { done in observer.save(tab.document) { done.resume(returning: $0) } }
            withExtendedLifetime(observer) {}
            report(saved && !tab.document.isDocumentEdited, "the edited file is saved")
        })
        for name in ["page.md", "site.html", "table.csv"] {
            files.append(await openForClosing(name, in: folder) { tab in
                tab.setTextPreview(true)
                for _ in 0..<100 where tab.textPreview?.isReady != true { await settle(50) }
                report(tab.showsTextPreview && tab.textPreview?.isReady == true, "the preview of \(name) shows")
            })
        }
        files.append(await openForClosing("folded.json", in: folder) { tab in
            for _ in 0..<100 where tab.controller.folding?.regions.isEmpty != false { await settle(20) }
            tab.controller.folding?.foldAll()
            await settle(200)
            report(tab.controller.folding?.folded.hidden.count == 500, "a file is folded")
        })
        files.append(await openForClosing("picture.png", in: folder))
        files.append(await openForClosing("bytes.txt", in: folder) { tab in
            tab.document.setHex(true)
            await settle(200)
            report(tab.hexViewer != nil, "a file shows in hex")
        })
        report(files.allSatisfy { $0.document != nil }, "the files are in memory while they are open")
        for file in files {
            closeTab(of: file.document)
            await settle(50)
        }
        await reportGone(files, "a closed tab", in: folder)
    }

    /// The document that shows for `url`, once it does.
    private static func shownForClosing(_ url: URL) async -> OpenFile {
        for _ in 0..<100 where NSDocumentController.shared.document(for: url).flatMap({ DocumentWindow.tab(of: $0) }) == nil { await settle(20) }
        await settle(300)
        let document = NSDocumentController.shared.document(for: url) as? KiriDocument
        // (The editor is the tab's, and stays with it.)
        return OpenFile(name: url.lastPathComponent, document: document)
    }

    private static func closedPreviews(_ folder: URL) async {
        guard let window = DocumentWindow.all.first else { return report(false, "a window for the preview tab") }
        var files: [OpenFile] = []
        for name in ["one.txt", "two.txt", "three.png", "four.txt"] {
            SidebarOpen.open(closedFile(name, in: folder), keep: false, from: window)
            files.append(await shownForClosing(folder.appendingPathComponent(name)))
        }
        report(files.last?.document != nil && NSDocumentController.shared.documents.filter { files.map(\.name).contains($0.displayName) }.count == 1,
               "the preview tab shows one file after another")
        await reportGone(files.dropLast(), "the preview tab", in: folder)
        closeTab(of: files.last?.document)
    }

    private static func closedWindow(_ folder: URL) async {
        let files = await openAndCloseWindow(folder)
        await reportGone(files, "a closed window", in: folder)
    }

    /// Two files in a window of their own, which closes. (A function of its
    /// own: a closed window still has its last tab, and in a Debug build a
    /// local holds the window until its function ends.)
    private static func openAndCloseWindow(_ folder: URL) async -> [OpenFile] {
        var files: [OpenFile] = []
        let window = DocumentWindow.makeWindow()
        for name in ["left.txt", "right.txt"] {
            WindowPlacement.next = .init(host: window)
            files.append(await openForClosing(name, in: folder))
        }
        report(window.tabs.list.count == 2, "a window of its own has two files")
        window.performClose(nil)
        return files
    }
}
#endif
