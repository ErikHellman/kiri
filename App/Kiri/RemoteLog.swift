import AppKit
import KiriKit

/// A file on a host that is followed as it grows: one too large for the
/// editor, or one the person follows (View ▸ Follow File). `tail` on the host
/// sends the last 10 MB of it and then whatever is added; that goes to a copy
/// on this Mac (`RemoteCopy`), which the viewer of large files shows.
@Observable final class RemoteLog {
    enum State: Equatable {
        case opening, following
        /// Nothing more comes. What is here stays.
        case lost(String)
    }

    private(set) var state = State.opening
    /// All of the file is here, not only the end.
    private(set) var isWhole = false
    /// How large the file was on the host when it was last asked.
    private(set) var size: Int
    /// How much of the whole file has come, 0 ... 1, while it is loaded.
    private(set) var progress: Double?

    /// How much of the end of a file is shown at once.
    nonisolated static let part = 10 << 20

    @ObservationIgnored private let location: RemoteLocation
    @ObservationIgnored private let host: RemoteHost
    @ObservationIgnored private let isElevated: Bool
    @ObservationIgnored private var copy: RemoteCopy?
    /// The copy that takes its place once enough of it is here.
    @ObservationIgnored private var coming: RemoteCopy?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isStopped = false
    /// There is a copy to show, in place of the one before.
    @ObservationIgnored var show: (LargeFile) -> Void = { _ in }
    /// A copy could not be had. What showed before still does.
    @ObservationIgnored var failed: (Error) -> Void = { _ in }

    #if DEBUG || KIRI_SELFTEST
    /// Runs after the size was asked for and before the file is read.
    nonisolated(unsafe) static var selfTestBeforeReading: (@Sendable () -> Void)?
    #endif

    init(_ location: RemoteLocation, on host: RemoteHost, elevated: Bool, size: Int) {
        self.location = location
        self.host = host
        self.size = size
        isElevated = elevated
    }

    /// Begins to follow the file: the end of it, or all of it.
    func start(whole: Bool = false) {
        guard !isStopped else { return }
        giveUp()
        let attempt = attempt, host = host, isElevated = isElevated, path = location.path
        if whole || copy != nil { progress = 0 }
        Task.detached {
            let result: Result<(copy: RemoteCopy, size: Int, isWhole: Bool), Error>
            do {
                let size = Int(clamping: try await host.files(elevated: isElevated).stat(path).size ?? 0)
                let isWhole = whole || size <= Self.part
                if isWhole { try RemoteCopy.makeSureOfRoom(for: size) }
                let copy = try RemoteCopy(dropsFirstLine: !isWhole)
                do {
                    #if DEBUG || KIRI_SELFTEST
                    Self.selfTestBeforeReading?()
                    #endif
                    let script = RemoteScripts.follow(path, from: isWhole ? .offset(0) : .last(Self.part))
                    let channel = if isElevated {
                        try await host.withSudo { try await host.connection.shell(script, keepsInput: true, elevated: true, password: $0) }
                    } else { try await host.connection.shell(script, keepsInput: true) }
                    copy.fill(from: channel)
                } catch {
                    copy.stop()
                    throw error
                }
                result = .success((copy, size, isWhole))
            } catch { result = .failure(error) }
            OnMain.run {
                guard self.attempt == attempt, !self.isStopped else {
                    if case .success(let (copy, _, _)) = result { copy.stop() }
                    return
                }
                switch result {
                case .success(let (copy, size, isWhole)):
                    self.size = size
                    self.wait(for: copy, whole: isWhole, patient: whole)
                case .failure(let error): self.fail(error)
                }
            }
        }
    }

    /// The connection was lost: connects, and has the same of the file again.
    func startAgain() { start(whole: isWhole && size > Self.part) }

