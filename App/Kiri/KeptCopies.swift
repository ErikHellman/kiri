import AppKit
import UniformTypeIdentifiers

/// Kiri's own list of the recovery copies that a quit kept.
///
/// AppKit remembers them too, with the windows, and brings them back. The
/// list is for when it doesn't: macOS lost or dropped the saved windows, or
/// it had recorded them before the copies were written. After a launch has
/// restored its windows, each copy on the list that no document has opens.
///
/// Every app keeps its copies in the same folder, so the list is believed
/// only about a copy that says it is this app's (`Stamp`).
enum KeptCopies {
    static let key = "KiriKeptCopies"

    /// What a recovery copy says of itself, in an extended attribute.
    struct Stamp: Codable, Equatable {
        /// The bundle identifier of the app that wrote it.
        var app: String
        /// The document's file as it was read or saved last: a file that
        /// is not so any more was changed by something else. Nil for a
        /// document without a file on this Mac.
        var modified: Double?
        /// Its size then, if that is known.
        var size: Int?

        private static let attribute = "se.hellsoft.kiri.copy"

        init(of file: URL?, modified: Date?) {
            app = Bundle.main.bundleIdentifier ?? ""
            guard let file, let modified else { return }
            self.modified = modified.timeIntervalSinceReferenceDate
            // (Changed on disk already: the size is another version's.)
            let now = Self.state(of: file)
            if now?.modified == self.modified { size = now?.size }
        }

        init?(on copy: URL) {
            var data = Data(count: 4 << 10)
            let count = data.withUnsafeMutableBytes { getxattr(copy.path, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
            guard count > 0, let stamp = try? JSONDecoder().decode(Stamp.self, from: data.prefix(count)) else { return nil }
            self = stamp
        }

        func put(on copy: URL) {
            guard let data = try? JSONEncoder().encode(self) else { return }
            _ = data.withUnsafeBytes { setxattr(copy.path, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
        }

        /// The date the document should have for `file`: nil when the file
        /// is as it was, else one that isn't the file's, so that Save asks
        /// before it writes over the other change.
        func dateIfChanged(_ file: URL) -> Date? {
            guard let modified, let now = Self.state(of: file) else { return nil }
            if now.modified != modified { return Date(timeIntervalSinceReferenceDate: modified) }
            if let size, now.size != size { return .distantPast }
            return nil
        }

        private static func state(of file: URL) -> (modified: Double, size: Int)? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let modified = attributes[.modificationDate] as? Date, let size = attributes[.size] as? Int else { return nil }
            return (modified.timeIntervalSinceReferenceDate, size)
        }
    }

    /// One line of the list.
    struct Entry: Equatable {
        var copy: URL
        /// The document's file, nil for one without a file on this Mac.
        var file: URL?
        /// Finds the file after a move.
        var bookmark: Data?

        init(copy: URL, file: URL? = nil) {
            self.copy = copy
            self.file = file
            bookmark = try? file?.bookmarkData()
        }

        init?(plist: Any) {
            guard let p = plist as? [String: Any], let copy = p["copy"] as? String else { return nil }
            self.copy = URL(fileURLWithPath: copy)
            file = (p["file"] as? String).map { URL(fileURLWithPath: $0) }
            bookmark = p["bookmark"] as? Data
        }

        var plist: [String: Any] {
            var p: [String: Any] = ["copy": copy.path]
            if let file { p["file"] = file.path }
            if let bookmark { p["bookmark"] = bookmark }
            return p
        }

        /// Where the file is now, or where it was.
        var place: URL? {
            var stale = false
            return bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: .withoutUI, bookmarkDataIsStale: &stale) } ?? file
        }
    }

    static var entries: [Entry] {
        get {
            #if DEBUG || KIRI_SELFTEST
            // (A test launch of Kiri itself never opens the person's text.)
            if SelfTest.isTestLaunch, SelfTest.isKiriItself { return forTests }
            #endif
            return (UserDefaults.standard.array(forKey: key) ?? []).compactMap(Entry.init(plist:))
        }
        set {
            #if DEBUG || KIRI_SELFTEST
            if SelfTest.isTestLaunch, SelfTest.isKiriItself { forTests = newValue; return }
            #endif
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(newValue.map(\.plist), forKey: key)
            }
        }
    }

    #if DEBUG || KIRI_SELFTEST
    private static var forTests: [Entry] = []
    #endif

    /// Kiri quits: the copies of `documents`, those of tabs that are not
    /// back yet, and what is still on the list from before.
    static func keep(_ documents: [KiriDocument]) {
        var list = documents.compactMap { document in
            document.autosavedContentsFileURL.map { Entry(copy: $0, file: document.fileURL) }
        }
        for entry in TabRestoration.waitingCopies + entries where !list.contains(where: { $0.copy.path == entry.copy.path }) {
            if mayBeOurs(entry.copy) { list.append(entry) }
        }
        entries = list
    }

