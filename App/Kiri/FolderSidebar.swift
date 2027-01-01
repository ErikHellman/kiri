import AppKit
import KiriKit
import SwiftUI

/// A folder opened with `kiri <folder>` (or File ▸ Open Folder…), shared by
/// every tab of its window: the tree, which folders are expanded and
/// whether the sidebar shows.
@Observable final class FolderSession {
    let root: FileNode
    var sidebarVisible = true
    var expanded: Set<URL> = [] { didSet { keptRows = nil } }
    /// The keyboard's row in the sidebar (↑ ↓ move it, Return opens it).
    var cursor: URL?
    /// Bumped when folders were read again (or could not be), so the sidebar
    /// shows how they are now.
    private(set) var generation = 0 { didSet { keptRows = nil } }
    /// `rows` as they were made last, and `FileNode.changes` then.
    @ObservationIgnored private var keptRows: (rows: SidebarRows, changes: Int)?
    /// The name being typed in place: Rename… or New File… (`SidebarMenu`).
    private(set) var editing: SidebarEdit?
    /// The tab whose sidebar the name is typed in. Every tab of the window
    /// has a sidebar of its own on this one session, and only that one
    /// shows the field.
    @ObservationIgnored private weak var editingWindow: NSWindow?
    /// Why the name typed can't be used, shown under the field until it changes.
    var editProblem: String?

    /// Every file under the folder, for the command palette and find.
    @ObservationIgnored let index: FolderIndex
    /// Find in the sidebar (⌘F while it has the keyboard).
    @ObservationIgnored private(set) var find: SidebarFind!

    /// For a folder on a host: how it is read (`RemoteTree`).
    private(set) var remote: RemoteTree?
    /// Opens the folders that were open the last time, and keeps those that
    /// are for the next.
    @ObservationIgnored private(set) var expansion: FolderExpansion!
    /// What differs from the last commit. Nil for a folder on a host.
    @ObservationIgnored private(set) var git: FolderGit?
    /// Where the symbolic links of the tree lead.
    @ObservationIgnored let links: FolderLinks
    /// Bumped when the row of `cursor` is to come into view.
    private(set) var revealRequest = 0

    /// Files made, renamed and deleted outside Kiri: the folders the tree
    /// shows read again, and the index too (`follow(_:)`).
    // periphery:ignore - kept for as long as the session: letting it go stops the watching
    @ObservationIgnored private var watcher: FolderWatcher?
    /// The changes that are still to be followed.
    @ObservationIgnored private let waiting = WaitingChanges()
    /// The index is to read the folder again shortly (`indexSoon()`).
    @ObservationIgnored private var indexPending = false

    init(root url: URL) {
        let location = url.remote
        root = FileNode(url: location?.url ?? url.standardizedFileURL, isDirectory: true)
        index = FolderIndex(root: root.url)
        links = FolderLinks(isRemote: location != nil)
        find = SidebarFind(session: self)
        expansion = FolderExpansion(session: self)
        if let location {
            // (It is read when somebody asks for it: `RemoteTree.load`.)
            remote = RemoteTree(location, session: self)
            return
        }
        git = FolderGit(root: root.url)
        watch()
        Telemetry.track("folder_open")
    }

    var name: String { root.name }

    func toggle(_ node: FileNode) {
        if expanded.contains(node.url) {
            expanded.remove(node.url)
            expansion.closed(node.url)
        } else {
            // Pick up files made since it was last open.
            if let remote { remote.read(node) } else { node.reload() }
            expanded.insert(node.url)
            expansion.opened(node.url)
        }
    }

    /// Rows were read: the tree shows them.
    func treeChanged() { generation += 1 }

    func refresh() {
        if let remote {
            remote.refresh(isAsked: true)
            index.refreshIfInUse()
            return
        }
        root.reload()
        generation += 1
        index.refreshIfInUse()
        git?.refresh()
        links.refresh()
    }

    /// Whether the tree, or the list of all files, knows `url` as a symbolic link.
    func isLink(_ url: URL) -> Bool {
        if let row = rows.row(at: url) { return row.node.isLink }
        guard let root = root.url.remote, let path = url.remote?.path else { return false }
        return SymbolicLink.path(path, from: root.path).map(index.links.contains) ?? false
    }

    /// Opens the folders down to `folder`, which is under this one, and puts
    /// the keyboard on its row. The folder itself stays as it is. False when
    /// the tree doesn't show it (`FileNode.hidden`).
    func reveal(folder: URL, in window: NSWindow) -> Bool {
        func show(_ url: URL?) {
            sidebarVisible = true
            cursor = url
            revealRequest += 1
            if let editor = FrontEditor.shared.editor(in: window), !editor.sidebarHasFocus { editor.sidebarFocusRequest += 1 }
        }
        guard let path = SymbolicLink.path(folder.remote?.path ?? folder.path, from: root.url.remote?.path ?? root.url.path) else { return false }
        // (The folder of the window itself: it has no row.)
        if path.isEmpty { show(rows.all.first?.node.url); return true }
        let names = path.split(separator: "/").map(String.init)
        guard !names.contains(where: FileNode.hidden.contains) else { return false }
        if let remote {
            remote.open(downTo: path) { show(folder) }
            return true
        }
        var node = root
        for (depth, name) in names.enumerated() {
            var child = node.children.first { $0.name == name }
            if child == nil {
                // Made since the folder was last read in the tree.
                node.reload()
                treeChanged()
                child = node.children.first { $0.name == name }
            }
            guard let child, child.isDirectory else { return false }
            if depth < names.count - 1, !expanded.contains(child.url) { toggle(child) }
            node = child
        }
        show(node.url)
        return true
    }

    // MARK: Changes outside Kiri

    private func watch() {
        let path = root.url.path
        // FSEvents names folders as they are on disk, past any link
        // (/private/var for /var); the tree has them as they were opened.
        let real = realpath(path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        }
        roots = [real, path].compactMap { $0 }
        links.setRoot(real)
        let changed = changed
        watcher = FolderWatcher(path: real ?? path, onChange: changed)
    }

    /// The folder's path on disk, and as it was opened.
    @ObservationIgnored private var roots: [String] = []

