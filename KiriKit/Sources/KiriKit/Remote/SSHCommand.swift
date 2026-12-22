import Foundation

/// How ssh is started. Kiri uses the ssh of macOS with the person's own
/// configuration, keys and agent. The options here are only about how Kiri
/// talks to it.
public struct SSHCommand: Sendable {
    /// What runs on the host.
    public enum Session: Equatable, Sendable {
        case sftp
        /// A command for the account's shell. It has to be the same in every
        /// shell (`sh`, fish, csh): no text from anywhere else goes in it.
        case command(String)
    }

    public var executable: URL
    /// Before all others, so that they win: a test's `-F` and the like.
    public var options: [String]
    public var environment: [String: String]
    /// Where the sockets of the shared connections are: a folder of the
    /// person's alone (0700).
    public var controlFolder: URL

    public init(executable: URL = URL(fileURLWithPath: "/usr/bin/ssh"), options: [String] = [], environment: [String: String],
                controlFolder: URL) {
        self.executable = executable
        self.options = options
        self.environment = environment
        self.controlFolder = controlFolder
    }

    /// The socket of the shared connection to `host`. A socket's path has
    /// room for 104 bytes on macOS, and ssh puts 17 more behind it while it
    /// makes it: so a short name, made from the host's and this process.
    func controlPath(for host: String) -> String {
        // FNV-1a: only to tell a few hosts apart, and the same all through a launch.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(ProcessInfo.processInfo.processIdentifier) \(host)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return controlFolder.path + "/" + String(hash, radix: 36)
    }

    /// The arguments for a session on `host`.
    public func arguments(for session: Session, on host: String) -> [String] {
        var out = options
        for option in [
            // One connection for each host; a session more takes milliseconds.
            "ControlMaster=auto", "ControlPersist=60", "ControlPath=\"\(controlPath(for: host))\"",
            // A dead line is known after 10 to 15 seconds.
            "ServerAliveInterval=5", "ServerAliveCountMax=2",
            // What the person's configuration may have for a terminal and
            // would be in the way here.
            "RemoteCommand=none", "SessionType=default", "ClearAllForwardings=yes", "PermitLocalCommand=no", "ForkAfterAuthentication=no",
            "StdinNull=no", "LogLevel=ERROR",
        ] where !(session == .sftp && option.hasPrefix("SessionType")) {
            out += ["-o", option]
        }
        out += ["-T", "-a", "-x"]
        switch session {
        case .sftp: out += ["-s", "--", host, "sftp"]
        case .command(let command): out += ["--", host, command]
        }
        return out
    }

    public func channel(_ session: Session, on host: String) -> any ByteChannel {
        ProcessChannel(executable: executable, arguments: arguments(for: session, on: host), environment: environment)
    }

    /// `NumberOfPasswordPrompts` of the person's configuration, which `ssh -G`
    /// prints without connecting. Each jump host on the way (`ProxyJump`) has
    /// a number of its own, and the smallest counts.
    public func passwordTries(on host: String) async -> Int? {
        var smallest = Int.max
        var seen: Set<String> = []
        var hosts = [host]
        while let next = hosts.popLast() {
            guard seen.insert(next).inserted else { continue }
            let configuration = await configuration(of: next)
            guard let tries = Self.passwordTries(in: configuration) else { return nil }
            smallest = min(smallest, tries)
            hosts += Self.jumpHosts(in: configuration)
        }
        return smallest
    }

    private func configuration(of host: String) async -> String {
        let channel = ProcessChannel(executable: executable, arguments: options + ["-G", "--", host], environment: environment)
        let output = await withCheckedContinuation { (c: CheckedContinuation<Data, Never>) in
            let collected = Output()
            channel.start { event in
                switch event {
                case .data(let data): collected.data.append(data)
                case .errorOutput: break
                case .ended: c.resume(returning: collected.data)
                }
            }
            channel.closeInput()
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// (The events of a channel come one at a time.)
    private final class Output: @unchecked Sendable { var data = Data() }

    static func passwordTries(in configuration: String) -> Int? {
        for line in configuration.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count == 2, words[0] == "numberofpasswordprompts" { return Int(words[1]) }
        }
        return nil
    }

    /// The hosts of `ProxyJump`, in the form that ssh takes as its host.
    static func jumpHosts(in configuration: String) -> [String] {
        for line in configuration.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            guard words.count == 2, words[0] == "proxyjump", words[1] != "none" else { continue }
            return words[1].split(separator: ",").map { $0.hasPrefix("ssh://") ? String($0) : "ssh://" + $0 }
        }
        return []
    }

    /// Ends the shared connection to `host`, and with it everything on it.
    /// Returns at once.
    public func disconnect(_ host: String) {
        let path = controlPath(for: host)
        guard FileManager.default.fileExists(atPath: path) else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = options + ["-o", "ControlPath=\"\(path)\"", "-O", "exit", "--", host]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}

/// Why there is no connection to a host, from what ssh wrote.
public enum SSHFailure: Equatable, Sendable {
    /// The key of the host is another one than before. ssh refuses, and so
    /// does Kiri: it could be another machine that answers.
    case hostKeyChanged(String)
    /// The host has no SFTP.
    case noSFTP
    case other(String)

    public init(_ end: ChannelEnd) {
        let text = SSHPrompt.cleaned(end.message)
        if text.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") || text.contains("HOST IDENTIFICATION HAS CHANGED") {
            self = .hostKeyChanged(text)
        } else if text.contains("subsystem request failed") {
            self = .noSFTP
        } else {
            // The last lines say what went wrong.
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            self = .other(lines.suffix(3).joined(separator: "\n"))
        }
    }
}