    /// `copy` is there, where recovery copies are, and written by this app.
    static func isOurs(_ copy: URL) -> Bool {
        RecoveryCopies.holds(copy) && Stamp(on: copy)?.app == Bundle.main.bundleIdentifier
    }

    /// The same for a copy on the list that can't be read now, and so
    /// can't say whose it is. It stays on the list, and is not opened.
    private static func mayBeOurs(_ copy: URL) -> Bool {
        if isOurs(copy) { return true }
        let files = FileManager.default
        return RecoveryCopies.holds(copy) && files.fileExists(atPath: copy.path) && !files.isReadableFile(atPath: copy.path)
    }

    /// The windows are back: opens what they are missing, one try each. A
    /// copy that can't be opened stays on the list, for the next launch.
    static func reopen() {
        let list = entries
        guard !list.isEmpty else { return }
        for entry in list where isOurs(entry.copy) && !isOpen(entry.copy) { open(entry) }
        entries = list.filter { mayBeOurs($0.copy) && !isOpen($0.copy) }
    }

    // MARK: Copies that can't be opened

    /// `copy` could not be opened, and AppKit is about to delete it: the
    /// text would be gone for good, when it may be readable the next time.
    /// It goes on the list, and has another name until `putBack`. (macOS
    /// permits no second link to a file in this folder.)
    static func hold(_ copy: URL, file: URL?) -> URL? {
        guard mayBeOurs(copy) else { return nil }
        if !entries.contains(where: { $0.copy.path == copy.path }) { entries.append(Entry(copy: copy, file: file == copy ? nil : file)) }
        let spare = RecoveryCopies.newURL(for: copy)
        do { try FileManager.default.moveItem(at: copy, to: spare) } catch { return nil }
        return spare
    }

    /// AppKit is done: the copy has its own name again.
    static func putBack(_ spare: URL, at copy: URL) {
        try? FileManager.default.moveItem(at: spare, to: copy)
    }

    // MARK: Opening

    private static func isOpen(_ copy: URL) -> Bool {
        let path = copy.standardizedFileURL.resolvingSymlinksInPath().path
        return NSDocumentController.shared.documents.contains {
            $0.autosavedContentsFileURL?.standardizedFileURL.resolvingSymlinksInPath().path == path
        }
    }

    /// Opens a copy in a tab: in the tab that shows its file as it was
    /// saved, or in place of an empty document, or in one of its own.
    private static func open(_ entry: Entry) {
        let controller = NSDocumentController.shared
        let saved = entry.place.flatMap { controller.document(for: $0) as? KiriDocument }
        // (The file is open with other changes: neither goes. This text
        // comes back as a document without a file.)
        let file = saved?.isDocumentEdited == true ? nil : entry.place
        guard let document = document(copy: entry.copy, file: file) else { return }
        controller.addDocument(document)
        let tabs = DocumentWindow.all.flatMap(\.tabs.list)
        if let tab = tabs.first(where: { $0.document === saved }) ?? tabs.first(where: { $0.document.isUntouched }),
           DocumentWindow.show(document, in: tab) { return }
        if let window = DocumentWindow.front ?? DocumentWindow.all.first {
            window.tabs.insert(DocumentTab(document: document, arriving: false), at: window.tabs.list.count, select: false)
        } else {
            document.makeWindowControllers()
            document.showWindows()
        }
    }

    /// The document that `copy` is of, with its unsaved text.
    /// - Parameter file: its file, which may be gone. Save makes it again.
    static func document(copy: URL, file: URL?) -> KiriDocument? {
        let type = (try? NSDocumentController.shared.typeForContents(of: copy)) ?? UTType.plainText.identifier
        guard let document = try? KiriDocument(for: file, withContentsOf: copy, ofType: type) else { return nil }
        document.cameBack(from: copy)
        return document
    }
}

extension KiriDocument {
    /// Says on a recovery copy that was just written whose it is, and which
    /// version of the file its changes are to.
    func stampRecoveryCopy(_ copy: URL) {
        KeptCopies.Stamp(of: fileURL, modified: fileModificationDate).put(on: copy)
    }

    /// The document was read from its recovery copy. AppKit takes the file
    /// for the version it was read from, whatever was done to it since; the
    /// copy knows better, and AppKit's question at the next Save follows.
    func cameBack(from copy: URL) {
        guard let fileURL, let date = KeptCopies.Stamp(on: copy)?.dateIfChanged(fileURL) else { return }
        fileModificationDate = date
    }

    /// An empty document without a file, as Kiri starts with.
    var isUntouched: Bool {
        place == nil && !isDocumentEdited && autosavedContentsFileURL == nil && holdsText && text.isEmpty
    }
}