    /// Takes a batch of changed folders (paths; nil for anywhere), on the
    /// watcher's queue: the main thread gets no path. While it is busy with
    /// one batch, those that come after join into one more.
    private var changed: FolderWatcher.Handler {
        let roots = roots, waiting = waiting, hidden = FileNode.hidden, skipped = FolderIndex.skippedFolders
        return { [weak self] folders in
            let changes = folders.map { FolderChangeSet(folders: $0, under: roots, hidden: hidden, skipped: skipped) } ?? .everything
            guard let self, waiting.add(changes) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.followWaiting() } }
        }
    }

    /// Follows changes that were held back (`FolderExpansion.hold`).
    func follow(_ changes: FolderChangeSet) {
        if waiting.add(changes) { followWaiting() }
    }

    private func followWaiting() {
        guard let changes = waiting.next() else { return }
        Task { [weak self] in
            await self?.apply(changes)
            self?.followWaiting()
        }
    }

    /// The folders with changes that show are read again, off the main
    /// thread, and show what is there now. One that has been read but is
    /// closed forgets what was in it; one that is yet to be read will be
    /// when it opens. (One that is being read to open right now is read
    /// again after: `FolderExpansion.hold`.)
    private func apply(_ changes: FolderChangeSet) async {
        #if DEBUG || KIRI_SELFTEST
        selfTestRounds += 1
        #endif
        expansion.hold(changes)
        if changes.reachesIndex { indexSoon() }
        if changes.affectsGit { git?.refresh() }
        links.refresh()
        let nodes = changedFolders(in: changes)
        guard !nodes.isEmpty else { return }
        let before = nodes.map(\.revision)
        let found = await Self.changedContents(of: nodes.map { ($0.url, $0.contents) })
        var hasNew = false
        // (Something else read the folder meanwhile, if its revision is
        // another: that is newer.)
        for (i, node) in nodes.enumerated() where node.revision == before[i] {
            guard let contents = found[i] else { continue }
            node.update(contents)
            hasNew = true
        }
        if hasNew { generation += 1 }
    }

    /// The folders of the tree to read again, a folder before what is in
    /// it. A changed folder brings all that is open in it: when a folder
    /// takes the name of another, macOS names only the one they are in.
    private func changedFolders(in changes: FolderChangeSet) -> [FileNode] {
        var found: [FileNode] = []
        func walk(_ node: FileNode, key: String, isInChanged: Bool, shows: Bool) {
            let isChanged = isInChanged || changes.contains(key)
            if isChanged {
                guard shows else { node.reload(); return }
                found.append(node)
            }
            for folder in node.readFolders {
                walk(folder, key: FolderChangeSet.key(of: folder.name, in: key), isInChanged: isChanged,
                     shows: shows && expanded.contains(folder.url))
            }
        }
        if root.hasRead { walk(root, key: "", isInChanged: false, shows: true) }
        return found
    }

    /// What is in each folder now; nil if that is what it had. (A file that
    /// is only written makes no row again, however big its folder is.)
    @concurrent private nonisolated static func changedContents(of folders: [(url: URL, had: FileNode.Contents)]) async -> [FileNode.Contents?] {
        folders.map { url, had in
            let now = FileNode.contents(of: url) ?? []
            return now == had ? nil : now
        }
    }

    #if DEBUG || KIRI_SELFTEST
    /// How often changes were followed: once for each batch, or for several.
    @ObservationIgnored private(set) var selfTestRounds = 0
    /// What the watcher calls.
    var selfTestChanged: FolderWatcher.Handler { changed }
    #endif

    /// The index reads the whole folder, so it reads it once for the
    /// changes of a second, however many there are (a checkout, a build).
    private func indexSoon() {
        guard !indexPending else { return }
        indexPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.indexPending = false
                self.index.refreshIfInUse()
            }
        }
    }

    // MARK: Names typed in place

    /// What is being typed in the sidebar of `window`, if it is there.
    func editing(in window: NSWindow?) -> SidebarEdit? {
        editingWindow == nil || editingWindow === window ? editing : nil
    }

    /// Rename…: the file's row shows a field with its name.
    func beginRename(_ url: URL, in window: NSWindow?) {
        editProblem = nil
        cursor = url
        editingWindow = window
        editing = .rename(url)
    }

    /// New File…: an empty field at the top of `folder`, which opens.
    func beginNewFile(in folder: URL, in window: NSWindow?) {
        editProblem = nil
        if folder != root.url, !expanded.contains(folder) {
            expanded.insert(folder)
            if let remote, let node = node(at: folder) { remote.read(node) }
            expansion.opened(folder)
        }
        if remote == nil { refresh() }
        editingWindow = window
        editing = .newFile(in: folder)
    }

    /// Escape, or the keyboard left the field: nothing is done.
    func cancelEdit() {
        editProblem = nil
        editing = nil
        editingWindow = nil
    }

    /// Return in the field. A new file is made empty and opens in a tab
    /// of `window`, to stay, with the keyboard in its editor; a renamed
    /// file's tab, if it has one, follows it. A name that can't be used
    /// leaves the field up and says why.
    func commitEdit(_ typed: String) {
        guard let editing else { return }
        let window = editingWindow
        let name = typed.trimmingCharacters(in: .whitespaces)
        if let remote {
            if case .rename(let url) = editing, name == url.lastPathComponent { cancelEdit(); return }
            if name.isEmpty { cancelEdit() } else { remote.commit(editing, name: name, in: window) }
            return
        }
        switch editing {
        case .newFile(let folder):
            // Nothing typed: no file was wanted after all.
            guard !name.isEmpty else { cancelEdit(); return }
            if let problem = SidebarFiles.problem(with: name, in: folder) { say(problem); return }
            do {
                let url = try SidebarFiles.create(named: name, in: folder)
                cancelEdit()
                refresh()
                cursor = url
                if let window { SidebarOpen.open(url, keep: true, from: window, keyboard: .editor) }
            } catch {
                say(error.localizedDescription)
            }
        case .rename(let url):
            guard !name.isEmpty, name != url.lastPathComponent else { cancelEdit(); return }
            if let problem = SidebarFiles.problem(with: name, in: url.deletingLastPathComponent(), renaming: url) { say(problem); return }
            SidebarFiles.rename(url, to: name) { [self] result in
                switch result {
                case .success(let renamed):
                    cancelEdit()
                    refresh()
                    cursor = renamed
                case .failure(let error):
                    say(error.localizedDescription)
                }
            }
        }
    }

    func say(_ problem: String) {
        editProblem = problem
        // VoiceOver hears it; everyone sees it under the field.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: problem, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    struct Row {
        let node: FileNode
        /// How many folders it is in, below the session's.
        let depth: Int
        let parent: URL?
    }

    /// The rows as shown, top to bottom. They are made again when a folder
    /// has opened or closed, its contents were read, or its reading began,
    /// ended or failed, and kept meanwhile: every key press asks for them.
    var rows: SidebarRows {
        // (Read here, so that a view that shows the rows follows them.)
        _ = generation
        let expanded = expanded
        if let keptRows, keptRows.changes == FileNode.changes { return keptRows.rows }
        let rows = SidebarRows(root: root, expanded: expanded)
        // (Making them can read folders, which is a change too.)
        keptRows = (rows, FileNode.changes)
        return rows
    }

    /// The files and folders among them.
    func visibleRows() -> [Row] { rows.all }
}

