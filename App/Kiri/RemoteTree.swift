import AppKit
import KiriKit
import SwiftUI

extension URL {
    /// The file or folder at `path` in this folder.
    nonisolated func below(_ path: String) -> URL {
        if let remote { return remote.child(path)?.url ?? self }
        return appendingPathComponent(path).standardizedFileURL
    }
}

extension RemoteLocation {
    /// Its URL as a folder's: with a slash at the end, as Open Recent tells
    /// folders by.
    nonisolated var folderURL: URL { path == "/" ? url : URL(string: url.absoluteString + "/") ?? url }
}

/// What a folder window's sidebar does for a folder on a host. Every reading
/// takes a while and may fail, so the tree never asks for one while it is
/// drawn: a folder is read when it opens, when Kiri comes to the front and on
/// Refresh, and what was there before stays until the answer is in.
@Observable final class RemoteTree {
    enum Phase: Equatable {
        /// Not connected, and nobody has asked for it: a window that came
        /// back at launch.
        case idle
        case reading
        case ready
        case failed(RemoteFile.Failure)
    }

    private(set) var phase = Phase.idle
    let location: RemoteLocation
    /// (It owns the tree. Work under way holds on to it, too: its window can
    /// close before the host answers.)
    @ObservationIgnored private unowned let session: FolderSession
    /// What waits for a folder that is being read.
    @ObservationIgnored private var waiting: [URL: [(Error?) -> Void]] = [:]
    /// The person waits for the folder to be read again (Refresh).
    @ObservationIgnored private var saysProblem = false
    /// A name that was given is on its way to the host.
    @ObservationIgnored private var isNaming = false

    var host: RemoteHost { RemoteHosts.host(of: location) }

    init(_ location: RemoteLocation, session: FolderSession) {
        self.location = location
        self.session = session
    }

    // MARK: Reading

