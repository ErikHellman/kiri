import Foundation
import Testing
@testable import KiriKit

/// A channel whose other end is the test.
private final class ScriptedChannel: ByteChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (ChannelEvent) -> Void)?
    private var requests = SFTPServerFrames()
    private(set) var isClosed = false
    /// Gets each request (kind, number, the rest) and answers through `reply`.
    private let answer: @Sendable (UInt8, UInt32, [UInt8], ScriptedChannel) -> Void

    init(_ answer: @escaping @Sendable (UInt8, UInt32, [UInt8], ScriptedChannel) -> Void) { self.answer = answer }

    func start(_ handler: @escaping @Sendable (ChannelEvent) -> Void) { lock.withLock { self.handler = handler } }

    func send(_ data: Data) {
        for message in lock.withLock({ requests.add(data) }) {
            if message[0] == 1 { answer(1, 0, [], self); continue }
            let id = UInt32(message[1]) << 24 | UInt32(message[2]) << 16 | UInt32(message[3]) << 8 | UInt32(message[4])
            answer(message[0], id, Array(message[5...]), self)
        }
    }

    func raw(_ bytes: Data) {
        let handler = lock.withLock { self.handler }
        DispatchQueue.global().async { handler?(.data(bytes)) }
    }

    func reply(_ kind: SFTPKind, _ id: UInt32, _ fill: (inout SFTPWriter) -> Void = { _ in }) {
        var out = SFTPWriter(kind)
        out.byte32(id)
        fill(&out)
        raw(out.frame)
    }

    func status(_ id: UInt32, _ code: UInt32, _ text: String = "") {
        reply(.status, id) {
            $0.byte32(code)
            $0.string(text)
            $0.string("")
        }
    }

    func hello() { reply(.version, 3) }
    func closeInput() {}
    func close() { lock.withLock { isClosed = true } }
}

/// Messages cut out of what the client sends.
private struct SFTPServerFrames {
    var buffer: [UInt8] = []
    mutating func add(_ data: Data) -> [[UInt8]] {
        buffer += data
        var out: [[UInt8]] = []
        while buffer.count >= 4 {
            let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
            guard buffer.count >= 4 + length else { break }
            out.append(Array(buffer[4..<(4 + length)]))
            buffer.removeFirst(4 + length)
        }
        return out
    }
}

@Suite("SFTP messages and a host that can't be trusted")
struct SFTPProtocolTests {
    @Test func framesInPiecesAndTogether() throws {
        var frames = SFTPFrames()
        var hello = SFTPWriter(.version)
        hello.byte32(3)
        var second = SFTPWriter(.status)
        second.byte32(7)
        let bytes = Data("Welcome to host!\r\n".utf8) + hello.frame + second.frame
        var found: [[UInt8]] = []
        for byte in bytes {
            frames.append(Data([byte]))
            while let message = try frames.next() { found.append(message) }
        }
        #expect(found == [hello.bytes, second.bytes])
    }

