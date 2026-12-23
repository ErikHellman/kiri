#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

extension SelfTest {
    /// The symbols of a program (`ProgramViewer`): Kiri's own library lists
    /// its functions with readable names, which filter, sort and copy; a
    /// symbol shows at its place in hex, and the way back finds the list as
    /// it was; `/bin/ls` has a program for each processor. `-KiriProgramTest
    /// YES` runs these.
    static func programStage() async {
        ProgramView.board = NSPasteboard.withUniqueName()
        let app = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
        let library = app.appendingPathComponent("Kiri.debug.dylib")
        let own = FileManager.default.fileExists(atPath: library.path) ? library : app.appendingPathComponent("Kiri")
        guard let document = await openProgram(own), let tab = DocumentWindow.tab(of: document), let viewer = tab.mediaViewer?.program else {
            report(false, "a program opens in the list of its symbols"); return
        }
        await untilShown(viewer)
        let model = viewer.model, view = viewer.programView
        report(viewer.view.window != nil && document.isReadOnly && document.isProgram, "a program shows its symbols, read-only")
        report(model.image?.libraries.isEmpty == false && model.rows.count == model.list?.symbols.count && model.rows.count > 1000,
               "with the libraries it needs and all its symbols (\(model.rows.count))")
        report(tab.model.mediaStatus?.text.contains("symbols") == true, "the status bar counts them (\(tab.model.mediaStatus?.text ?? "-"))")

        // Readable names, filtered as they are typed.
        model.filter.text = "programstage"
        await untilShown(viewer)
        let names = model.rows.prefix(50).compactMap { model.list?.names[Int($0)] }
        report(!names.isEmpty && names.allSatisfy { $0.lowercased().contains("programstage") } && names.contains { $0.contains("Kiri.SelfTest.programStage() async -> ()") },
               "a filter finds a function by its readable name (\(names.count) found)")
        model.filter = SymbolList.Filter(scope: .imported)
        await untilShown(viewer)
        report(!model.rows.isEmpty && model.rows.allSatisfy { model.list?.symbols[Int($0)].scope == .imported }, "only imported ones show (\(model.rows.count))")
        model.filter = SymbolList.Filter(scope: .internal)
        model.sort = SymbolList.Sort(column: .address)
        await untilShown(viewer)
        let places = model.rows.prefix(500).compactMap { model.list?.symbols[Int($0)].address }
        report(places.count > 100 && places == places.sorted(), "they sort by address")

        // ⌘F goes to the filter, and what is selected is copied.
        if let window = tab.window { FrontEditor.shared.selfTestMain(window) }
        EditAction.find(.show)
        await settle(200)
        report(view.window?.firstResponder is NSTextView, "⌘F goes to the filter (\(view.window?.firstResponder.map { "\(type(of: $0))" } ?? "-"))")
        view.table.selectRowIndexes([3], byExtendingSelection: false)
        view.table.copy(nil)
        let row = Int(model.rows[3])
        report(ProgramView.board.string(forType: .string) == model.list?.names[row], "⌘C copies a symbol's name")

        // To its place in hex, and back to the list as it was.
        guard let symbol = view.selected, let place = symbol.fileOffset else { report(false, "a symbol with a place in the file"); return }
        view.showInHex(row: 3)
        await settle(400)
        report(document.hex != nil && tab.hexViewer?.view.caret == place && document.isProgram, "a symbol shows at its place in hex (\(place))")
        document.setHex(false)
        await settle(200)
        if let again = tab.mediaViewer?.program {
            await untilShown(again)
            report(again.model.filter.scope == .internal && again.model.sort.column == .address && again.programView.selected?.name == symbol.name,
                   "back in the list, it is as it was")
        } else {
            report(false, "back from hex to the list")
        }
        document.close()

        // One for each processor.
        guard let ls = await openProgram(URL(fileURLWithPath: "/bin/ls")), let lsViewer = DocumentWindow.tab(of: ls)?.mediaViewer?.program else {
            report(false, "a program of macOS opens"); return
        }
        await untilShown(lsViewer)
        let first = lsViewer.model.architecture
        report(lsViewer.model.architectures.count > 1 && lsViewer.model.note != nil, "a universal program lists its processors, and says what was taken out")
        if let other = lsViewer.model.architectures.firstIndex(where: { $0 != first }) {
            lsViewer.model.choose?(other)
            await settle(500)
            report(lsViewer.model.index == other && lsViewer.model.image?.architecture == lsViewer.model.architectures[other], "and shows another one")
        }
        ls.close()

        // Not a program after all: it says so, and offers hex.
        let broken = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-broken-\(UUID().uuidString).so")
        try? Data([0x7F, 0x45, 0x4C, 0x46, 2, 1, 1, 0, 0, 0]).write(to: broken)
        defer { try? FileManager.default.removeItem(at: broken) }
        if let document = await openProgram(broken), let viewer = DocumentWindow.tab(of: document)?.mediaViewer?.program {
            await settle(300)
            var failed = false
            if case .failed = viewer.model.state { failed = true }
            report(failed, "a damaged program says so")
            viewer.showInHex?(0)
            await settle(200)
            report(document.hex?.size == 10, "and still shows in hex")
            document.close()
        } else {
            report(false, "a damaged program opens")
        }
        await settle(100)
    }

    private static func openProgram(_ url: URL) async -> KiriDocument? {
        await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
    }

    private static func untilShown(_ viewer: ProgramViewer) async {
        for _ in 0..<200 where viewer.model.list == nil || viewer.model.isFiltering { await settle(50) }
    }
}
#endif
