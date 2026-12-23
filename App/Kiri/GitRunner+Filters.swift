import Foundation
import KiriKit

/// Git for what Kiri asks without being told to, in any folder that a file
/// is opened from: nothing in the repository's own configuration, which
/// can be somebody else's, may start a program.
nonisolated extension GitRunner {
    /// `cancellable` for git, which then talks to no server: what Kiri asks
    /// is about the files that are here.
    static func offline(_ git: URL, _ arguments: [String]) async -> Data? {
        await cancellable(URL(fileURLWithPath: "/usr/bin/env"), ["GIT_ALLOW_PROTOCOL=", git.path] + arguments)
    }

    /// The `-c` arguments for a command that compares files, such as
    /// `status`, in the repository of `folder` (`GitFilters`). Nil when git
    /// can't say which filters there are: then don't run that command.
    static func filterOverrides(_ git: URL, in folder: URL) async -> [String]? {
        let arguments = ["-C", folder.path, "-c", "core.fsmonitor=false", "config", "--list", "--show-scope", "-z"]
        guard let config = await offline(git, arguments) else { return nil }
        return GitFilters.overrides(config: config)
    }
}
