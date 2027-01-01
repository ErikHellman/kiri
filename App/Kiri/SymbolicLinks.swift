import AppKit
import KiriKit

/// Follows a symbolic link before anything opens, from wherever it was asked
/// for: the sidebar, the palette, the `kiri` command, a drop, a link in a
/// document. Kiri opens the real file, so that a tab has the target's name,
/// a save can't replace the link, and one file never has two tabs.
///
/// A target in the folder that is open opens at once. About any other the
/// person is asked first, and then that very path opens: the link is not
/// followed again. Where a link leads is found off the main thread, because
/// the disk of the target can be asleep or gone.
enum SymbolicLinks {
    /// Where a link leads.
    nonisolated enum Found: Sendable {
        /// In the open folder, or in a tab already.
        case inside(URL, isFolder: Bool)
        /// Any other place: the person is asked with this.
        case outside(URL, LinkNotice)
        /// Nowhere.
        case broken(LinkNotice)
    }

    /// What came of it.
    enum Outcome: Equatable {
        case file(URL)
        /// `isInside`: in the folder that is open.
        case folder(URL, isInside: Bool)
        /// The person said no, or has been told that the link is broken.
        case stopped
    }

    /// Whether `url` itself is a link. Of a file on a host, whether the
    /// sidebar of `window` knows it as one: nothing is asked of the host.
    static func isLink(_ url: URL, in window: NSWindow? = nil) -> Bool {
        if url.isFileURL { return SymbolicLink.isLink(url.path) }
        guard let session = window.flatMap(FolderSessions.session(for:)), session.remote != nil else { return false }
        return session.isLink(url)
    }

    // MARK: Following

    private struct Request: Hashable {
        let link: URL
        let window: ObjectIdentifier?
        let folder: URL?
    }

    /// What waits for the answer about a link: the second click of a
    /// double-click doesn't ask again.
    private static var waiting: [Request: [(isWanted: () -> Bool, then: (Outcome) -> Void)]] = [:]

    /// Follows `link`, and asks if need be.
    /// - Parameters:
    ///   - session: the folder that counts as open. Without one (or with
    ///     one in another place than the link, on a host or this Mac), it is
    ///     the folder that the link is in.
    ///   - window: where the question shows; nil for a panel of its own.
    ///   - asks: false for what a launch brings back, which opens without a
    ///     word or not at all.
    ///   - isWanted: asked once it is known where the link leads, before the
    ///     question shows. The person may have clicked something else while
    ///     a slow disk was looked at.
    static func follow(_ link: URL, in session: FolderSession?, on window: NSWindow?, asks: Bool = true,
                       isWanted: @escaping () -> Bool = { true }, then: @escaping (Outcome) -> Void) {
        let request = Request(link: link, window: window.map(ObjectIdentifier.init), folder: session?.root.url)
        let isAsked = waiting[request] != nil
        waiting[request, default: []].append((isWanted, then))
        guard !isAsked else { return }
        func finish(_ outcome: Outcome) {
            for (_, then) in waiting.removeValue(forKey: request) ?? [] { then(outcome) }
        }
        find(link, in: session) { found in
            guard waiting[request]?.contains(where: { $0.isWanted() }) == true else { return finish(.stopped) }
            switch found {
            case .inside(let url, let isFolder):
                finish(isFolder ? .folder(url, isInside: true) : .file(url))
            case .outside(let url, let notice):
                let outcome: Outcome = notice.isFolder ? .folder(url, isInside: false) : .file(url)
                guard asks else { return finish(outcome) }
                ask(notice, on: window) { finish($0 ? outcome : .stopped) }
            case .broken(let notice):
                guard asks else { return finish(.stopped) }
                ask(notice, on: window) { _ in finish(.stopped) }
            }
        }
    }

    /// Where `link` leads, off the main thread. `then` is not in a block of
    /// the main queue, which a panel that runs there would hold up.
    static func find(_ link: URL, in session: FolderSession?, then: @escaping (Found) -> Void) {
        if let location = link.remote { return findRemote(location, in: session, then: then) }
        let root = session.flatMap { $0.remote == nil ? $0.root.url : nil }, name = root == nil ? nil : session?.name
        let open = NSDocumentController.shared.documents.compactMap(\.fileURL)
        let answer = Answer(then: then)
        // (Not a task: a disk that doesn't answer would keep a thread of
        // those that all tasks share.)
        queue.async {
            let found = find(link, from: root ?? link.deletingLastPathComponent(), named: name, open: open)
            OnMain.run { answer.then(found) }
        }
    }

