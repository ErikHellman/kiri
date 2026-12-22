import Foundation
import KiriKit

/// Runs `body` on the main thread at its next turn, also while the app is
/// quitting and asks about unsaved changes: AppKit then runs a loop of its
/// own, in which neither the main queue nor a main actor task gets a turn.
nonisolated enum OnMain {
    static func run(_ body: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { body() } }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

/// A folder of this account's alone (0700) in the temporary folder, for the
/// sockets of ssh and of `RemoteAskpass`.
nonisolated enum RemoteFolder {
    /// Short: the path of a socket has room for 104 bytes.
    static let sockets = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("kiri-ssh", isDirectory: true)

    /// Makes the folder, or throws if what is there is somebody else's.
    static func make(_ folder: URL = sockets) throws {
        if mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var info = stat()
        // (Not through a link.)
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw POSIXError(.EPERM)
        }
        if info.st_mode & 0o777 != 0o700, chmod(folder.path, 0o700) != 0 { throw POSIXError(.EPERM) }
    }
}

/// Where ssh's questions arrive: `kiri-askpass` (App/CLI), which ssh runs
/// for each, connects to this socket and waits for the answer.
///
/// The socket is in a folder that only this account can open, the other end
/// has to be a process of this account, and it has to know the token of the
/// host that Kiri gave to ssh alone.
nonisolated final class RemoteAskpass: Sendable {
    /// A question: the token of the host it is for, what ssh says it is
    /// (`SSH_ASKPASS_PROMPT`), its text, and the ssh process that asks: a
    /// jump host has one of its own.
    struct Question: Sendable {
        let token: String
        let hint: String
        let text: String
        let process: Int
    }

    /// Gives the answer; nil for none.
    typealias Reply = @Sendable (String?) -> Void

    let path: String
    private let source: any DispatchSourceRead

    /// Starts to listen. `ask` is called on a queue of the background, once
    /// for each question, and calls its reply once.
    init(ask: @escaping @Sendable (Question, @escaping Reply) -> Void) throws {
        try RemoteFolder.make()
        let folder = RemoteFolder.sockets
        // What a Kiri that crashed left behind.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard name.hasPrefix("ask-"), let pid = pid_t(name.dropFirst(4)), kill(pid, 0) != 0, errno == ESRCH else { continue }
            unlink(folder.path + "/" + name)
        }
        path = folder.path + "/ask-\(getpid())"
        unlink(path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(listener)
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { target in bytes.withUnsafeBytes { target.copyMemory(from: $0) } }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(listener, 8) == 0 else {
            let error = errno
            Darwin.close(listener)
            throw POSIXError(.init(rawValue: error) ?? .EIO)
        }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .global(qos: .userInitiated))
        source.setEventHandler {
            let peer = accept(listener, nil, nil)
            guard peer >= 0 else { return }
            _ = fcntl(peer, F_SETFD, FD_CLOEXEC)
            DispatchQueue.global(qos: .userInitiated).async { Self.serve(peer, ask) }
        }
        source.setCancelHandler { Darwin.close(listener) }
        source.resume()
    }

    func stop() {
        source.cancel()
        unlink(path)
    }

    /// The most a question may be, in base64.
    private static let limit = 64 << 10

    private static func serve(_ peer: Int32, _ ask: @Sendable (Question, @escaping Reply) -> Void) {
        var on: Int32 = 1
        setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var user = uid_t.max, group = gid_t.max
        var patience = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        guard getpeereid(peer, &user, &group) == 0, user == getuid(), let question = read(peer) else {
            Darwin.close(peer)
            return
        }
        ask(question) { answer in
            let line = answer.map { "OK" + $0.prefix { !$0.isNewline } } ?? "NO"
            let data = Array((line + "\n").utf8)
            var sent = 0
            while sent < data.count {
                let count = data[sent...].withUnsafeBytes { Darwin.write(peer, $0.baseAddress, $0.count) }
                if count <= 0 { break }
                sent += count
            }
            Darwin.close(peer)
        }
    }

    /// The four lines of `kiri-askpass`.
    private static func read(_ peer: Int32) -> Question? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count(where: { $0 == 0x0A }) < 4 {
            let count = Darwin.read(peer, &buffer, buffer.count)
            guard count > 0, data.count < limit else { return nil }
            data.append(contentsOf: buffer[..<count])
        }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let text = Data(base64Encoded: lines[2]), let process = Int(lines[3]) else { return nil }
        return Question(token: lines[0], hint: lines[1], text: String(decoding: text, as: UTF8.self), process: process)
    }
}
