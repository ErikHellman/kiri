import AppKit
import KiriKit

/// Where the symbolic links of a folder window's sidebar lead: a row shows
/// at once as a link, which reading its folder says, and this finds the rest
/// of it, a file, a folder or nothing.
///
/// A target can be on a disk that is asleep, so it is looked for off the
/// main thread, and only for the rows that are on the screen. The row shows
/// it when it is there. What was known stays until the next answer. Of a
/// folder on a host, the reading of the folder says it (`RemoteTree`).
@Observable final class FolderLinks {
    private(set) var targets: [URL: SymbolicLink] = [:]
    /// The real path of the folder, from which a target in it is named.
    @ObservationIgnored private(set) var root: String?

    @ObservationIgnored private let isRemote: Bool
    /// The links that are on the screen.
    @ObservationIgnored private var showing: Set<URL> = []
    @ObservationIgnored private var asking: Set<URL> = []
    /// Something changed while they were asked about.
    @ObservationIgnored private var again: Set<URL> = []
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?

    /// (Not tasks: a disk that doesn't answer would keep a thread of those
    /// that all tasks share. It keeps one of these.)
    @ObservationIgnored private let queue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        return queue
    }()

    init(isRemote: Bool) {
        self.isRemote = isRemote
        guard !isRemote else { return }
        // A target outside the folder can come and go unseen.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    deinit {
        activeObserver.map(NotificationCenter.default.removeObserver)
        queue.cancelAllOperations()
    }

    func setRoot(_ path: String?) { root = path }

    /// A row of the link at `url` came on the screen, or left it.
    func appeared(_ url: URL) {
        guard !isRemote else { return }
        showing.insert(url)
        ask(url)
    }

    func disappeared(_ url: URL) { showing.remove(url) }

    /// The links on the screen are looked at again.
    func refresh() { for url in showing { ask(url) } }

    /// What a folder on a host says of the links in it.
    func take(_ found: [URL: SymbolicLink]) {
        if found.contains(where: { targets[$0.key] != $0.value }) { targets.merge(found) { _, new in new } }
    }

    private func ask(_ url: URL) {
        guard asking.insert(url).inserted else { again.insert(url); return }
        let path = url.path
        queue.addOperation { [weak self] in
            let target = SymbolicLink(at: path)
            OnMain.run { self?.answered(url, target) }
        }
    }

    private func answered(_ url: URL, _ target: SymbolicLink?) {
        asking.remove(url)
        // (Nil: a file has taken its place, and the row is about to say so.)
        if let target, targets[url] != target { targets[url] = target }
        if again.remove(url) != nil, showing.contains(url) { ask(url) }
    }
}
