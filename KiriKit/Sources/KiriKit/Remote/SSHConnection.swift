import Foundation

/// Opens channels to a host: ssh, or a test's stand-in.
public protocol SSHLauncher: Sendable {
    func channel(_ session: SSHCommand.Session, on host: String) -> any ByteChannel
    func disconnect(_ host: String)
    /// How often ssh asks for the same password or passphrase when the
    /// answer is wrong; nil if that can't be told.
    func passwordTries(on host: String) async -> Int?
}

extension SSHCommand: SSHLauncher {}

/// Why sudo didn't let Kiri in.
public enum SudoError: Error, Equatable, Sendable {
    /// The person gave no password.
    case cancelled
    /// The host has no sudo, no SFTP server that Kiri knows of, or the
    /// account may not use sudo. In words.
    case refused(String)
}

/// The connection to one host: an SFTP channel that stays open, commands
/// beside it, and an SFTP channel with sudo's rights when one is asked for.
/// All of them are sessions of one ssh connection, which ssh shares.
///
/// Nothing connects until something is asked of the host. When the
/// connection breaks, the next request makes a new one.
public actor SSHConnection {
    public nonisolated let host: String
    private let launcher: any SSHLauncher
    private var connecting: Task<SFTPClient, Error>?
    private var client: SFTPClient?
    private var elevating: Task<SFTPClient, Error>?
    private var elevatedClient: SFTPClient?
    private var serverPath: String?
    private var closed: (@Sendable (SFTPError) -> Void)?

    /// Asks the person for the password of sudo. `again`: the last one was
    /// wrong. Nil is Cancel.
    public typealias Password = @Sendable (_ again: Bool) async -> String?

    public init(host: String, launcher: any SSHLauncher) {
        self.host = host
        self.launcher = launcher
    }

    /// `handler` hears it when a connection that was up is gone.
    public func whenClosed(_ handler: @escaping @Sendable (SFTPError) -> Void) { closed = handler }

    // MARK: Files

    /// The files of the host, connecting first when there is no connection.
    /// Everyone who asks while it connects gets the same one.
    public func files() async throws -> SFTPClient {
        if let client, !client.isClosed { return client }
        if let connecting { return try await connecting.value }
        let task = Task { [launcher, host] in try await SFTPClient.start(on: launcher.channel(.sftp, on: host)) }
        connecting = task
        defer { connecting = nil }
        let new = try await task.value
        client = new
        if let closed { new.whenClosed(closed) }
        return new
    }

    /// There is a connection, or was one a moment ago.
    public var isConnected: Bool { client.map { !$0.isClosed } ?? false }

    /// See `SSHLauncher.passwordTries`.
    public func passwordTries() async -> Int? { await launcher.passwordTries(on: host) }

    /// Ends the connection and everything on it.
    public func disconnect() {
        connecting?.cancel()
        client?.close()
        elevatedClient?.close()
        client = nil
        elevatedClient = nil
        launcher.disconnect(host)
    }

    // MARK: Commands

    private static func newMarker() -> String { "KIRI-" + UUID().uuidString }

    /// A shell on the host that runs `script` (POSIX sh). The script goes in
    /// through the shell's input, so whatever shell the account has, it
    /// reads only the word `sh`.
    /// - Parameters:
    ///   - keepsInput: the script's input stays open until the channel is closed.
    ///   - elevated: with sudo; `password` is asked when it needs one.
    public func shell(_ script: String, keepsInput: Bool = false, elevated: Bool = false,
                      password: Password? = nil) async throws -> any ByteChannel {
        // (Only one connection is made, however many ask at once.)
        _ = try await files()
        let marker = Self.newMarker()
        if elevated {
            let channel = try await sudo("sh", password: password)
            channel.send(Data((script + "\n").utf8))
            if !keepsInput { channel.closeInput() }
            return channel
        }
        let channel = MarkedChannel(launcher.channel(.command("sh"), on: host), marker: marker)
        try await channel.waitUntilReady(begin: {
            channel.send(Data("echo \(marker)\n\(script)\n".utf8))
            if !keepsInput { channel.closeInput() }
        })
        return channel
    }

    /// Runs `script` to its end and returns what it printed. Throws
    /// `SFTPError.closed` when its status isn't 0.
    /// - Parameter limit: the most that is read; the script is stopped there.
    public func run(_ script: String, limit: Int = 1 << 20, elevated: Bool = false, password: Password? = nil) async throws -> Data {
        let channel = try await shell(script, elevated: elevated, password: password)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                let output = Collector(limit: limit)
                channel.start { event in
                    switch event {
                    case .errorOutput: break
                    case .data(let data): if output.add(data) { channel.close() }
                    case .ended(let end):
                        if end.status == 0 || output.isFull { c.resume(returning: output.data) } else { c.resume(throwing: SFTPError.closed(end)) }
                    }
                }
            }
        } onCancel: { channel.close() }
    }

    /// What a command prints. (The events come one at a time.)
    private final class Collector: @unchecked Sendable {
        let limit: Int
        private(set) var data = Data()
        private(set) var isFull = false
        init(limit: Int) { self.limit = limit }

        /// True when that was enough.
        func add(_ more: Data) -> Bool {
            guard !isFull else { return false }
            data.append(more.prefix(limit - data.count))
            isFull = data.count == limit
            return isFull
        }
    }

    // MARK: sudo

    /// Where the SFTP server is, on the systems that have OpenSSH.
    static let servers = ["/usr/lib/openssh/sftp-server", "/usr/libexec/openssh/sftp-server", "/usr/lib/ssh/sftp-server",
                          "/usr/libexec/sftp-server", "/usr/lib/misc/sftp-server"]
    /// How long sudo may take to say something about a password.
    static let patience = 20.0

    /// The files of the host with sudo's rights. The channel is one of its
    /// own: nothing else goes over it.
    public func elevatedFiles(password: @escaping Password) async throws -> SFTPClient {
        if let elevatedClient, !elevatedClient.isClosed { return elevatedClient }
        if let elevating { return try await elevating.value }
        let task = Task {
            _ = try await files()
            let server = try await findServer()
            return try await SFTPClient.start(on: try await sudo(server, password: password))
        }
        elevating = task
        defer { elevating = nil }
        let new = try await task.value
        elevatedClient = new
        return new
    }

    /// The host has what `elevatedFiles` needs: sudo, and an SFTP server
    /// that it can start.
    public var offersSudo: Bool { get async { (try? await findServer()) != nil } }

    private func findServer() async throws -> String {
        if let serverPath { return serverPath }
        let script = "command -v sudo >/dev/null 2>&1 || exit 1; for p in \(Self.servers.joined(separator: " ")); do if [ -x \"$p\" ]; then echo \"$p\"; exit 0; fi; done; exit 1"
        guard let out = try? await run(script),
              let found = Self.servers.first(where: { String(decoding: out, as: UTF8.self).contains($0) }) else {
            throw SudoError.refused("Kiri found no SFTP server on this host that sudo could start.")
        }
        serverPath = found
        return found
    }

    /// Starts `program` with sudo: without a password if the host lets it,
    /// else with the one the person gives.
    private func sudo(_ program: String, password: Password?) async throws -> any ByteChannel {
        do {
            return try await sudo(program, answer: nil)
        } catch SFTPError.closed(let end) {
            guard end.message.contains("password") || end.message.contains("authentication") else { throw Self.refusal(end) }
        }
        guard let password else { throw SudoError.cancelled }
        // As often as sudo itself lets one try.
        for attempt in 0..<3 {
            guard let answer = await password(attempt > 0), !answer.contains(where: \.isNewline) else { throw SudoError.cancelled }
            do {
                return try await sudo(program, answer: answer)
            } catch SFTPError.permissionDenied {
                continue
            } catch SFTPError.closed(let end) {
                throw Self.refusal(end)
            }
        }
        throw SudoError.refused("The password was wrong three times.")
    }

    /// One try. A wrong password throws `permissionDenied`.
    ///
    /// sudo reads the password from the channel, and what follows is the
    /// program's. After a wrong one it would read the next line too, and
    /// wait for it for ever: so nothing is sent before the program has said
    /// that it runs, and the channel is closed when sudo asks again.
    private func sudo(_ program: String, answer: String?) async throws -> any ByteChannel {
        let marker = Self.newMarker()
        let flags = answer == nil ? "-n" : "-S -p ''"
        let command = "env LC_ALL=C sudo \(flags) sh -c 'echo \(marker); exec \(program)'"
        let channel = MarkedChannel(launcher.channel(.command(command), on: host), marker: marker)
        let wrong = Flag()
        let timer = DispatchWorkItem {
            wrong.set()
            channel.close()
        }
        defer { timer.cancel() }
        do {
            try await channel.waitUntilReady { text in
                if answer != nil, text.contains("try again") || text.contains("incorrect password") {
                    wrong.set()
                    channel.close()
                }
            } begin: {
                if let answer { channel.send(Data((answer + "\n").utf8)) }
                DispatchQueue.global().asyncAfter(deadline: .now() + Self.patience, execute: timer)
            }
        } catch {
            if wrong.isSet, answer != nil { throw SFTPError.permissionDenied }
            throw error
        }
        return channel
    }

    private static func refusal(_ end: ChannelEnd) -> SudoError {
        let text = SSHPrompt.cleaned(end.message)
        return .refused(text.isEmpty ? "sudo did not start on this host." : text)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
