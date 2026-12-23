import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// The bytes behind the hex view: any file, of any size, read as it is
// needed (`pread`, never mapped, for the reason `LargeFile` gives), with
// what the person has typed over it kept apart until it is saved. Plain
// Foundation and POSIX so it tests on Linux too.

/// Bytes that can be read from any thread: what a byte search runs on.
protocol ByteSource: AnyObject, Sendable {
    /// How many there are.
    var size: Int { get }
    /// Fills `buffer` from `offset` on; how many bytes there were.
    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) -> Int
}

/// A file as bytes, with the changes made to it that aren't saved. A change
/// overwrites: the file never gets longer or shorter.
public final class HexFile: ByteSource, @unchecked Sendable {
    /// A change keeps the whole page it is on, as it is in the file too, so
    /// a byte that is typed back to what it was is no change.
    static let pageSize = 4096

    public enum Failure: Error, Equatable, Sendable {
        /// The file is no longer as long as when it was opened: the changes
        /// have no place in it.
        case sizeChanged
        case notWritten(Int32)
    }

    public let url: URL
    /// The file's size when it was opened.
    public let size: Int
    /// The open file, which stays the one that was opened when another one
    /// takes its place on disk.
    private let descriptor: Int32

    private struct Page {
        var original: [UInt8]
        var bytes: [UInt8]
    }
    private let lock = NSLock()
    /// The pages that differ from the file, by number. Guarded by `lock`.
    private var pages: [Int: Page] = [:]

    public init(url: URL) throws {
        self.url = url
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        descriptor = fd
        size = Int(st.st_size)
    }

    deinit { close(descriptor) }

    /// The size of the open file on disk now.
    public var currentSize: Int {
        var st = stat()
        return fstat(descriptor, &st) == 0 ? Int(st.st_size) : 0
    }

    // MARK: Reading

