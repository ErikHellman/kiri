import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// How a channel to a host ended.
public struct ChannelEnd: Equatable, Sendable {
    /// The exit status of the process. ssh's own is 255.
    public var status: Int32
    /// What it wrote to its standard error, the end of it.
    public var message: String

    public init(status: Int32, message: String = "") {
        self.status = status
        self.message = message
    }
}

public enum ChannelEvent: Sendable {
    case data(Data)
    /// Something on the standard error, as it comes. (`ChannelEnd` has it
    /// all again.)
    case errorOutput(String)
    /// The last event.
    case ended(ChannelEnd)
}

/// Bytes to and from a program on a host: ssh, or a test's stand-in.
public protocol ByteChannel: AnyObject, Sendable {
    /// Begins to deliver what arrives, one event at a time and in order.
    /// Called once.
    func start(_ handler: @escaping @Sendable (ChannelEvent) -> Void)
    /// Queues `data` to be sent. A channel that has ended drops it.
    func send(_ data: Data)
    /// No more is sent: the program at the other end reads the end of its input.
    func closeInput()
    /// Ends the channel.
    func close()
}

/// A process as a channel: its standard input and output.
public final class ProcessChannel: ByteChannel, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lock = NSLock()
    /// Writing waits for the process to read; nothing else waits for it.
    private let writing = DispatchQueue(label: "se.hellsoft.kiri.ssh.write", qos: .userInitiated)
    /// The events go out from here, one at a time.
    private let events = DispatchQueue(label: "se.hellsoft.kiri.ssh.events", qos: .userInitiated)
    // Used only on `events`.
    private var handler: (@Sendable (ChannelEvent) -> Void)?
    private var message = Data()
    private var outputEnded = false
    private var errorsEnded = false
    private var status: Int32?
    private var ended = false
    // Guarded by `lock`.
    private var inputClosed = false

    /// The most that is kept of the standard error.
    static let messageLimit = 16 << 10
    /// How long after the process has ended its last output may take to
    /// arrive. (A helper that it left running can hold the pipe open.)
    static let lastOutput = 0.5

    public init(executable: URL, arguments: [String], environment: [String: String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // Writing to a process that has ended is an error to handle, not a
        // signal that ends Kiri.
        #if canImport(Darwin)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #else
        signal(SIGPIPE, SIG_IGN)
        #endif
    }

    public func start(_ handler: @escaping @Sendable (ChannelEvent) -> Void) {
        events.async { [self] in
            self.handler = handler
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                guard let self else { return }
                events.async { self.received(data) }
            }
            errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                guard let self else { return }
                events.async { self.receivedError(data) }
            }
            process.terminationHandler = { [self] process in
                let status = process.terminationReason == .exit ? process.terminationStatus : -1
                events.async { self.processEnded(status) }
            }
            do {
                try process.run()
            } catch {
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                process.terminationHandler = nil
                message = Data(error.localizedDescription.utf8)
                status = -1
                end()
            }
        }
    }

    private func received(_ data: Data) {
        if data.isEmpty {
            outputEnded = true
            endIfDone()
        } else if !ended {
            handler?(.data(data))
        }
    }

    private func receivedError(_ data: Data) {
        if data.isEmpty {
            errorsEnded = true
            endIfDone()
        } else if !ended {
            message.append(data)
            if message.count > Self.messageLimit { message = Data(message.suffix(Self.messageLimit)) }
            handler?(.errorOutput(String(decoding: data, as: UTF8.self)))
        }
    }

    private func processEnded(_ status: Int32) {
        process.terminationHandler = nil
        self.status = status
        endIfDone()
        events.asyncAfter(deadline: .now() + Self.lastOutput) { [self] in end() }
    }

    private func endIfDone() {
        if status != nil, outputEnded, errorsEnded { end() }
    }

    private func end() {
        guard !ended, let status else { return }
        ended = true
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        let handler = handler
        self.handler = nil
        closeInput()
        handler?(.ended(ChannelEnd(status: status, message: String(decoding: message, as: UTF8.self))))
    }

    public func send(_ data: Data) {
        writing.async { [self] in
            guard !lock.withLock({ inputClosed }) else { return }
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
    }

    public func closeInput() {
        writing.async { [self] in
            let first = lock.withLock { () -> Bool in
                defer { inputClosed = true }
                return !inputClosed
            }
            if first { try? input.fileHandleForWriting.close() }
        }
    }

    public func close() {
        // (After `start`'s own turn, so that there is a process to end.)
        events.async { [self] in if process.isRunning { process.terminate() } }
    }
}

/// A channel whose program says when it is ready: with a line of its own,
/// `marker`. What comes before is dropped (a shell's startup files can print
/// anything) and what comes after is the program's.
public final class MarkedChannel: ByteChannel, @unchecked Sendable {
    private let inner: any ByteChannel
    private let marker: Data
    private let lock = NSLock()
    // Guarded by `lock`.
    private var before = Data()
    private var isReady = false
    private var held: [ChannelEvent] = []
    private var handler: (@Sendable (ChannelEvent) -> Void)?
    private var end: ChannelEnd?
    private var ready: CheckedContinuation<Void, Error>?
    private var watch: (@Sendable (String) -> Void)?

    /// The most that may come before the marker.
    static let limit = 256 << 10

    public init(_ inner: any ByteChannel, marker: String) {
        self.inner = inner
        self.marker = Data((marker + "\n").utf8)
    }

    /// Waits until the program is ready. Throws `SFTPError.closed` when it
    /// ends before.
    /// - Parameter onError: hears what comes on the standard error meanwhile.
    public func waitUntilReady(onError: (@Sendable (String) -> Void)? = nil, begin: () -> Void = {}) async throws {
        lock.withLock { watch = onError }
        inner.start { [weak self] in self?.received($0) }
        begin()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let now: Result<Void, Error>? = lock.withLock {
                if isReady { return .success(()) }
                if let end { return .failure(SFTPError.closed(end)) }
                ready = c
                return nil
            }
            if let now { c.resume(with: now) }
        }
    }

    private func received(_ event: ChannelEvent) {
        var resume: (() -> Void)?
        var watched: (() -> Void)?
        lock.withLock {
            switch event {
            case .data(let data):
                guard !isReady else { deliver(event); return }
                before.append(data)
                if let found = before.range(of: marker) {
                    isReady = true
                    watch = nil
                    let rest = Data(before[found.upperBound...])
                    before = Data()
                    if !rest.isEmpty { deliver(.data(rest)) }
                    let ready = ready
                    self.ready = nil
                    resume = { ready?.resume() }
                } else if before.count > Self.limit {
                    before = Data(before.suffix(marker.count))
                }
            case .errorOutput(let text):
                if isReady { deliver(event) } else if let watch { watched = { watch(text) } }
            case .ended(let end):
                self.end = end
                if isReady { deliver(event) }
                let ready = ready
                self.ready = nil
                resume = { ready?.resume(throwing: SFTPError.closed(end)) }
            }
        }
        watched?()
        resume?()
    }

    /// (With the lock held: events keep their order.)
    private func deliver(_ event: ChannelEvent) {
        guard let handler else { held.append(event); return }
        handler(event)
        // (The handler may hold this channel, and with it the pipes.)
        if case .ended = event { self.handler = nil }
    }

    public func start(_ handler: @escaping @Sendable (ChannelEvent) -> Void) {
        lock.withLock {
            self.handler = handler
            let held = held
            self.held = []
            for event in held { deliver(event) }
        }
    }

    public func send(_ data: Data) { inner.send(data) }
    public func closeInput() { inner.closeInput() }
    public func close() { inner.close() }
}
