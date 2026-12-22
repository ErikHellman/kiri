import AppKit
import KiriKit
import SwiftUI

/// The folders that were open in the sidebar open again when their folder
/// does (`ExpandedFolderStore`), also after a relaunch. One for each folder
/// session.
///
/// Nothing here makes the window wait. For a folder on this Mac, the saved
/// list and the folders in it are read off the main thread once the sidebar
/// has been drawn, and all open in one change. For a folder on a host, they
/// are read once the folder itself has been, a few at a time, and each opens
/// when its rows are there.
///
/// What the person opens or closes meanwhile stays as they left it.
///
/// Settings ▸ Editor ▸ Reopen subfolders turns it off
/// (`Prefs.reopenSubfoldersKey`): then nothing opens by itself, and Kiri
/// keeps no list of what was open.
final class FolderExpansion {
    private enum State {
        /// Nothing has shown yet: the sidebar, or a host's answer. What is
        /// saved is not this window's to change.
        case new
        /// The saved list is being read.
        case loading
        case loaded
    }

    /// (It owns this. Work under way holds on to it, too: its window can
    /// close meanwhile.)
    private unowned let session: FolderSession
    private var state = State.new
    /// The folders that were open the last time and are not open yet, by
    /// their paths from the session's folder. They are saved with the open
    /// ones, so what can't open today can another time.
    private(set) var pending: Set<String> = []
    /// Opened or closed by the person before the saved list was here.
    private var touched: Set<String> = []
    /// Pending folders that could not be read. They stay closed until the
    /// person opens them, and are not asked for again.
    private var refused: Set<String> = []
    /// Folders of a host that are being read to open.
    private var reading: Set<String> = []
    /// The host is out of reach, or the person said no to its question:
    /// nothing is asked for until some other folder has been read.
    private var isPaused = false
    /// Folders of this Mac are being read to open.
    private var isReading = false
    /// What changed on disk meanwhile, in folders the tree has not read.
    private var held: [(folders: [String]?, root: String)] = []
    /// The person opened or closed something since the last save.
    private var isDirty = false
    /// The saved list was used, which counts for how long it is kept.
    private var isUsed = false
    private var saveRequest = 0
    private var isClosed = false

    /// Reads of a host at a time.
    static let mostReads = 8
    /// How long after the last change the open folders are saved.
    private static let saveDelay = 1.0

    init(session: FolderSession) { self.session = session }

    static var enabled: Bool { UserDefaults.standard.object(forKey: Prefs.reopenSubfoldersKey) as? Bool ?? true }