/// The changes of a folder that wait for the main thread. The watcher adds
/// to them on its queue, and the main thread takes all of them at once.
nonisolated private final class WaitingChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var changes = FolderChangeSet()
    /// The main thread knows, and takes what comes until there is no more.
    private var isTold = false

    /// True if the main thread is to be told.
    func add(_ new: FolderChangeSet) -> Bool {
        lock.withLock {
            guard !new.isEmpty else { return false }
            changes.formUnion(new)
            defer { isTold = true }
            return !isTold
        }
    }

    /// All that wait, or nil when there are none.
    func next() -> FolderChangeSet? {
        lock.withLock {
            guard !changes.isEmpty else { isTold = false; return nil }
            defer { changes = FolderChangeSet() }
            return changes
        }
    }
}

/// Which window shows which folder. The tabs of a folder window, opened
/// in it, dragged into it or merged into it, share its sidebar.
enum FolderSessions {
    private static var byWindow: [ObjectIdentifier: (window: WeakWindow, session: FolderSession)] = [:]
    private static var observing = false

    struct WeakWindow { weak var window: NSWindow? }

    /// Posted when a window gets a folder, so its tabs show the sidebar.
    static let didChange = Notification.Name("KiriFolderSessionsDidChange")

    /// `window` shows `session`'s folder from now on, which is a recent
    /// item (as it is again when the window closes).
    static func set(_ session: FolderSession, for window: NSWindow) {
        observe()
        byWindow[ObjectIdentifier(window)] = (WeakWindow(window: window), session)
        (NSDocumentController.shared as? KiriDocumentController)?.noteFolder(session.root.url)
        NotificationCenter.default.post(name: didChange, object: nil)
    }


    static func session(for window: NSWindow) -> FolderSession? {
        if let entry = byWindow[ObjectIdentifier(window)], entry.window.window === window { return entry.session }
        return nil
    }

    /// A window that shows `session`'s folder.
    static func window(of session: FolderSession) -> DocumentNSWindow? {
        byWindow.values.first { $0.session === session }?.window.window as? DocumentNSWindow
    }

    /// The folders that are open.
    static var all: [FolderSession] { byWindow.values.map(\.session) }

    /// The folders on hosts that are open.
    static var remote: [RemoteTree] { byWindow.values.compactMap(\.session.remote) }

    private static func observe() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil,
                                               queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            let id = ObjectIdentifier(window)
            MainActor.assumeIsolated {
                if let session = byWindow.removeValue(forKey: id)?.session {
                    session.expansion.close()
                    (NSDocumentController.shared as? KiriDocumentController)?.noteFolder(session.root.url)
                }
            }
        }
        // (AppKit doesn't close the windows it restores at the next launch.)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { for entry in byWindow.values { entry.session.expansion.save() } }
        }
    }

    /// The panel of Open Folder…, while it shows.
    private static var folderPanel: NSOpenPanel?

    /// File ▸ Open Folder…
    static func openFolderPanel() {
        if let folderPanel { folderPanel.makeKeyAndOrderFront(nil); return }
        let panel = NSOpenPanel()
        folderPanel = panel
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Folder"
        // (Not `runModal`: called from a block of the main queue, as the
        // palette does, it holds up the queue for as long as the panel shows.)
        panel.begin { response in
            folderPanel = nil
            guard response == .OK, let url = panel.url else { return }
            KiriCLI.open(KiriCLI.Request(entries: [.folder(url)]))
        }
    }
}

/// How wide the folder sidebar is: one width for every folder window and
/// every tab (a window's tabs share its one sidebar), remembered
/// from launch to launch (`Prefs.sidebarWidthKey`). The edge between the
/// sidebar and the editor sets it (`SidebarEdge`).
@Observable final class SidebarWidth {
    static let shared = SidebarWidth()

    /// The width asked for, within `SidebarLayout.widths`. A window too
    /// narrow for it shows less (`SidebarLayout.shown`).
    private(set) var preferred: Double

    init() { preferred = Self.remembered }

    /// The width in the preferences (or among the launch's arguments,
    /// `-sidebarWidth 300`), the default without one.
    static var remembered: Double {
        // (`double(forKey:)` reads an argument, which is a string, too.)
        let saved = UserDefaults.standard.double(forKey: Prefs.sidebarWidthKey)
        return saved > 0 ? SidebarLayout.clamped(saved) : SidebarLayout.defaultWidth
    }

    /// While the edge is dragged: every sidebar follows at once, and
    /// nothing is written until `save`.
    func set(_ width: Double) {
        let width = SidebarLayout.clamped(width)
        if width != preferred { preferred = width }
    }

    /// The edge was let go: the width is remembered.
    func save() {
        #if DEBUG || KIRI_SELFTEST
        // A test launch leaves the person's preferences as they are: its
        // width is kept among the launch's arguments, where a setting
        // given on the command line lives.
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.sidebarWidthKey, String(preferred)); return }
        #endif
        UserDefaults.standard.set(preferred, forKey: Prefs.sidebarWidthKey)
    }

    /// A double-click on the edge: the default again, and no preference.
    func reset() {
        set(SidebarLayout.defaultWidth)
        #if DEBUG || KIRI_SELFTEST
        // (The default itself, not nothing: without an argument, the width
        // the person has saved would be the one remembered.)
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.sidebarWidthKey, String(SidebarLayout.defaultWidth)); return }
        #endif
        UserDefaults.standard.removeObject(forKey: Prefs.sidebarWidthKey)
    }
}

