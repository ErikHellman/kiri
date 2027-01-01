import AppKit
import KiriKit
import UniformTypeIdentifiers

/// What a window keeps of its tabs for the next launch, and how they come
/// back. Each tab is its file (as a bookmark, which finds it after a move)
/// and its recovery copy, if it has unsaved changes. With them go the
/// language and the text direction that the person chose, and for a document without a file where
/// they were in it (a file's place is in `FilePositions`). An untitled
/// document with nothing kept for it is not a record, nor is one that is
/// only passing through (`KiriDocument.isPassing`).
///
/// A launch shows each window with the tab that showed, which AppKit
/// brings back. The other tabs open after the first window is on screen,
/// one per turn of the run loop. Until then they wait here, and a window
/// that is recorded again has them too.
enum TabRestoration {
    typealias Record = [String: Any]

    static let key = "KiriTabs"
    static let folderKey = "KiriFolder"
    /// A split window's edge and sides: `fraction`, `besideIsLeft`, and
    /// `preview` for the selected tab's preview beside its text. (The tab
    /// beside is the record with `beside`.)
    static let splitKey = "KiriSplit"

    // MARK: Recording

    static func split(of tabs: WindowTabs) -> [String: Any]? {
        if let waiting = waiting.first(where: { $0.window?.tabs === tabs && $0.isBeside }) { return waiting.split }
        guard let beside = tabs.beside else { return nil }
        return ["fraction": tabs.splitFraction, "besideIsLeft": tabs.besideIsLeft, "preview": beside == .preview]
    }

    static func records(of tabs: WindowTabs) -> [Record] {
        let beside = tabs.besideTab
        var missing = waiting.filter { $0.window?.tabs === tabs }
        var records: [Record] = []
        for tab in tabs.list {
            // (The tabs that are not back yet, in their places.)
            if let index = tab.restoreIndex {
                records += missing.filter { $0.index < index }.map(\.record)
                missing.removeAll { $0.index < index }
            }
            if let record = record(of: tab, selected: tab === tabs.selectedTab, beside: tab === beside) { records.append(record) }
        }
        return records + missing.map(\.record)
    }

    private static func record(of tab: DocumentTab, selected: Bool, beside: Bool) -> Record? {
        let document = tab.document
        guard !document.isPassing else { return nil }
        var record: Record = ["selected": selected, "preview": tab.preview]
        if beside { record["beside"] = true }
        if let url = document.fileURL {
            record["file"] = document.fileBookmark
            record["path"] = url.path
        }
        if let remote = document.remote { record["remote"] = remote.location.url.absoluteString }
        if let copy = document.autosavedContentsFileURL {
            record["copy"] = copy.path
        } else if document.place == nil, !selected {
            return nil
        }
        if let language = tab.chosenLanguage { record["language"] = language.id }
        if document.holdsText || document.isLargeFile, tab.model.direction != .automatic { record["direction"] = tab.model.direction.rawValue }
        if document.place == nil, document.holdsText, let position = tab.controller.currentPosition() {
            record["position"] = try? JSONEncoder().encode(position)
        }
        return record
    }

    static func records(in coder: NSCoder) -> [Record]? {
        coder.decodeObject(of: [NSArray.self, NSDictionary.self, NSString.self, NSNumber.self, NSData.self], forKey: key) as? [Record]
    }

    // MARK: Coming back

    /// A window for the tabs in `state`, when AppKit has none because the
    /// file that showed is gone. An empty document holds the place of that
    /// file until its unsaved text, or another tab, is back. Nil when
    /// nothing else is left of the window.
    static func standIn(for state: NSCoder) -> DocumentNSWindow? {
        guard let records = records(in: state),
              records.contains(where: { record in
                  copy(record) != nil || remoteLocation(record) != nil || file(record).map { FileManager.default.fileExists(atPath: $0.path) } == true
              }) || state.containsValue(forKey: folderKey) else { return nil }
        let document = KiriDocument()
        document.fileType = UTType.plainText.identifier
        NSDocumentController.shared.addDocument(document)
        let window = DocumentWindow.makeWindow()
        window.tabs.insert(DocumentTab(document: document, arriving: false))
        whenDone.append { [weak window] in
            // (Not the last tab: a folder's window has an empty one.)
            if let window, document.isUntouched, window.tabs.list.count > 1 { document.close() }
        }
        return window
    }

