import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Where a symbolic link leads, past every link on the way.
///
/// Reading one asks the disk of the target, which can be asleep or a
/// network volume that is gone: never on the main thread. Only `isLink`
/// asks nothing but the folder that the link is in.
public struct SymbolicLink: Hashable, Sendable {
    public enum Target: Sendable {
        case file, folder
        /// Nothing is at the path.
        case missing
        /// The links lead to each other, and to no file.
        case loop
    }

    /// The real path of the target. Of a broken link the path it points to.
    public let path: String
    public let target: Target

    public init(path: String, target: Target) {
        self.path = path
        self.target = target
    }

    public var isBroken: Bool { target == .missing || target == .loop }

    // MARK: On this Mac

    /// Whether `path` itself is a link. A link among the folders above it
    /// (/tmp is one) doesn't count.
    public static func isLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    /// Follows the link at `path`. Nil when there is none.
    public init?(at path: String) {
        guard Self.isLink(path) else { return nil }
        if let real = Self.realPath(path) {
            var info = stat()
            let isFolder = stat(real, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            self.init(path: real, target: isFolder ? .folder : .file)
            return
        }
        let problem = errno
        let (end, loops) = Self.walk(path)
        // (A folder on the way that the account may not look into: the file
        // can be there, and opening it says what is wrong.)
        self.init(path: end, target: loops ? .loop : problem == ENOENT || problem == ENOTDIR || problem == ELOOP ? .missing : .file)
    }

    /// `path` without any links; nil when nothing is there.
    public static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// Goes from link to link as far as there is something.
    private static func walk(_ path: String) -> (path: String, loops: Bool) {
        let parts = path.split(separator: "/").map(String.init)
        var at = realPath("/" + parts.dropLast().joined(separator: "/")) ?? "/" + parts.dropLast().joined(separator: "/")
        var rest = Array(parts.suffix(1))[...]
        var first: String?
        var links = 0
        while let name = rest.popFirst() {
            if name == "." { continue }
            if name == ".." { at = joined(at, ".."); continue }
            let here = joined(at, name)
            guard let next = try? FileManager.default.destinationOfSymbolicLink(atPath: here) else { at = here; continue }
            links += 1
            if next.hasPrefix("/") { at = "/" }
            let whole = joined(at, next)
            if first == nil { first = whole }
            // (As many as macOS follows.)
            if links > 32 { return (first ?? whole, true) }
            rest = next.split(separator: "/").map(String.init) + rest
        }
        return (at, false)
    }

    /// `path` from `folder`, with "." and ".." taken out.
    public static func joined(_ folder: String, _ path: String) -> String {
        var out: [Substring] = path.hasPrefix("/") ? [] : folder.split(separator: "/")
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = out.popLast() } else { out.append(part) }
        }
        return "/" + out.joined(separator: "/")
    }

    // MARK: The rule

    /// The path from `folder` to the target: empty for the folder itself,
    /// nil when the target is not in it. Kiri opens a target in the folder
    /// at once and asks about any other.
    /// - Parameter folder: its real path, as `path` is.
    public func path(from folder: String) -> String? { Self.path(path, from: folder) }

    /// (Name by name: /a/kiri-old is not in /a/kiri.)
    public static func path(_ path: String, from folder: String) -> String? {
        let inner = path.split(separator: "/"), outer = folder.split(separator: "/")
        guard inner.starts(with: outer) else { return nil }
        return inner.dropFirst(outer.count).joined(separator: "/")
    }

    // MARK: In words

    /// For the help tag of a row and for VoiceOver: "Symbolic link to
    /// AGENTS.md", from `folder` for a target in it and from the home
    /// folder (~) for others.
    public func words(from folder: String?, home: String) -> String {
        let inside = folder.flatMap { path(from: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        return (isBroken ? "Broken symbolic link to " : Self.words + " to ")
            + Self.shown(inside ?? TabNames.abbreviatingHome(path, home: home), limit: .max)
    }

    /// While it is not known where it leads.
    public static let words = "Symbolic link"

    /// A name or a path from the disk for a sentence of Kiri's: nothing in
    /// it can break the line, or turn around the words beside it. A long
    /// name loses its middle.
    public static func shown(_ name: String, limit: Int = 80) -> String {
        var out = String.UnicodeScalarView()
        var isTurned = false
        for scalar in name.unicodeScalars {
            switch scalar.value {
            // Marks of direction. (One that hides is worse than a sign for it.)
            case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: out.append("\u{FFFD}")
            // The scripts that are written from right to left.
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
                isTurned = true
                out.append(scalar)
            default:
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator: out.append("\u{FFFD}")
                default: out.append(scalar)
                }
            }
        }
        var text = String(out)
        if text.count > limit { text = text.prefix(limit * 2 / 3) + "…" + text.suffix(limit / 4) }
        // (Kept to itself: the quotes around it stay where they are.)
        return isTurned ? "\u{2068}" + text + "\u{2069}" : text
    }
}

/// What Kiri says before it follows a link to a place outside the open
/// folder, or that a link leads nowhere. Below the text is a box with the
/// name and the path of the target.
public struct LinkNotice: Equatable, Sendable {
    public let title: String
    public let text: String
    /// The target, in the box.
    public let name: String
    public let path: String
    public let isFolder: Bool
    /// It is a question: Open or Cancel. Otherwise there is only OK.
    public let asks: Bool

    /// - Parameters:
    ///   - name: the link's own name.
    ///   - folder: the name of the folder that is open in the window, if one is.
    ///   - host: for a link on a host, its name.
    public init(link name: String, to link: SymbolicLink, folder: String?, home: String, host: String? = nil) {
        let end = link.path.split(separator: "/").last.map(String.init) ?? "/"
        let source = "“\(SymbolicLink.shown(name))”", target = "“\(SymbolicLink.shown(end))”"
        let place = folder.map { ", which is not in the folder “\(SymbolicLink.shown($0))”:" }
        isFolder = link.target == .folder
        asks = !link.isBroken
        switch link.target {
        case .file:
            title = folder == nil ? "Open \(target)?" : "Open \(target) from outside this folder?"
            text = "\(source) is a symbolic link. It opens this file" + (place ?? " in another folder:")
        case .folder:
            title = "Open the folder \(target) in a new window?"
            text = "\(source) is a symbolic link. It opens this folder" + (place ?? " in another place:")
        case .missing:
            title = "\(source) is a broken link"
            text = "The file that this symbolic link points to does not exist:"
        case .loop:
            title = "\(source) is a broken link"
            text = "This symbolic link points to another link that leads back to it:"
        }
        self.name = SymbolicLink.shown(end, limit: .max)
        // (Each name by itself, so that they stay in their order.)
        let whole = host == nil ? TabNames.abbreviatingHome(link.path, home: home) : link.path
        path = (host.map { SymbolicLink.shown($0) + ":" } ?? "")
            + whole.split(separator: "/", omittingEmptySubsequences: false).map { SymbolicLink.shown(String($0), limit: .max) }.joined(separator: "/")
    }
}