    /// Reads the folder, connecting first if need be.
    func load() {
        guard phase != .reading, phase != .ready else { return }
        phase = .reading
        read(session.root)
        // (A turn later: the window of a folder that opens is made after it.)
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = FolderSessions.window(of: session) else { return }
            host.window = window
            // Connect in the sidebar is for the file beside it, too.
            window.tabs.selectedTab?.document.remote?.loadIfFailed()
        }
    }

    /// The host is connected, for something else: the folder needs no asking.
    func hostConnected() { if phase != .ready { load() } }

    /// Reads the folder and the open ones in it again.
    /// - Parameter isAsked: the person asked for it, and hears when the
    ///   folder can't be read.
    func refresh(isAsked: Bool = false) {
        guard phase == .ready else { load(); return }
        if isAsked { saysProblem = true }
        read(session.root)
        for row in session.visibleRows() where row.node.isDirectory && session.expanded.contains(row.node.url) { read(row.node) }
    }

    /// Kiri came to the front.
    func checkForChanges() { if phase == .ready, host.isConnected { refresh() } }

    /// Something was made in the folder at `url`.
    func folderChanged(_ url: URL) {
        if phase == .ready, let node = session.node(at: url), node.hasRead { read(node) }
    }

    #if DEBUG || KIRI_SELFTEST
    /// Makes each reading take longer, as on a host far away.
    static var selfTestDelay: Duration?
    #endif

    /// What one reading of a folder found.
    nonisolated private struct Reading: Sendable {
        var items: FileNode.Contents = []
        var links: [URL: SymbolicLink] = [:]
        /// Of the folder that the window shows: its path without links.
        var root: String?
    }

    /// Reads one folder of the tree. `then` runs once that is done, and gets
    /// why the folder could not be read, if it couldn't.
    func read(_ node: FileNode, then: ((Error?) -> Void)? = nil) {
        guard let folder = node.url.remote else { return }
        let isRead = waiting[node.url] != nil
        waiting[node.url, default: []] += then.map { [$0] } ?? []
        guard !isRead else { return }
        node.isReading = true
        let host = host, hidden = FileNode.hidden, session = session, isRoot = node === session.root
        #if DEBUG || KIRI_SELFTEST
        let delay = Self.selfTestDelay
        #endif
        Task.detached {
            #if DEBUG || KIRI_SELFTEST
            if let delay { try? await Task.sleep(for: delay) }
            #endif
            let result: Result<Reading, Error>
            do {
                let client = try await host.files()
                let at = try await RemoteFiles.resolve(folder, on: client)
                var found = Reading()
                for entry in try await client.list(at.path).filter({ !hidden.contains($0.name) }).sorted(by: RemoteBrowser.order) {
                    guard let url = folder.child(entry.name)?.url else { continue }
                    // (A link to a folder stays with the folders, and is none itself.)
                    let isLink = entry.link != nil
                    found.items.append(.init(url: url, isFolder: entry.attributes.kind == .folder && !isLink, isLink: isLink))
                    if let link = entry.link { found.links[url] = link }
                }
                if isRoot { found.root = try? await client.realpath(at.path) }
                result = .success(found)
            } catch { result = .failure(error) }
            OnMain.run { withExtendedLifetime(session) { self.finish(node, result) } }
        }
    }

    private func finish(_ node: FileNode, _ result: Result<Reading, Error>) {
        node.isReading = false
        let isRoot = node === session.root
        var problem: Error?
        switch result {
        case .success(let found):
            if isRoot {
                saysProblem = false
                session.links.setRoot(found.root)
            }
            session.links.take(found.links)
            // (A folder that is still there keeps what it has read.)
            let old = Dictionary(node.children.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            node.take(found.items.map { item in
                if let same = old[item.url], same.isDirectory == item.isFolder, same.isLink == item.isLink { return same }
                return FileNode(item)
            })
            if isRoot, phase != .ready { phase = .ready }
        case .failure(let error):
            problem = error
            // What was read before stays, when the host is out of reach.
            if isRoot, saysProblem {
                saysProblem = false
                if node.hasRead, !(error is RemoteCancelled) { tell(error) }
            }
            if !node.hasRead {
                node.problem = error is RemoteCancelled ? nil : RemoteFiles.describe(error)
                if isRoot {
                    phase = if case SFTPError.closed(let end) = error { .failed(RemoteFile.failure(for: end, host: host.shortName)) } else {
                        node.problem.map { .failed(.init(title: "“\(location.name)” did not open", text: $0)) } ?? .idle
                    }
                }
                if !isRoot, node.problem == nil, session.expanded.remove(node.url) != nil { session.expansion.didNotOpen(node.url) }
            }
        }
        session.treeChanged()
        if problem == nil, isRoot || session.expanded.contains(node.url) { session.expansion.folderWasRead() }
        for then in waiting.removeValue(forKey: node.url) ?? [] { then(problem) }
    }

    private func tell(_ error: Error) {
        guard let window = FolderSessions.window(of: session), window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "“\(location.name)” could not be read again"
        alert.informativeText = if case SFTPError.closed(let end) = error { RemoteFile.failure(for: end, host: host.shortName).text } else {
            RemoteFiles.describe(error)
        }
        alert.beginSheetModal(for: window)
    }

    /// Opens the folders on the way to `path`, one after another as each is
    /// read, and says when the row is there.
    func open(downTo path: String, then done: @escaping () -> Void) {
        var names = path.split(separator: "/").map(String.init)[...]
        func next(_ node: FileNode) {
            guard let name = names.popFirst(), !names.isEmpty else { done(); return }
            guard let child = node.children.first(where: { $0.name == name }), child.isDirectory else { done(); return }
            if session.expanded.insert(child.url).inserted { session.expansion.opened(child.url) }
            if child.hasRead { next(child) } else { read(child) { _ in next(child) } }
        }
        next(session.root)
    }

    // MARK: Files

    /// Every file under the folder, for the palette and the sidebar's find
    /// (`FolderIndex`): with `find` on the host, or when that can't be had
    /// (or prints too much), over SFTP from the top.
    nonisolated static func files(under folder: RemoteLocation, on host: RemoteHost) async throws -> RemoteScripts.Found {
        let client = try await host.files()
        let root = try await RemoteFiles.resolve(folder, on: client).path
        let skipped = FolderIndex.skippedFolders, skippedFiles = FolderIndex.skippedFiles, most = 8 << 20
        if let output = try? await host.connection.run(RemoteScripts.files(under: root, skipping: skipped), limit: most), output.count < most {
            return RemoteScripts.paths(in: output, limit: FolderIndex.limit, skipping: skippedFiles)
        }
        try Task.checkCancellation()
        return try await RemoteScripts.walk(root, on: client, limit: FolderIndex.limit, skipping: skipped, files: skippedFiles)
    }

    /// New File… or Rename…: does it on the host. The field stays up until
    /// the host has answered, and says what was wrong.
    func commit(_ edit: SidebarEdit, name: String, in window: NSWindow?) {
        guard !isNaming else { return }
        if name == "." || name == ".." || name.contains("/") {
            session.say("A name can't be “.” or “..”, or have / in it.")
            return
        }
        let folder: RemoteLocation?
        var old: RemoteLocation?
        switch edit {
        case .newFile(let url): folder = url.remote
        case .rename(let url):
            old = url.remote
            folder = old?.parent
        }
        guard let folder, let new = folder.child(name) else { return }
        isNaming = true
        let host = host, source = old, session = session
        Task.detached {
            var problem: String?
            do {
                let client = try await host.files()
                // (Capitals alone may change where the host ignores them.)
                let sameName = source?.name.lowercased() == name.lowercased()
                if !sameName, (try? await client.stat(new.path)) != nil {
                    problem = "“\(name)” is already in this folder."
                } else if let source {
                    try await client.rename(source.path, to: new.path)
                } else {
                    try await client.close(try await client.open(new.path, [.write, .create, .exclusive]))
                }
            } catch is RemoteCancelled { problem = "Kiri is not connected to \(host.shortName)." } catch { problem = RemoteFiles.describe(error) }
            let answer = problem
            OnMain.run { withExtendedLifetime(session) { self.committed(edit, new, from: source, problem: answer, in: window) } }
        }
    }

    private func committed(_ edit: SidebarEdit, _ new: RemoteLocation, from old: RemoteLocation?, problem: String?, in window: NSWindow?) {
        isNaming = false
        if let problem {
            // (Unless the name was given up meanwhile.)
            if session.editing == edit { session.say(problem) }
            return
        }
        if let old {
            RemoteRecents.moved(old, to: new)
            (NSDocumentController.shared.document(for: old.url) as? KiriDocument)?.remote?.moved(to: new)
        }
        if session.editing == edit { session.cancelEdit() }
        let parent = session.node(at: new.parent.url) ?? session.root
        read(parent) { [session] _ in session.cursor = new.url }
        if old == nil, let window { SidebarOpen.open(new.url, keep: true, from: window, keyboard: .editor) }
    }
}

