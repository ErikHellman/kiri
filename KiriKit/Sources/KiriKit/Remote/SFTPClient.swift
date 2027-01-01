import Foundation

/// Files on a host, over one SFTP channel. Requests go out without waiting
/// for the answers of those before, so a file is read and written at the
/// speed of the line and not of its round trips.
///
/// It may be used from any thread. When the channel ends, every request
/// that waits, and every later one, throws `SFTPError.closed`.
public final class SFTPClient: @unchecked Sendable {
    private let channel: any ByteChannel
    private let lock = NSLock()
    // Guarded by `lock`.
    private var frames = SFTPFrames()
    private var waiting: [UInt32: CheckedContinuation<Reply, Error>] = [:]
    private var hello: CheckedContinuation<[String: String], Error>?
    private var nextID: UInt32 = 1
    private var ending: SFTPError?
    private var onEnd: (@Sendable (SFTPError) -> Void)?
    /// What the host's server can do beyond the protocol.
    private var extensions: [String: String] = [:]
    private var maxRead = 32 << 10
    private var maxWrite = 32 << 10

    /// Requests under way at a time, for one file.
    static let window = 32
    /// The most a request reads or writes, whatever the server offers.
    static let largestChunk = 255 << 10
    /// The most names one folder may have.
    static let entryLimit = 200_000

    /// An answer: its kind and what follows its number.
    private struct Reply: Sendable {
        let kind: SFTPKind
        let body: [UInt8]
    }

    private init(channel: any ByteChannel) { self.channel = channel }