/// The edge between the folder sidebar and the editor: the 10 pt of
/// canvas between the two panels. Dragging it makes the sidebar narrower
/// or wider, a double-click gives it its default width back, and the
/// pointer over it is the resize cursor. A small grip shows while the
/// pointer is on it or it is dragged.
struct SidebarEdge: View {
    /// The width the sidebar shows now, and the widest this window has room for.
    let width: Double
    let widest: Double
    let store: SidebarWidth
    #if DEBUG || KIRI_SELFTEST
    /// -KiriSidebarEdgeHover YES: the edge as under the pointer, for a picture.
    @State private var hovering = UserDefaults.standard.bool(forKey: "KiriSidebarEdgeHover")
    #else
    @State private var hovering = false
    #endif
    /// The width when the drag began: the edge then follows the pointer.
    @State private var dragStart: Double?
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let motion = HoneyMotion(appearance, systemReduced: reduce)
        Color.clear
            .frame(width: Honey.gap)
            .frame(maxHeight: .infinity)
            .overlay {
                Capsule().fill(Color.honeyMuted)
                    .frame(width: 4, height: 36)
                    .opacity(hovering || dragStart != nil ? 0.7 : 0)
                    .animation(motion.quick, value: hovering || dragStart != nil)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .onHover { hovering = $0 }
            // In the window's coordinates: the edge moves under the pointer.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? width
                    dragStart = start
                    store.set(SidebarLayout.dragged(from: start, by: drag.translation.width, widest: widest))
                }
                .onEnded { _ in
                    dragStart = nil
                    store.save()
                })
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                withAnimation(motion.shape) { store.reset() }
            })
            // VoiceOver and Voice Control: a slider, which they can step
            // (SwiftUI has no splitter to say it is).
            .accessibilityRepresentation {
                Slider(value: Binding(get: { width }, set: { new in
                    store.set(SidebarLayout.dragged(from: new, by: 0, widest: widest))
                    store.save()
                }), in: SidebarLayout.widths.lowerBound...max(widest, SidebarLayout.widths.lowerBound + SidebarLayout.step),
                       step: SidebarLayout.step) { Text("Sidebar width") }
                    .accessibilityValue("\(Int(width.rounded())) points")
                    .accessibilityAction(named: "Default Width") { store.reset() }
            }
    }
}

/// A file or folder in the sidebar. Folders read their contents when first
/// expanded.
final class FileNode: Identifiable {
    let url: URL
    let isDirectory: Bool
    /// It is a symbolic link. A link to a folder is no folder of the tree:
    /// it leads to another place, which opens there.
    let isLink: Bool
    private var loaded: [FileNode]? {
        didSet {
            Self.changes += 1
            revision += 1
        }
    }
    /// Counts the changes to what rows are made from, in every tree: what is
    /// read and let go of, and what a folder on a host says of its reading
    /// (`remoteState`). Rows made before the last change may not be the ones
    /// to show (`FolderSession.rows`).
    private(set) static var changes = 0
    /// It is on a host: `RemoteTree` reads it, and nothing here does.
    let isRemote: Bool
    var isReading = false { didSet { if isReading != oldValue { Self.changes += 1 } } }
    /// Why it could not be read.
    var problem: String? { didSet { if problem != oldValue { Self.changes += 1 } } }

    nonisolated var id: URL { url }
    let name: String

    init(url: URL, isDirectory: Bool, isLink: Bool = false) {
        self.url = url
        self.isLink = isLink
        name = url.remote?.name ?? url.lastPathComponent
        self.isDirectory = isDirectory
        isRemote = url.scheme == RemoteLocation.scheme
    }

    convenience init(_ item: Item) { self.init(url: item.url, isDirectory: item.isFolder, isLink: item.isLink) }

    var hasRead: Bool { loaded != nil }

    /// What was found in it.
    func take(_ nodes: [FileNode]) {
        loaded = nodes
        problem = nil
    }

    var children: [FileNode] {
        guard isDirectory else { return [] }
        if let loaded { return loaded }
        if isRemote { return [] }
        #if DEBUG || KIRI_SELFTEST
        let found = SidebarProbe.read { Self.contents(of: url) ?? [] }
        #else
        let found = Self.contents(of: url) ?? []
        #endif
        let list = found.map(FileNode.init)
        loaded = list
        return list
    }

    func reload() { loaded = nil }

    /// Counts how often it was read, or let go of what was read.
    private(set) var revision = 0

    /// The folders right in it that have been read too.
    var readFolders: [FileNode] { loaded?.filter { $0.isDirectory && $0.hasRead } ?? [] }

    /// What was read in it.
    var contents: Contents { loaded?.map { Item(url: $0.url, isFolder: $0.isDirectory, isLink: $0.isLink) } ?? [] }

    /// Takes over what is in it now. A folder that is still there stays as
    /// it is, with what was read in it.
    func update(_ found: Contents) {
        let folders = Dictionary((loaded ?? []).filter(\.isDirectory).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        take(found.map { item in (item.isFolder ? folders[item.url] : nil) ?? FileNode(item) })
    }
    enum Place {
        case found(FileNode)
        /// The folder it is in has been read, and it isn't there.
        case gone
        /// A folder on the way has not been read.
        case unread
    }

    /// The folder `names` down from this one, as far as the tree has been
    /// read. With `readingDisk`, folders on the way that have not been are.
    func folder(at names: [String], readingDisk: Bool = false) -> Place {
        var node = self
        for name in names {
            guard let nodes = readingDisk ? node.children : node.loaded else { return .unread }
            guard let next = nodes.first(where: { $0.isDirectory && $0.name == name }) else { return .gone }
            node = next
        }
        return .found(node)
    }

    /// Hidden files show (quick edits often target dotfiles), except the
    /// noise nobody edits by hand.
    nonisolated static let hidden: Set<String> = [".git", ".DS_Store", ".build", "node_modules", "DerivedData", ".svn", ".hg"]

    /// What reading its folder says of a file or a folder.
    nonisolated struct Item: Equatable, Sendable {
        let url: URL
        let isFolder: Bool
        var isLink = false
    }

    typealias Contents = [Item]

    /// What is in the folder at `url` on this Mac, in the tree's order. Nil
    /// if it can't be read.
    nonisolated static func contents(of url: URL) -> Contents? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) else { return nil }
        return items
            .filter { !hidden.contains($0.lastPathComponent) }
            .map { item in
                let values = try? item.resourceValues(forKeys: Set(keys))
                // (By name: standardizing it would ask the disk of the target.)
                if values?.isSymbolicLink == true {
                    return Item(url: url.appendingPathComponent(item.lastPathComponent, isDirectory: false), isFolder: false, isLink: true)
                }
                let dir = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
                return Item(url: item.standardizedFileURL, isFolder: dir)
            }
            .sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
            }
    }
}