    /// Shows `copy` once what was asked for is here. When only the end of the
    /// file is (or a small file), after a second in any case: the rest then
    /// comes while it shows.
    private func wait(for copy: RemoteCopy, whole: Bool, patient: Bool) {
        coming = copy
        let wanted = whole ? size : min(size, Self.part), began = ContinuousClock.now
        var last = (received: 0, at: began)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            nonisolated(unsafe) let timer = timer
            MainActor.assumeIsolated {
                guard let self, self.coming === copy else { timer.invalidate(); return }
                let received = copy.received
                if received < wanted {
                    if let end = copy.end { self.fail(SFTPError.closed(end)); return }
                    guard patient else {
                        if ContinuousClock.now - began < .seconds(1) { return }
                        self.take(copy, whole: whole)
                        return
                    }
                    self.progress = Double(received) / Double(wanted)
                    if received != last.received { last = (received, .now) }
                    // Nothing comes: perhaps this is all there is by now.
                    if ContinuousClock.now - last.at > .seconds(1) {
                        last.at = .now
                        self.takeIfShorter(copy)
                    }
                    return
                }
                self.take(copy, whole: whole)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Asks how long the file is now. If it was cut while it was loaded, all
    /// that is left of it can be here already.
    private func takeIfShorter(_ copy: RemoteCopy) {
        let host = host, isElevated = isElevated, path = location.path
        Task.detached {
            let now: Int
            do {
                now = Int(clamping: try await host.files(elevated: isElevated).stat(path).size ?? .max)
            } catch SFTPError.noSuchFile { now = 0 } catch { return }
            OnMain.run {
                guard self.coming === copy, copy.end == nil, now <= copy.received else { return }
                self.size = now
                self.take(copy, whole: true)
            }
        }
    }

    private func take(_ new: RemoteCopy, whole: Bool) {
        endWaiting()
        guard let file = try? LargeFile(url: new.url) else { new.stop(); fail(CocoaError(.fileReadUnknown)); return }
        let old = copy
        copy = new
        isWhole = whole
        state = .following
        show(file)
        old?.stop()
        new.whenEnded { [weak self] end in
            guard let self, self.copy === new else { return }
            state = .lost(RemoteFiles.describe(SFTPError.closed(end)))
        }
    }

    private func fail(_ error: Error) {
        giveUp()
        failed(error)
    }

    private func endWaiting() {
        timer?.invalidate()
        timer = nil
        coming = nil
        progress = nil
    }

    /// Cancel, while the whole file is loaded: what shows stays.
    func giveUp() {
        attempt += 1
        let coming = coming
        endWaiting()
        coming?.stop()
    }

    /// The tab closes, or shows the file as text again: the copy goes.
    func stop() {
        isStopped = true
        giveUp()
        copy?.stop()
        copy = nil
    }
}

/// What has come of a file on a host, as a file on this Mac: in a folder that
/// only this account can open, and only until it is no longer shown.
nonisolated final class RemoteCopy: @unchecked Sendable {
    let url: URL
    private let handle: FileHandle
    private let lock = NSLock()
    // Guarded by `lock`.
    private var channel: (any ByteChannel)?
    private var count = 0
    private var ended: ChannelEnd?
    private var stopped = false
    private var listener: (@MainActor @Sendable (ChannelEnd) -> Void)?
    /// What comes begins in the middle of a line, which is left out.
    private var dropsLine: Bool

    static let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("kiri-logs", isDirectory: true)
    /// A line longer than this shows, whatever part of it is here.
    private static let longestDropped = 1 << 20

    init(dropsFirstLine: Bool) throws {
        try RemoteFolder.make(Self.folder)
        dropsLine = dropsFirstLine
        url = Self.folder.appendingPathComponent("log-\(getpid())-\(UUID().uuidString)")
        let file = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    }

    /// How many bytes have come from the host.
    var received: Int { lock.withLock { count } }
    /// How the channel ended, if it has.
    var end: ChannelEnd? { lock.withLock { ended } }

    /// Writes down what `channel` brings, until one of them ends.
    func fill(from channel: any ByteChannel) {
        let isStopped = lock.withLock {
            self.channel = channel
            return stopped
        }
        guard !isStopped else { channel.close(); return }
        channel.start { [weak self] event in
            switch event {
            case .data(let data): self?.write(data)
            case .errorOutput: break
            case .ended(let end): self?.finish(end)
            }
        }
    }

    private func write(_ data: Data) {
        let problem: ChannelEnd? = lock.withLock {
            guard !stopped, ended == nil else { return nil }
            count += data.count
            var piece = data[...]
            if dropsLine {
                if let line = data.firstIndex(of: 0x0A) { piece = data[data.index(after: line)...] } else if count < Self.longestDropped { return nil }
                dropsLine = false
            }
            do {
                try handle.write(contentsOf: piece)
                return nil
            } catch { return ChannelEnd(status: 1, message: "It can’t be written to this Mac’s disk: \(error.localizedDescription)") }
        }
        if let problem {
            finish(problem)
            lock.withLock { channel }?.close()
        }
    }

    private func finish(_ end: ChannelEnd) {
        let listener = lock.withLock { () -> (@MainActor @Sendable (ChannelEnd) -> Void)? in
            guard !stopped, ended == nil else { return nil }
            ended = end
            return self.listener
        }
        if let listener { OnMain.run { listener(end) } }
    }

    /// `listener` hears when nothing more comes: at once if that is so already.
    func whenEnded(_ listener: @escaping @MainActor @Sendable (ChannelEnd) -> Void) {
        let end = lock.withLock {
            self.listener = listener
            return ended
        }
        if let end { OnMain.run { listener(end) } }
    }

    /// Ends the channel and deletes the file.
    func stop() {
        let channel = lock.withLock { () -> (any ByteChannel)? in
            guard !stopped else { return nil }
            stopped = true
            listener = nil
            try? handle.close()
            return self.channel
        }
        channel?.close()
        unlink(url.path)
    }

    /// Throws when this Mac's disk has no room for `size` bytes (and some to spare).
    static func makeSureOfRoom(for size: Int) throws {
        let values = try? URL(fileURLWithPath: NSTemporaryDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free < Int64(size) + (500 << 20) else { return }
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        throw RemoteFile.Refusal(title: "There is no room for the whole file", text: "It is \(bytes), and this Mac’s disk has too little space left.")
    }

    /// Deletes the copies of a Kiri that is gone, or, as this one quits, its own.
    static func clean(own: Bool = false) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let parts = name.split(separator: "-")
            guard parts.count > 2, parts[0] == "log", let pid = pid_t(parts[1]) else { continue }
            if own ? pid == getpid() : kill(pid, 0) != 0 && errno == ESRCH { unlink(folder.path + "/" + name) }
        }
    }
}
