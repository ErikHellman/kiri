import Foundation

/// A file on a host as it was read or saved last: what tells whether it has
/// changed since.
public struct RemoteVersion: Equatable, Sendable {
    /// Nil for a file that is not there yet.
    public var attributes: SFTPAttributes?
    /// The bytes of a small file (`comparedLimit`): the time of a change is
    /// kept in whole seconds only, so for these the contents decide.
    public var contents: Data?

    public static let comparedLimit = 1 << 20

    public init(attributes: SFTPAttributes?, contents: Data? = nil) {
        self.attributes = attributes
        self.contents = contents.flatMap { $0.count <= Self.comparedLimit ? $0 : nil }
    }

    /// A file that is made with the first save.
    public static let missing = RemoteVersion(attributes: nil)
    public var exists: Bool { attributes != nil }
}

/// Why a save on a host didn't happen, beyond what `SFTPError` says.
public enum RemoteSaveError: Error, Equatable, Sendable {
    /// The file is another one than the text was made from.
    case changedOnHost
    /// The host has all the new text in the file `copy`, but the file itself
    /// was not written to its end. Nothing is lost, and the file may be cut.
    case incomplete(copy: String, reason: String)
}

/// Reading and saving a file on a host.
public enum RemoteFiles {
    /// `location` as a path from the root, without "..": both take the host
    /// to know. Links that no ".." comes after stay in it, as they were asked for.
    public static func resolve(_ location: RemoteLocation, on client: SFTPClient) async throws -> RemoteLocation {
        var path = location.path
        if location.isInHome { path = try await client.realpath(".") + path.dropFirst() }
        let parts = path.split(separator: "/")
        if let last = parts.lastIndex(of: "..") {
            path = ([try await client.realpath("/" + parts[...last].joined(separator: "/"))] + parts[(last + 1)...].map(String.init)).joined(separator: "/")
        }
        guard let resolved = RemoteLocation(host: location.host, path: path) else { throw SFTPError.badMessage }
        return resolved
    }

    /// Whether the file at `path` differs from `version`.
    public static func hasChanged(_ path: String, since version: RemoteVersion, on client: SFTPClient) async throws -> Bool {
        let now: SFTPAttributes
        do { now = try await client.stat(path) } catch SFTPError.noSuchFile { return version.exists }
        guard let then = version.attributes else { return true }
        guard now.size == then.size else { return true }
        guard let contents = version.contents else { return now.modified != then.modified }
        return try await client.contents(of: path, limit: max(contents.count, 1) * 2) != contents
    }

    /// Writes `data` to the file at `path`, in two steps: into a new file
    /// beside it first, which the host then copies into the file itself. A
    /// line that breaks while the text is sent leaves the file as it was,
    /// and the file keeps its owner, its permissions and its links (a file
    /// that is renamed into its place would not).
    ///
    /// - Parameters:
    ///   - version: what the file was when it was read; if it is no longer
    ///     that, `changedOnHost` is thrown. Nil writes over it whatever it is.
    ///   - leftovers: what `incomplete` named in saves before this one. They
    ///     are deleted when this one has worked.
    ///   - copy: copies one file into another with a command, for a host
    ///     whose SFTP server can't.
    /// - Returns: the file as it was saved. If something has added to it
    ///   since, that is a change after this version.
    public static func save(_ data: Data, to path: String, replacing version: RemoteVersion?, on client: SFTPClient, leftovers: [String] = [],
                            copy: (_ from: String, _ to: String) async throws -> Void) async throws -> RemoteVersion {
        var exists = true
        do {
            guard try await client.stat(path).kind == .file else { throw SFTPError.failure("It is not a file.") }
        } catch SFTPError.noSuchFile { exists = false }
        // (A file that is gone is made again: there is nothing to write over.)
        if let version, exists, try await hasChanged(path, since: version, on: client) { throw RemoteSaveError.changedOnHost }

        if exists {
            // Whether it may be written is asked before anything is sent.
            try await client.close(try await client.open(path, .write))
            let saved = try await replace(path, with: data, on: client, copy: copy)
            for file in leftovers { try? await client.remove(file) }
            return RemoteVersion(attributes: saved, contents: data)
        } else {
            let handle = try await client.open(path, [.write, .create, .exclusive])
            do {
                try await client.write(data, to: handle)
                try await client.close(handle)
            } catch {
                // Half a new file is of no use to anyone.
                try? await client.close(handle)
                try? await client.remove(path)
                throw error
            }
        }
        let saved = try await written(data, to: path, on: client)
        for file in leftovers { try? await client.remove(file) }
        return RemoteVersion(attributes: saved, contents: data)
    }