/// The file browser beside the editor in a folder window.
struct FolderSidebar: View {
    let session: FolderSession
    let model: EditorModel
    /// This window's tabs: where a file picked here opens.
    let tabs: WindowTabs
    let currentFile: URL?
    /// What shows of `SidebarWidth`'s width in this window.
    let width: Double
    @FocusState private var focused: Bool
    #if DEBUG || KIRI_SELFTEST
    /// A background launch never has the key window: the self-test (and
    /// -KiriSidebarKeyLook YES, for a picture) says to draw as in one.
    static var drawsAsKey = UserDefaults.standard.bool(forKey: "KiriSidebarKeyLook")
    #endif
    @State private var typed = ""
    @State private var typedAt = Date.distantPast
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The window is the key one (or the main one).
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        let motion = HoneyMotion(appearance, systemReduced: reduce)
        // The find field pops in as the find bar does; with Reduce Motion it fades.
        let arrive: AnyTransition = motion.reduced ? .opacity : .honeyPop
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").foregroundStyle(Color.honeyAccentInk)
                    .font(.system(size: 12, weight: .bold))
                Text(session.name)
                    .font(.honey(.subheadline, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let remote = session.remote {
                    Text(remote.location.hostName)
                        .font(.honey(.caption, weight: .semibold))
                        .foregroundStyle(Color.honeyMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button {
                    session.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.honeyMuted)
                        .frame(width: 24, height: 24) // the smallest target Honey allows
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Refresh")
                .accessibilityLabel("Refresh folder")
            }
            .padding(.leading, 14)
            .padding(.trailing, 7) // the glyph stays 19 pt from the edge
            .frame(height: 38)
            .help(session.remote?.location.description ?? session.root.url.path)

            // Find (⌘F while the sidebar has the keyboard): above the rows,
            // wherever they are scrolled to.
            if session.find.isOpen(in: tabs.window) {
                SidebarFindField(find: session.find)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                    .transition(arrive)
            }
            // New File… in the folder itself: its field stays above the
            // rows, wherever they are scrolled to (a row of the list is
            // not made while it is out of view, and would never get the
            // keyboard).
            if session.editing(in: tabs.window) == .newFile(in: session.root.url) {
                NameRow(session: session, depth: 0).padding(.horizontal, 6)
            }
            if let remote = session.remote, remote.phase != .ready { RemoteTreeState(tree: remote) }
            ScrollViewReader { proxy in
                ScrollView {
                    list
                        .padding(.horizontal, 6)
                        .padding(.bottom, 8)
                }
                .scrollIndicators(.automatic)
                .onChange(of: session.cursor) { _, url in
                    guard let url, focused else { return }
                    // A turn later: SwiftUI drops some of the long animated
                    // jumps (Home, End) that begin while the change that
                    // moved the row is still being drawn.
                    DispatchQueue.main.async {
                        guard session.cursor == url else { return }
                        withAnimation(HoneyMotion(appearance, systemReduced: reduce).quick) { proxy.scrollTo(SidebarLine.ID.row(url)) }
                    }
                }
                // Find moved the row: into view, wherever it is.
                .onChange(of: session.find.scrollRequest) {
                    guard let url = session.cursor, session.find.belongs(to: tabs.window) else { return }
                    scrollToMatch(url, proxy)
                }
                // A link led to a folder of the tree.
                .onChange(of: session.revealRequest) {
                    if let url = session.cursor { scrollToMatch(url, proxy) }
                }
                // ⌘F with the last query goes to its match as the field
                // comes in, while the list is still making room for it:
                // again once it has.
                .onChange(of: findShown) { _, shown in
                    guard shown else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        if findShown, let url = session.cursor { scrollToMatch(url, proxy) }
                    }
                }
                // New File… in a folder of the list: its field comes into view.
                .onChange(of: session.editing(in: tabs.window)) { _, editing in
                    guard case .newFile(let folder) = editing, folder != session.root.url else { return }
                    DispatchQueue.main.async { proxy.scrollTo(SidebarLine.ID.newFile) }
                }
            }
        }
        .animation(motion.shape, value: findShown)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        // The header and the empty area below the rows: the folder itself.
        .contentShape(Rectangle())
        .contextMenu { SidebarMenuItems(groups: SidebarMenu.groups(for: .root, session: session, window: tabs.window)) }
        .honeyGlass(.chrome, radius: .panel)
        // Keyboard: ⇧⌘E (View ▸ Focus Sidebar) moves here and back. The
        // panel itself shows nothing for it: the keyboard's row does
        // (`showsKeyboard`).
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        // (While a name is typed in place, the keys are its field's.)
        .onKeyPress(.upArrow) { typing ? .ignored : move(-1) }
        .onKeyPress(.downArrow) { typing ? .ignored : move(1) }
        .onKeyPress(.home) { typing ? .ignored : jump(toEnd: false) }
        .onKeyPress(.end) { typing ? .ignored : jump(toEnd: true) }
        .onKeyPress(.pageUp) { typing ? .ignored : move(-12) }
        .onKeyPress(.pageDown) { typing ? .ignored : move(12) }
        .onKeyPress(.leftArrow) { typing ? .ignored : collapseOrParent() }
        .onKeyPress(.rightArrow) { typing ? .ignored : expandOrChild() }
        .onKeyPress(.return, phases: [.down, .repeat]) { press in
            typing ? .ignored : activate(thenEdit: true, toSide: press.modifiers.contains(.option))
        }
        .onKeyPress(.space) { typing ? .ignored : activate(thenEdit: false) }
        .onKeyPress(.escape) {
            // (A name's field takes Escape itself; should the keyboard not
            // be in it, Escape still gives the name up. The find field's
            // Escape puts the row back.)
            if session.find.fieldHasFocus {
                session.find.cancel()
            } else if typing {
                session.cancelEdit()
            } else {
                model.controller?.focus()
            }
            return .handled
        }
        .onKeyPress(phases: .down) { press in typing ? .ignored : typeSelect(press) }
        // The name was given or given up: the keyboard is the sidebar's
        // again (a new file then takes it to its editor).
        .onChange(of: session.editing(in: tabs.window)) { old, new in
            if old != nil, new == nil { focused = true }
        }
        .onAppear {
            session.expansion.sidebarAppeared()
            session.git?.sidebarAppeared()
        }
        .onChange(of: showsKeyboard, initial: true) { _, now in
            if model.sidebarShowsKeyboard != now { model.sidebarShowsKeyboard = now }
        }
        .onChange(of: focused) { _, now in
            updateHasFocus()
            if now, cursorIndex == nil {
                session.cursor = session.rows.row(at: currentFile)?.node.url ?? rows.first?.node.url
            }
        }
        // The find field is the sidebar's too: ⌘G there is the sidebar's,
        // not the editor's.
        .onChange(of: session.find.fieldHasFocus) { updateHasFocus() }
        // Return or Escape in the find field: the rows have the keyboard again.
        .onChange(of: session.find.treeFocusRequest) {
            if session.find.belongs(to: tabs.window) { focused = true }
        }
        .onChange(of: model.sidebarFocusRequest, initial: true) {
            // (The find field is the sidebar's: it keeps the keyboard.)
            guard model.sidebarFocusRequest > 0, !focused, !session.find.fieldHasFocus else { return }
            focused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files in \(session.name)")
    }

    private var list: some View {
        let editing = session.editing(in: tabs.window)
        var naming: URL?, renamed: URL?
        switch editing {
        case .newFile(let folder): naming = folder
        case .rename(let url): renamed = url
        case nil: break
        }
        return SidebarList(rows: session.rows, naming: naming, renamed: renamed, session: session, tabs: tabs, currentFile: currentFile,
                           marks: tabs.openFiles, showsKeyboard: showsKeyboard)
    }

    // MARK: Keyboard

    private var rows: [FolderSession.Row] { session.visibleRows() }

    /// The sidebar has the keyboard: its rows, or its find field.
    private func updateHasFocus() {
        let now = focused || session.find.fieldHasFocus
        if model.sidebarHasFocus != now { model.sidebarHasFocus = now }
    }

    /// The find field shows in this window's sidebar.
    private var findShown: Bool { session.find.isOpen(in: tabs.window) }

    /// Scrolls the row at `url` into view, a turn later: a match may be deep
    /// in a folder that has only now opened, and the list has its row then.
    private func scrollToMatch(_ url: URL, _ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo(SidebarLine.ID.row(url)) }
    }