    /// Says hello to the SFTP server at the other end of `channel`. A task
    /// that is cancelled meanwhile closes the channel.
    public static func start(on channel: any ByteChannel) async throws -> SFTPClient {
        let client = SFTPClient(channel: channel)
        channel.start { [weak client] in client?.received($0) }
        let extensions = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[String: String], Error>) in
                let ended = client.lock.withLock { () -> SFTPError? in
                    if client.ending == nil { client.hello = c }
                    return client.ending
                }
                if let ended { c.resume(throwing: ended); return }
                var message = SFTPWriter(.initialize)
                message.byte32(3)
                channel.send(message.frame)
            }
        } onCancel: { client.close() }
        client.lock.withLock { client.extensions = extensions }
        if extensions["limits@openssh.com"] != nil { await client.readLimits() }
        return client
    }

    deinit { channel.close() }

    /// The connection is gone.
    public var isClosed: Bool { lock.withLock { ending != nil } }

    /// `handler` hears it when the connection ends (at once if it has).
    public func whenClosed(_ handler: @escaping @Sendable (SFTPError) -> Void) {
        let ended = lock.withLock { () -> SFTPError? in
            if ending == nil { onEnd = handler }
            return ending
        }
        if let ended { handler(ended) }
    }

    public func close() {
        end(.closed(ChannelEnd(status: 0)))
    }

    /// The server can copy a file into another by itself.
    public var copiesData: Bool { lock.withLock { extensions["copy-data"] != nil } }

    // MARK: Messages

    private func received(_ event: ChannelEvent) {
        switch event {
        case .errorOutput: break
        case .ended(let end): self.end(.closed(end))
        case .data(let data):
            lock.withLock { frames.append(data) }
            while true {
                do {
                    guard let message = try lock.withLock({ try frames.next() }) else { return }
                    try handle(message)
                } catch {
                    end(.badMessage)
                    return
                }
            }
        }
    }

    private func handle(_ message: [UInt8]) throws {
        var reader = SFTPReader(message)
        // (A message of a kind that isn't known can't be an answer to anything asked.)
        guard let kind = SFTPKind(rawValue: try reader.byte()) else { throw SFTPError.badMessage }
        let number = try reader.byte32()
        if kind == .version {
            var found: [String: String] = [:]
            while !reader.isAtEnd {
                let name = String(decoding: try reader.string(), as: UTF8.self)
                found[name] = String(decoding: try reader.string(), as: UTF8.self)
            }
            let hello = lock.withLock { () -> CheckedContinuation<[String: String], Error>? in
                defer { self.hello = nil }
                return self.hello
            }
            // (`number` is the version here, and only one hello is waited for.)
            guard let hello else { throw SFTPError.badMessage }
            hello.resume(returning: found)
            return
        }
        guard let c = lock.withLock({ waiting.removeValue(forKey: number) }) else { throw SFTPError.badMessage }
        c.resume(returning: Reply(kind: kind, body: Array(message[5...])))
    }

    private func end(_ error: SFTPError) {
        let (requests, hello, onEnd) = lock.withLock {
            () -> ([CheckedContinuation<Reply, Error>], CheckedContinuation<[String: String], Error>?, (@Sendable (SFTPError) -> Void)?) in
            guard ending == nil else { return ([], nil, nil) }
            ending = error
            defer {
                waiting = [:]
                self.hello = nil
                self.onEnd = nil
            }
            return (Array(waiting.values), self.hello, self.onEnd)
        }
        for c in requests { c.resume(throwing: error) }
        hello?.resume(throwing: error)
        onEnd?(error)
        channel.close()
    }

    /// Sends a request and waits for its answer.
    private func request(_ kind: SFTPKind, _ fill: (inout SFTPWriter) -> Void) async throws -> Reply {
        var message = SFTPWriter(kind)
        let id = lock.withLock { () -> UInt32 in
            defer { nextID &+= 1 }
            return nextID
        }
        message.byte32(id)
        fill(&message)
        let frame = message.frame
        return try await withCheckedThrowingContinuation { c in
            let ended = lock.withLock { () -> SFTPError? in
                if ending == nil { waiting[id] = c }
                return ending
            }
            if let ended { c.resume(throwing: ended) } else { channel.send(frame) }
        }
    }

    /// The error a STATUS answer stands for; nil for "OK". The end of a
    /// file or a folder is `endOfFile`.
    private static func error(in reply: Reply) throws -> Error? {
        var reader = SFTPReader(reply.body)
        let code = try reader.byte32()
        let text = (try? reader.string()).map { String(decoding: $0, as: UTF8.self) } ?? ""
        switch code {
        case 0: return nil
        case 1: return EndOfFile()
        case 2: return SFTPError.noSuchFile
        case 3: return SFTPError.permissionDenied
        case 8: return SFTPError.unsupported
        default: return SFTPError.failure(text)
        }
    }

    private struct EndOfFile: Error {}

    /// The body of an answer that has to be a `kind`.
    private func expect(_ kind: SFTPKind, _ reply: Reply) throws -> SFTPReader {
        if reply.kind == .status {
            // (An "OK" where something was asked for is no answer.)
            throw try Self.error(in: reply) ?? SFTPError.badMessage
        }
        guard reply.kind == kind else { throw SFTPError.badMessage }
        return SFTPReader(reply.body)
    }

    private func expectOK(_ reply: Reply) throws {
        guard reply.kind == .status else { throw SFTPError.badMessage }
        if let error = try Self.error(in: reply) { throw error is EndOfFile ? SFTPError.failure("") : error }
    }

    private func readLimits() async {
        guard let reply = try? await request(.extended, { $0.string("limits@openssh.com") }),
              var reader = try? expect(.extendedReply, reply), (try? reader.byte64()) != nil,
              let read = try? reader.byte64(), let write = try? reader.byte64() else { return }
        lock.withLock {
            // (0 is "no limit said".)
            if read > 0 { maxRead = Int(min(read, UInt64(Self.largestChunk))) }
            if write > 0 { maxWrite = Int(min(write, UInt64(Self.largestChunk))) }
        }
    }

    // MARK: Files and folders

    /// A file that is open on the host.
    public struct Handle: Sendable {
        fileprivate let id: [UInt8]
    }

    /// The path as the host writes it: from the root, links followed.
    public func realpath(_ path: String) async throws -> String {
        var reader = try expect(.name, try await request(.realpath) { $0.string(path) })
        guard try reader.byte32() >= 1 else { throw SFTPError.badMessage }
        return String(decoding: try reader.string(), as: UTF8.self)
    }

    /// What the link at `path` says, as it was written.
    private func readlink(_ path: String) async throws -> String {
        var reader = try expect(.name, try await request(.readlink) { $0.string(path) })
        guard try reader.byte32() >= 1 else { throw SFTPError.badMessage }
        return String(decoding: try reader.string(), as: UTF8.self)
    }

    /// Where the link at `path` leads. Nil when it is no link.
    public func link(at path: String) async throws -> SymbolicLink? {
        var reader = try expect(.attributes, try await request(.lstat) { $0.string(path) })
        guard try reader.attributes().kind == .link else { return nil }
        return try await follow(path).link
    }

    /// Follows the link at `path`, and says what is at its end.
    private func follow(_ path: String) async throws -> (link: SymbolicLink, attributes: SFTPAttributes?) {
        do {
            let attributes = try await stat(path)
            // (A server that can't say where it leads: the link still opens.)
            let real = await orNil { try await self.realpath(path) } ?? path
            return (SymbolicLink(path: real, target: attributes.kind == .folder ? .folder : .file), attributes)
        } catch SFTPError.closed(let end) {
            throw SFTPError.closed(end)
        } catch SFTPError.permissionDenied {
            let real = await orNil { try await self.realpath(path) } ?? path
            return (SymbolicLink(path: real, target: .file), nil)
        } catch {
            // OpenSSH follows a link to the end also when only the last name
            // is missing there. Otherwise what the link itself says has to do.
            if let real = await orNil({ try await self.realpath(path) }), real != path { return (SymbolicLink(path: real, target: .missing), nil) }
            let parent = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
            let end = await orNil { try await self.readlink(path) }
            return (SymbolicLink(path: end.map { SymbolicLink.joined(parent, $0) } ?? path, target: .missing), nil)
        }
    }

    private func orNil<T: Sendable>(_ work: () async throws -> T) async -> T? { try? await work() }

    /// What is at `path`, a link followed.
    public func stat(_ path: String) async throws -> SFTPAttributes {
        var reader = try expect(.attributes, try await request(.stat) { $0.string(path) })
        return try reader.attributes()
    }

    /// `mode` is of a file that is made; without it the host decides.
    public func open(_ path: String, _ flags: SFTPOpenFlags, mode: UInt32? = nil) async throws -> Handle {
        var reader = try expect(.handle, try await request(.open) {
            $0.string(path)
            $0.byte32(flags.rawValue)
            $0.attributes(mode: mode)
        })
        return Handle(id: Array(try reader.string()))
    }

    public func close(_ handle: Handle) async throws {
        try expectOK(try await request(.close) { $0.string(handle.id) })
    }

    /// Deletes a file.
    public func remove(_ path: String) async throws {
        try expectOK(try await request(.remove) { $0.string(path) })
    }

    /// Gives a file or folder another path. Fails when there is something
    /// at `new` already.
    public func rename(_ old: String, to new: String) async throws {
        try expectOK(try await request(.rename) {
            $0.string(old)
            $0.string(new)
        })
    }

    /// Bytes of a file, fewer than `length` when the server has a smaller
    /// limit; nil at its end.
    private func read(_ handle: Handle, at offset: UInt64, length: Int) async throws -> ArraySlice<UInt8>? {
        let reply = try await request(.read) {
            $0.string(handle.id)
            $0.byte64(offset)
            $0.byte32(UInt32(length))
        }
        do {
            var reader = try expect(.data, reply)
            let bytes = try reader.string()
            guard !bytes.isEmpty, bytes.count <= length else { throw SFTPError.badMessage }
            return bytes
        } catch is EndOfFile {
            return nil
        }
    }

    /// Reads a file from its start to its end and gives each piece to
    /// `sink` with where it belongs; the pieces come in any order. Returns
    /// how long the file is.
    /// - Parameter limit: a file that is longer throws `tooLarge`.
    @discardableResult
    public func read(_ handle: Handle, limit: Int, sink: (Int, ArraySlice<UInt8>) throws -> Void) async throws -> Int {
        let expected = (try? await size(of: handle)) ?? 0
        let chunk = lock.withLock { maxRead }
        // The size is a hint only: a file of /proc says 0, and a log grows.
        return try await withThrowingTaskGroup(of: (Int, Int, ArraySlice<UInt8>?).self) { group in
            var next = 0
            var running = 0
            var end: Int?
            var length = 0
            func ask(_ offset: Int, _ count: Int) {
                running += 1
                group.addTask { (offset, count, try await self.read(handle, at: UInt64(offset), length: count)) }
            }
            func fill() {
                // Up to the size it said, many at a time; past it, one.
                while end == nil, running < Self.window, next < expected || running == 0 {
                    ask(next, chunk)
                    next += chunk
                }
            }
            fill()
            while let (offset, count, bytes) = try await group.next() {
                running -= 1
                try Task.checkCancellation()
                if let bytes {
                    guard offset + bytes.count <= limit else { throw SFTPError.tooLarge }
                    try sink(offset, bytes)
                    length = max(length, offset + bytes.count)
                    if bytes.count < count { ask(offset + bytes.count, count - bytes.count) }
                } else {
                    end = min(end ?? offset, offset)
                }
                fill()
            }
            // (Cut while it was read: what is past the end is not the file's.)
            return min(length, end ?? length)
        }
    }

    /// The size of an open file.
    public func size(of handle: Handle) async throws -> Int {
        var reader = try expect(.attributes, try await request(.fstat) { $0.string(handle.id) })
        guard let size = try reader.attributes().size, size < UInt64(Int.max) else { return 0 }
        return Int(size)
    }

    /// The whole file at `path`.
    public func contents(of path: String, limit: Int) async throws -> Data {
        let handle = try await open(path, .read)
        do {
            var out = Data()
            let length = try await read(handle, limit: limit) { offset, bytes in
                if out.count < offset + bytes.count { out.append(Data(count: offset + bytes.count - out.count)) }
                out.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
            }
            try? await close(handle)
            return length < out.count ? Data(out.prefix(length)) : out
        } catch {
            try? await close(handle)
            throw error
        }
    }

    /// The first bytes of the file at `path`, `count` at most.
    public func head(of path: String, count: Int) async throws -> Data {
        let handle = try await open(path, .read)
        do {
            var out = Data()
            while out.count < count, let bytes = try await read(handle, at: UInt64(out.count), length: min(count - out.count, 32 << 10)) {
                out.append(contentsOf: bytes)
            }
            try? await close(handle)
            return out
        } catch {
            try? await close(handle)
            throw error
        }
    }

    /// Writes `data` to an open file, from its start.
    public func write(_ data: Data, to handle: Handle) async throws {
        let chunk = lock.withLock { maxWrite }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var running = 0
            var offset = 0
            while offset < data.count {
                if running == Self.window {
                    try await group.next()
                    running -= 1
                }
                try Task.checkCancellation()
                let at = offset
                let piece = data[(data.startIndex + at)..<(data.startIndex + min(at + chunk, data.count))]
                group.addTask {
                    try self.expectOK(try await self.request(.write) {
                        $0.string(handle.id)
                        $0.byte64(UInt64(at))
                        $0.string(piece)
                    })
                }
                running += 1
                offset += piece.count
            }
            try await group.waitForAll()
        }
    }

    /// The server copies all of `source` into `target`, by itself.
    public func copyData(from source: Handle, to target: Handle) async throws {
        try expectOK(try await request(.extended) {
            $0.string("copy-data")
            $0.string(source.id)
            $0.byte64(0)
            $0.byte64(0) // to the end
            $0.string(target.id)
            $0.byte64(0)
        })
    }

    /// Cuts the file (or makes it longer) to `size` bytes.
    public func setSize(_ handle: Handle, _ size: Int) async throws {
        try expectOK(try await request(.fsetstat) {
            $0.string(handle.id)
            $0.attributes(size: UInt64(size))
        })
    }

    /// What is in the folder at `path`, without "." and "..". A link has
    /// the attributes of what it leads to, so a link to a folder is one; a
    /// link that leads nowhere stays a link. `SFTPEntry.link` says that it is
    /// a link, and where it leads.
    ///
    /// Names that are not UTF-8 are left out: Kiri has no way to write them.
    public func list(_ path: String) async throws -> [SFTPEntry] {
        var reader = try expect(.handle, try await request(.opendir) { $0.string(path) })
        let handle = Handle(id: Array(try reader.string()))
        var entries: [SFTPEntry] = []
        do {
            while true {
                try Task.checkCancellation()
                var names = try expect(.name, try await request(.readdir) { $0.string(handle.id) })
                for _ in 0..<(try names.byte32()) {
                    let bytes = try names.string()
                    _ = try names.string() // as `ls -l` has it
                    let attributes = try names.attributes()
                    guard let name = String(validating: bytes, as: UTF8.self), name != ".", name != "..",
                          !name.isEmpty, !name.contains("/") else { continue }
                    entries.append(SFTPEntry(name: name, attributes: attributes))
                }
                guard entries.count <= Self.entryLimit else { throw SFTPError.tooLarge }
            }
        } catch is EndOfFile {
            try? await close(handle)
        } catch {
            try? await close(handle)
            throw error
        }
        let links = entries.indices.filter { entries[$0].attributes.kind == .link }
        let base = path.hasSuffix("/") ? path : path + "/"
        let names = links.map { ($0, base + entries[$0].name) }
        try await withThrowingTaskGroup(of: (Int, SymbolicLink, SFTPAttributes?).self) { group in
            var rest = names.makeIterator()
            func add() {
                guard let (index, path) = rest.next() else { return }
                group.addTask {
                    let (link, attributes) = try await self.follow(path)
                    return (index, link, attributes)
                }
            }
            for _ in 0..<Self.window { add() }
            while let (index, link, attributes) = try await group.next() {
                entries[index].link = link
                if let attributes { entries[index].attributes = attributes }
                add()
            }
        }
        return entries
    }
}
