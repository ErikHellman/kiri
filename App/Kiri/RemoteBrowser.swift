import AppKit
import KiriKit

/// What the Open Remote panel (`PaletteController.Kind.remote`) lists for
/// what is typed: hosts first, then, once a host and a colon are there, the
/// folder on that host the path is in. Choosing a host or a folder types it
/// into the field, so the keyboard alone gets to any file.
final class RemoteBrowser {
    /// Tells the panel that there is something new to list.
    var changed: () -> Void = {}
    /// What the panel says at the end of its field while it waits.
    private(set) var status: String?
    /// Why a folder could not be listed.
    private(set) var problem: String?

    private weak var window: NSWindow?
    /// The hosts of the person's ssh configuration.
    private var configured: [String] = []
    /// The folders read since the panel opened.
    private var folders: [RemoteLocation: (at: RemoteLocation, entries: [SFTPEntry])] = [:]
    private var failed: [RemoteLocation: String] = [:]
    /// The folder that is being read, or about to be.
    private var reading: RemoteLocation?
    private var work: DispatchWorkItem?
    private var closed = false

    init(window: NSWindow?) {
        self.window = window
        Task { [weak self] in
            let names = await RemoteHosts.configured()
            guard let self, !self.closed else { return }
            self.configured = names
            self.changed()
        }
    }

    func close() {
        closed = true
        work?.cancel()
    }