    /// The bytes of `range` with the changes in them, fewer when the file
    /// has become shorter.
    public func bytes(_ range: Range<Int>) -> [UInt8] {
        let range = range.clamped(to: 0..<size)
        guard !range.isEmpty else { return [] }
        var out = [UInt8](repeating: 0, count: range.count)
        let got = out.withUnsafeMutableBytes { read(into: $0, at: range.lowerBound) }
        if got < out.count { out.removeSubrange(got...) }
        return out
    }

    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) -> Int {
        let got = readFile(into: buffer, at: offset)
        guard got > 0 else { return got }
        lock.withLock {
            guard !pages.isEmpty else { return }
            let last = (offset + got - 1) / Self.pageSize
            // Whichever are fewer: the pages that are read, or those with changes.
            let first = offset / Self.pageSize
            let touched = last - first < pages.count ? Array(first...last) : pages.keys.filter { (first...last).contains($0) }
            for number in touched {
                guard let page = pages[number] else { continue }
                let start = number * Self.pageSize
                let from = max(start, offset), to = min(start + page.bytes.count, offset + got)
                guard from < to else { continue }
                page.bytes.withUnsafeBytes { bytes in
                    UnsafeMutableRawBufferPointer(rebasing: buffer[(from - offset)..<(to - offset)])
                        .copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[(from - start)..<(to - start)]))
                }
            }
        }
        return got
    }

    private func readFile(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) -> Int {
        guard let start = buffer.baseAddress, offset >= 0 else { return 0 }
        var done = 0
        while done < buffer.count {
            let n = pread(descriptor, start + done, buffer.count - done, off_t(offset + done))
            if n > 0 { done += n } else if n < 0 && errno == EINTR { continue } else { break }
        }
        return done
    }

    // MARK: Changes

    /// Some byte differs from the file.
    public var hasChanges: Bool { lock.withLock { !pages.isEmpty } }

    /// Which bytes of `range` differ from the file, as offsets in it.
    public func changes(in range: Range<Int>) -> IndexSet {
        var out = IndexSet()
        let range = range.clamped(to: 0..<size)
        guard !range.isEmpty else { return out }
        lock.withLock {
            guard !pages.isEmpty else { return }
            for number in (range.lowerBound / Self.pageSize)...((range.upperBound - 1) / Self.pageSize) {
                guard let page = pages[number] else { continue }
                let start = number * Self.pageSize
                for i in range.clamped(to: start..<(start + page.bytes.count)) where page.bytes[i - start] != page.original[i - start] {
                    out.insert(i)
                }
            }
        }
        return out
    }

    /// Puts `new` over the bytes from `offset` on, and returns those that
    /// were there. Nil, and nothing changes, where they don't fit or the
    /// file can't be read there.
    public func overwrite(at offset: Int, with new: [UInt8]) -> [UInt8]? {
        guard offset >= 0, !new.isEmpty, offset <= size - new.count else { return nil }
        let old = bytes(offset..<(offset + new.count))
        guard old.count == new.count else { return nil }
        return lock.withLock {
            let numbers = (offset / Self.pageSize)...((offset + new.count - 1) / Self.pageSize)
            // Every page first: all of the change is made, or none.
            var changed: [Int: Page] = [:]
            for number in numbers {
                let start = number * Self.pageSize
                let length = min(Self.pageSize, size - start)
                var page: Page
                if let known = pages[number] {
                    page = known
                } else {
                    var original = [UInt8](repeating: 0, count: length)
                    guard original.withUnsafeMutableBytes({ readFile(into: $0, at: start) }) == length else { return nil }
                    page = Page(original: original, bytes: original)
                }
                let part = (offset..<(offset + new.count)).clamped(to: start..<(start + length))
                page.bytes.replaceSubrange((part.lowerBound - start)..<(part.upperBound - start),
                                           with: new[(part.lowerBound - offset)..<(part.upperBound - offset)])
                changed[number] = page
            }
            for (number, page) in changed { pages[number] = page.bytes == page.original ? nil : page }
            return old
        }
    }

    /// Writes the whole file, changes and all, to `url`: a copy of the open
    /// file (a clone, which takes no time and no room, where the volume can
    /// make one), and then the changes in it. What was at `url` goes first.
    public func write(to url: URL) throws {
        unlink(url.path)
        #if canImport(Darwin)
        let cloned = fclonefileat(descriptor, AT_FDCWD, url.path, 0) == 0
        #else
        let cloned = false
        #endif
        if !cloned { try copy(to: url) }
        // (A clone of a file that can't be written can't be either.)
        chmod(url.path, S_IRUSR | S_IWUSR)
        try writeChanges(to: url)
    }

    private func copy(to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw Failure.notWritten(errno) }
        defer { close(fd) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 << 20, alignment: 4096)
        defer { buffer.deallocate() }
        var offset = 0
        while true {
            let got = readFile(into: buffer, at: offset)
            guard got > 0 else { break }
            try Self.write(UnsafeRawBufferPointer(rebasing: buffer[..<got]), to: fd, at: offset)
            offset += got
        }
    }

    private static func write(_ bytes: UnsafeRawBufferPointer, to fd: Int32, at offset: Int) throws {
        guard let start = bytes.baseAddress else { return }
        var done = 0
        while done < bytes.count {
            let n = pwrite(fd, start + done, bytes.count - done, off_t(offset + done))
            if n > 0 { done += n } else if n < 0 && errno == EINTR { continue } else { throw Failure.notWritten(errno) }
        }
    }

    /// Writes the changes into the file at `copy`, which holds the bytes of
    /// this one as it is on disk, and waits until they are there.
    func writeChanges(to copy: URL) throws {
        let fd = open(copy.path, O_WRONLY)
        guard fd >= 0 else { throw Failure.notWritten(errno) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, Int(st.st_size) == size else { throw Failure.sizeChanged }
        let changed = lock.withLock { pages }
        for (number, page) in changed {
            // Only the bytes that differ: what something else has written
            // around them since stays.
            for run in Self.runs(page.bytes, page.original) {
                try page.bytes[run].withUnsafeBytes { try Self.write($0, to: fd, at: number * Self.pageSize + run.lowerBound) }
            }
        }
        guard fsync(fd) == 0 else { throw Failure.notWritten(errno) }
    }

    /// Where `a` and `b`, of the same length, differ.
    static func runs(_ a: [UInt8], _ b: [UInt8]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        for i in a.indices {
            if a[i] != b[i] {
                if start == nil { start = i }
            } else if let from = start {
                out.append(from..<i)
                start = nil
            }
        }
        if let start { out.append(start..<a.count) }
        return out
    }
}
