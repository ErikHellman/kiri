import Foundation
import KiriKit
import PDFKit

/// An open PDF (`MediaKind.pdf`): the document (`KiriDocument.pdf`) owns it,
/// and the viewer (`PDFViewer`) shows it. So what is known of the file stays
/// when its tab moves to another window or side.
///
/// Reading is off the main thread. The file is read whole into memory, since
/// PDFKit reads a page when it is needed: a file that something writes to in
/// place (a LaTeX build) would give it pages of another file.
///
/// A password is only passed on to PDFKit, never kept: a locked file that
/// changes on disk asks for it again.
final class PDFFile {
    enum State: Equatable {
        /// Being read; the number of pages, once it is known, of a file
        /// long enough to take a moment.
        case reading(pages: Int?)
        /// It needs a password. `wrong`: the one that was given isn't it.
        case locked(wrong: Bool)
        case ready
        case damaged
    }

    private(set) var state = State.reading(pages: nil)
    /// The document that shows, once it is `ready`. The main thread's.
    private(set) var document: PDFDocument?
    /// Its text, for find.
    private(set) var text: PDFPageText?
    /// Where the viewer is in it.
    var place: PagePosition?
    /// The state changed, or (still `ready`) the file did, and the document
    /// is a new one.
    var onChange: (() -> Void)?

    private var url: URL?
    private var reading: Token?
    /// The locked document a password is for.
    private var locked: OpenedPDF?
    private var source: OpenedPDF.Source?
    private let queue = DispatchQueue(label: "se.hellsoft.kiri.pdf", qos: .userInitiated)

    var pageCount: Int { document?.pageCount ?? 0 }

    /// The file lets its text be copied. (Its owner may forbid it.)
    var allowsCopying: Bool { document?.allowsCopying ?? false }

    /// How long after a failed reading of a file that did show it is read
    /// again: whatever writes it may not be done.
    private static let retries = [0.3, 0.7, 1.5, 3.0]

    /// Reads the file at `url`: when it opens, and again when it changes on
    /// disk. What shows goes on showing until the new one can.
    func load(_ url: URL) {
        self.url = url
        read(attempt: 0)
    }

    func stop() {
        reading?.cancel()
        reading = nil
        onChange = nil
    }

    private func read(attempt: Int) {
        guard let url else { return }
        reading?.cancel()
        let token = Token()
        reading = token
        let old = document == nil ? nil : source
        queue.async { [weak self] in
            let read = OpenedPDF.read(url, unless: old)
            if case .opened(let opened) = read, !opened.isLocked { self?.measure(opened, token) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.reading === token else { return }
                    self.reading = nil
                    self.take(read, attempt: attempt)
                }
            }
        }
    }

    /// Has PDFKit read the size of every page, off the main thread: a view
    /// that is given a document asks for them all at once, which takes some
    /// seconds for thousands of pages.
    private nonisolated func measure(_ opened: OpenedPDF, _ token: Token) {
        if opened.pageCount > Self.longFile {
            let pages = opened.pageCount
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.reading === token, self.document == nil else { return }
                    self.set(.reading(pages: pages))
                }
            }
        }
        opened.measure { token.isCancelled }
    }

    /// Pages that take a noticeable time to read.
    private nonisolated static let longFile = 500

    private func take(_ read: OpenedPDF.Reading, attempt: Int) {
        switch read {
        case .unchanged:
            break
        case .opened(let opened):
            source = opened.source
            if opened.isLocked {
                locked = opened
                document = nil
                text = nil
                set(.locked(wrong: false))
            } else {
                show(opened)
            }
        case .failed:
            if document != nil, Self.retries.indices.contains(attempt) {
                let token = Token()
                reading = token
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.retries[attempt]) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.reading === token else { return }
                        self.read(attempt: attempt + 1)
                    }
                }
                return
            }
            document = nil
            text = nil
            source = nil
            locked = nil
            set(.damaged)
        }
    }

    private func show(_ opened: OpenedPDF) {
        locked = nil
        document = opened.document
        text = opened.text
        state = .ready
        onChange?()
    }

    private func set(_ new: State) {
        guard state != new else { return }
        state = new
        onChange?()
    }

    /// Tries `password` on the locked file.
    func unlock(with password: String) {
        guard let locked, reading == nil else { return }
        let token = Token()
        reading = token
        queue.async { [weak self] in
            let right = locked.unlock(with: password)
            if right { self?.measure(locked, token) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.reading === token else { return }
                    self.reading = nil
                    if right {
                        self.show(locked)
                    } else {
                        // (Said again for a second wrong one.)
                        self.state = .locked(wrong: true)
                        self.onChange?()
                    }
                }
            }
        }
    }

    /// Says whether work off the main thread is still wanted.
    nonisolated final class Token: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }
}

