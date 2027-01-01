import AppKit
import KiriKit

/// What a document that is a file on a host knows about it: where it is, the
/// state of its connection, and the version its text was made from. Such a
/// document has no `fileURL`, so nothing of AppKit's looks for a file on
/// this Mac.
@Observable final class RemoteFile {
    enum Phase: Equatable {
        /// Not connected, and nobody has asked for it: a tab that came back
        /// at launch.
        case idle
        case connecting
        case loading
        /// The text is here. (The host may be out of reach since: that shows
        /// when something is asked of it.)
        case ready
        case failed(Failure)
    }

    /// Why the file isn't here.
    struct Failure: Equatable {
        var title: String
        var text: String
        /// ssh's own words, when they are long.
        var detail: String?
        /// The host refused the account: sudo may do it.
        var offersSudo = false
        var canRetry = true
    }

    /// Where it is. The home folder ("~") becomes a full path when the host
    /// has said what it is.
    private(set) var location: RemoteLocation
    private(set) var phase: Phase
    /// It is read and saved with sudo's rights.
    private(set) var isElevated = false
    /// Its text was read with sudo's rights: none of it goes on this Mac's disk.
    private(set) var needsSudoToRead = false
    /// The first save makes the file.
    var isNew: Bool { version?.exists == false }
    private(set) var isSaving = false

    /// The file on the host as this document read or saved it last. Nil when
    /// that isn't known (a save broke off half way): the next one writes
    /// over whatever is there.
    @ObservationIgnored private(set) var version: RemoteVersion?
    @ObservationIgnored private weak var document: KiriDocument?
    /// It was asked for by name: if that is a symbolic link out of the open
    /// folder, the person is asked before it opens (`SymbolicLinks`). What a
    /// launch brings back opens without a question.
    @ObservationIgnored var asksAboutLink = false
    /// Told, once, when the text is here.
    @ObservationIgnored private var loaded: [() -> Void] = []
    /// Counts the tries to load: an answer to one that was given up is dropped.
    @ObservationIgnored private var attempt = 0
    /// Where saves that failed half-way left the text on the host. The next
    /// one that works deletes them.
    @ObservationIgnored private var leftovers: [String] = []
    /// Counts the document's edits, and those the last save had.
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var savedEdits = 0
    /// Who waits for a save. The host has what they asked for once it has the
    /// text as of `edits`; for a tab that closes, all that is in the editor.
    private struct Save {
        let edits: Int
        let closes: Bool
        let done: (Bool) -> Void
    }
    @ObservationIgnored private var saves: [Save] = []
    /// The text of the last ⌘S while another save was on its way.
    @ObservationIgnored private var next: Taken?
    /// What the host has already of a document that is being saved again.
    /// AppKit can't be told of two saves that overlap: the later one says it
    /// for both, unless it fails.
    @ObservationIgnored private var untold: Token?
    @ObservationIgnored private var isChecking = false

    /// The file is followed as it grows, read-only (`RemoteLog`).
    private(set) var log: RemoteLog?

    var host: RemoteHost { RemoteHosts.host(of: location) }
    var isReady: Bool { phase == .ready }

    init(_ location: RemoteLocation, document: KiriDocument) {
        self.location = location
        self.document = document
        phase = .idle
    }

    /// Unsaved text that comes back from its recovery copy: it is here, and
    /// the host is asked about the file when it is saved.
    init(_ location: RemoteLocation, recovered version: RemoteVersion?, document: KiriDocument) {
        self.location = location
        self.document = document
        self.version = version
        phase = .ready
    }

    // MARK: Loading

    /// `then` runs once the text is here: at once if it is.
    func whenLoaded(_ then: @escaping () -> Void) {
        if isReady { then() } else { loaded.append(then) }
    }

    /// A tab that came back at launch was selected.
    func connectIfIdle() { if phase == .idle { load() } }

    /// The host is asked again for the folder beside it.
    func loadIfFailed() {
        if case .failed(let failure) = phase, failure.canRetry { load() } else { connectIfIdle() }
    }