    /// The keyboard's row shows the Honey focus ring: only while the
    /// sidebar really has the keyboard, which it has only in the key
    /// window. Otherwise the current file's capsule is all a row shows.
    /// While the find field is up the ring is on the match, so it is
    /// clear where the keyboard will be.
    private var showsKeyboard: Bool {
        #if DEBUG || KIRI_SELFTEST
        (focused || findShown) && (appearsActive || Self.drawsAsKey)
        #else
        (focused || findShown) && appearsActive
        #endif
    }

    /// A name is being typed in place (Rename…, New File…), or one is
    /// being found: the keys are the field's.
    private var typing: Bool {
        session.editing(in: tabs.window) != nil || session.find.fieldHasFocus
            // (The field can have AppKit's keyboard a moment before SwiftUI says so.)
            || findShown && (tabs.window?.firstResponder as? NSTextView)?.isFieldEditor == true
    }

    private var cursorIndex: Int? { session.rows.index(of: session.cursor) }

    private func move(_ by: Int) -> KeyPress.Result {
        let rows = rows
        guard !rows.isEmpty else { return .handled }
        let i = cursorIndex.map { min(max($0 + by, 0), rows.count - 1) } ?? 0
        session.cursor = rows[i].node.url
        return .handled
    }

    private func jump(toEnd: Bool) -> KeyPress.Result {
        session.cursor = (toEnd ? rows.last : rows.first)?.node.url
        return .handled
    }

    /// ←: closes an open folder, or steps out to the parent folder.
    private func collapseOrParent() -> KeyPress.Result {
        guard let i = cursorIndex else { return move(0) }
        let row = rows[i]
        if row.node.isDirectory, session.expanded.contains(row.node.url) {
            withAnimation(HoneyMotion(appearance, systemReduced: reduce).quick) { session.toggle(row.node) }
        } else if let parent = row.parent {
            session.cursor = parent
        }
        return .handled
    }

    /// →: opens a closed folder, or steps into an open one.
    private func expandOrChild() -> KeyPress.Result {
        guard let i = cursorIndex else { return move(0) }
        let node = rows[i].node
        guard node.isDirectory else { return .handled }
        if !session.expanded.contains(node.url) {
            withAnimation(HoneyMotion(appearance, systemReduced: reduce).quick) { session.toggle(node) }
        } else if let first = node.children.first {
            session.cursor = first.url
        }
        return .handled
    }

    /// Return and Space: a folder opens or closes, a file opens. Space
    /// shows it in the preview tab and the keyboard stays here; Return
    /// opens it to stay and moves the keyboard to its editor; ⌥↩ does
    /// that on the side without the keyboard (Open to the Side).
    private func activate(thenEdit: Bool, toSide: Bool = false) -> KeyPress.Result {
        guard let i = cursorIndex else { return move(0) }
        let node = rows[i].node
        if node.isDirectory {
            withAnimation(HoneyMotion(appearance, systemReduced: reduce).quick) { session.toggle(node) }
        } else if toSide {
            FileRow.open(node.url, keep: true, toSide: true, in: tabs)
        } else if let window = tabs.window {
            SidebarOpen.open(node.url, keep: thenEdit, from: window, keyboard: thenEdit ? .editor : .sidebar)
        }
        return .handled
    }

    /// Typing a name's first letters jumps to the next row that starts with
    /// them, as in Finder.
    private func typeSelect(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]),
              press.characters.count == 1, let c = press.characters.first,
              c.isLetter || c.isNumber || c.isPunctuation else { return .ignored }
        let now = Date()
        typed = now.timeIntervalSince(typedAt) < 1 ? typed + String(c) : String(c)
        typedAt = now
        let rows = rows
        guard !rows.isEmpty else { return .handled }
        let start = cursorIndex ?? 0
        // A fresh letter looks past the current row; more letters refine it.
        let offset = typed.count == 1 ? 1 : 0
        for k in 0..<rows.count {
            let row = rows[(start + offset + k) % rows.count]
            if row.node.name.lowercased().hasPrefix(typed.lowercased()) {
                session.cursor = row.node.url
                break
            }
        }
        return .handled
    }
}

