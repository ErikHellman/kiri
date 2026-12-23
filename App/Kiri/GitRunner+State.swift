import Foundation
import KiriKit

/// The branch and the uncommitted changes of a repository, for the top bar
/// (`RepositoryState`).
///
/// Kiri asks for these without being told to, for any folder that a file is
/// opened from. So nothing in the repository's own configuration may start
/// a program or reach a server: no file monitor, no filters (`filterOverrides`),
/// no server (`offline`).
nonisolated extension GitRunner {
    /// The root of the repository that `folder` is in, when there is a git
    /// to ask.
    @concurrent static func repository(holding folder: URL) async -> URL? {
        guard executable() != nil else { return nil }
        return GitRepository.root(containing: folder.appendingPathComponent("file"))
    }

    /// Nil when git can't say, or takes longer than `timeout`. Run in a
    /// task: cancelling it stops git.
    @concurrent static func state(of root: URL) async -> GitState? {
        guard let git = executable() else { return nil }
        let start = ["-C", root.path, "-c", "core.fsmonitor=false"]
        guard let filters = await filterOverrides(git, in: root) else { return nil }
        // (A submodule counts when another commit of it is checked out. For
        // the files in it, git would start again there, with its own
        // configuration.)
        var arguments = start + filters + ["status", "--porcelain=v2", "--branch", "--no-renames", "--ignore-submodules=dirty"]
        // New files count as the person's `status.showUntrackedFiles` says.
        // For a repository of the whole home folder they never do: looking
        // for them, macOS would ask about Documents, Photos and the rest.
        if holdsHome(root) { arguments.append("--untracked-files=no") }
        guard let output = await offline(git, arguments) else { return nil }
        return GitState(porcelain: String(decoding: output, as: UTF8.self))
    }

    /// `root` is the home folder, or above it.
    static func holdsHome(_ root: URL) -> Bool {
        FolderChanges.names(of: NSHomeDirectory(), under: root.path) != nil
    }
}
