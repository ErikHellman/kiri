import Foundation

/// Which files of a folder differ from the last commit, for the colors of
/// the folder sidebar: what `git status --porcelain=v1 -z` says, by paths
/// from that folder ("Sources/Kiri/App.swift").
public struct GitStatus: Equatable, Sendable {
    /// What a row shows. In order: a folder shows the last of those that are
    /// in it.
    public enum Mark: Int, Comparable, Sendable, CaseIterable {
        /// Git doesn't know the file yet.
        case untracked
        /// New, and part of the next commit.
        case added
        /// Changed since the last commit. Of a folder also: something in it
        /// was deleted.
        case modified
        /// A merge left it for the person to resolve.
        case conflicted

        public static func < (a: Mark, b: Mark) -> Bool { a.rawValue < b.rawValue }

        /// The letter at the end of a file's row: the color isn't all that
        /// tells the marks apart.
        public var letter: String {
            switch self {
            case .untracked: "U"
            case .added: "A"
            case .modified: "M"
            case .conflicted: "!"
            }
        }

        /// What VoiceOver and the row's help tag say.
        public func words(isFolder: Bool) -> String {
            switch self {
            case .untracked: isFolder ? "contains untracked files" : "untracked"
            case .added: isFolder ? "contains added files" : "added"
            case .modified: isFolder ? "contains changes" : "modified"
            case .conflicted: isFolder ? "contains conflicts" : "conflict"
            }
        }

        /// The colors of the change marks in the editor's gutter.
        public var token: Honey.Token {
            switch self {
            case .untracked, .added: Honey.ok
            case .modified: Honey.accentInk
            case .conflicted: Honey.danger
            }
        }

        /// The color of the name: the token with a little of the text's own
        /// color, because the tokens alone are too light for small text on
        /// the sidebar and on the capsule of the current file.
        public func ink(in theme: Honey.Theme) -> Honey.Token { theme[token].mixed(with: theme[Honey.fg], 0.15) }
    }

    private var files: [String: Mark] = [:]
    /// Every folder with a marked file in it, at any depth.
    private var folders: [String: Mark] = [:]
    /// Folders that git knows nothing in. It names the folder and none of
    /// its files.
    private var untrackedFolders: Set<String> = []

    public var isEmpty: Bool { files.isEmpty && folders.isEmpty && untrackedFolders.isEmpty }

    /// - Parameters:
    ///   - porcelain: what git wrote. Its paths are from the root of the
    ///     repository.
    ///   - prefix: where the folder is from there, as `git rev-parse
    ///     --show-prefix` says it: "" for the root itself, or "app/src/".
    public init(porcelain: Data, prefix: String = "") {
        var fields = porcelain.split(separator: 0).makeIterator()
        while let field = fields.next() {
            // "XY path": the index, and the files on disk.
            let start = field.startIndex
            guard field.count > 3, field[start + 2] == UInt8(ascii: " ") else { continue }
            let index = field[start], disk = field[start + 1]
            // (The old name of a file that was renamed is a field of its own.)
            if [index, disk].contains(where: { $0 == UInt8(ascii: "R") || $0 == UInt8(ascii: "C") }) { _ = fields.next() }
            add(String(decoding: field[(start + 3)...], as: UTF8.self), index: index, disk: disk, prefix: prefix)
        }
    }

    private mutating func add(_ path: String, index: UInt8, disk: UInt8, prefix: String) {
        if index == UInt8(ascii: "!") { return }
        let isFolder = path.hasSuffix("/")
        guard path.hasPrefix(prefix), path != prefix else {
            // The folder itself is in a folder that git doesn't know.
            if isFolder, prefix.hasPrefix(path) { untrackedFolders.insert("") }
            return
        }
        let name = String(path.dropFirst(prefix.count).dropLast(isFolder ? 1 : 0))
        let mark = Self.mark(index: index, disk: disk)
        if isFolder {
            untrackedFolders.insert(name)
        } else if let mark {
            // (Two lines for one file: taken out of the index, and still there.)
            files[name] = files[name].map { max($0, mark) } ?? mark
        }
        // A deleted file has no row: the folder it was in says it.
        let inFolder = mark ?? .modified
        var rest = Substring(name)
        while let slash = rest.lastIndex(of: "/") {
            rest = rest[..<slash]
            let folder = String(rest)
            // The folders above have it, too.
            if let known = folders[folder], known >= inFolder { break }
            folders[folder] = inFolder
        }
    }

    /// Nil for a file that is gone.
    private static func mark(index: UInt8, disk: UInt8) -> Mark? {
        let x = Character(UnicodeScalar(index)), y = Character(UnicodeScalar(disk))
        switch (x, y) {
        case ("?", _): return .untracked
        case ("U", _), (_, "U"), ("A", "A"), ("D", "D"): return .conflicted
        case (_, "D"), ("D", _): return nil
        // (" A": `git add --intent-to-add`.)
        case ("A", _), ("R", _), ("C", _), (_, "A"): return .added
        default: return .modified
        }
    }

    /// The mark of the file or folder at `path`, if it has one.
    public func mark(of path: String, isFolder: Bool) -> Mark? {
        // (A submodule is a folder here and a file to git.)
        if let mark = isFolder ? folders[path] ?? files[path] : files[path] { return mark }
        guard !untrackedFolders.isEmpty else { return nil }
        if untrackedFolders.contains("") || untrackedFolders.contains(path) { return .untracked }
        var rest = Substring(path)
        while let slash = rest.lastIndex(of: "/") {
            rest = rest[..<slash]
            if untrackedFolders.contains(String(rest)) { return .untracked }
        }
        return nil
    }

    /// Whether git may say something else after a change in the folder
    /// `names` down from the folder: anywhere, but not where the sidebar shows
    /// nothing (`hidden`), and of git's own files only those that a commit,
    /// `git add` or a checkout writes.
    public static func isAffected(by names: [String], hidden: Set<String>) -> Bool {
        guard let git = names.firstIndex(of: ".git") else { return !names.contains { hidden.contains($0) } }
        guard let inside = names[(git + 1)...].first else { return true }
        return ["refs", "info", "reftable"].contains(inside)
    }
}
