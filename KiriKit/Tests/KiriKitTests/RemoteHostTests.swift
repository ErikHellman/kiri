import Foundation
import Testing
@testable import KiriKit

/// The private ssh server of `scripts/test-sshd.sh`, for one test.
private final class TestServer: Sendable {
    let folder: URL
    let command: SSHCommand
    private static let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../scripts/test-sshd.sh").standardizedFileURL
    #if os(Linux)
    /// Foundation there does not say when ssh has ended, and starts it with
    /// SIGTERM blocked: the tests would wait for ever. (Kiri runs ssh on macOS only.)
    static let isAvailable = false
    #else
    static let isAvailable = FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd")
        && FileManager.default.isExecutableFile(atPath: script.path) && getuid() != 0
    #endif

    init(sftpArguments: [String] = []) throws {
        // (A short path: the sockets of the shared connections are in it.)
        folder = URL(fileURLWithPath: "/tmp/kiri-sshd-" + UUID().uuidString.prefix(8))
        try Self.run(["start", folder.path] + sftpArguments)
        command = SSHCommand(options: ["-F", folder.path + "/ssh_config"], environment: ["PATH": "/usr/bin:/bin", "HOME": folder.path],
                             controlFolder: folder.appendingPathComponent("control"))
    }

    deinit {
        for host in ["kiri-test", "kiri-second"] { command.disconnect(host) }
        try? Self.run(["stop", folder.path])
        try? FileManager.default.removeItem(at: folder)
    }

    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = script
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw SFTPError.failure("test-sshd.sh \(arguments[0]) failed") }
    }

    func connection(_ host: String = "kiri-test") -> SSHConnection { SSHConnection(host: host, launcher: command) }
    var files: URL { folder.appendingPathComponent("files").resolvingSymlinksInPath() }
    func path(_ name: String) -> String { files.path + "/" + name }
    func write(_ text: String, to name: String) throws { try Data(text.utf8).write(to: files.appendingPathComponent(name)) }
    func read(_ name: String) -> String? { try? String(contentsOf: files.appendingPathComponent(name), encoding: .utf8) }
    var sudoCalls: Int { ((try? String(contentsOf: folder.appendingPathComponent("sudo.log"), encoding: .utf8)) ?? "").split(separator: "\n").count }
}

private func noCopy(_: String, _: String) async throws { throw SFTPError.failure("not asked for") }

@Suite("Files on a host, over a real ssh", .enabled(if: TestServer.isAvailable), .serialized)
struct RemoteHostTests {
    @Test func readsAndLists() async throws {
        let server = try TestServer()
        let big = String((0..<400_000).map { "\($0)\n" }.joined().prefix(3_000_000))
        try server.write(big, to: "big.txt")
        try server.write("", to: "empty.txt")
        try FileManager.default.createDirectory(at: server.files.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: server.path("link"), withDestinationPath: "sub")
        try FileManager.default.createSymbolicLink(atPath: server.path("broken"), withDestinationPath: "nothing")
        let client = try await server.connection().files()
        #expect(try await client.contents(of: server.path("big.txt"), limit: 10 << 20) == Data(big.utf8))
        #expect(try await client.contents(of: server.path("empty.txt"), limit: 10).isEmpty)
        #expect(try await client.head(of: server.path("big.txt"), count: 10) == Data(big.utf8.prefix(10)))
        await #expect(throws: SFTPError.tooLarge) { try await client.contents(of: server.path("big.txt"), limit: 1000) }
        await #expect(throws: SFTPError.noSuchFile) { try await client.stat(server.path("none")) }
        let list = try await client.list(server.files.path)
        #expect(Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0.attributes.kind) })
            == ["big.txt": .file, "empty.txt": .file, "sub": .folder, "link": .folder, "broken": .link])
        #expect(try await client.realpath(".").hasPrefix("/"))