    /// Connects if need be and reads the file.
    func load(elevated: Bool = false) {
        guard phase != .connecting, phase != .loading else { return }
        attempt += 1
        let attempt = attempt, host = host, location = location
        if elevated { isElevated = true }
        let isElevated = isElevated
        phase = host.isConnected ? .loading : .connecting
        host.window = document.flatMap { DocumentWindow.window(of: $0) } ?? host.window
        let limit = KiriDocument.largeFileThreshold
        let session = document.flatMap { DocumentWindow.window(of: $0) }.flatMap(FolderSessions.session(for:))
        let folder = session?.root.url.remote.flatMap { $0.host == location.host ? $0 : nil }, name = folder == nil ? nil : session?.name
        Task.detached {
            let result: Result<Contents, Error>
            do {
                let client = try await host.files(elevated: isElevated)
                OnMain.run { if self.attempt == attempt { self.phase = .loading } }
                // (A link first, so that the file is read under its own name.)
                if let found = await SymbolicLinks.find(location, from: folder ?? location.parent, named: name, on: client) {
                    OnMain.run { if self.attempt == attempt { self.follow(found, elevated: elevated) } }
                    return
                }
                result = .success(try await Self.read(location, on: client, limit: limit))
            } catch { result = .failure(error) }
            let offersSudo = await Self.offersSudo(result, on: host)
            OnMain.run { if self.attempt == attempt { self.finishLoading(result, offersSudo: offersSudo) } }
        }
    }

    /// It is a symbolic link: the document becomes that of the real file.
    private func follow(_ found: SymbolicLinks.Found, elevated: Bool) {
        guard let document else { return }
        let asks = asksAboutLink
        asksAboutLink = false
        func open(_ url: URL, isFolder: Bool) {
            guard let location = url.remote else { return }
            if isFolder {
                // (In the tree, if it is in the folder that the window shows.)
                if let window = DocumentWindow.window(of: document), window.tabs.list.count > 1, case .inside = found,
                   let session = FolderSessions.session(for: window), session.reveal(folder: url, in: window) { return document.close() }
                return document.remoteIsFolder(location)
            }
            self.location = location
            if document.remoteIsOpenAlready() { return }
            document.remoteLooksChanged()
            phase = .idle
            load(elevated: elevated)
        }
        switch found {
        case .inside(let url, let isFolder):
            open(url, isFolder: isFolder)
        case .outside(let url, let notice):
            // (It is in a tab already, or nobody is to be asked.)
            guard asks, NSDocumentController.shared.document(for: url) == nil else { return open(url, isFolder: notice.isFolder) }
            SymbolicLinks.ask(notice, on: DocumentWindow.window(of: document)) { isYes in
                // (The tab can have closed meanwhile.)
                guard let document = self.document, NSDocumentController.shared.documents.contains(document) else { return }
                if isYes { open(url, isFolder: notice.isFolder) } else { document.close() }
            }
        case .broken(let notice):
            guard asks else { return phase = .failed(Failure(title: notice.title, text: notice.text + " " + notice.path, canRetry: false)) }
            SymbolicLinks.ask(notice, on: DocumentWindow.window(of: document)) { _ in self.document?.close() }
        }
    }

    /// Gives up the try that is on.
    func cancel() {
        guard phase == .connecting || phase == .loading else { return }
        attempt += 1
        if phase == .connecting { host.cancel() }
        stopLog()
        phase = .idle
    }

    /// The tab closed: what the host still answers is for nobody.
    func close() {
        attempt += 1
        stopLog()
    }

    /// What is at a location.
    nonisolated enum Contents: Sendable {
        case text(TextFile, RemoteVersion, RemoteLocation)
        case folder(RemoteLocation)
        /// Too large for the editor.
        case large(SFTPAttributes, RemoteLocation)
    }

    /// Something Kiri doesn't open.
    nonisolated struct Refusal: Error {
        var title: String
        var text: String
    }