/// A PDF read from its file. Used by one thread at a time: made (and
/// unlocked, and measured) on the file's queue, then handed to the main one.
nonisolated final class OpenedPDF: @unchecked Sendable {
    /// Where the pages are read from.
    enum Source {
        case data(Data)
        /// Too large to hold in memory.
        case file(URL)
    }

    enum Reading {
        case opened(OpenedPDF)
        /// The very bytes that show already (the file was only touched).
        case unchanged
        case failed
    }

    /// The largest file that is read into memory.
    private static let largestInMemory = 256 << 20

    let source: Source
    let document: PDFDocument
    let text: PDFPageText

    private init?(_ source: Source) {
        guard let document = Self.document(source), document.isLocked || document.pageCount > 0 else { return nil }
        self.source = source
        self.document = document
        text = PDFPageText(source)
    }

    static func read(_ url: URL, unless old: Source?) -> Reading {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        let source: Source
        if size > largestInMemory {
            source = .file(url)
        } else {
            guard let data = try? Data(contentsOf: url) else { return .failed }
            if case .data(let shown) = old, shown == data { return .unchanged }
            source = .data(data)
        }
        return OpenedPDF(source).map(Reading.opened) ?? .failed
    }

    fileprivate static func document(_ source: Source) -> PDFDocument? {
        switch source {
        case .data(let data): PDFDocument(data: data)
        case .file(let url): PDFDocument(url: url)
        }
    }

    var isLocked: Bool { document.isLocked }
    var pageCount: Int { document.pageCount }

    func unlock(with password: String) -> Bool {
        guard document.unlock(withPassword: password) else { return false }
        text.unlock(with: password)
        return true
    }

    func measure(isCancelled: () -> Bool) {
        for i in 0..<document.pageCount {
            if isCancelled() { return }
            autoreleasepool { _ = document.page(at: i)?.bounds(for: .cropBox) }
        }
    }
}

/// The text of a PDF's pages, for find: from a second document over the same
/// bytes, so taking it out of thousands of pages (two milliseconds each)
/// never touches the one on screen. Each page's is kept.
nonisolated final class PDFPageText: @unchecked Sendable {
    private let lock = NSLock()
    private let source: OpenedPDF.Source
    private var document: PDFDocument?
    private var pages: [Int: String] = [:]

    fileprivate init(_ source: OpenedPDF.Source) { self.source = source }

    fileprivate func unlock(with password: String) {
        lock.withLock {
            document = OpenedPDF.document(source)
            document?.unlock(withPassword: password)
        }
    }

    /// The text of page `index` (0-based).
    func string(ofPage index: Int) -> String {
        lock.withLock {
            if let known = pages[index] { return known }
            if document == nil { document = OpenedPDF.document(source) }
            let text = autoreleasepool { document?.page(at: index)?.string ?? "" }
            pages[index] = text
            return text
        }
    }

    /// Whether any page has text (a scan has none); nil when cancelled.
    func hasText(pageCount: Int, isCancelled: () -> Bool) -> Bool? {
        for i in 0..<pageCount {
            if isCancelled() { return nil }
            if string(ofPage: i).contains(where: { !$0.isWhitespace }) { return true }
        }
        return false
    }
}
