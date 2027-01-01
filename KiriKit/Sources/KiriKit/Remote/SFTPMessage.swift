import Foundation

// The SFTP protocol, version 3, as OpenSSH speaks it
// (draft-ietf-secsh-filexfer-02 and OpenSSH's PROTOCOL file): the bytes of
// its messages. `SFTPClient` sends and receives them.
//
// What a host sends is never trusted: every length is checked against what
// is there before it is read, and a message larger than `SFTPFrames.limit`
// ends the connection instead of filling the memory.

/// Why something on a host could not be done.
public enum SFTPError: Error, Equatable, Sendable {
    case noSuchFile
    case permissionDenied
    /// The host's server doesn't know the request.
    case unsupported
    /// The host said no, in its own words.
    case failure(String)
    /// The host sent something that is not SFTP.
    case badMessage
    /// The file has more bytes than were asked for at most.
    case tooLarge
    /// The connection ended.
    case closed(ChannelEnd)
}

/// The numbers of the messages.
enum SFTPKind: UInt8 {
    case initialize = 1, version = 2, open = 3, close = 4, read = 5, write = 6, lstat = 7, fstat = 8, fsetstat = 10
    case opendir = 11, readdir = 12, remove = 13
    case realpath = 16, stat = 17, rename = 18, readlink = 19
    case status = 101, handle = 102, data = 103, name = 104, attributes = 105
    case extended = 200, extendedReply = 201
}

/// How a file is opened.
public struct SFTPOpenFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let read = SFTPOpenFlags(rawValue: 0x01)
    public static let write = SFTPOpenFlags(rawValue: 0x02)
    public static let create = SFTPOpenFlags(rawValue: 0x08)
    public static let truncate = SFTPOpenFlags(rawValue: 0x10)
    /// With `create`: fails when there is a file already.
    public static let exclusive = SFTPOpenFlags(rawValue: 0x20)
}

/// What the host says of a file.
public struct SFTPAttributes: Equatable, Sendable {
    public var size: UInt64?
    /// The file's kind and its permissions, as `st_mode`.
    public var mode: UInt32?
    /// Seconds since 1970.
    public var modified: UInt32?

    public init(size: UInt64? = nil, mode: UInt32? = nil, modified: UInt32? = nil) {
        self.size = size
        self.mode = mode
        self.modified = modified
    }

    public enum Kind: Sendable { case file, folder, link, other }

    /// A file whose kind the host doesn't say is taken for a plain one.
    public var kind: Kind {
        guard let mode, mode & 0o170000 != 0 else { return .file }
        switch mode & 0o170000 {
        case 0o100000: return .file
        case 0o040000: return .folder
        case 0o120000: return .link
        default: return .other
        }
    }
}

/// A name in a folder on the host.
public struct SFTPEntry: Equatable, Sendable {
    public var name: String
    /// Those of the target, for a link that leads somewhere.
    public var attributes: SFTPAttributes
    /// It is a symbolic link, and leads there.
    public var link: SymbolicLink?

    public init(name: String, attributes: SFTPAttributes, link: SymbolicLink? = nil) {
        self.name = name
        self.attributes = attributes
        self.link = link
    }
}

/// Puts a message together.
struct SFTPWriter {
    private(set) var bytes: [UInt8] = []

    init(_ kind: SFTPKind) { bytes = [kind.rawValue] }

    mutating func byte32(_ value: UInt32) {
        for shift in [24, 16, 8, 0] { bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
    }

    mutating func byte64(_ value: UInt64) {
        byte32(UInt32(truncatingIfNeeded: value >> 32))
        byte32(UInt32(truncatingIfNeeded: value))
    }

    mutating func string<C: Collection>(_ value: C) where C.Element == UInt8 {
        byte32(UInt32(value.count))
        bytes.append(contentsOf: value)
    }

    mutating func string(_ value: String) { string(Array(value.utf8)) }

    /// Only the permissions, for a file that is made.
    mutating func attributes(mode: UInt32?) {
        byte32(mode == nil ? 0 : 0x4)
        if let mode { byte32(mode & 0o7777) }
    }

    /// Only the size.
    mutating func attributes(size: UInt64) {
        byte32(0x1)
        byte64(size)
    }

    /// The message with its length before it.
    var frame: Data {
        var out = Data(capacity: bytes.count + 4)
        for shift in [24, 16, 8, 0] { out.append(UInt8(truncatingIfNeeded: UInt32(bytes.count) >> UInt32(shift))) }
        out.append(contentsOf: bytes)
        return out
    }
}

/// Takes a message apart. Every read checks that the bytes are there.
struct SFTPReader {
    private let bytes: [UInt8]
    private var at = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { at >= bytes.count }