        // That it is a link stays known, and where it leads.
        try FileManager.default.createSymbolicLink(atPath: server.path("far"), withDestinationPath: "no/such/file")
        try FileManager.default.createSymbolicLink(atPath: server.path("loop"), withDestinationPath: "loop")
        let links = Dictionary(uniqueKeysWithValues: try await client.list(server.files.path).map { ($0.name, $0.link) })
        let real = try #require(SymbolicLink.realPath(server.files.path))
        #expect(links["link"] == SymbolicLink(path: real + "/sub", target: .folder) && links["sub"] == .some(nil))
        #expect(links["broken"] == SymbolicLink(path: real + "/nothing", target: .missing))
        #expect(links["far"]??.target == .missing && links["far"]??.path.hasSuffix("/no/such/file") == true)
        #expect(links["loop"]??.isBroken == true)
        #expect(try await client.link(at: server.path("link")) == links["link"])
        #expect(try await client.link(at: server.path("big.txt")) == nil)
        await #expect(throws: SFTPError.noSuchFile) { try await client.link(at: server.path("none")) }
    }

    @Test("A save keeps the file itself: its mode, its links and what it is", arguments: [[], ["-P", "copy-data"]])
    func saves(arguments: [String]) async throws {
        let server = try TestServer(sftpArguments: arguments)
        let connection = server.connection()
        let client = try await connection.files()
        #expect(client.copiesData == arguments.isEmpty)
        let copy = { (from: String, to: String) async throws in _ = try await connection.run(RemoteScripts.copy(from, into: to)) }
        try server.write("one\n", to: "it's a file.sh")
        let path = server.path("it's a file.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: path)
        try FileManager.default.linkItem(atPath: path, toPath: server.path("hard"))
        try FileManager.default.createSymbolicLink(atPath: server.path("soft"), withDestinationPath: "it's a file.sh")
        let number = try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? Int
        let before = RemoteVersion(attributes: try await client.stat(path), contents: Data("one\n".utf8))

        let long = Data(String(repeating: "a longer text\n", count: 100_000).utf8)
        let after = try await RemoteFiles.save(long, to: server.path("soft"), replacing: before, on: client, copy: copy)
        #expect(server.read("hard").map { Data($0.utf8) } == long)
        // And shorter than it was: nothing of the old text stays.
        let last = try await RemoteFiles.save(Data("two\n".utf8), to: path, replacing: after, on: client, copy: copy)
        #expect(server.read("hard") == "two\n")
        #expect(last.attributes?.size == 4)
        let now = try FileManager.default.attributesOfItem(atPath: path)
        #expect(now[.systemFileNumber] as? Int == number)
        #expect(now[.posixPermissions] as? Int == 0o750)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: server.path("soft")) == "it's a file.sh")
        #expect(try FileManager.default.contentsOfDirectory(atPath: server.files.path).count == 3)
    }

    @Test("A file that grows right after the save is saved, and has changed since")
    func growsAfterTheSave() async throws {
        let server = try TestServer(sftpArguments: ["-P", "copy-data"])
        let connection = server.connection()
        let client = try await connection.files()
        try server.write("one\n", to: "log")
        let path = server.path("log"), new = Data("one\ntwo\n".utf8)
        let saved = try await RemoteFiles.save(new, to: path, replacing: nil, on: client) { from, to in
            _ = try await connection.run(RemoteScripts.copy(from, into: to) + "; echo three >> \(ShellQuote.quote(to))")
        }
        #expect(server.read("log") == "one\ntwo\nthree\n")
        #expect(saved.attributes?.size == UInt64(new.count) && saved.contents == new)
        #expect(try await RemoteFiles.hasChanged(path, since: saved, on: client))
        #expect(try FileManager.default.contentsOfDirectory(atPath: server.files.path) == ["log"])
        // Longer, but not with the text at its start: that is no save.
        await #expect(throws: RemoteSaveError.self) {
            _ = try await RemoteFiles.save(new, to: path, replacing: nil, on: client) { _, to in
                _ = try await connection.run("echo something else altogether > \(ShellQuote.quote(to))")
            }
        }
    }

    @Test("What an incomplete save left on the host goes with the next one that works")
    func removesWhatWasLeft() async throws {
        let server = try TestServer(sftpArguments: ["-P", "copy-data"])
        let connection = server.connection()
        let client = try await connection.files()
        try server.write("one\n", to: "file")
        var left: [String] = []
        do {
            _ = try await RemoteFiles.save(Data("two\n".utf8), to: server.path("file"), replacing: nil, on: client) { _, to in
                _ = try await connection.run("echo x > \(ShellQuote.quote(to))")
            }
        } catch RemoteSaveError.incomplete(let copy, _) { left = [copy] }
        #expect(left.count == 1 && FileManager.default.contents(atPath: left.first ?? "") == Data("two\n".utf8))
        _ = try await RemoteFiles.save(Data("two\n".utf8), to: server.path("file"), replacing: nil, on: client, leftovers: left) { from, to in
            _ = try await connection.run(RemoteScripts.copy(from, into: to))
        }
        #expect(server.read("file") == "two\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: server.files.path) == ["file"])
    }

    @Test("The host says where .. leads: out of the folder that a link is to")
    func resolvesDots() async throws {
        let server = try TestServer()
        let client = try await server.connection().files()
        for name in ["here", "there/deep"] {
            try FileManager.default.createDirectory(at: server.files.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(atPath: server.path("here/link"), withDestinationPath: "../there/deep")
        func resolved(_ path: String) async throws -> String {
            try await RemoteFiles.resolve(try #require(RemoteLocation(host: "h", path: path)), on: client).path
        }
        // (/tmp is a link itself on macOS.)
        let there = try await client.realpath(server.path("there"))
        #expect(there.hasSuffix("/files/there"))
        #expect(try await resolved(server.path("here/link/../a/link")) == there + "/a/link")
        #expect(try await resolved(server.path("here/link/..")) == there)
        // A path without ".." stays as it was asked for, with its links.
        #expect(try await resolved(server.path("here/link/new.txt")) == server.path("here/link/new.txt"))
        #expect(try await resolved("/../..") == "/")
        #expect(try await resolved("~") == client.realpath("."))
        await #expect(throws: SFTPError.noSuchFile) { _ = try await resolved(server.path("none/../here")) }
    }

    @Test("ssh says how often it asks for a password")
    func passwordTries() async throws {
        let server = try TestServer()
        #expect(await server.connection().passwordTries() == 3)
        // A jump host may have a number of its own: the smallest counts.
        #expect(await server.connection("kiri-behind").passwordTries() == 3)
        #expect(await server.connection("kiri-once").passwordTries() == 1)
        #expect(await server.connection("kiri-behind-once").passwordTries() == 1)
        #expect(SSHCommand.passwordTries(in: "port 22\nnumberofpasswordprompts 1\n") == 1)
        #expect(SSHCommand.passwordTries(in: "port 22\n") == nil)
        #expect(SSHCommand.jumpHosts(in: "port 22\nproxyjump bee@a:22,ssh://b,[::1]:5\n") == ["ssh://bee@a:22", "ssh://b", "ssh://[::1]:5"])
        #expect(SSHCommand.jumpHosts(in: "port 22\nproxyjump none\n").isEmpty)
    }

    @Test func conflictsAndNewFiles() async throws {
        let server = try TestServer()
        let client = try await server.connection().files()
        let new = try await RemoteFiles.save(Data("new\n".utf8), to: server.path("new"), replacing: .missing, on: client, copy: noCopy)
        #expect(server.read("new") == "new\n")
        // The same length and, most likely, the same second.
        try server.write("NEW\n", to: "new")
        #expect(try await RemoteFiles.hasChanged(server.path("new"), since: new, on: client))
        await #expect(throws: RemoteSaveError.changedOnHost) {
            _ = try await RemoteFiles.save(Data("mine".utf8), to: server.path("new"), replacing: new, on: client, copy: noCopy)
        }
        await #expect(throws: RemoteSaveError.changedOnHost) {
            _ = try await RemoteFiles.save(Data("mine".utf8), to: server.path("new"), replacing: .missing, on: client, copy: noCopy)
        }
        #expect(server.read("new") == "NEW\n")
        _ = try await RemoteFiles.save(Data("mine".utf8), to: server.path("new"), replacing: nil, on: client, copy: noCopy)
        #expect(server.read("new") == "mine")
        // Touched, with the same bytes: no conflict.
        let same = RemoteVersion(attributes: SFTPAttributes(size: 4, modified: 1), contents: Data("mine".utf8))
        #expect(try await !RemoteFiles.hasChanged(server.path("new"), since: same, on: client))
        await #expect(throws: SFTPError.noSuchFile) {
            _ = try await RemoteFiles.save(Data(), to: server.path("no/such"), replacing: .missing, on: client, copy: noCopy)
        }
    }

    @Test("A folder that can't be written to: the text goes by way of /tmp")
    func readOnlyFolder() async throws {
        let server = try TestServer()
        let client = try await server.connection().files()
        let folder = server.files.appendingPathComponent("closed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try server.write("one", to: "closed/file")
        try server.write("one", to: "closed/locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: server.path("closed/locked"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        _ = try await RemoteFiles.save(Data("two".utf8), to: server.path("closed/file"), replacing: nil, on: client, copy: noCopy)
        #expect(server.read("closed/file") == "two")
        await #expect(throws: SFTPError.permissionDenied) {
            _ = try await RemoteFiles.save(Data("two".utf8), to: server.path("closed/locked"), replacing: nil, on: client, copy: noCopy)
        }
        await #expect(throws: SFTPError.permissionDenied) {
            _ = try await RemoteFiles.save(Data("two".utf8), to: server.path("closed/new"), replacing: .missing, on: client, copy: noCopy)
        }
        #expect(server.read("closed/locked") == "one")
    }

    @Test("A script that has ended keeps no files open")
    func closesItsPipes() async throws {
        func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
        let server = try TestServer()
        let connection = server.connection()
        _ = try await connection.run("true")
        let before = open()
        for _ in 0..<60 { _ = try await connection.run("true") }
        try await Task.sleep(for: .milliseconds(200))
        // (Other tests run at the same time, with files of their own.)
        #expect(open() - before < 50)
    }

    @Test func scripts() async throws {
        let server = try TestServer()
        // What a shell prints when it starts is not the script's.
        try "echo noise\n".write(to: server.folder.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
        let connection = server.connection()
        #expect(String(decoding: try await connection.run("printf 'a b'"), as: UTF8.self) == "a b")
        await #expect(throws: SFTPError.closed(ChannelEnd(status: 3, message: "no\n"))) { try await connection.run("echo no >&2; exit 3") }
        #expect(try await connection.run("yes", limit: 100).count == 100)

        for name in ["b.txt", "a.txt", "sub/deep.txt", "sub/line\nbreak", "node_modules/x.js", ".DS_Store"] {
            let url = server.files.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        for (name, target) in ["link.txt": "a.txt", "gone.txt": "nothing", "folder": "sub"] {
            try FileManager.default.createSymbolicLink(atPath: server.files.path + "/" + name, withDestinationPath: target)
        }
        let output = try await connection.run(RemoteScripts.files(under: server.files.path, skipping: ["node_modules"]))
        let found = RemoteScripts.paths(in: output, limit: 100, skipping: [".DS_Store"])
        #expect(found.paths == ["a.txt", "b.txt", "folder", "gone.txt", "link.txt", "sub/deep.txt", "sub/line\nbreak"] && !found.cut)
        #expect(found.links == ["link.txt", "gone.txt", "folder"])
        #expect(RemoteScripts.paths(in: output, limit: 2, skipping: [".DS_Store"]).cut)
        let walked = try await RemoteScripts.walk(server.files.path, on: try await connection.files(), limit: 100,
                                                  skipping: ["node_modules"], files: [".DS_Store"])
        #expect(walked.paths == found.paths && walked.links == found.links && !walked.cut)
        #expect(walked.broken == ["gone.txt"])
    }

    @Test("Everyone who asks at once gets the same connection, and a lost one comes back")
    func reconnects() async throws {
        let server = try TestServer()
        let connection = server.connection()
        try await withThrowingTaskGroup(of: SFTPClient.self) { group in
            for _ in 0..<5 { group.addTask { try await connection.files() } }
            let clients = try await group.reduce(into: []) { $0.append($1) }
            #expect(clients.allSatisfy { $0 === clients[0] })
        }
        let first = try await connection.files()
        server.command.disconnect("kiri-test")
        for _ in 0..<50 where !first.isClosed { try await Task.sleep(for: .milliseconds(100)) }
        #expect(first.isClosed)
        #expect(try await connection.files().stat(server.files.path).kind == .folder)
        await #expect(throws: SFTPError.self) { try await server.connection("kiri-nobody").files() }
        do {
            _ = try await server.connection("kiri-changed").files()
            Issue.record("Connected to a host whose key has changed.")
        } catch SFTPError.closed(let end) {
            guard case .hostKeyChanged = SSHFailure(end) else { Issue.record("\(end)"); return }
        }
    }

    @Test func sudo() async throws {
        let server = try TestServer()
        let connection = server.connection()
        #expect(String(decoding: try await connection.run("command -v sudo"), as: UTF8.self).contains(server.folder.lastPathComponent),
                "The stand-in has to come before the real sudo.")
        let secret = server.folder.resolvingSymlinksInPath().path + "/secret/file"
        await #expect(throws: SFTPError.permissionDenied) { try await connection.files().stat(secret) }

        await #expect(throws: SudoError.cancelled) { try await connection.elevatedFiles { _ in nil } }
        let asked = Asked(["wrong", "bees"])
        let elevated = try await connection.elevatedFiles { await asked.next($0) }
        #expect(await asked.again == [false, true])
        let saved = try await RemoteFiles.save(Data("root's".utf8), to: secret, replacing: .missing, on: elevated, copy: noCopy)
        #expect(try await elevated.contents(of: secret, limit: 100) == Data("root's".utf8))
        #expect(saved.attributes?.size == 6)
        let again = try await connection.elevatedFiles { _ in nil }
        #expect(again === elevated)

        let three = Asked(["a", "b", "c", "d"])
        await #expect(throws: SudoError.refused("The password was wrong three times.")) {
            try await server.connection("kiri-second").elevatedFiles { await three.next($0) }
        }
        #expect(await three.again.count == 3)
        // Without a password, when the host lets it.
        try Data().write(to: server.folder.appendingPathComponent("sudo-free"))
        let output = try await server.connection("kiri-second").run("echo it works", elevated: true)
        #expect(String(decoding: output, as: UTF8.self) == "it works\n")
        #expect(server.sudoCalls > 0)
    }

    private actor Asked {
        private var answers: [String]
        private(set) var again: [Bool] = []
        init(_ answers: [String]) { self.answers = answers }
        func next(_ again: Bool) -> String? {
            self.again.append(again)
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }

    @Test("The end of a log, what is added to it, and the log after it")
    func follows() async throws {
        let server = try TestServer()
        try server.write((0..<1000).map { "line \($0)\n" }.joined(), to: "log")
        let connection = server.connection()
        let channel = try await connection.shell(RemoteScripts.follow(server.path("log"), from: .last(20)), keepsInput: true)
        let output = Output()
        channel.start { if case .data(let data) = $0 { output.add(data) } }
        try await output.wait { $0 == "line 998\nline 999\n" || $0.hasSuffix("line 998\nline 999\n") }
        let handle = try FileHandle(forWritingTo: server.files.appendingPathComponent("log"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more\n".utf8))
        try await output.wait { $0.hasSuffix("more\n") }
        try FileManager.default.moveItem(atPath: server.path("log"), toPath: server.path("log.1"))
        try server.write("rotated\n", to: "log")
        try await output.wait { $0.hasSuffix("rotated\n") }
        channel.close()
        // Nothing stays running on the host.
        let left = "ps ax -o command= | grep '[t]ail -c 20 -F \(server.files.path)' | wc -l"
        for _ in 0..<50 {
            let count = String(decoding: try await connection.run(left), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if count == "0" { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("tail still runs on the host.")
    }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ more: Data) { lock.withLock { data += more } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
        func wait(_ done: (String) -> Bool) async throws {
            for _ in 0..<100 {
                if done(text) { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            Issue.record("Still only: \(text)")
        }
    }
}
