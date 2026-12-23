import Foundation

/// What a repository has checked out and whether it has uncommitted
/// changes, for the top bar: `git status --porcelain=v2 --branch`, read.
public struct GitState: Equatable, Sendable {
    public enum Head: Equatable, Sendable {
        case branch(String)
        /// A commit without a branch (a tag, a rebase under way), by its hash.
        case detached(String)
    }

    public let head: Head
    /// Files differ from the last commit: changed, staged, in conflict, or
    /// new and not ignored.
    public let isDirty: Bool

    public init(head: Head, isDirty: Bool) {
        self.head = head
        self.isDirty = isDirty
    }

    /// Nil when it isn't the output of that command.
    public init?(porcelain: String) {
        var commit: String?
        var branch: String?
        var isDirty = false
        for line in porcelain.split(separator: "\n") {
            if line.hasPrefix("# branch.oid ") {
                commit = String(line.dropFirst("# branch.oid ".count))
            } else if line.hasPrefix("# branch.head ") {
                branch = String(line.dropFirst("# branch.head ".count))
            } else if !line.hasPrefix("#") {
                // (Every other line is a file.)
                isDirty = true
                break
            }
        }
        guard let commit, let branch, !branch.isEmpty else { return nil }
        self.init(head: branch == "(detached)" ? .detached(commit) : .branch(branch), isDirty: isDirty)
    }

    /// The most characters of a branch's name that the top bar shows.
    public static let longestLabel = 28

    /// What the top bar shows: "main", or "Detached · 1a2b3c4". A long name
    /// loses its middle: teams start branches alike, and tell them apart
    /// at the end.
    public var label: String {
        switch head {
        case .detached(let hash): return "Detached · \(hash.prefix(7))"
        case .branch(let name):
            guard name.count > Self.longestLabel else { return name }
            let kept = Self.longestLabel - 1
            return "\(name.prefix(kept - kept / 2))…\(name.suffix(kept / 2))"
        }
    }

    /// The tooltip, with the whole name.
    public var help: String {
        let place = switch head {
        case .branch(let name): "Git branch: \(name)"
        case .detached(let hash): "No git branch: commit \(hash.prefix(7)) is checked out"
        }
        return "\(place)\n\(isDirty ? "Uncommitted changes" : "No uncommitted changes")"
    }

    /// What VoiceOver reads after "Git branch".
    public var spoken: String {
        let place = switch head {
        case .branch(let name): name
        case .detached(let hash): "detached at \(hash.prefix(7))"
        }
        return isDirty ? "\(place), uncommitted changes" : place
    }
}

extension GitRepository {
    /// The folder with the HEAD and the index of the repository at `root`:
    /// its `.git`, or the one that names, in a worktree or a submodule.
    public static func gitFolder(of root: URL) -> URL {
        let entry = root.appendingPathComponent(".git")
        guard let text = try? String(contentsOf: entry, encoding: .utf8), text.hasPrefix("gitdir:") else { return entry }
        let path = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return entry }
        // (Appended, not `relativeTo:`: that starts from the parent when the
        // URL of the root doesn't end in a slash.)
        let folder = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : root.appendingPathComponent(path, isDirectory: true)
        return folder.standardizedFileURL
    }

    /// Whether a change in a folder of the repository, given by its names
    /// from the root, can change the branch or make a file differ from its
    /// commit. In `.git`, that is HEAD, the index and the branches, and not
    /// the objects, which git writes many of. Outside, all folders but the
    /// `skipped` ones: builds and packages write there all the time, and
    /// they are rarely committed.
    public static func affectsState(_ names: [String], skipping skipped: Set<String>) -> Bool {
        guard names.first == ".git" else { return FolderChanges.reachesIndex(names, skipping: skipped) }
        return names.count == 1 || names[1] == "refs"
    }
}