    @Test func oversizeAndNoise() {
        var frames = SFTPFrames()
        frames.append(Data(repeating: 0x41, count: SFTPFrames.noiseLimit + 100))
        #expect(throws: SFTPError.badMessage) { _ = try frames.next() }
        var hello = SFTPWriter(.version)
        hello.byte32(3)
        var large = SFTPFrames()
        large.append(hello.frame + Data([0x7F, 0xFF, 0xFF, 0xFF]))
        #expect(throws: SFTPError.badMessage) {
            _ = try large.next()
            _ = try large.next()
        }
    }

    @Test func shortBodies() {
        var reader = SFTPReader([0, 0, 0, 9, 1])
        #expect(throws: SFTPError.badMessage) { _ = try reader.string() }
        var attributes = SFTPReader([0x80, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: SFTPError.badMessage) { _ = try attributes.attributes() }
    }

    @Test("More bytes than were asked for end the read")
    func tooMuchData() async throws {
        let channel = ScriptedChannel { kind, id, _, channel in
            switch kind {
            case 1: channel.hello()
            case SFTPKind.open.rawValue: channel.reply(.handle, id) { $0.string("h") }
            case SFTPKind.fstat.rawValue: channel.reply(.attributes, id) { $0.byte32(0) }
            case SFTPKind.read.rawValue: channel.reply(.data, id) { $0.string(Data(count: 40 << 10)) }
            default: channel.status(id, 0)
            }
        }
        let client = try await SFTPClient.start(on: channel)
        await #expect(throws: SFTPError.badMessage) { try await client.contents(of: "/x", limit: 1 << 20) }
    }

    @Test("A file without an end stops at the limit")
    func endlessFile() async throws {
        let channel = ScriptedChannel { kind, id, _, channel in
            switch kind {
            case 1: channel.hello()
            case SFTPKind.open.rawValue: channel.reply(.handle, id) { $0.string("h") }
            case SFTPKind.fstat.rawValue: channel.reply(.attributes, id) { $0.byte32(0) }
            case SFTPKind.read.rawValue: channel.reply(.data, id) { $0.string(Data(count: 32 << 10)) }
            default: channel.status(id, 0)
            }
        }
        let client = try await SFTPClient.start(on: channel)
        await #expect(throws: SFTPError.tooLarge) { try await client.contents(of: "/dev/zero", limit: 1 << 20) }
    }

    @Test("Short answers are asked for again, in any order")
    func shortReads() async throws {
        let text = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let channel = ScriptedChannel { kind, id, body, channel in
            switch kind {
            case 1: channel.hello()
            case SFTPKind.open.rawValue: channel.reply(.handle, id) { $0.string("h") }
            case SFTPKind.fstat.rawValue:
                channel.reply(.attributes, id) {
                    $0.byte32(1)
                    $0.byte64(UInt64(text.count))
                }
            case SFTPKind.read.rawValue:
                var reader = SFTPReader(body)
                guard (try? reader.string()) != nil, let offset = try? reader.byte64(), let count = try? reader.byte32() else { return }
                guard offset < text.count else { channel.status(id, 1); return }
                let end = min(Int(offset) + min(Int(count), 10_000), text.count)
                channel.reply(.data, id) { $0.string(text[Int(offset)..<end]) }
            default: channel.status(id, 0)
            }
        }
        let client = try await SFTPClient.start(on: channel)
        #expect(try await client.contents(of: "/x", limit: 1 << 20) == text)
    }

    @Test("An answer to nothing, and the end, fail what waits")
    func endings() async throws {
        let channel = ScriptedChannel { kind, _, _, channel in
            if kind == 1 { channel.hello() } else { channel.reply(.status, 9999) { $0.byte32(0) } }
        }
        let client = try await SFTPClient.start(on: channel)
        await #expect(throws: SFTPError.badMessage) { try await client.stat("/x") }
        // (Who waits hears of the end a moment before the channel is closed.)
        let start = ContinuousClock.now
        while !channel.isClosed, ContinuousClock.now - start < timeLimit(.seconds(2)) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(client.isClosed && channel.isClosed)
        await #expect(throws: SFTPError.badMessage) { try await client.stat("/y") }
    }

    /// (After a shorter text nothing is cut: what is over then was added by
    /// something else meanwhile.)
    @Test("The file is not emptied before the host copies the new text into it", arguments: [100, 3])
    func savesWithoutEmptying(old: UInt64) async throws {
        let log = Log()
        let text = Data("short".utf8)
        let channel = ScriptedChannel { kind, id, body, channel in
            switch kind {
            case 1: channel.reply(.version, 3) {
                $0.string("copy-data")
                $0.string("1")
            }
            case SFTPKind.stat.rawValue, SFTPKind.fstat.rawValue: channel.reply(.attributes, id) {
                $0.byte32(1)
                $0.byte64(log.has("size 5") || (old < 5 && log.has("copy")) ? 5 : old)
            }
            case SFTPKind.open.rawValue:
                var reader = SFTPReader(body)
                let path = (try? reader.string()).map { String(decoding: $0, as: UTF8.self) } ?? ""
                let flags = SFTPOpenFlags(rawValue: (try? reader.byte32()) ?? 0)
                if path == "/x" { log.add(flags.contains(.truncate) ? "open and empty" : "open") }
                channel.reply(.handle, id) { $0.string(path) }
            case SFTPKind.extended.rawValue:
                log.add("copy")
                channel.status(id, 0)
            case SFTPKind.fsetstat.rawValue:
                var reader = SFTPReader(body)
                _ = try? reader.string()
                log.add("size \((try? reader.attributes())?.size ?? 0)")
                channel.status(id, 0)
            default: channel.status(id, 0)
            }
        }
        let client = try await SFTPClient.start(on: channel)
        _ = try await RemoteFiles.save(text, to: "/x", replacing: nil, on: client) { _, _ in }
        // (The first is the question whether it may be written.)
        #expect(log.lines == ["open", "open", "copy"] + (old > 5 ? ["size 5"] : []))
    }

    /// What a server was asked, in order.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var lines: [String] { lock.withLock { all } }
        func add(_ line: String) { lock.withLock { all.append(line) } }
        func has(_ line: String) -> Bool { lines.contains(line) }
    }

    @Test("Names that lead out of the folder are left out")
    func names() async throws {
        let channel = ScriptedChannel { kind, id, _, channel in
            switch kind {
            case 1: channel.hello()
            case SFTPKind.opendir.rawValue: channel.reply(.handle, id) { $0.string("h") }
            case SFTPKind.readdir.rawValue:
                if id > 2 { channel.status(id, 1); return }
                channel.reply(.name, id) {
                    $0.byte32(5)
                    for name in [Array("..".utf8), Array("../evil".utf8), Array("ok".utf8), [0xFF, 0xFE], Array("".utf8)] {
                        $0.string(name)
                        $0.string("")
                        $0.byte32(0)
                    }
                }
            default: channel.status(id, 0)
            }
        }
        let client = try await SFTPClient.start(on: channel)
        #expect(try await client.list("/x").map(\.name) == ["ok"])
    }
}
