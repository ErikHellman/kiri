import AppKit
import KiriKit

/// The git marks of a folder window's sidebar: which files and folders
/// differ from the last commit. One for each folder on this Mac that is open.
///
/// Git is asked off the main thread, for the first time once the sidebar
/// shows, and again when something changes on disk (`FolderWatcher`) or Kiri
/// comes back to the front. The old marks stay until the answer is there.
///
/// View ▸ Git Changes turns it off, together with the marks in the gutter.
@Observable final class FolderGit {
    /// Nil until git has answered, and for a folder that is in no repository.
    private(set) var status: GitStatus?

    @ObservationIgnored private let root: URL
    /// What every path of the tree starts with.
    @ObservationIgnored private let base: String
    /// The sidebar has shown.
    @ObservationIgnored private var hasStarted = false
    /// Git is running, or resting after it has.
    @ObservationIgnored private var run: Task<Void, Never>?
    /// Something changed meanwhile.
    @ObservationIgnored private var again = false
    @ObservationIgnored private var shown = EditorChanges.isOn
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: NSObjectProtocol?

    /// From the sidebar's first appearance to git's first start: the window
    /// is drawn by then, and the launch doesn't share the processor with git.
    static let startDelay = Duration.milliseconds(200)
    /// Git rests this long after an answer, and `restFactor` times as long
    /// as the answer took if that is longer: a build that writes files all
    /// the time must not keep git running all the time.
    static let rest = Duration.seconds(1)
    static let restFactor = 5

    init(root: URL) {
        self.root = root
        base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        // What FSEvents doesn't say: a commit in a worktree, or of a folder
        // below the root of its repository, whose `.git` is elsewhere.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.preferenceChanged() }
        }
    }

    deinit {
        activeObserver.map(NotificationCenter.default.removeObserver)
        defaultsObserver.map(NotificationCenter.default.removeObserver)
        run?.cancel()
    }

    /// The mark of a row of the tree.
    func mark(of node: FileNode) -> GitStatus.Mark? {
        guard let status, !status.isEmpty else { return nil }
        let path = node.url.path
        guard path.hasPrefix(base) else { return nil }
        return status.mark(of: String(path.dropFirst(base.count)), isFolder: node.isDirectory)
    }

    // MARK: Asking git

    /// The sidebar of a tab shows: the first one starts it.
    func sidebarAppeared() {
        guard !hasStarted else { return }
        hasStarted = true
        refresh(after: Self.startDelay)
    }

    /// Something changed in the folders `names` down from the root.
    func changed(in folders: [[String]]) {
        if folders.contains(where: { GitStatus.isAffected(by: $0, hidden: FileNode.hidden) }) { refresh() }
    }

    /// Asks git now, or as soon as it has rested.
    func refresh() { refresh(after: .zero) }

    private func refresh(after delay: Duration) {
        guard hasStarted, shown else { return }
        guard run == nil else { again = true; return }
        run = Task { [weak self, root] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let clock = ContinuousClock(), start = clock.now
            let status = await GitRunner.status(of: root)
            guard !Task.isCancelled else { return }
            self?.answered(status)
            try? await Task.sleep(for: max(Self.rest, (clock.now - start) * Self.restFactor))
            guard !Task.isCancelled else { return }
            self?.rested()
        }
    }

    private func answered(_ new: GitStatus?) {
        if status != new { status = new }
    }

    private func rested() {
        run = nil
        guard again else { return }
        again = false
        refresh()
    }

    private func preferenceChanged() {
        let on = EditorChanges.isOn
        guard on != shown else { return }
        shown = on
        if on { refresh(); return }
        run?.cancel()
        run = nil
        again = false
        if status != nil { status = nil }
    }
}