    /// What is told, on the main thread only.
    nonisolated private struct Answer: @unchecked Sendable { let then: (Found) -> Void }

    nonisolated private static let queue = DispatchQueue(label: "se.hellsoft.kiri.links", qos: .userInitiated, attributes: .concurrent)

    nonisolated private static func find(_ link: URL, from folder: URL, named name: String?, open: [URL]) -> Found {
        #if DEBUG || KIRI_SELFTEST
        if let delay = selfTestDelay { Thread.sleep(forTimeInterval: delay) }
        #endif
        // (Nil if it has been replaced by a file since.)
        guard let target = SymbolicLink(at: link.path) else { return .inside(link, isFolder: false) }
        let notice = LinkNotice(link: link.lastPathComponent, to: target, folder: name, home: NSHomeDirectory())
        if target.isBroken { return .broken(notice) }
        let isFolder = target.target == .folder
        let url = URL(fileURLWithPath: target.path, isDirectory: isFolder).standardizedFileURL
        if !isFolder, let tab = open.first(where: {
            $0.lastPathComponent.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame && SymbolicLink.realPath($0.path) == target.path
        }) { return .inside(tab, isFolder: false) }
        // (In the words that the folder was opened with, as the tree has it.)
        if let path = SymbolicLink.realPath(folder.path).flatMap(target.path(from:)) {
            return .inside((path.isEmpty ? folder : folder.appendingPathComponent(path)).standardizedFileURL, isFolder: isFolder)
        }
        // (/tmp, /var and /etc are links of macOS's own.)
        if target.path == "/private" + link.path { return .inside(link, isFolder: isFolder) }
        return .outside(url, notice)
    }

    // MARK: On a host

    private static func findRemote(_ link: RemoteLocation, in session: FolderSession?, then: @escaping (Found) -> Void) {
        let host = RemoteHosts.host(of: link)
        let root = session?.root.url.remote.flatMap { $0.host == link.host ? $0 : nil }, name = root == nil ? nil : session?.name
        let answer = Answer(then: then)
        Task.detached {
            var found: Found?
            if let client = try? await host.files() {
                found = await find(link, from: root ?? link.parent, named: name, on: client)
            }
            // (It can't be asked now: opening it says why.)
            let result = found ?? .inside(link.url, isFolder: false)
            OnMain.run {
                if case .outside(let url, _) = result, NSDocumentController.shared.document(for: url) != nil {
                    answer.then(.inside(url, isFolder: false))
                } else {
                    answer.then(result)
                }
            }
        }
    }

    /// The same rule for a link on a host. Nil when there is none at `link`,
    /// or the host can't say.
    nonisolated static func find(_ link: RemoteLocation, from folder: RemoteLocation, named name: String?, on client: SFTPClient) async -> Found? {
        guard let at = try? await RemoteFiles.resolve(link, on: client), let target = try? await client.link(at: at.path) else { return nil }
        let notice = LinkNotice(link: link.name, to: target, folder: name, home: "", host: link.hostName)
        if target.isBroken { return .broken(notice) }
        let isFolder = target.target == .folder
        if let root = try? await RemoteFiles.resolve(folder, on: client), let real = try? await client.realpath(root.path),
           let path = target.path(from: real), let inside = path.isEmpty ? folder : folder.child(path) {
            return .inside(inside.url, isFolder: isFolder)
        }
        guard let location = RemoteLocation(host: link.host, path: target.path) else { return nil }
        return .outside(location.url, notice)
    }

    // MARK: A folder in the open folder

    /// Opens what a link to a folder leads to: in the tree if it is in the
    /// folder that `window` shows, else in a window of its own.
    static func open(folder url: URL, isInside: Bool, from window: NSWindow?) {
        if isInside, let window, let session = FolderSessions.session(for: window), session.reveal(folder: url, in: window) { return }
        KiriCLI.open(KiriCLI.Request(entries: [.folder(url)]))
    }