    /// A typed text as its host and what follows the colon.
    static func split(_ text: String) -> (host: String, path: String)? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let colon = text.firstIndex(of: ":"), let host = RemoteLocation(host: String(text[..<colon]), path: "/")?.host else { return nil }
        return (host, String(text[text.index(after: colon)...]))
    }

    /// - Parameter typed: the person is typing: the host is asked a moment
    ///   after the last key.
    func rows(for text: String) -> [PaletteRow] {
        status = nil
        problem = nil
        guard let (host, path) = Self.split(text) else {
            work?.cancel()
            reading = nil
            return hostRows(text.trimmingCharacters(in: .whitespaces))
        }
        // "host:" and "host:~" are the home folder.
        let whole = path.isEmpty || path == "~" ? "~/" : path
        guard whole.hasPrefix("/") || whole.hasPrefix("~/"), let slash = whole.lastIndex(of: "/"),
              let folder = RemoteLocation(host: host, path: String(whole[...slash])) else {
            problem = "A path on a host starts with / or with ~/ for your home folder there."
            return []
        }
        let name = String(whole[whole.index(after: slash)...])
        if let (at, entries) = folders[folder] {
            reading = nil
            return fileRows(entries, in: at, prefix: "\(host):\(whole[...slash])", name: name)
        }
        var rows: [PaletteRow] = []
        if !name.isEmpty, let file = folder.child(name) { rows.append(Self.open(file)) }
        if let why = failed[folder] {
            problem = why
        } else {
            status = RemoteHosts.host(host).isConnected ? "Reading the folder…" : "Connecting…"
            read(folder)
        }
        return rows
    }

    /// Asks again for what could not be read.
    func forgetFailures() { failed = [:] }

    // MARK: Rows

    private func hostRows(_ text: String) -> [PaletteRow] {
        let recent = RemoteRecents.hosts
        let hosts = recent + configured.filter { !recent.contains($0) }
        let query = FuzzyQuery(text)
        var rows: [PaletteRow] = []
        if query.isEmpty {
            rows = hosts.map { Self.host($0, recent: recent.contains($0)) }
        } else {
            let ranked = query.rank(hosts.map { FuzzyCandidate($0) }, limit: PaletteController.rowLimit) ?? []
            rows = ranked.map { Self.host(hosts[$0.index], recent: recent.contains(hosts[$0.index]), marks: $0.match.ranges) }
        }
        let locations = RemoteRecents.entries.compactMap { entry in entry.url.remote.map { (entry.url, $0.description) } }
        if query.isEmpty {
            rows += locations.map { Self.recent($0.0, $0.1) }
        } else {
            rows += (query.rank(locations.map { FuzzyCandidate($0.1, isPath: true) }, limit: PaletteController.rowLimit) ?? [])
                .map { Self.recent(locations[$0.index].0, locations[$0.index].1, marks: $0.match.ranges) }
        }
        // A host that is in no list.
        if !hosts.contains(text), RemoteLocation.isHost(text) {
            rows.append(PaletteRow(action: .remoteText(text + ":~/"), symbol: "network", title: text, detail: "connect"))
        }
        return rows
    }

    private static func host(_ name: String, recent: Bool, marks: [Range<Int>] = []) -> PaletteRow {
        PaletteRow(action: .remoteText(name + ":~/"), symbol: "network", title: name, titleMarks: marks, detail: recent ? "recent" : "")
    }

    private static func recent(_ url: URL, _ path: String, marks: [Range<Int>] = []) -> PaletteRow {
        .file(url.hasDirectoryPath ? .folder(url) : .file(url), path: path, marks: marks)
    }

    private static func open(_ location: RemoteLocation) -> PaletteRow {
        PaletteRow(action: .file(location.url), symbol: "arrow.up.forward", title: "Open \(location.name)", detail: location.parent.path)
    }

    private func fileRows(_ entries: [SFTPEntry], in folder: RemoteLocation, prefix: String, name: String) -> [PaletteRow] {
        func row(_ entry: SFTPEntry, _ marks: [Range<Int>] = []) -> PaletteRow? {
            let badge = entry.link.map(LinkBadge.of)
            if entry.attributes.kind == .folder {
                return PaletteRow(action: .remoteText(prefix + entry.name + "/"), symbol: "folder", title: entry.name, titleMarks: marks, detail: "", link: badge)
            }
            guard let location = folder.child(entry.name) else { return nil }
            let icon = FileIcon.forFile(named: entry.name)
            return PaletteRow(action: .file(location.url), symbol: icon.symbol, tint: badge == .broken ? nil : icon.tint, title: entry.name, titleMarks: marks,
                              detail: "", link: badge)
        }
        if name.isEmpty {
            let open = PaletteRow(action: .folder(folder.folderURL), symbol: "sidebar.left", title: "Open this folder", detail: folder.path)
            // What starts with a dot comes last.
            let hidden = entries.filter { $0.name.hasPrefix(".") }, plain = entries.filter { !$0.name.hasPrefix(".") }
            return [open] + (plain + hidden).compactMap { row($0) }
        }
        let query = FuzzyQuery(name)
        var rows = (query.rank(entries.map { FuzzyCandidate($0.name) }, limit: PaletteController.rowLimit) ?? [])
            .compactMap { row(entries[$0.index], $0.match.ranges) }
        // A name that is typed whole goes first.
        if let exact = entries.first(where: { $0.name == name }), let first = row(exact) {
            rows.removeAll { $0.id == first.id }
            rows.insert(first, at: 0)
        } else if let file = folder.child(name) {
            rows.append(PaletteRow(action: .file(file.url), symbol: "doc.badge.plus", title: "New file \(name)", detail: folder.path))
        }
        return rows
    }

    // MARK: Reading

    private func read(_ folder: RemoteLocation) {
        guard reading != folder else { return }
        reading = folder
        work?.cancel()
        // (Not at every key of a path that is typed.)
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.start(folder) } }
        self.work = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func start(_ folder: RemoteLocation) {
        let host = RemoteHosts.host(of: folder)
        host.window = window as? DocumentNSWindow
        Task.detached {
            let result: Result<(at: RemoteLocation, entries: [SFTPEntry]), Error>
            do {
                let client = try await host.files()
                let at = try await RemoteFiles.resolve(folder, on: client)
                result = .success((at, try await client.list(at.path).sorted(by: RemoteBrowser.order)))
            } catch { result = .failure(error) }
            OnMain.run {
                guard !self.closed else { return }
                switch result {
                case .success(let found): self.folders[folder] = found
                case .failure(is RemoteCancelled): self.failed[folder] = "Kiri is not connected to \(host.shortName)."
                case .failure(let error): self.failed[folder] = RemoteFiles.describe(error)
                }
                if self.reading == folder { self.reading = nil }
                self.changed()
            }
        }
    }

    /// Folders first, then by name as Finder sorts.
    nonisolated static func order(_ a: SFTPEntry, _ b: SFTPEntry) -> Bool {
        let folders = (a.attributes.kind == .folder, b.attributes.kind == .folder)
        if folders.0 != folders.1 { return folders.0 }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

/// File ▸ Open Remote…
enum RemoteOpen {
    /// Opens the panel over the front editor, or closes it. With no window
    /// open there is a new one to show it in.
    static func showPanel() {
        if let editor = FrontEditor.shared.editor {
            editor.palette.toggleRemote()
            return
        }
        guard let document = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true) else { return }
        Editors.whenReady(document) { _ in DocumentWindow.tab(of: document)?.model.palette.toggleRemote() }
    }
}
