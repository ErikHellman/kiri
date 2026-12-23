import AppKit
import KiriKit

// The branch in the top bar (`BranchLabel`): which repository the window's
// file is in (`WindowBranch`), and what that has checked out
// (`RepositoryState`), asked again when something changes on disk.

/// What one repository has checked out, and whether it has uncommitted
/// changes. The windows that show files of the repository share it, and it
/// follows the disk for as long as one of them does.
@Observable final class RepositoryState {
    let root: URL
    /// Nil until git has answered, and when it can't.
    private(set) var state: GitState?

    @ObservationIgnored private var run: Task<Void, Never>?
    /// Something changed while git was running, or resting after it.
    @ObservationIgnored private var again = false
    @ObservationIgnored private var watchers: [FolderWatcher] = []
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?

    /// Git rests this long after an answer, and `restFactor` times as long
    /// as the answer took if that is longer: a build that writes files all
    /// the time must not keep git running all the time.
    static let rest = Duration.seconds(1)
    static let restFactor = 5

    private struct Weak { weak var state: RepositoryState? }
    private static var shared: [String: Weak] = [:]

    /// The one for the repository at `root`.
    static func at(_ root: URL) -> RepositoryState {
        if let state = shared[root.path]?.state { return state }
        shared = shared.filter { $0.value.state != nil }
        let state = RepositoryState(root: root)
        shared[root.path] = Weak(state: state)
        return state
    }

    private init(root: URL) {
        self.root = root
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    deinit {
        activeObserver.map(NotificationCenter.default.removeObserver)
        run?.cancel()
    }

    /// Asks git now, or as soon as it has rested.
    func refresh() {
        guard run == nil else { again = true; return }
        run = Task { [weak self, root] in
            let clock = ContinuousClock()
            let start = clock.now
            let state = await GitRunner.state(of: root)
            guard !Task.isCancelled else { return }
            self?.answered(state)
            try? await Task.sleep(for: max(Self.rest, (clock.now - start) * Self.restFactor))
            guard !Task.isCancelled else { return }
            self?.rested()
        }
    }

    private func answered(_ new: GitState?) {
        if state != new { state = new }
        if watchers.isEmpty { watch() }
    }

    private func rested() {
        run = nil
        guard again else { return }
        again = false
        refresh()
    }

    // MARK: The disk

    /// Follows the files of the repository, and its git folder where that
    /// is elsewhere. (Of a repository of the whole home folder only the
    /// git folder: something always changes in the rest.)
    private func watch() {
        let git = GitRepository.gitFolder(of: root)
        let holdsHome = GitRunner.holdsHome(root)
        if !holdsHome { follow(root) { GitRepository.affectsState($0, skipping: FolderIndex.skippedFolders) } }
        if holdsHome || FolderChanges.names(of: git.path, under: root.path) == nil {
            follow(git) { GitRepository.affectsState([".git"] + $0, skipping: []) }
        }
    }

    private func follow(_ folder: URL, matters: @escaping @Sendable ([String]) -> Bool) {
        // FSEvents names folders as they are on disk, past any link.
        let real = realpath(folder.path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? folder.path
        let watcher = FolderWatcher(path: real) { [weak self] folders in
            let changed = folders?.contains { FolderChanges.names(of: $0, under: real).map(matters) ?? false } ?? true
            guard changed, let self else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.refresh() } }
        }
        if let watcher { watchers.append(watcher) }
    }
}

/// The repository of the file that a window shows: of the file's folder,
/// or of the window's folder while the document has no file. None for a file
/// on a host.
@Observable final class WindowBranch {
    private(set) var repository: RepositoryState?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?

    init() {
        // `git init` in a terminal shows when Kiri comes back to the front.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    deinit {
        activeObserver.map(NotificationCenter.default.removeObserver)
        lookup?.cancel()
    }

    /// The folder to look from, for a tab that shows `document`.
    static func folder(of document: KiriDocument, in session: FolderSession?) -> URL? {
        if document.remote != nil { return nil }
        if let file = document.place { return file.standardizedFileURL.deletingLastPathComponent() }
        return session?.remote == nil ? session?.root.url : nil
    }

    func follow(_ folder: URL?) {
        self.folder = folder
        look()
    }

    /// (The old repository stays until the answer: most often it is the
    /// same one.)
    private func look() {
        lookup?.cancel()
        guard let folder else {
            if repository != nil { repository = nil }
            return
        }
        lookup = Task(priority: .utility) { [weak self] in
            let root = await GitRunner.repository(holding: folder)
            guard let self, !Task.isCancelled, repository?.root != root else { return }
            repository = root.map(RepositoryState.at)
        }
    }
}