    // MARK: The question

    #if DEBUG || KIRI_SELFTEST
    /// What a self-test is told of a notice instead of its panel, and the answer.
    static var askedForTests: ((LinkNotice) -> Bool)?
    /// Makes it take longer to find a target, as on a slow disk (seconds).
    nonisolated(unsafe) static var selfTestDelay: TimeInterval?
    #endif

    /// Shows `notice`. `then` hears whether the person chose Open.
    static func ask(_ notice: LinkNotice, on window: NSWindow?, then: @escaping (Bool) -> Void) {
        #if DEBUG || KIRI_SELFTEST
        if let asked = askedForTests { return then(asked(notice) && notice.asks) }
        #endif
        let alert = alert(notice)
        let answered = { (response: NSApplication.ModalResponse) in then(notice.asks && response == .alertFirstButtonReturn) }
        if let window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: answered)
        } else {
            answered(alert.runModal())
        }
    }

    /// Return is Open, Escape is Cancel.
    static func alert(_ notice: LinkNotice) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = notice.title
        alert.informativeText = notice.text
        alert.accessoryView = LinkTargetBox(notice)
        alert.addButton(withTitle: notice.asks ? "Open" : "OK")
        if notice.asks { alert.addButton(withTitle: "Cancel") }
        return alert
    }
}

/// The target of a link in the question before it opens: its icon and its
/// name, and below them its path, which can be selected.
final class LinkTargetBox: NSView {
    static let width: CGFloat = 348
    private static let padding: CGFloat = 12, icon: CGFloat = 16

    init(_ notice: LinkNotice) {
        let kind = FileIcon.forFile(named: notice.name)
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: notice.isFolder ? "folder.fill" : kind.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        image.contentTintColor = .honey(notice.isFolder ? Honey.accentInk : kind.tint?.token ?? Honey.fgMuted)
        image.setAccessibilityElement(false)
        let name = NSTextField(labelWithString: notice.name)
        name.font = .honey(size: 13, weight: .bold)
        name.textColor = .honey(Honey.fg)
        name.lineBreakMode = .byTruncatingMiddle
        let path = NSTextField(wrappingLabelWithString: notice.path)
        path.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        path.textColor = .honey(Honey.fgMuted)
        path.lineBreakMode = .byCharWrapping
        path.isSelectable = true
        path.setAccessibilityLabel("Path: " + notice.path)
        let inner = Self.width - 2 * Self.padding
        let nameHeight = ceil(name.intrinsicContentSize.height)
        // (A path can be a thousand letters long: the rest of it scrolls.)
        let pathHeight = ceil(path.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude)).height)
        let shown = min(pathHeight, 120)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 2 * Self.padding + nameHeight + 6 + shown))
        let top = bounds.height - Self.padding - nameHeight
        image.frame = NSRect(x: Self.padding, y: top + (nameHeight - Self.icon) / 2, width: Self.icon, height: Self.icon)
        name.frame = NSRect(x: Self.padding + Self.icon + 6, y: top, width: inner - Self.icon - 6, height: nameHeight)
        path.frame = NSRect(x: 0, y: 0, width: inner, height: pathHeight)
        addSubview(image)
        addSubview(name)
        if shown < pathHeight {
            let scroll = NSScrollView(frame: NSRect(x: Self.padding, y: Self.padding, width: inner, height: shown))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.documentView = path
            path.scroll(NSPoint(x: 0, y: path.isFlipped ? 0 : pathHeight))
            addSubview(scroll)
        } else {
            path.setFrameOrigin(NSPoint(x: Self.padding, y: Self.padding))
            addSubview(path)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var intrinsicContentSize: NSSize { frame.size }

    override func draw(_ dirtyRect: NSRect) {
        let line = 1 / (window?.backingScaleFactor ?? 2)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: line / 2, dy: line / 2), xRadius: Honey.Radius.control.value, yRadius: Honey.Radius.control.value)
        NSColor.honey(Honey.surface).setFill()
        shape.fill()
        shape.lineWidth = line
        NSColor.honey(Honey.line).setStroke()
        shape.stroke()
    }
}
