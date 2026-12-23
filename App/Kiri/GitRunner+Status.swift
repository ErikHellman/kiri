import Foundation
import KiriKit

/// Which files of a folder differ from the last commit, for the folder
/// sidebar (`FolderGit`).
///
/// Kiri asks for it without being told to, for any folder that it opens. So
/// nothing in the repository's own configuration may start a program:
/// no file monitor, no filters (`filterOverrides`), no server (`offline`).
nonisolated extension GitRunner {
    /// Nil for a folder that is in no repository, and when git can't say or
    /// takes longer than `timeout`. Run in a task: cancelling it stops git.
    @concurrent static func status(of folder: URL) async -> GitStatus? {
        // (Asked first, because it starts no program.)
        guard GitRepository.root(containing: folder.appendingPathComponent("file")) != nil, let git = executable() else { return nil }
        let start = ["-C", folder.path, "-c", "core.fsmonitor=false"]
        guard let prefix = await offline(git, start + ["rev-parse", "--show-prefix"]),
              let filters = await filterOverrides(git, in: folder) else { return nil }
        // (Of a submodule only that another commit of it is checked out:
        // for the files in it, git would start again there, with its own
        // configuration.)
        var arguments = start + filters + ["status", "--porcelain=v1", "-z", "--no-renames", "--ignore-submodules=dirty"]
        // Not in the whole home folder: looking for new files there, macOS
        // would ask the person about Documents, Photos and the rest.
        if FolderChanges.names(of: NSHomeDirectory(), under: folder.path) != nil { arguments.append("--untracked-files=no") }
        guard let output = await offline(git, arguments + ["--", "."]) else { return nil }
        var from = String(decoding: prefix, as: UTF8.self)
        if from.hasSuffix("\n") { from.removeLast() }
        return GitStatus(porcelain: output, prefix: from)
    }
}