/// The rows, one flat list. SwiftUI goes through all of its lines when the
/// list itself is drawn again, which takes a while for thousands: so it does
/// not follow the keyboard's row, and a press of ↓ leaves it alone.
private struct SidebarList: View {
    let rows: SidebarRows
    /// The folder in which New File… asks for a name, and the file that
    /// Rename… does, in this window.
    let naming: URL?
    let renamed: URL?
    let session: FolderSession
    let tabs: WindowTabs
    let currentFile: URL?
    /// The files open in the window's tabs.
    let marks: [URL: WindowTabs.FileMark]
    /// The keyboard's row has its ring.
    let showsKeyboard: Bool

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 1) {
            ForEach(rows.lines(namingIn: naming)) { line in
                SidebarLineView(line: line, list: self)
            }
        }
    }

    /// One line. It follows the keyboard's row, the open folders and what git
    /// says, and gives its row plain values, so only the rows that change are
    /// drawn.
    struct SidebarLineView: View {
        let line: SidebarLine
        let list: SidebarList

        var body: some View {
            // (In a stack: one view, whichever line it is. With a bare
            // `switch`, the list would make every line to count its views.)
            VStack(alignment: .leading, spacing: 0) {
                switch line {
                case .row(let row):
                    let url = row.node.url, isFolder = row.node.isDirectory
                    let link = row.node.isLink ? list.session.links.targets[url] : nil
                    FileRow(node: row.node, depth: row.depth, session: list.session, tabs: list.tabs,
                            isExpanded: isFolder && list.session.expanded.contains(url), isCurrent: url == list.currentFile,
                            hasCursor: list.showsKeyboard && url == list.session.cursor, isRenamed: url == list.renamed,
                            mark: isFolder ? nil : list.marks[url], git: list.session.git?.mark(of: row.node),
                            link: link, linkWords: row.node.isLink ? words(for: link) : nil)
                case .newFile(let depth):
                    NameRow(session: list.session, depth: depth)
                case .state(let words, _, let depth):
                    RemoteNodeState(words: words, depth: depth)
                }
            }
        }

        private func words(for link: SymbolicLink?) -> String {
            let isRemote = list.session.remote != nil
            return link?.words(from: list.session.links.root, home: isRemote ? "" : NSHomeDirectory()) ?? SymbolicLink.words
        }
    }
}

/// A file or a folder. It gets what it shows as values and reads nothing of
/// the session while it is drawn: SwiftUI then draws it again only when one
/// of them has changed.
private struct FileRow: View {
    let node: FileNode
    let depth: Int
    let session: FolderSession
    let tabs: WindowTabs
    /// A folder that is open.
    let isExpanded: Bool
    /// The file that the window shows.
    let isCurrent: Bool
    /// The keyboard is on it, and the ring says so.
    let hasCursor: Bool
    /// Rename…: a field is in its place.
    let isRenamed: Bool
    /// How the file is open in the window's tabs, if it is: its name is bold
    /// (slanted while it is the preview), and one with unsaved changes has
    /// the tabs' amber dot at the row's end.
    let mark: WindowTabs.FileMark?
    /// How it differs from the last commit: the name has the mark's color,
    /// with a letter at the end of a file's row and a ring at the end of a
    /// folder's.
    let git: GitStatus.Mark?
    /// Of a symbolic link: where it leads, once that is known, and that in
    /// words.
    let link: SymbolicLink?
    let linkWords: String?
    @State private var hovering = false
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// It leads to a folder, which is not in the tree here: the row has no chevron.
    private var isFolderLink: Bool { link?.target == .folder }
    private var isBroken: Bool { link?.isBroken == true }
    private var badge: LinkBadge? { node.isLink ? .of(link) : nil }

    var body: some View {
        #if DEBUG || KIRI_SELFTEST
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no `_ =`
        let _ = SidebarProbe.draw(node.url)
        #endif
        if isRenamed {
            // Rename…: a field in the row's place (not in the button: a
            // click in the field is the field's).
            NameRow(session: session, depth: depth, icon: FileIcon.forFile(named: node.name),
                    isFolder: isFolderLink, badge: badge, name: node.name, label: "Name of \(node.name)")
        } else {
            row
        }
    }