    nonisolated private static func read(_ asked: RemoteLocation, on client: SFTPClient, limit: Int) async throws -> Contents {
        let location = try await RemoteFiles.resolve(asked, on: client)
        let path = location.path
        let attributes: SFTPAttributes
        do {
            attributes = try await client.stat(path)
        } catch SFTPError.noSuchFile {
            // A new file, as for a path on this Mac: its folder has to be there.
            guard (try? await client.stat(location.parent.path))?.kind == .folder else { throw SFTPError.noSuchFile }
            return .text(TextFile(), .missing, location)
        }
        switch attributes.kind {
        case .folder: return .folder(location)
        case .file: break
        case .link, .other:
            throw Refusal(title: "“\(location.name)” is not a file", text: "It is a device, a socket or a pipe, which Kiri does not open.")
        }
        // (Before all of it is fetched. A video can be of any size.)
        let size = Int(clamping: attributes.size ?? 0)
        if size > MediaKind.headLength || size >= limit {
            let head = try await client.head(of: path, count: size >= limit ? 64 << 10 : MediaKind.headLength)
            try refuseMedia(location, head: head.prefix(MediaKind.headLength))
            if size >= limit {
                // (As a large file on this Mac: bytes that are no text.)
                if head.contains(0) { throw notText(location) }
                return .large(attributes, location)
            }
        }
        let data = try await client.contents(of: path, limit: max(limit, 1 << 20))
        try refuseMedia(location, head: data.prefix(MediaKind.headLength))
        guard let text = try? TextFile(data: data) else {
            throw notText(location)
        }
        return .text(text, RemoteVersion(attributes: attributes, contents: data), location)
    }

    nonisolated private static func notText(_ location: RemoteLocation) -> Refusal {
        Refusal(title: "“\(location.name)” is not text", text: "Kiri could not read it in any encoding it knows.")
    }

    nonisolated private static func refuseMedia(_ location: RemoteLocation, head: Data) throws {
        guard MediaKind.detect(fileName: location.name, head: head) != nil else { return }
        throw Refusal(title: "“\(location.name)” can’t be shown here",
                      text: "On a host, Kiri opens text. Copy the file to this Mac to see a picture, a video, a PDF, a document or an archive.")
    }

    /// The host refused the account, and has a sudo that Kiri can use.
    nonisolated private static func offersSudo<T>(_ result: Result<T, Error>, on host: RemoteHost) async -> Bool {
        guard case .failure(SFTPError.permissionDenied) = result else { return false }
        return await host.connection.offersSudo
    }

    private func finishLoading(_ result: Result<Contents, Error>, offersSudo: Bool = false) {
        guard let document else { return }
        switch result {
        case .success(.text(let text, let version, let location)):
            if self.location != location { self.location = location }
            self.version = version
            if isElevated { needsSudoToRead = true }
            let wasReady = document.remoteWasLoaded
            phase = .ready
            document.takeRemote(text)
            if !wasReady { tellLoaded() }
        case .success(.folder(let location)):
            document.remoteIsFolder(location)
        case .success(.large(let attributes, let location)):
            if self.location != location { self.location = location }
            follow(size: Int(clamping: attributes.size ?? 0))
        case .failure(is RemoteCancelled):
            isElevated = needsSudoToRead
            phase = .idle
        case .failure(let error):
            let failure = failure(for: error, offersSudo: offersSudo)
            // (With sudo it didn't work either: the next try is without.)
            isElevated = needsSudoToRead
            phase = .failed(failure)
        }
    }

    private func tellLoaded() {
        let loaded = loaded
        self.loaded = []
        for then in loaded { then() }
    }

    private func failure(for error: Error, offersSudo: Bool) -> Failure {
        let name = location.name, host = host.shortName
        switch error {
        case let refusal as Refusal:
            return Failure(title: refusal.title, text: refusal.text, canRetry: false)
        case SudoError.refused(let why):
            return Failure(title: "sudo did not open “\(name)”", text: why, offersSudo: true)
        case SFTPError.permissionDenied:
            return Failure(title: "You can’t open “\(name)”", text: "\(host) does not let this account read it.", offersSudo: offersSudo && !isElevated)
        case SFTPError.noSuchFile:
            return Failure(title: "“\(name)” is not there", text: "\(host) has no folder \(location.parent.path).")
        case SFTPError.closed(let end):
            return Self.failure(for: end, host: host)
        default:
            return Failure(title: "“\(name)” did not open", text: RemoteFiles.describe(error))
        }
    }