    /// The switch in Settings. Off forgets what was saved, of every folder.
    /// The windows that are open stay as they are: with it on again, what
    /// is open in them is saved, and nothing opens by itself.
    static func turn(on: Bool) {
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.reopenSubfoldersKey, plist: on) } else { UserDefaults.standard.set(on, forKey: Prefs.reopenSubfoldersKey) }
        #else
        UserDefaults.standard.set(on, forKey: Prefs.reopenSubfoldersKey)
        #endif
        if !on {
            store = ExpandedFolderStore()
            if !isInMemory { UserDefaults.standard.removeObject(forKey: key) }
        }
        for session in FolderSessions.all { session.expansion.turned(on: on) }
    }

    private func turned(on: Bool) {
        // (Nothing of it has shown yet: it starts by the setting when it does.)
        guard state != .new else { return }
        if on {
            isDirty = true
            saveSoon()
        } else {
            // A read under way finds nothing left to open.
            startWithout()
        }
    }

    // MARK: What happens

    /// The sidebar appears. For a folder on this Mac, that is when the rest
    /// may start: after the frame that shows it.
    func sidebarAppeared() {
        guard state == .new, session.remote == nil else { return }
        guard Self.enabled else { startWithout(); return }
        state = .loading
        let session = session
        // (Core Animation commits a frame as the run loop is about to wait,
        // and an observer with the last order comes after that.)
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max) { _, _ in
            MainActor.assumeIsolated { session.expansion.load() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// A folder of the host that shows has been read.
    func folderWasRead() {
        isPaused = false
        if state == .new {
            guard Self.enabled else { startWithout(); return }
            state = .loading
            load()
        } else {
            openPending()
        }
    }

    /// The setting is off: nothing waits to open in this window, also if it
    /// is turned on later.
    private func startWithout() {
        state = .loaded
        pending = []
        touched = []
        refused = []
        isUsed = false
    }

    /// The person opened the folder at `url`: what was open in it opens too.
    func opened(_ url: URL) {
        changed(url)
        openPending()
    }

    /// The person closed the folder at `url`.
    func closed(_ url: URL) { changed(url) }

    /// The person opened the folder of a host at `url` and then would not
    /// connect: it is closed again, and opens when there is a connection.
    func didNotOpen(_ url: URL) {
        isPaused = true
        if Self.enabled, let path = path(of: url) { pending.insert(path) }
    }

    /// The window closes: its open folders are saved, and no more are read.
    /// (On a host, that could connect again for a window nobody has.)
    func close() {
        save()
        isClosed = true
    }

    /// Something changed in `folder` (nil: anywhere), which the tree has not
    /// read. If it is being read right now, that may have come too early.
    func hold(_ folder: String?, root: String) {
        if isReading { held.append((folder.map { [$0] }, root)) }
    }

    private func changed(_ url: URL) {
        guard let path = path(of: url) else { return }
        pending.remove(path)
        refused.remove(path)
        if state != .loaded { touched.insert(path) }
        isDirty = true
        saveSoon()
    }

    // MARK: Opening

    private func load() {
        guard state == .loading else { return }
        let session = session, url = session.root.url, fromDisk = Self.store == nil && !Self.isInMemory
        Task {
            let (key, store) = await Self.saved(for: url, fromDisk: fromDisk)
            if Self.store == nil { Self.store = store }
            session.expansion.loaded(key)
        }
    }

    @concurrent private nonisolated static func saved(for url: URL, fromDisk: Bool) async -> (key: String, store: ExpandedFolderStore) {
        (FilePositions.key(for: url), fromDisk ? readStore() : ExpandedFolderStore())
    }

    private func loaded(_ key: String) {
        guard state == .loading else { return }
        state = .loaded
        savedKey = key
        pending = Set(Self.store?.paths(for: key) ?? []).subtracting(touched)
        touched = []
        isUsed = true
        saveSoon()
        openPending()
    }

    /// The folders to open now, those nearest the top first: the pending
    /// ones that would show. None while the setting is off.
    private var showing: [String] {
        pending.isEmpty || !Self.enabled ? [] : ExpandedFolderStore.showing(pending.subtracting(refused), open: openPaths)
    }

    private var openPaths: Set<String> { Set(session.expanded.compactMap(path(of:))) }

    private func openPending() {
        guard state == .loaded, !pending.isEmpty, !isClosed else { return }
        if let remote = session.remote { openPending(on: remote) } else { openPendingOnDisk() }
    }

    private func openPendingOnDisk() {
        guard !isReading else { return }
        let paths = showing
        guard !paths.isEmpty else { return }
        isReading = true
        let session = session, root = session.root.url
        #if DEBUG || KIRI_SELFTEST
        let delay = Self.selfTestDelay
        #else
        let delay: Duration? = nil
        #endif
        Task {
            let found = await Self.contents(of: paths, in: root, delay: delay)
            session.expansion.open(found)
        }
    }

    /// What is in each of the folders `paths`; nil for one that can't be read.
    @concurrent private nonisolated static func contents(of paths: [String], in root: URL, delay: Duration?) async -> [String: FileNode.Contents?] {
        var found: [String: FileNode.Contents?] = [:]
        for path in paths { found.updateValue(FileNode.contents(of: root.appendingPathComponent(path, isDirectory: true)), forKey: path) }
        if let delay { try? await Task.sleep(for: delay) }
        return found
    }

    /// Opens what was read, all in one change, unless the person was faster.
    private func open(_ found: [String: FileNode.Contents?]) {
        isReading = false
        var open = openPaths
        var new: Set<URL> = []
        for path in showing {
            // (One that came up meanwhile is read next.)
            guard let contents = found[path] else { continue }
            let parent = ExpandedFolderStore.parent(of: path)
            guard parent.isEmpty || open.contains(parent) else { continue }
            guard case .found(let node) = session.root.folder(at: ExpandedFolderStore.names(in: path), readingDisk: true) else {
                forget(path)
                continue
            }
            guard let contents else { refused.insert(path); continue }
            node.take(contents.map { FileNode(url: $0.url, isDirectory: $0.isFolder) })
            pending.remove(path)
            open.insert(path)
            new.insert(node.url)
        }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            if !new.isEmpty {
                session.expanded.formUnion(new)
                session.treeChanged()
            }
            let changes = held
            held = []
            for change in changes { session.changed(change.folders, root: change.root) }
        }
        openPending()
    }

    private func openPending(on tree: RemoteTree) {
        guard !isPaused else { return }
        for path in showing where !reading.contains(path) {
            guard reading.count < Self.mostReads else { return }
            switch session.root.folder(at: ExpandedFolderStore.names(in: path)) {
            case .gone: forget(path)
            case .unread: continue
            case .found(let node):
                reading.insert(path)
                #if DEBUG || KIRI_SELFTEST
                Self.selfTestMostReads = max(Self.selfTestMostReads, reading.count)
                #endif
                tree.read(node) { error in self.wasRead(node, path, error) }
            }
        }
    }

    private func wasRead(_ node: FileNode, _ path: String, _ error: Error?) {
        reading.remove(path)
        if let error {
            var isLost = error is RemoteCancelled
            if case SFTPError.closed = error { isLost = true }
            if isLost { isPaused = true }
            // (If the person opened it, its row says why it can't be read.)
            if !session.expanded.contains(node.url) {
                if isLost { node.problem = nil } else if pending.contains(path) { refused.insert(path) }
            }
        } else if showing.contains(path) {
            // (Not if the person opened it, or closed the one it is in.)
            pending.remove(path)
            session.expanded.insert(node.url)
        }
        openPending()
    }

    /// The folder at `path` is not there anymore, and what was in it isn't either.
    private func forget(_ path: String) {
        pending = pending.filter { $0 != path && ExpandedFolderStore.path($0, from: path) == nil }
    }

    private func path(of url: URL) -> String? {
        let root = session.root.url
        return ExpandedFolderStore.path(url.remote?.path ?? url.path, from: root.remote?.path ?? root.path)
    }

    // MARK: Saving

    /// The preferences key.
    nonisolated static let key = "KiriExpandedFolders"

    /// What is saved of every folder, once something has needed it.
    private static var store: ExpandedFolderStore?
    /// What the session's folder is saved under (`FilePositions.key(for:)`).
    private var savedKey: String?

    private nonisolated static func readStore() -> ExpandedFolderStore {
        ExpandedFolderStore.decoded(UserDefaults.standard.data(forKey: key))
    }

    /// A test launch of Kiri itself keeps its own, in memory: the person's
    /// stay as they are (as in `FilePositions`).
    private static var isInMemory: Bool {
        #if DEBUG || KIRI_SELFTEST
        SelfTest.isTestLaunch && SelfTest.isKiriItself
        #else
        false
        #endif
    }

    private func saveSoon() {
        saveRequest += 1
        let request = saveRequest
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay) { [weak session] in
            MainActor.assumeIsolated {
                if let expansion = session?.expansion, expansion.saveRequest == request { expansion.save() }
            }
        }
    }

    /// Saves the open folders if the person changed something: a moment
    /// after they did, and when the window closes or Kiri quits. With two
    /// windows on a folder, the last change in either is what stays. While
    /// the setting is off, nothing is.
    func save() {
        guard Self.enabled, state != .new, isDirty || isUsed else { return }
        if savedKey == nil {
            // Quicker than the reading, or the setting was off when the
            // window opened: what was saved has to be known first.
            guard isDirty else { return }
            if Self.store == nil { Self.store = Self.isInMemory ? ExpandedFolderStore() : Self.readStore() }
            let key = FilePositions.key(for: session.root.url)
            if state == .loading { loaded(key) } else { savedKey = key }
        }
        guard let savedKey, var store = Self.store else { return }
        let changed = if isDirty {
            // (Without those that are gone.)
            store.set(openPaths.union(pending).filter {
                if case .gone = session.root.folder(at: ExpandedFolderStore.names(in: $0)) { false } else { true }
            }, for: savedKey)
        } else {
            store.use(savedKey)
        }
        isDirty = false
        isUsed = false
        Self.store = store
        if changed, !Self.isInMemory { UserDefaults.standard.set(store.encoded(), forKey: Self.key) }
    }

    #if DEBUG || KIRI_SELFTEST
    /// Makes the reading of this Mac's folders take longer, as on a slow disk.
    static var selfTestDelay: Duration?
    /// The most reads of a host there were at a time.
    static var selfTestMostReads = 0

    /// What is saved for the folder at `url`.
    static func selfTestSaved(_ url: URL) -> [String] { store?.paths(for: FilePositions.key(for: url)) ?? [] }

    static func selfTestSave(_ paths: [String], for url: URL) {
        var store = store ?? ExpandedFolderStore()
        store.set(paths, for: FilePositions.key(for: url))
        Self.store = store
    }
    #endif
}