extension FolderSession {
    /// The row of the folder at `url`, if the tree has read that far.
    func node(at url: URL) -> FileNode? {
        if url == root.url { return root }
        return rows.row(at: url)?.node
    }
}

/// In place of the sidebar's rows while a folder on a host isn't here.
struct RemoteTreeState: View {
    let tree: RemoteTree
    @Environment(\.honeyOffscreen) private var offscreen

    var body: some View {
        VStack(spacing: 10) {
            switch tree.phase {
            case .idle:
                text("Not connected to \(tree.host.shortName).")
                Button("Connect") { tree.load() }.buttonStyle(.honeyGlass)
            case .reading:
                if !offscreen { ProgressView().controlSize(.small) }
                text(tree.host.isConnected ? "Reading the folder…" : "Connecting to \(tree.host.shortName)…")
            case .failed(let why):
                Text(why.title)
                    .font(.honey(.subheadline, weight: .bold))
                    .foregroundStyle(Color.honeyFg)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                text(why.text)
                if let detail = why.detail { text(detail).textSelection(.enabled) }
                Button("Try Again") { tree.load() }.buttonStyle(.honeyGlass)
            case .ready:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 18)
        .frame(maxWidth: .infinity)
    }

    private func text(_ words: String) -> some View {
        Text(words)
            .font(.honey(.subheadline, weight: .semibold))
            .foregroundStyle(Color.honeyMuted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension FileNode {
    /// What stands under an open folder of a host that has no rows yet: that
    /// it is being read, or why it can't be.
    var remoteState: String? {
        guard isRemote, !hasRead else { return nil }
        return problem ?? (isReading ? "Reading…" : nil)
    }
}

/// The line for `FileNode.remoteState` (`SidebarLine.state`).
struct RemoteNodeState: View {
    let words: String
    let depth: Int

    var body: some View {
        Text(words)
            .font(.honey(.caption, weight: .semibold))
            .foregroundStyle(Color.honeyMuted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 6 + CGFloat(depth) * 14 + 38)
            .padding(.trailing, 6)
            .frame(minHeight: 22)
    }
}