    /// Why there is no connection to a host.
    static func failure(for end: ChannelEnd, host: String) -> Failure {
        switch SSHFailure(end) {
        case .hostKeyChanged(let text):
            return Failure(title: "The key of \(host) has changed",
                           text: "ssh refused to connect: another machine could be answering in its place. If the host was set up anew, "
                               + "remove its old key from your known hosts, then try again.", detail: text)
        case .noSFTP:
            return Failure(title: "\(host) has no SFTP", text: "Kiri reads files over SFTP, which this host’s ssh server does not offer.")
        case .other(let text):
            return Failure(title: "Kiri could not connect to \(host)", text: text.isEmpty ? "The connection was closed." : text)
        }
    }

    /// The file has another name on the host.
    func moved(to new: RemoteLocation) {
        location = new
        document?.remoteLooksChanged()
    }

    // MARK: Following

    /// View ▸ Follow File can be used. A file too large for the editor is
    /// always followed.
    var canFollow: Bool { isReady && !isNew && log.map { $0.size < KiriDocument.largeFileThreshold } ?? true }

    /// View ▸ Follow File: shows the file read-only as it grows, or, back
    /// again, its text in the editor.
    func setFollowing(_ on: Bool) {
        guard canFollow, !isSaving, let document, on != (log != nil) else { return }
        guard on else {
            stopLog()
            document.showLog(nil)
            // (Its text opens anew.)
            document.remoteWasLoaded = false
            phase = .idle
            load()
            return
        }
        if document.isDocumentEdited {
            tell("Save “\(location.name)” before you follow it", text: "A file that is followed shows read-only, as it is on \(host.shortName).")
            return
        }
        document.editor?.rememberPosition()
        phase = .loading
        attempt += 1
        follow(size: Int(clamping: version?.attributes?.size ?? 0))
    }

    /// Opens the file as a log. It shows once the end of it is here.
    private func follow(size: Int) {
        stopLog()
        let log = RemoteLog(location, on: host, elevated: isElevated, size: size)
        self.log = log
        log.show = { [weak self] file in self?.show(file) }
        log.failed = { [weak self] error in
            guard let self, self.log === log else { return }
            if case .opening = log.state {
                stopLog()
                finishLoading(.failure(error))
            } else if !(error is RemoteCancelled) {
                let failure = failure(for: error, offersSudo: false)
                tell(failure.title, text: failure.text)
            }
        }
        log.start()
    }

    /// The copy that is here now shows, in place of the text or the copy before.
    private func show(_ file: LargeFile) {
        guard let document else { return }
        let first = phase != .ready
        if isElevated { needsSudoToRead = true }
        if first, document.remoteIsOpenAlready() { return }
        phase = .ready
        document.showLog(file) { [weak self] in if first { self?.tellLoaded() } }
    }

    func stopLog() {
        log?.stop()
        log = nil
    }

    // MARK: Changes on the host

    /// Kiri came to the front: a document without unsaved changes takes up
    /// what has changed on the host, as one of a file on this Mac does.
    /// Only over a connection that is there: nothing connects by itself.
    func checkForChanges() {
        guard isReady, !isChecking, !isSaving, let document, !document.isDocumentEdited, document.holdsText,
              let version, host.isConnected else { return }
        isChecking = true
        let host = host, path = location.path, isElevated = isElevated, edits = edits
        Task.detached {
            let now: SFTPAttributes?
            do {
                now = try await host.files(elevated: isElevated).stat(path)
            } catch SFTPError.noSuchFile { now = nil } catch { now = version.attributes }
            OnMain.run {
                self.isChecking = false
                // (A file that is gone stays as it is in the editor.)
                guard let now, now.size != version.attributes?.size || now.modified != version.attributes?.modified else { return }
                if self.edits == edits { self.reload(onlyUnedited: true) }
            }
        }
    }