    private var row: some View {
        let isOpen = isCurrent || mark != nil
        let ink = git.map { Color(nsColor: .honeyFixed($0.ink(in: Honey.theme))) }
        return Button {
            session.cursor = node.url
            if node.isDirectory {
                withAnimation(HoneyMotion(appearance, systemReduced: reduce).quick) { session.toggle(node) }
            } else {
                // ⌥-click: to the side, to stay.
                open(keep: false, toSide: NSEvent.modifierFlags.contains(.option))
            }
        } label: {
            HStack(spacing: 6) {
                Group {
                    if node.isDirectory {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .heavy))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .foregroundStyle(Color.honeyMuted)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 10)
                // A folder is amber; a file has its kind's shape in its
                // language's syntax color (`FileIcon`), from its name alone.
                let icon = node.isDirectory || isFolderLink ? nil : FileIcon.forFile(named: node.name)
                let tint = icon == nil ? Color.honeyAccentInk : isBroken ? nil : icon?.tint.map { Color.honey($0.token) }
                Image(systemName: icon?.symbol ?? "folder.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint ?? Color.honeyMuted)
                    .frame(width: 16)
                    .linkBadge(badge)
                    .background {
                        // (Only a link's row has this: it asks where it leads
                        // while it is on the screen.)
                        if node.isLink {
                            Color.clear
                                .onAppear { session.links.appeared(node.url) }
                                .onDisappear { session.links.disappeared(node.url) }
                        }
                    }
                Text(node.name)
                    .font(mark?.preview == true ? .honeyOblique(.subheadline, weight: .bold)
                          : .honey(.subheadline, weight: isOpen ? .bold : .semibold))
                    .foregroundStyle(isBroken ? Color.honeyMuted : ink ?? (isOpen ? Color.honeyFg : Color.honeyFg.opacity(0.85)))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if let git, let ink {
                    Group {
                        if node.isDirectory {
                            // (Not a dot: that is a file's unsaved changes.)
                            Circle().strokeBorder(ink, lineWidth: 1.5).frame(width: 7, height: 7)
                        } else {
                            Text(git.letter).font(.honey(.caption, weight: .bold)).foregroundStyle(ink)
                        }
                    }
                    .frame(width: 14)
                    .transition(.opacity)
                }
                if mark?.edited == true {
                    Circle().fill(Color.honeyAccent).frame(width: 7, height: 7)
                        .padding(.trailing, 4)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(HoneyMotion(appearance, systemReduced: reduce).quick, value: mark?.edited)
            .animation(HoneyMotion(appearance, systemReduced: reduce).quick, value: git)
            .padding(.leading, 6 + CGFloat(depth) * 14)
            .padding(.trailing, 6)
            .frame(height: 26)
            .background {
                if hasCursor {
                    Capsule().fill(isCurrent ? Color.honeyAccentSoft : Color.honeySurface2)
                        .overlay { Capsule().strokeBorder(Color.honeyFocus, lineWidth: 2) }
                } else if isCurrent {
                    Capsule().fill(Color.honeyAccentSoft)
                } else if hovering {
                    Capsule().fill(Color.honeySurface2.opacity(0.7))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A double-click keeps the file's tab. Beside the button, not in
        // its place: the first click shows the file at once.
        .simultaneousGesture(TapGesture(count: 2).onEnded { if !node.isDirectory { open(keep: true) } })
        .modifier(KeepOpenAction(isFile: !node.isDirectory && !isFolderLink, keep: { open(keep: true) },
                                 toSide: { open(keep: true, toSide: true) }))
        .contextMenu {
            SidebarMenuItems(groups: SidebarMenu.groups(for: node.isDirectory ? .folder(node.url) : isFolderLink ? .folderLink(node.url) : .file(node.url),
                                                        session: session, window: tabs.window))
        }
        .focusable(false) // the sidebar takes the keys, not each row
        .onHover { hovering = $0 }
        .help((node.url.remote?.description ?? node.url.path) + (linkWords.map { "\n" + $0 } ?? "") + (git.map { "\nGit: \($0.words(isFolder: node.isDirectory))" } ?? ""))
        // The tree in words, since SwiftUI has no outline to say
        // it is: a folder is open or closed, and a row inside one
        // says how deep it is.
        .accessibilityLabel(node.isDirectory || isFolderLink ? "\(node.name), folder" : node.name)
        .accessibilityValue(Self.spokenState(folderExpanded: node.isDirectory ? isExpanded : nil, mark: mark, git: git, link: linkWords, depth: depth))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func open(keep: Bool, toSide: Bool = false) { Self.open(node.url, keep: keep, toSide: toSide, in: tabs) }

    /// A click on a file's row shows it in the preview tab; the second
    /// click of a double-click keeps it. ⌥-click opens it to the side, to
    /// stay, with the keyboard in its editor.
    static func open(_ url: URL, keep: Bool, toSide: Bool = false, in tabs: WindowTabs) {
        guard let window = tabs.window else { return }
        if toSide {
            SidebarOpen.open(url, keep: true, from: window, keyboard: .editor, toSide: .sidebar)
        } else {
            SidebarOpen.open(url, keep: keep, from: window)
        }
    }
}

extension FileRow {
    /// What VoiceOver hears after a row's name: "expanded" or "collapsed"
    /// for a folder, "Open", "Open, edited" or "Preview" for a file in a
    /// tab, "modified" and so on for one that differs from the last commit,
    /// where a symbolic link leads, and "level 2" and deeper for a row inside
    /// a folder.
    static func spokenState(folderExpanded: Bool?, mark: WindowTabs.FileMark?, git: GitStatus.Mark?, link: String? = nil, depth: Int) -> String {
        var parts = [link].compactMap { $0 }
        if let folderExpanded { parts.append(folderExpanded ? "expanded" : "collapsed") }
        if let mark { parts.append(mark.preview ? "Preview" : mark.edited ? "Open, edited" : "Open") }
        if let git { parts.append(git.words(isFolder: folderExpanded != nil)) }
        if depth > 0 { parts.append("level \(depth + 1)") }
        return parts.joined(separator: ", ")
    }
}

/// "Open in a Tab" for VoiceOver and Voice Control, which have no
/// double-click: what a double-click on a file's row does; and "Open to
/// the Side", a ⌥-click.
private struct KeepOpenAction: ViewModifier {
    let isFile: Bool
    let keep: () -> Void
    let toSide: () -> Void

    func body(content: Content) -> some View {
        if isFile {
            content.accessibilityAction(named: "Open in a Tab", keep)
                .accessibilityAction(named: WindowTabs.openToSideTitle, toSide)
        } else {
            content
        }
    }
}

/// The field a name is typed into in place: Return gives it, Escape or
/// the keyboard going elsewhere gives it up. A paper-colored well with
/// the Honey focus ring, red while the name can't be used.
private struct NameField: View {
    let session: FolderSession
    /// What the field starts with: the file's name, or nothing.
    let name: String
    let label: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous)
        TextField("File name", text: $text)
            .textFieldStyle(.plain)
            .font(.honey(.subheadline, weight: .semibold))
            .foregroundStyle(Color.honeyFg)
            .focused($focused)
            .onSubmit { session.commitEdit(text) }
            .onChange(of: text) { if session.editProblem != nil { session.editProblem = nil } }
            .onChange(of: focused) { was, now in if was, !now { session.cancelEdit() } }
            .onAppear {
                text = name
                focused = true
            }
            .padding(.horizontal, 5)
            .frame(height: 22)
            .background(Color.honeySurface, in: shape)
            .overlay { shape.strokeBorder(session.editProblem == nil ? Color.honeyFocus : Color.honeyDanger, lineWidth: 2) }
            .accessibilityLabel(label)
    }
}

/// A row whose name is being typed: New File… (an empty field at the top
/// of its folder) or Rename… (the file's row, with its name).
private struct NameRow: View {
    let session: FolderSession
    let depth: Int
    var icon = FileIcon.document
    /// A link to a folder.
    var isFolder = false
    var badge: LinkBadge?
    var name = ""
    var label = "Name of the new file"

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Color.clear.frame(width: 10)
                Image(systemName: isFolder ? "folder.fill" : icon.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isFolder ? Color.honeyAccentInk : icon.tint.map { Color.honey($0.token) } ?? Color.honeyMuted)
                    .frame(width: 16)
                    .linkBadge(badge)
                NameField(session: session, name: name, label: label)
            }
            .padding(.leading, 6 + CGFloat(depth) * 14)
            .padding(.trailing, 6)
            .frame(height: 26)
            if let problem = session.editProblem { NameProblem(text: problem, depth: depth) }
        }
        // Escape in the field (on the row, as the find bar has it on the
        // bar: the field itself is not told).
        .onExitCommand { session.cancelEdit() }
    }
}

/// Why the name typed can't be used, under its field.
private struct NameProblem: View {
    let text: String
    let depth: Int

    var body: some View {
        Text(text)
            .font(.honey(.caption, weight: .semibold))
            .foregroundStyle(Color.honeyDanger)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 6 + CGFloat(depth) * 14 + 38)
            .padding(.trailing, 6)
            .padding(.bottom, 3)
            .accessibilityHidden(true) // announced when it appears
    }
}