    /// A tab that is not back yet.
    private final class Waiting {
        weak var window: DocumentNSWindow?
        /// Its place in the window's list, and that of the tab that shows.
        let index: Int, shown: Int
        let record: Record
        let split: [String: Any]?

        init(_ record: Record, at index: Int, shown: Int, in window: DocumentNSWindow, split: [String: Any]?) {
            self.record = record
            self.index = index
            self.shown = shown
            self.window = window
            self.split = split
        }

        var isBeside: Bool { split != nil && record["beside"] as? Bool == true }

        var copy: URL? { TabRestoration.copy(record) }
        var file: URL? { TabRestoration.file(record) }
    }

    private static var waiting: [Waiting] = []
    private static var isRunning = false
    /// A window is on screen (or none came in time): the others may open.
    private static var mayRun = false
    private static var whenDone: [() -> Void] = []
    /// How long the other tabs wait at most for the first window.
    private static let patience: TimeInterval = 1

    /// The copies of the tabs that are not back yet (`KeptCopies.keep`).
    static var waitingCopies: [KeptCopies.Entry] {
        waiting.compactMap { tab in tab.copy.map { KeptCopies.Entry(copy: $0, file: tab.file) } }
    }

    /// Runs `action` once every tab is back: now, if none is on its way.
    static func whenAllAreBack(_ action: @escaping () -> Void) {
        if waiting.isEmpty, !isRunning { action() } else { whenDone.append(action) }
    }

    /// An editor is on screen (`TabEditorSlot`).
    static func windowShown() {
        guard !mayRun else { return }
        mayRun = true
        run()
    }

    /// AppKit restored `window` with the document that showed in it: the
    /// other tabs in `records` come back around that, in their order. A
    /// split window shows its two sides again once the tab beside is back
    /// (and one side if it never comes).
    static func restore(_ records: [Record], in window: DocumentNSWindow, split: [String: Any]? = nil) {
        guard let shown = records.firstIndex(where: { $0["selected"] as? Bool == true }) else { return }
        restoreShown(records[shown], at: shown, in: window)
        if split?["preview"] as? Bool == true {
            // Once the tab knows its language.
            DispatchQueue.main.async {
                window.tabs.restorePreviewBeside(besideIsLeft: split?["besideIsLeft"] as? Bool ?? false,
                                                 fraction: split?["fraction"] as? Double ?? SplitLayout.defaultFraction)
            }
        }
        let others = records.enumerated().filter { $0.offset != shown }
            .map { Waiting($0.element, at: $0.offset, shown: shown, in: window, split: split) }
        guard !others.isEmpty else { return }
        waiting += others
        // (The other side of a split window is seen: it goes first.)
        waiting = waiting.filter(\.isBeside) + waiting.filter { !$0.isBeside }
        if mayRun { run() } else { DispatchQueue.main.asyncAfter(deadline: .now() + patience) { windowShown() } }
    }

    /// The tab that shows. AppKit brings back an empty document for a file
    /// on a host, and for one whose file is gone.
    private static func restoreShown(_ record: Record, at index: Int, in window: DocumentNSWindow) {
        guard let tab = window.tabs.selectedTab else { return }
        tab.restoreIndex = index
        if tab.document.isUntouched {
            if let copy = copy(record), KeptCopies.isOurs(copy), let document = KeptCopies.document(copy: copy, file: file(record)) {
                NSDocumentController.shared.addDocument(document)
                DocumentWindow.show(document, in: tab)
            } else if let remote = remoteLocation(record) {
                tab.document.becomeRemote(remote)
            }
        }
        finish(tab, record)
    }

    private static func run() {
        guard mayRun, !isRunning, !waiting.isEmpty else { return }
        isRunning = true
        DispatchQueue.main.async { openNext() }
    }