    mutating func byte() throws -> UInt8 {
        guard at < bytes.count else { throw SFTPError.badMessage }
        defer { at += 1 }
        return bytes[at]
    }

    mutating func byte32() throws -> UInt32 {
        guard bytes.count - at >= 4 else { throw SFTPError.badMessage }
        defer { at += 4 }
        return UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
    }

    mutating func byte64() throws -> UInt64 {
        let high = try byte32()
        return UInt64(high) << 32 | UInt64(try byte32())
    }

    mutating func string() throws -> ArraySlice<UInt8> {
        let length = Int(try byte32())
        guard length <= bytes.count - at else { throw SFTPError.badMessage }
        defer { at += length }
        return bytes[at..<(at + length)]
    }

    mutating func attributes() throws -> SFTPAttributes {
        let flags = try byte32()
        var out = SFTPAttributes()
        if flags & 0x1 != 0 { out.size = try byte64() }
        if flags & 0x2 != 0 {
            // The numbers of the owner and the group.
            _ = try byte64()
        }
        if flags & 0x4 != 0 { out.mode = try byte32() }
        if flags & 0x8 != 0 {
            _ = try byte32()
            out.modified = try byte32()
        }
        if flags & 0x8000_0000 != 0 {
            // (Each takes 8 bytes at least, so a made-up count ends at
            // the end of the message.)
            for _ in 0..<(try byte32()) {
                _ = try string()
                _ = try string()
            }
        }
        return out
    }
}

/// Cuts what arrives into messages: they come in pieces, or several at once.
struct SFTPFrames {
    /// The largest message that is taken. OpenSSH's own is 256 KB.
    static let limit = 1 << 20
    /// Before the first message, the shell of a host can have printed
    /// something (an `echo` in a `.bashrc`). So much of it is skipped.
    static let noiseLimit = 64 << 10

    private var buffer: [UInt8] = []
    private var start = 0
    private var skipsNoise = true

    mutating func append(_ data: Data) { buffer.append(contentsOf: data) }

    /// The next whole message, without its length; nil when more has to
    /// come first.
    mutating func next() throws -> [UInt8]? {
        if skipsNoise {
            guard try skipNoise() else { return nil }
            skipsNoise = false
        }
        guard buffer.count - start >= 4 else { return nil }
        let length = Int(buffer[start]) << 24 | Int(buffer[start + 1]) << 16 | Int(buffer[start + 2]) << 8 | Int(buffer[start + 3])
        guard length >= 1, length <= Self.limit else { throw SFTPError.badMessage }
        guard buffer.count - start - 4 >= length else { return nil }
        let message = Array(buffer[(start + 4)..<(start + 4 + length)])
        start += 4 + length
        if start == buffer.count || start > Self.limit {
            buffer.removeSubrange(0..<start)
            start = 0
        }
        return message
    }

    /// Goes to the first message, VERSION: a length below 64 KB, 2, and
    /// the version 3 as 32 bits.
    private mutating func skipNoise() throws -> Bool {
        while buffer.count - start >= 9 {
            if buffer[start] == 0, buffer[start + 1] == 0, buffer[start + 4] == SFTPKind.version.rawValue,
               buffer[start + 5] == 0, buffer[start + 6] == 0, buffer[start + 7] == 0, buffer[start + 8] >= 3 {
                return true
            }
            start += 1
            if start > Self.noiseLimit { throw SFTPError.badMessage }
        }
        return false
    }
}