    /// Reads the file again, into the document that shows it.
    func reload(onlyUnedited: Bool = false) {
        guard isReady, !isSaving, !onlyUnedited || document?.isDocumentEdited == false else { return }
        attempt += 1
        let attempt = attempt, edits = edits
        let host = host, location = location, isElevated = isElevated, limit = KiriDocument.largeFileThreshold
        Task.detached {
            let result: Result<Contents, Error>
            do { result = .success(try await Self.read(location, on: try await host.files(elevated: isElevated), limit: limit)) } catch { result = .failure(error) }
            OnMain.run {
                guard self.attempt == attempt, !self.isSaving, !onlyUnedited || (self.edits == edits && self.document?.isDocumentEdited == false) else { return }
                if case .success = result {
                    self.finishLoading(result)
                } else if case .failure(let error) = result, !onlyUnedited, !(error is RemoteCancelled) {
                    self.tell("“\(self.location.name)” could not be read again", error)
                }
            }
        }
    }

    // MARK: Saving

    /// The document changed: its text (at once, before AppKit counts it) or
    /// its save format.
    func edited() { edits += 1 }

    /// Sends the text to the host. `done` hears whether the host has it;
    /// what stopped it, the person has been told. What is typed while it is
    /// on its way is not sent, but stays unsaved: the person may be in the
    /// middle of a word.
    /// - Parameter closing: the tab closes after it, so what is typed
    ///   meanwhile is sent too.
    func save(closing: Bool = false, _ done: @escaping (Bool) -> Void) {
        guard isReady, let document, document.holdsText else { done(false); return }
        do {
            let text = try take(document)
            saves.append(Save(edits: text.edits, closes: closing, done: done))
            if isSaving { next = text } else { send(text, of: document, replacing: version) }
        } catch {
            done(false)
            document.presentRemoteError(error)
        }
    }

    /// Everything that is in the editor is on its way already.
    var isSavingEverything: Bool { isSaving && edits == next?.edits ?? savedEdits }

    /// For a tab that closes: `done` hears how the save that is on its way ends.
    func whenSaved(_ done: @escaping (Bool) -> Void) {
        if isSaving { saves.append(Save(edits: edits, closes: true, done: done)) } else { done(true) }
    }

    #if DEBUG || KIRI_SELFTEST
    /// Makes each save take longer, for what happens during one.
    static var selfTestDelay: Duration?
    #endif

    /// What `changeCountToken` gives: AppKit's own, which is only carried
    /// past the save and given back on the main thread.
    nonisolated private struct Token: @unchecked Sendable { let value: Any }

    /// The document's text as it was when a save was asked for.
    private struct Taken {
        let data: Data
        let token: Token
        let edits: Int
    }

    private func take(_ document: KiriDocument) throws -> Taken {
        document.endTyping()
        return Taken(data: try document.data(ofType: ""), token: Token(value: document.changeCountToken(for: .saveOperation)), edits: edits)
    }

    /// Sends the text as it is now.
    private func send(_ document: KiriDocument, replacing version: RemoteVersion?) {
        do { send(try take(document), of: document, replacing: version) } catch {
            finish(false)
            document.presentRemoteError(error)
        }
    }

    private func send(_ text: Taken, of document: KiriDocument, replacing version: RemoteVersion?) {
        isSaving = true
        savedEdits = text.edits
        next = nil
        self.host.window = DocumentWindow.window(of: document) ?? self.host.window
        // Answers to a load that is still under way are of no use now.
        attempt += 1
        let data = text.data, token = text.token
        #if DEBUG || KIRI_SELFTEST
        let delay = Self.selfTestDelay
        #endif
        let host = host, path = location.path, isElevated = isElevated, leftovers = leftovers
        Task.detached {
            #if DEBUG || KIRI_SELFTEST
            if let delay { try? await Task.sleep(for: delay) }
            #endif
            let result: Result<RemoteVersion, Error>
            do {
                result = .success(try await Self.save(data, to: path, replacing: version, on: host, elevated: isElevated, leftovers: leftovers))
            } catch { result = .failure(error) }
            let offersSudo = await Self.offersSudo(result, on: host)
            OnMain.run { self.finishSaving(result, token: token, offersSudo: offersSudo) }
        }
    }

