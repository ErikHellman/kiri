import AppKit
import KiriKit

/// The folder of the window, as a model on the person's own server may see
/// it (`AITool`): the files that aren't hidden and that git doesn't ignore,
/// up to 1 MB, and only text. A file that is open is read as it is in Kiri,
/// also when it isn't saved. Nothing else of the Mac is in reach.
nonisolated struct AIFolder: AIFiles {
    let name: String
    let paths: [String]
    let document: String
    /// The folder as the window has it, and without links on the way to it.
    private let folder: URL
    private let root: URL
    private let allowed: Set<String>
    /// The files that are open in Kiri, as they were when the person asked.
    private let open: [String: Open]

    private struct Open: Sendable {
        let file: URL?
        let text: String
    }

    /// The folder on this Mac whose sidebar `tab` is beside. A folder on a
    /// host has none, nor has a document that is on one.
    @MainActor static func root(for tab: DocumentTab?) -> URL? {
        guard let tab, tab.document.remote == nil, let window = tab.window, let folder = FolderSessions.session(for: window)?.root.url,
              folder.isFileURL, folder.remote == nil else { return nil }
        return folder
    }

    /// Looks through `folder` for a request about `tab`'s document.
    @MainActor static func make(_ folder: URL, for tab: DocumentTab) async -> AIFolder {
        var open: [URL: String] = [:]
        for case let document as KiriDocument in NSDocumentController.shared.documents where document.holdsText && !document.holdsLongText {
            if let file = document.fileURL, file.remote == nil { open[file] = document.text }
        }
        return await read(folder, open: open, asked: tab.document.fileURL, text: tab.document.text, name: tab.document.displayName ?? "")
    }

    @concurrent private static func read(_ folder: URL, open: [URL: String], asked: URL?, text: String, name: String) async -> AIFolder {
        let root = folder.resolvingSymlinksInPath()
        let all = FolderIndex.read(root, isCancelled: { Task.isCancelled })?.paths ?? []
        let paths = AIFolderRules.allowed(all, repositories: await repositories(in: root, all))
        var texts: [String: Open] = [:]
        for (file, text) in open { if let path = path(of: file, in: root) { texts[path] = Open(file: file, text: text) } }
        // The person asked about this one, wherever it is and whatever its name.
        let document = asked.flatMap { path(of: $0, in: root) } ?? "(open) " + name
        texts[document] = Open(file: asked, text: text)
        return AIFolder(name: folder.lastPathComponent, paths: paths, document: document, folder: folder, root: root,
                        allowed: Set(paths).union([document]), open: texts)
    }

    func text(of path: String) -> String? {
        guard allowed.contains(path) else { return nil }
        if let open = open[path] { return open.text }
        // (A link can lead out of the folder, or to a file that isn't allowed.)
        let file = root.appendingPathComponent(path).resolvingSymlinksInPath()
        guard let real = Self.path(of: file, in: root), allowed.contains(real) else { return nil }
        if let open = open[real] { return open.text }
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              values.fileSize ?? .max <= AIFolderRules.longestFile, let data = try? Data(contentsOf: file) else { return nil }
        return (try? TextFile(data: data))?.text
    }

    /// (A file that is open keeps the address it was opened with: its tab comes.)
    func url(of path: String) -> URL { open[path]?.file ?? folder.appendingPathComponent(path) }

    private static func path(of file: URL, in root: URL) -> String? {
        let inner = file.resolvingSymlinksInPath().pathComponents, outer = root.pathComponents
        return inner.count > outer.count && inner.starts(with: outer) ? inner.dropFirst(outer.count).joined(separator: "/") : nil
    }

    // MARK: What git ignores

    /// The repositories in `root` and the one around it, with the files that
    /// git doesn't ignore (`AIFolderRules.allowed`).
    private static func repositories(in root: URL, _ paths: [String]) async -> [String: Set<String>?] {
        func isRepository(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) }
        var folders: Set<String> = []
        for path in paths {
            var parts = path.split(separator: "/").dropLast()
            while !parts.isEmpty, folders.insert(parts.joined(separator: "/")).inserted { parts = parts.dropLast() }
        }
        var found = folders.filter { isRepository(root.appendingPathComponent($0)) }
        if sequence(first: root, next: { $0.path == "/" ? nil : $0.deletingLastPathComponent() }).contains(where: isRepository) { found.insert("") }
        return await withTaskGroup(of: (String, Set<String>?).self) { group in
            for folder in found { group.addTask { (folder, await files(in: root.appendingPathComponent(folder))) } }
            return await group.reduce(into: [:]) { $0.updateValue($1.1, forKey: $1.0) }
        }
    }

    /// Nil when git isn't there, or says no.
    private static func files(in repository: URL) async -> Set<String>? {
        guard let git = GitRunner.executable(),
              let list = await GitRunner.offline(git, ["-C", repository.path, "ls-files", "-z", "--cached", "--others", "--exclude-standard"]) else { return nil }
        return Set(list.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
    }
}

/// The changes of several files that one request brought, one review after
/// the other. Each file opens as a tab when its turn comes.
final class AIBatch {
    let changes: [AIFileChange]
    let instruction: String
    private let folder: AIFolder
    private var at = 0
    private(set) var accepted = 0

    init(_ changes: [AIFileChange], instruction: String, folder: AIFolder) {
        self.changes = changes
        self.instruction = instruction
        self.folder = folder
    }

    var change: AIFileChange { changes[at] }
    var hasNext: Bool { at + 1 < changes.count }
    /// "File 2 of 3", nil for one.
    var place: String? { changes.count > 1 ? "File \(at + 1) of \(changes.count)" : nil }
    var isOfDocument: Bool { change.path == folder.document }

    func answered(_ isAccepted: Bool) { if isAccepted { accepted += 1 } }

    /// The next file; false when there is none.
    func next() -> Bool {
        guard hasNext else { return false }
        at += 1
        return true
    }

    /// Opens the file of `change` as a tab, and gives its editor.
    func open(_ ready: @escaping (EditorController?) -> Void) {
        NSDocumentController.shared.openDocument(withContentsOf: folder.url(of: change.path), display: true) { document, _, _ in
            MainActor.assumeIsolated {
                guard let document = document as? KiriDocument else { return ready(nil) }
                Editors.whenReady(document) { controller in
                    // (The change is of the text, not of its preview.)
                    controller.tab?.setTextPreview(false)
                    ready(controller)
                }
            }
        }
    }
}
