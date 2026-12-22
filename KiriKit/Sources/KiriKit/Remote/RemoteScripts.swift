import Foundation

/// The commands that Kiri runs on a host, as scripts for a POSIX shell
/// (`SSHConnection.shell`). Every path is quoted.
public enum RemoteScripts {
    /// Copies the file `from` into the file `to`, which stays the file it is.
    public static func copy(_ from: String, into to: String) -> String {
        "cat < \(ShellQuote.quote(from)) > \(ShellQuote.quote(to))"
    }

    /// The end of a file, and then what is written to it, also after the
    /// log has been rotated. It needs an input that stays open
    /// (`SSHConnection.shell(keepsInput:)`): when that ends, with the
    /// connection or before, `tail` is stopped. By itself the one of macOS
    /// would stay on the host until the log grows again.
    /// - Parameter start: `last(bytes)`, or everything from a byte on.
    public static func follow(_ path: String, from start: FollowStart) -> String {
        let count = switch start {
        case .last(let bytes): "\(bytes)"
        case .offset(let bytes): "+\(bytes + 1)"
        }
        // (In braces: the shell reads all of it before `cat` takes the input.)
        return "{ tail -c \(count) -F \(ShellQuote.quote(path)) 2>/dev/null & cat >/dev/null; kill $! 2>/dev/null; }"
    }

    public enum FollowStart: Equatable, Sendable {
        case last(Int), offset(Int)
    }

    /// Every file under `root`, as paths from it, each ended by a NUL (a
    /// name may have a line break in it).
    public static func files(under root: String, skipping folders: Set<String>) -> String {
        let names = folders.sorted().map { "-name \(ShellQuote.quote($0))" }.joined(separator: " -o ")
        var prune = names.isEmpty ? "" : "-type d \\( \(names) \\) -prune -o "
        // What Linux makes up there is no files, and has no end.
        if root == "/" { prune += "\\( \(madeUp.map { "-path ./\($0)" }.joined(separator: " -o ")) \\) -prune -o " }
        // (Folders the account may not read are passed over.)
        return "cd \(ShellQuote.quote(root)) || exit 1\nfind . \(prune)\\( -type f -o -type l \\) -print0 2>/dev/null\nexit 0"
    }

    /// Folders at the root that hold no files anybody wrote.
    private static let madeUp = ["proc", "sys", "dev"]

    /// The paths in what `files` printed, nearest the top first and by name.
    public static func paths(in output: Data, limit: Int, skipping files: Set<String>) -> (paths: [String], cut: Bool) {
        var out: [String] = []
        // (Without the last piece: it is empty, or was cut.)
        for piece in output.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
            guard piece.starts(with: Array("./".utf8)), let path = String(validating: piece.dropFirst(2), as: UTF8.self),
                  !files.contains(path.split(separator: "/").last.map(String.init) ?? "") else { continue }
            out.append(path)
        }
        let sorted = order(out)
        return (Array(sorted.prefix(limit)), sorted.count > limit)
    }

    /// How many folders `path` is in.
    private static func depth(of path: String) -> Int {
        path.utf8.reduce(0) { $1 == 0x2F ? $0 + 1 : $0 }
    }

    static func order(_ paths: [String]) -> [String] {
        let measured: [(depth: Int, path: String)] = paths.map { (depth(of: $0), $0) }
        let sorted = measured.sorted { a, b in
            if a.depth != b.depth { return a.depth < b.depth }
            return a.path.compare(b.path, options: [.caseInsensitive, .numeric]) == .orderedAscending
        }
        return sorted.map(\.path)
    }

    /// The same as `files`, over SFTP: for a host that runs no commands.
    /// A folder at a time from the top. Links are not followed.
    public static func walk(_ root: String, on client: SFTPClient, limit: Int, skipping folders: Set<String>,
                            files skipped: Set<String>) async throws -> (paths: [String], cut: Bool) {
        var level = [""]
        var out: [String] = []
        var seen: Set<String> = []
        while !level.isEmpty {
            var below: [String] = []
            for start in stride(from: 0, to: level.count, by: 8) {
                try Task.checkCancellation()
                let batch = level[start..<min(start + 8, level.count)]
                let lists = try await withThrowingTaskGroup(of: (String, [SFTPEntry]).self) { group in
                    for prefix in batch {
                        group.addTask {
                            let folder = root == "/" ? "/" + prefix : root + "/" + prefix
                            do { return (prefix, try await client.list(folder)) } catch SFTPError.closed(let end) {
                                throw SFTPError.closed(end)
                            } catch { return (prefix, []) }
                        }
                    }
                    return try await group.reduce(into: []) { $0.append($1) }
                }
                for (prefix, entries) in lists {
                    for entry in entries {
                        switch entry.attributes.kind {
                        // (A link to a folder can lead back up: its depth is bounded below.)
                        case .folder: if !folders.contains(entry.name), root != "/" || !prefix.isEmpty || !madeUp.contains(entry.name) { below.append(prefix + entry.name + "/") }
                        case .file, .link: if !skipped.contains(entry.name) { out.append(prefix + entry.name) }
                        case .other: break
                        }
                    }
                }
                if out.count > limit { return (Array(order(out).prefix(limit)), true) }
            }
            level = below.filter { depth(of: $0) <= 24 && seen.insert($0).inserted }
        }
        return (order(out), false)
    }
}