    private static func openNext() {
        guard let next = waiting.first else {
            isRunning = false
            let actions = whenDone
            whenDone = []
            for action in actions { action() }
            return
        }
        open(next) {
            waiting.removeAll { $0 === next }
            // (The keyboard and the pointer are answered in between.)
            DispatchQueue.main.async { openNext() }
        }
    }

    /// - Parameter done: called once, when the tab is there or can't be.
    private static func open(_ next: Waiting, then done: @escaping () -> Void) {
        let record = next.record, controller = NSDocumentController.shared
        guard let window = next.window, !window.closing else { done(); return }
        let copy = next.copy, file = next.file
        if copy == nil, let remote = remoteLocation(record) {
            // It comes back without a connection (`RemoteFile.connectIfIdle`).
            if let open = controller.document(for: remote.url) as? KiriDocument {
                put(open, next, in: window)
            } else {
                let document = KiriDocument(remote: remote)
                controller.addDocument(document)
                put(document, next, in: window)
            }
            done()
            return
        }
        guard let contents = copy ?? file, FileManager.default.fileExists(atPath: contents.path) else { done(); return }
        if let open = file.flatMap({ controller.document(for: $0) }) ?? controller.documents.first(where: { copy != nil && $0.autosavedContentsFileURL == copy }),
           let document = open as? KiriDocument {
            put(document, next, in: window)
            done()
            return
        }
        // Its file is gone: the unsaved text comes back all the same.
        if let copy, let file, !FileManager.default.fileExists(atPath: file.path) {
            if let document = KeptCopies.document(copy: copy, file: file) {
                controller.addDocument(document)
                put(document, next, in: window)
            }
            done()
            return
        }
        controller.reopenDocument(for: file, withContentsOf: contents, display: false) { document, _, _ in
            MainActor.assumeIsolated {
                if let document = document as? KiriDocument { put(document, next, in: window) }
                done()
            }
        }
    }

    /// The tab goes after those that are back from before it in the list.
    private static func put(_ document: KiriDocument, _ next: Waiting, in window: DocumentNSWindow) {
        guard !window.closing else { return }
        let existing = DocumentWindow.tab(of: document)
        // Opened by name in the meantime: it stays where the person has it.
        if document.wasAskedFor, existing != nil { return }
        let tab = existing ?? DocumentTab(document: document, arriving: false)
        tab.restoreIndex = next.index
        let position = window.tabs.list.filter { $0 !== tab && ($0.restoreIndex ?? next.shown) < next.index }.count
        window.tabs.insert(tab, at: position, select: false)
        if next.record["preview"] as? Bool == true { PreviewTabs.mark(tab) }
        if next.isBeside {
            window.tabs.restoreBeside(tab, besideIsLeft: next.split?["besideIsLeft"] as? Bool ?? false,
                                      fraction: next.split?["fraction"] as? Double ?? SplitLayout.defaultFraction)
        }
        finish(tab, next.record)
    }

    /// The language, the direction and the place in the text.
    private static func finish(_ tab: DocumentTab, _ record: Record) {
        if let language = (record["language"] as? String).flatMap(Language.with(id:)) { tab.choose(language) }
        if let direction = (record["direction"] as? String).flatMap(TextDirection.init(rawValue:)) { tab.controller.setDirection(direction) }
        if tab.document.place == nil, let data = record["position"] as? Data,
           let position = try? JSONDecoder().decode(FilePosition.self, from: data) {
            tab.controller.restore(position)
        }
    }

    // MARK: Reading a record

    private static func remoteLocation(_ record: Record) -> RemoteLocation? {
        (record["remote"] as? String).flatMap(URL.init(string:)).flatMap(RemoteLocation.init(url:))
    }

    private static func file(_ record: Record) -> URL? {
        var stale = false
        return (record["file"] as? Data).flatMap { try? URL(resolvingBookmarkData: $0, bookmarkDataIsStale: &stale) }
            ?? (record["path"] as? String).map { URL(fileURLWithPath: $0) }
    }

    /// Its recovery copy, if that is still there.
    private static func copy(_ record: Record) -> URL? {
        (record["copy"] as? String).map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }
}
