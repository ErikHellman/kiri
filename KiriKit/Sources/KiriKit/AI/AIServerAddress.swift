import Foundation

/// The address of the person's own AI server, as they typed it: "macmini:8080",
/// "http://macmini:8080/v1" and ".../v1/chat/completions" are the same server.
public struct AIServerAddress: Equatable, Sendable {
    /// What the paths of the API follow: "http://macmini:8080/v1".
    public let base: URL

    public init?(_ typed: String) {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            let host = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
            let name = host.hasPrefix("[") ? host : String(host.split(separator: ":").first ?? "")
            text = (Self.isLocal(name) ? "http://" : "https://") + text
        }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = scheme
        parts.query = nil
        parts.fragment = nil
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        for end in ["/chat/completions", "/completions", "/models"] where path.hasSuffix(end) {
            path.removeLast(end.count)
            break
        }
        parts.path = path.isEmpty ? "/v1" : path
        guard let url = parts.url else { return nil }
        base = url
    }

    public var chat: URL { base.appendingPathComponent("chat/completions") }
    public var models: URL { base.appendingPathComponent("models") }

    /// Who gets the text, and whose the API key is: "http://macmini:8080".
    /// A key is never sent to another one.
    public var origin: String { Self.origin(of: base) ?? base.absoluteString }

    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// The name the person knows it by: "macmini:8080".
    public var name: String { (base.host ?? "") + (base.port.map { ":\($0)" } ?? "") }

    public var isEncrypted: Bool { base.scheme == "https" }
    /// It is this Mac: nothing goes over a network.
    public var isThisMac: Bool {
        let host = (base.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

    /// macOS refuses `http` to a server on the internet.
    public var isRefusedByMacOS: Bool { !isEncrypted && !Self.isLocal(base.host ?? "") }

    /// A name or an address of the local network.
    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        if host.contains(":") || host.hasPrefix("[") { return true }
        if !host.contains(".") || host.hasSuffix(".local") { return true }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false)
        return numbers.count == 4 && numbers.allSatisfy { UInt8($0) != nil }
    }
}
