import AppKit
import KiriKit
import KiriMarkdown

/// Opens the note that a link in a Markdown preview names (`[[Note]]`,
/// `WikiLink`). Nothing is looked for before the click: then beside the file
/// with the link, and in the folder of its window, whose list of files
/// (`FolderIndex`) the palette uses too. Without a folder only the first.
///
/// A note opens on its preview, so that the reader goes on from there. A
/// link to a file of another kind is a link like any other (`DocumentLink`).
enum NoteLink {
    /// The latest click: a note found after another click isn't opened.
    private static var latest = 0

    /// How long the message that there is no such note stays.
    private static let messageTime = Duration.seconds(6)

    static func open(_ link: WikiLink, from tab: DocumentTab) {
        latest += 1
        let click = latest
        tab.linkNotice = nil
        let folder = tab.window.flatMap { FolderSessions.session(for: $0) }?.index
        let place = tab.document.place
        Task { @MainActor [weak tab] in
            let found = await find(link, from: place, in: folder)
            guard click == latest else { return }
            if let found {
                show(found, heading: link.heading, from: tab?.window)
            } else if let tab, tab.document.place == place {
                tell(missing(link.note, from: place, in: folder), in: tab)
            }
        }
    }

    // MARK: Finding it

    private static func find(_ link: WikiLink, from place: URL?, in folder: FolderIndex?) async -> URL? {
        if let place, !link.goesUp, !link.note.hasPrefix("/"), let file = await beside(place, link.fileNames) { return file }
        guard let folder else { return nil }
        // What was read before does, if the file is still there: the list
        // follows the folder, a moment late.
        if folder.hasRead, let file = await find(link, from: place, inRead: folder) { return file }
        await folder.refreshed()
        return folder.hasRead ? await find(link, from: place, inRead: folder) : nil
    }

    private static func find(_ link: WikiLink, from place: URL?, inRead folder: FolderIndex) async -> URL? {
        let paths = folder.paths, root = folder.root
        let inner = place.flatMap { path(ofFolderOf: $0, under: root) }
        return await Task.detached(priority: .userInitiated) {
            guard let path = link.find(in: paths, from: inner) else { return nil }
            let file = root.below(path)
            return !file.isFileURL || isFile(file) ? file : nil
        }.value
    }

    /// The first of `names` that is a file in the folder of `place`.
    private static func beside(_ place: URL, _ names: [String]) async -> URL? {
        if let location = place.remote {
            let host = RemoteHosts.host(of: location)
            // (Nothing connects to a host for a click on a link.)
            guard host.isConnected else { return nil }
            return await Task.detached(priority: .userInitiated) {
                guard let client = try? await host.files(),
                      let here = try? await RemoteFiles.resolve(location.parent, on: client) else { return nil }
                for name in names {
                    guard let path = here.child(name)?.path else { continue }
                    if let found = try? await client.stat(path), found.kind == .file { return location.parent.child(name)?.url }
                }
                return nil
            }.value
        }
        // (Off the main thread: a disk can be asleep, or on the network.)
        return await Task.detached(priority: .userInitiated) {
            let here = place.deletingLastPathComponent()
            let files = names.map { here.appendingPathComponent($0) }
            // (A link that leads nowhere has its own message.)
            return files.first(where: isFile)?.standardizedFileURL ?? files.first { SymbolicLink.isLink($0.path) && SymbolicLink(at: $0.path)?.isBroken == true }
        }.value
    }

    nonisolated private static func isFile(_ file: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder) && !isFolder.boolValue
    }

    /// The folder of the file at `place` as a path from `root` ("" for
    /// `root` itself); nil when it isn't under it.
    private static func path(ofFolderOf place: URL, under root: URL) -> String? {
        guard place.scheme == root.scheme, place.host() == root.host(), place.user() == root.user() else { return nil }
        let inner = place.deletingLastPathComponent().pathComponents, outer = root.pathComponents
        return inner.starts(with: outer) ? inner.dropFirst(outer.count).joined(separator: "/") : nil
    }

    // MARK: Showing it

    private static func show(_ file: URL, heading: String?, from window: NSWindow?) {
        guard file.remote != nil || Language.markdown.extensions.contains(file.pathExtension.lowercased()) else {
            return DocumentLink.open(file, from: window)
        }
        (NSDocumentController.shared as? KiriDocumentController)?.openDocument(withContentsOf: file, from: window) { document, wasOpen, error in
            MainActor.assumeIsolated {
                if let error {
                    if (error as? CocoaError)?.code != .userCancelled { _ = NSApp.presentError(error) }
                    return
                }
                guard let document = document as? KiriDocument else { return }
                let go = { [weak document] in
                    guard let document else { return }
                    Editors.whenReady(document) { controller in
                        Task { @MainActor in await controller.tab?.showNote(at: heading, isNew: !wasOpen) }
                    }
                }
                if let remote = document.remote { remote.whenLoaded(go) } else { go() }
            }
        }
    }

    // MARK: When there is none

    private static func missing(_ note: String, from place: URL?, in folder: FolderIndex?) -> String {
        let name = note.count > 80 ? note.prefix(80) + "…" : note[...]
        if let host = place?.remote ?? folder?.root.remote, !RemoteHosts.host(of: host).isConnected {
            return "Kiri can’t look for “\(name)”: it isn’t connected to \(host.hostName)."
        }
        guard let folder else {
            return "There is no note “\(name)” beside this file. Open a folder to look for notes in all of it."
        }
        if folder.isCut {
            return "“\(name)” wasn’t found. Kiri looks through the first \(FolderIndex.limit.formatted()) files of a folder."
        }
        return "There is no note “\(name)” in this folder."
    }

    /// Over the preview, for a moment, and to VoiceOver.
    private static func tell(_ message: String, in tab: DocumentTab) {
        tab.linkNotice = message
        if let view = tab.textPreview?.view {
            NSAccessibility.post(element: view, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        Task { @MainActor [weak tab] in
            try? await Task.sleep(for: messageTime)
            if tab?.linkNotice == message { tab?.linkNotice = nil }
        }
    }
}
