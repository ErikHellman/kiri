/// Changes on disk under a folder, gathered until the folder's window has
/// time for them: which folders something changed in, and whether the index
/// and git care. A checkout or a build changes thousands of folders, so all
/// work on their paths is done here, off the main thread; the window then
/// asks for each of the few folders that it shows (`contains`).
public struct FolderChangeSet: Equatable, Sendable {
    /// macOS lost count: any folder may have changed.
    public private(set) var isEverything = false
    /// The index has to read the folder again.
    public private(set) var reachesIndex = false
    /// Git may say something else.
    public private(set) var affectsGit = false
    /// The folders by `key(of:)`, without those the sidebar hides.
    private var keys: Set<String> = []

    /// Nothing changed.
    public init() {}

    public static let everything: FolderChangeSet = {
        var all = FolderChangeSet()
        all.isEverything = true
        all.reachesIndex = true
        all.affectsGit = true
        return all
    }()

    /// - Parameters:
    ///   - folders: paths on disk, as FSEvents gives them.
    ///   - roots: the paths that the window's folder has: as it is on disk,
    ///     and as it was opened. A path in none of them is no matter.
    ///   - hidden: names the sidebar does not show.
    ///   - skipped: names of folders that the index does not read.
    public init(folders: [String], under roots: [String], hidden: Set<String>, skipped: Set<String>) {
        for folder in Set(folders) {
            guard let names = roots.lazy.compactMap({ FolderChanges.names(of: folder, under: $0) }).first else { continue }
            if !reachesIndex { reachesIndex = FolderChanges.reachesIndex(names, skipping: skipped) }
            if !affectsGit { affectsGit = GitStatus.isAffected(by: names, hidden: hidden) }
            if !names.contains(where: hidden.contains) { keys.insert(Self.key(of: names)) }
        }
    }

    public var isEmpty: Bool { !isEverything && !reachesIndex && !affectsGit && keys.isEmpty }

    public mutating func formUnion(_ other: FolderChangeSet) {
        isEverything = isEverything || other.isEverything
        reachesIndex = reachesIndex || other.reachesIndex
        affectsGit = affectsGit || other.affectsGit
        // (With everything, no folder needs a name.)
        if isEverything { keys = [] } else if keys.isEmpty { keys = other.keys } else { keys.formUnion(other.keys) }
    }

    /// Whether something changed right in the folder with this key.
    public func contains(_ key: String) -> Bool { isEverything || keys.contains(key) }

    /// What a folder is known by: its names from the root down, in small
    /// letters, as letter case is no matter (`FolderChanges.names`). The
    /// root's is empty.
    public static func key(of names: [String]) -> String { names.map { $0.lowercased() }.joined(separator: "/") }

    /// The key of the folder `name` in the one with the key `parent`.
    public static func key(of name: String, in parent: String) -> String {
        parent.isEmpty ? name.lowercased() : parent + "/" + name.lowercased()
    }
}