    /// Makes sure that the file has `data`, by its size. One that is longer
    /// has it at its start: a log that grew in the meantime.
    /// - Returns: its attributes, with the size of `data`.
    private static func written(_ data: Data, to path: String, on client: SFTPClient) async throws -> SFTPAttributes {
        var now = try await client.stat(path)
        let count = UInt64(data.count)
        if let size = now.size, size != count {
            guard size > count, try await client.head(of: path, count: data.count) == data else {
                throw SFTPError.failure("The host did not write all of the file.")
            }
            now.size = count
        }
        return now
    }

    private static func replace(_ path: String, with data: Data, on client: SFTPClient,
                                copy: (String, String) async throws -> Void) async throws -> SFTPAttributes {
        let (temporary, handle) = try await makeTemporary(beside: path, on: client)
        do {
            try await client.write(data, to: handle)
            try await client.close(handle)
        } catch {
            try? await client.close(handle)
            try? await client.remove(temporary)
            throw error
        }
        let saved: SFTPAttributes
        do {
            if client.copiesData {
                let source = try await client.open(temporary, .read)
                // (Not emptied first: a line that breaks right then would
                // leave nothing. What is over of the old text goes after.)
                let target = try await client.open(path, .write)
                let old = try await client.size(of: target)
                try await client.copyData(from: source, to: target)
                if old > data.count { try await client.setSize(target, data.count) }
                try await client.close(target)
                try? await client.close(source)
            } else {
                do {
                    try await copy(temporary, path)
                } catch SFTPError.closed(let end) where client.isClosed {
                    throw SFTPError.closed(end)
                } catch {
                    // A host that runs no commands: the text once more, into the file.
                    let target = try await client.open(path, [.write, .truncate])
                    try await client.write(data, to: target)
                    try await client.close(target)
                }
            }
            saved = try await written(data, to: path, on: client)
        } catch {
            // The file may have been emptied already: the text stays beside it.
            throw RemoteSaveError.incomplete(copy: temporary, reason: Self.describe(error))
        }
        try? await client.remove(temporary)
        return saved
    }

    /// A new file that only the account can read, in the folder of `path`,
    /// or in /tmp when that folder can't be written to.
    private static func makeTemporary(beside path: String, on client: SFTPClient) async throws -> (String, SFTPClient.Handle) {
        let folder = path.lastIndex(of: "/").map { String(path[...$0]) } ?? "/"
        let name = ".kiri-" + (0..<12).map { _ in String("abcdefghijklmnopqrstuvwxyz0123456789".randomElement() ?? "x") }.joined()
        do {
            let beside = folder + name
            return (beside, try await client.open(beside, [.write, .create, .exclusive], mode: 0o600))
        } catch SFTPError.closed(let end) {
            throw SFTPError.closed(end)
        } catch {
            let away = "/tmp/" + name
            return (away, try await client.open(away, [.write, .create, .exclusive], mode: 0o600))
        }
    }

    /// The error in words, for a sentence of Kiri's to go before.
    public static func describe(_ error: Error) -> String {
        switch error {
        case SFTPError.noSuchFile: return "There is no such file or folder on the host."
        case SFTPError.permissionDenied: return "The host does not permit it."
        case SFTPError.unsupported: return "The host’s SFTP server does not support it."
        case SFTPError.failure(let text) where !text.isEmpty && text != "Failure": return SSHPrompt.cleaned(text)
        case SFTPError.failure: return "The host refused, and gave no reason."
        case SFTPError.badMessage: return "The host sent something that is not SFTP."
        case SFTPError.tooLarge: return "It is too large."
        case SFTPError.closed(let end):
            switch SSHFailure(end) {
            case .hostKeyChanged: return "The key of the host has changed, and ssh refused to connect."
            case .noSFTP: return "The host has no SFTP."
            case .other(let text): return text.isEmpty ? "The connection to the host was lost." : text
            }
        case RemoteSaveError.changedOnHost: return "The file has changed on the host."
        case RemoteSaveError.incomplete(let copy, let reason):
            return reason + " The whole text is on the host in \(copy)."
        default: return error.localizedDescription
        }
    }
}
