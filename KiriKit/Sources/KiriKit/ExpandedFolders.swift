import Foundation

/// Which folders were open in the sidebar of each folder window, for the
/// next time that folder opens (also after a relaunch). By a key for each
/// folder (the app uses a hash of its path); an open folder is its path from
/// there ("Sources/Kiri").
///
/// Only so much is kept. Of one folder's open folders the ones nearest the
/// top stay, so that a folder never stays without the one it is in. Of the
/// folders, the ones used longest ago go first.
public struct ExpandedFolderStore: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var paths: [String]
        /// When it was last used, as a count that only goes up.
        var stamp: Int
    }

    public static let defaultLimit = 50
    public static let defaultPathLimit = 100

    private var entries: [String: Entry] = [:]
    private var clock = 0
    /// Not saved: they are the program's to say.
    public var limit = ExpandedFolderStore.defaultLimit
    public var pathLimit = ExpandedFolderStore.defaultPathLimit

    private enum CodingKeys: String, CodingKey { case entries, clock }

    public init(limit: Int = ExpandedFolderStore.defaultLimit, pathLimit: Int = ExpandedFolderStore.defaultPathLimit) {
        self.limit = limit
        self.pathLimit = pathLimit
    }

    public var count: Int { entries.count }

    /// The open folders kept for `key`, those nearest the top first.
    public func paths(for key: String) -> [String] { entries[key]?.paths ?? [] }

    /// Keeps `paths` for `key`, as the latest used. With nothing open there
    /// is nothing to keep, so that forgets it. True if what is kept for
    /// `key` changed.
    @discardableResult
    public mutating func set(_ paths: some Sequence<String>, for key: String) -> Bool {
        let old = self.paths(for: key)
        let new = Array(Self.ordered(paths).prefix(pathLimit))
        if new.isEmpty { entries[key] = nil } else {
            clock += 1
            entries[key] = Entry(paths: new, stamp: clock)
            trim()
        }
        return old != new
    }

    /// The folder of `key` has opened again. True if that is to be saved:
    /// it is kept, and was not the latest used already.
    public mutating func use(_ key: String) -> Bool {
        guard let entry = entries[key], entry.stamp != clock else { return false }
        clock += 1
        entries[key]?.stamp = clock
        return true
    }

    private mutating func trim() {
        guard entries.count > limit else { return }
        for (key, _) in entries.sorted(by: { $0.value.stamp < $1.value.stamp }).prefix(entries.count - limit) { entries[key] = nil }
    }

    // MARK: Paths

    /// The names a path is made of. (By its bytes: a name may begin with an
    /// accent, which Swift takes for one character with the "/" before it.)
    public static func names(in path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The path of the folder that `path` is in, "" for one at the top.
    public static func parent(of path: String) -> String { names(in: path).dropLast().joined(separator: "/") }

    /// `path` from the folder `root` down (both from the disk's root), nil
    /// if it isn't in it.
    public static func path(_ path: String, from root: String) -> String? {
        let start = root.utf8.last == UInt8(ascii: "/") ? root : root + "/"
        guard path.utf8.count > start.utf8.count, path.utf8.starts(with: start.utf8) else { return nil }
        return String(decoding: path.utf8.dropFirst(start.utf8.count), as: UTF8.self)
    }

    /// `paths` with each folder after the one it is in: by how deep they
    /// are, and in the same order however they came. Without those that
    /// can't be a folder inside another.
    public static func ordered(_ paths: some Sequence<String>) -> [String] {
        Set(paths).compactMap { path -> (path: String, depth: Int)? in
            let names = names(in: path)
            guard !names.isEmpty, !names.contains("."), !names.contains(".."), names.joined(separator: "/") == path else { return nil }
            return (path, names.count)
        }
        .sorted { ($0.depth, $0.path) < ($1.depth, $1.path) }
        .map(\.path)
    }

    /// The paths of `pending` that would show if they were open: every
    /// folder above each is in `open`, or in `pending` and shows itself.
    /// Those nearest the top first.
    public static func showing(_ pending: Set<String>, open: Set<String>) -> [String] {
        var shows: Set = [""]
        var found: [String] = []
        for path in ordered(open.union(pending)) where shows.contains(parent(of: path)) {
            shows.insert(path)
            if pending.contains(path) { found.append(path) }
        }
        return found
    }

    // MARK: Saving

    /// As saved between launches.
    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    /// What `encoded` saved; empty if it can't be read.
    public static func decoded(_ data: Data?, limit: Int = ExpandedFolderStore.defaultLimit,
                               pathLimit: Int = ExpandedFolderStore.defaultPathLimit) -> ExpandedFolderStore {
        guard let data, var store = try? JSONDecoder().decode(ExpandedFolderStore.self, from: data) else {
            return ExpandedFolderStore(limit: limit, pathLimit: pathLimit)
        }
        store.limit = limit
        store.pathLimit = pathLimit
        store.trim()
        for (key, entry) in store.entries { store.entries[key]?.paths = Array(ordered(entry.paths).prefix(pathLimit)) }
        return store
    }
}
