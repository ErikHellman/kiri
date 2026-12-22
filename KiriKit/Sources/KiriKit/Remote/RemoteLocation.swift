import Foundation

/// A file or folder on a host that ssh reaches: `host:/path`, as `scp` and
/// the `kiri` command write it.
public struct RemoteLocation: Hashable, Sendable {
    /// What ssh is given: a name from `~/.ssh/config`, a host name or an
    /// address, with `user@` before it when that was said.
    public let host: String
    /// From the root ("/etc/hosts"), or from the home folder of the account
    /// ("~", "~/site"), which the host is asked for (`SFTPClient.realpath`).
    public let path: String

    /// Nil when either is nothing ssh or a host could take.
    public init?(host: String, path: String) {
        guard Self.isHost(host), !path.utf8.contains(0), path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") else { return nil }
        self.host = host
        self.path = Self.tidy(path)
    }

    /// `[user@]host:/path` or `[user@]host:~/path`. An IPv6 address is in
    /// brackets. Nil for anything else: `notes.md:12` is a file and a line,
    /// and `https://…` is a web address.
    public init?(_ text: String) {
        let afterHost: String.Index
        var host: String
        let user = text.firstIndex(of: "@").map { text.index(after: $0) } ?? text.startIndex
        if text[user...].hasPrefix("["), let close = text[user...].firstIndex(of: "]") {
            host = String(text[..<user]) + String(text[text.index(after: user)..<close])
            guard host.contains(":") else { return nil }
            afterHost = text.index(after: close)
        } else {
            guard let colon = text.firstIndex(of: ":") else { return nil }
            host = String(text[..<colon])
            afterHost = colon
        }
        guard text[afterHost...].hasPrefix(":") else { return nil }
        let path = String(text[text.index(after: afterHost)...])
        guard !path.hasPrefix("//") else { return nil }
        self.init(host: host, path: path)
    }

    /// A host that ssh can be given: not an option (`-oProxyCommand=…`),
    /// and none of the characters that a shell or a `ProxyCommand` of the
    /// person's would read as more than a name.
    public static func isHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 255 else { return false }
        let bad = CharacterSet(charactersIn: "'\"`$\\;&<>|(){}/*?!#%").union(.whitespacesAndNewlines).union(.controlCharacters)
        guard host.rangeOfCharacter(from: bad) == nil else { return false }
        let parts = host.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count <= 2 && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") }
    }

    /// Without "." and "..", doubled slashes and a slash at the end.
    static func tidy(_ path: String) -> String {
        let home = path.hasPrefix("~")
        var parts: [Substring] = []
        for part in (home ? path.dropFirst() : Substring(path)).split(separator: "/") where part != "." {
            // (".." from the home folder goes to a place only the host knows.)
            if part == "..", let last = parts.last, last != ".." { parts.removeLast() } else if part != ".." || home { parts.append(part) }
        }
        let joined = parts.joined(separator: "/")
        return home ? (joined.isEmpty ? "~" : "~/" + joined) : "/" + joined
    }

    /// The path starts in the home folder, which is not known yet.
    public var isInHome: Bool { path.hasPrefix("~") }

    /// `host:/path`.
    public var description: String {
        guard host.contains(":") else { return host + ":" + path }
        let parts = host.split(separator: "@")
        return (parts.count == 2 ? parts[0] + "@" : "") + "[" + (parts.last ?? "") + "]:" + path
    }

    /// The last name of the path; the host's name for its root.
    public var name: String { path.split(separator: "/").last.map(String.init) ?? host }

    /// The host as a tab shows it: without the account.
    public var hostName: String { String(host.split(separator: "@").last ?? Substring(host)) }

    /// The folder it is in; the root is in itself.
    public var parent: RemoteLocation {
        guard path != "/", path != "~" else { return self }
        let up = path.split(separator: "/").dropLast()
        let text = path.hasPrefix("~") ? up.joined(separator: "/") : "/" + up.joined(separator: "/")
        return RemoteLocation(host: host, path: text) ?? self
    }

    /// The thing called `name` in this folder.
    public func child(_ name: String) -> RemoteLocation? {
        RemoteLocation(host: host, path: path == "/" ? "/" + name : path + "/" + name)
    }

    // MARK: As a URL

    /// The scheme of `url`. It is for Kiri alone: no such link opens anything.
    public static let scheme = "kiri-remote"

    /// The location as a URL, which Kiri's windows, tabs and sidebar tell
    /// files apart by. The host is written as hex, since not every name in
    /// an ssh configuration can be the host of a URL.
    public var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        if isInHome { parts.user = "home" }
        parts.host = host.utf8.map { String(format: "%02x", $0) }.joined()
        parts.path = isInHome ? String(path.dropFirst()) : path
        // (Every part is made of what is allowed in it.)
        return parts.url ?? URL(fileURLWithPath: "/")
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, let hex = url.host(), hex.utf8.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        var rest = Substring(hex)
        while !rest.isEmpty {
            guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
            bytes.append(byte)
            rest = rest.dropFirst(2)
        }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? url.path
        guard let host = String(validating: bytes, as: UTF8.self) else { return nil }
        self.init(host: host, path: url.user() == nil ? (path.isEmpty ? "/" : path) : "~" + path)
    }
}

/// Writing something into a command for a POSIX shell.
public enum ShellQuote {
    /// `text` as one word, whatever is in it.
    public static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
