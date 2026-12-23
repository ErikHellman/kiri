import Foundation
import KiriKit

/// The committed copy of a file, for the change markers (`EditorChanges`).
nonisolated extension GitRunner {
    enum Committed: Sendable {
        /// The file's text at HEAD, with "\n" line endings.
        case text(String)
        /// HEAD has no such file (new, untracked, or no commits yet), or
        /// it isn't text.
        case none
    }

    /// `file` as the last commit has it: the bytes git keeps, read as Kiri
    /// reads a file (its encoding, any line endings), so a checkout that
    /// turns LF into CRLF changes no line. Run in a task: cancelling it stops git.
    @concurrent static func committed(_ file: URL) async -> Committed {
        guard let git = executable() else { return .none }
        let folder = file.deletingLastPathComponent()
        // (`cat-file blob` runs no filter of the repository's over it; `./`
        // names the file from the folder git runs in. A partial clone can
        // lack the text: git then asks no server for it.)
        let args = ["-C", folder.path, "-c", "core.fsmonitor=false", "cat-file", "blob", "HEAD:./\(file.lastPathComponent)"]
        guard let data = await offline(git, args), let text = try? TextFile(data: data).text else { return .none }
        return .text(text)
    }
}