    nonisolated private static func save(_ data: Data, to path: String, replacing version: RemoteVersion?, on host: RemoteHost,
                                         elevated: Bool, leftovers: [String]) async throws -> RemoteVersion {
        let client = try await host.files(elevated: elevated)
        do {
            return try await RemoteFiles.save(data, to: path, replacing: version, on: client, leftovers: leftovers) { from, to in
                let script = RemoteScripts.copy(from, into: to)
                if elevated {
                    try await host.withSudo { _ = try await host.connection.run(script, elevated: true, password: $0) }
                } else { _ = try await host.connection.run(script) }
            }
        } catch RemoteSaveError.changedOnHost {
            // A save whose confirmation was lost with the connection: the
            // host has this very text already.
            let now = try await client.stat(path)
            guard now.size == UInt64(data.count), try await client.contents(of: path, limit: data.count + 1) == data else {
                throw RemoteSaveError.changedOnHost
            }
            return RemoteVersion(attributes: now, contents: data)
        }
    }

    private func finishSaving(_ result: Result<RemoteVersion, Error>, token: Token, offersSudo: Bool) {
        isSaving = false
        guard let document else { finish(false); return }
        switch result {
        case .success(let version):
            let isNew = isNew
            self.version = version
            leftovers = []
            // Saved again while the text was on its way: that is sent next.
            let next = saves.contains(where: \.closes) ? nil : next
            untold = next == nil ? nil : token
            document.remoteSaved(next == nil ? token.value : nil, isNew: isNew)
            let sent = savedEdits, isAll = edits == sent
            let served = saves.filter { $0.closes ? isAll : $0.edits <= sent }
            saves.removeAll { $0.closes ? isAll : $0.edits <= sent }
            if let next { send(next, of: document, replacing: version) } else if !saves.isEmpty { again(document) }
            for save in served { save.done(true) }
        case .failure(let error):
            if error is RemoteCancelled { finish(false); return }
            ask(about: error, document, offersSudo: offersSudo)
        }
    }

    private func again(_ document: KiriDocument) { send(document, replacing: version) }

    private func finish(_ saved: Bool) {
        let saves = saves
        self.saves = []
        next = nil
        if let untold { document?.updateChangeCount(withToken: untold.value, for: .saveOperation) }
        untold = nil
        for save in saves { save.done(saved) }
    }

    /// The save failed: what the person can do about it.
    private func ask(about error: Error, _ document: KiriDocument, offersSudo: Bool) {
        let name = location.name, host = host.shortName
        let alert = NSAlert()
        var actions: [() -> Void] = []
        func button(_ title: String, _ action: @escaping () -> Void) {
            alert.addButton(withTitle: title)
            actions.append(action)
        }
        let cancel = { self.finish(false) }
        switch error {
        case RemoteSaveError.changedOnHost:
            alert.messageText = "“\(name)” has changed on \(host)"
            alert.informativeText = "Something else has written to the file since Kiri read it. If you save, its changes are lost. "
                + "If you reload, yours are."
            button("Save Anyway") { self.send(document, replacing: nil) }
            button("Cancel", cancel)
            button("Reload") {
                self.finish(false)
                self.reload()
            }
        case SFTPError.permissionDenied where offersSudo && !isElevated:
            alert.messageText = "\(host) does not let you save “\(name)”"
            alert.informativeText = "This account may not write to it. With sudo, Kiri can save it as the administrator of the host."
            button("Save with sudo") {
                self.isElevated = true
                document.remoteLooksChanged()
                self.again(document)
            }
            button("Cancel", cancel)
        default:
            if case RemoteSaveError.incomplete(let copy, _) = error {
                version = nil
                leftovers.append(copy)
            }
            alert.messageText = "“\(name)” was not saved on \(host)"
            alert.informativeText = Self.reason(error) + " Your changes are still here."
            button("Try Again") { self.again(document) }
            button("Cancel", cancel)
        }
        document.showForQuestion()
        guard let window = document.windowForSheet else { cancel(); return }
        alert.beginSheetModal(for: window) { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if actions.indices.contains(index) { actions[index]() } else { cancel() }
        }
    }

    private static func reason(_ error: Error) -> String {
        if case SudoError.refused(let why) = error { return why }
        let text = RemoteFiles.describe(error)
        return text.hasSuffix(".") ? text : text + "."
    }

    private func tell(_ title: String, _ error: Error) { tell(title, text: Self.reason(error)) }

    private func tell(_ title: String, text: String) {
        guard let window = document?.windowForSheet else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }
}
