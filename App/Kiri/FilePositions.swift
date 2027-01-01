import AppKit
import CryptoKit
import KiriKit

/// Where each file was when it was last open (`FilePositionStore`): the
/// selection and the scroll, or a PDF's page and zoom. A file that opens again, in a tab or the
/// folder sidebar's preview tab, also after a relaunch, comes back there
/// (`EditorController.restorePosition`). Kept in the preferences.
///
/// A tab notes its position a moment after the selection or the scroll
/// changes, when it closes or takes another file, and when Kiri quits.
enum FilePositions {
    static let key = "KiriFilePositions"

    private static var store: FilePositionStore = {
        #if DEBUG || KIRI_SELFTEST
        // A test launch of Kiri itself keeps its own, in memory: the
        // person's stay as they are. (A copy under another identifier has
        // preferences of its own: the relaunch test keeps them there.)
        if SelfTest.isTestLaunch, SelfTest.isKiriItself { return FilePositionStore() }
        #endif
        return FilePositionStore.decoded(UserDefaults.standard.data(forKey: key))
    }()

    /// The key a file's position is kept under: a SHA-256 hash of its path
    /// (the same however it was reached), so the preferences hold no list
    /// of the files opened.
    nonisolated static func key(for url: URL) -> String {
        let path = url.remote?.description ?? url.standardizedFileURL.resolvingSymlinksInPath().path
        return SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The keys of the files that were opened in this launch. A key takes a
    /// look at each folder of the path, and a position is noted after each
    /// move of the caret: on a slow disk that would hold the app up. So the
    /// key is made as the file opens, and kept.
    private static var keys: [URL: String] = [:]

    /// `opening`: the file opens now, and may be another one than before
    /// (a link that leads elsewhere).
    private static func keptKey(for url: URL, opening: Bool = false) -> String {
        if !opening, let kept = keys[url] { return kept }
        if keys.count >= 1000 { keys = [:] }
        let made = key(for: url)
        keys[url] = made
        return made
    }

    static func position(for url: URL) -> FilePosition? { store.position(for: keptKey(for: url, opening: true)) }

    static func set(_ position: FilePosition, for url: URL) {
        start()
        if store.set(position, for: keptKey(for: url)) { save() }
    }

    /// The direction of a large file, which has no other place kept here. (One
    /// from when the editor had it stays.)
    static func set(_ direction: TextDirection, for url: URL) {
        var position = store.position(for: keptKey(for: url)) ?? .top
        guard position.direction != direction else { return }
        position.direction = direction
        set(position, for: url)
    }

    /// Where a PDF was (`PDFViewer`).
    static func page(for url: URL) -> PagePosition? { store.page(for: keptKey(for: url, opening: true)) }

    static func set(_ page: PagePosition, for url: URL) {
        start()
        if store.set(page: page, for: keptKey(for: url)) { save() }
    }

    private static func save() {
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch, SelfTest.isKiriItself { return }
        #endif
        UserDefaults.standard.set(store.encoded(), forKey: key)
    }

    private static var started = false

    /// At quit every tab notes where it is: AppKit doesn't close the
    /// documents of windows it restores at the next launch.
    private static func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                for window in DocumentWindow.all {
                    for tab in window.tabs.list { tab.controller.rememberPosition() }
                }
                save()
            }
        }
    }

    #if DEBUG || KIRI_SELFTEST
    /// For the self-test: forgets every position.
    static func forgetAll() { store = FilePositionStore() }
    #endif
}

extension EditorController {
    /// The position to keep for the document: the one still waiting to be
    /// put back if the editor hasn't been laid out since, or where it is.
    func currentPosition() -> FilePosition? {
        if var pendingPosition {
            pendingPosition.direction = model.direction
            return pendingPosition
        }
        guard let textView, let scroll = textView.enclosingScrollView, let tlm = textView.textLayoutManager,
              scroll.contentView.bounds.height > 0 else { return nil }
        let index = currentLineIndex
        let sel = textView.selectedRange()
        let clip = scroll.contentView.bounds
        let insets = scroll.contentInsets
        // The line at the top of what shows, below whatever floats over it.
        let top = clip.minY + insets.top
        var topLine = 0
        var topDelta = 0.0
        if top > 0 {
            let origin = textView.textContainerOrigin
            if let visible = textView.visibleCharacters(),
               // (Half a point in: a line put exactly at the top is that line,
               // not the one whose bottom edge is there too.)
               let fragment = tlm.textLayoutFragment(for: CGPoint(x: 0, y: top - origin.y + 0.5)) {
                let offset = visible.range.lowerBound + tlm.offset(from: visible.start, to: fragment.rangeInElement.location)
                topLine = index.line(at: offset)
                let lineStart = index.starts[topLine]
                if lineStart == offset {
                    topDelta = max(0, top - (fragment.layoutFragmentFrame.minY + origin.y))
                }
            }
        }
        let wraps = textView.textContainer?.widthTracksTextView == true
        let scrollX = wraps ? 0 : look.lines == .rightToLeft ? container?.scrolledFromRight ?? 0 : max(0, clip.minX)
        return FilePosition(selection: sel.location..<NSMaxRange(sel), topLine: topLine, topDelta: topDelta,
                            scrollX: scrollX, direction: model.direction, in: index)
    }

    /// Notes where the document is, for the next time it opens.
    func rememberPosition() {
        tab?.mediaViewer?.pdf?.rememberPosition()
        // (A large file shows in its own viewer: the editor has nothing else of it.)
        if document?.isLargeFile == true, let url = document?.place { return FilePositions.set(model.direction, for: url) }
        guard document?.holdsText != false, document?.remote?.isReady != false, let url = document?.place, let position = currentPosition() else { return }
        FilePositions.set(position, for: url)
    }

    /// The document opened (in a new tab, or the preview tab took it): the
    /// selection goes back where it was the last time it was open, now,
    /// and the scroll once the editor has its size (`applyPendingPosition`).
    func restorePosition() {
        if document?.isLargeFile == true, let url = document?.place {
            return setDirection(FilePositions.position(for: url)?.direction ?? model.direction)
        }
        guard document?.holdsText != false, document?.remote?.isReady != false, let url = document?.place,
              let position = FilePositions.position(for: url) else { return }
        restore(position)
    }

    /// The same for a place that is known (`TabRestoration`).
    func restore(_ position: FilePosition) {
        guard let textView else { return }
        setDirection(position.direction)
        let index = currentLineIndex
        let sel = position.selection(in: index)
        restoringSelection = true
        textView.setSelectedRange(NSRange(location: sel.lowerBound, length: sel.count))
        restoringSelection = false
        pendingPosition = position.scrolledToTop ? nil : position
        applyPendingPosition()
    }

    /// Puts the scroll back where `restorePosition` found it, if the editor
    /// is in a window with a size by now. Before the tab's text fades in
    /// (`TabEditorSlot.show`), so what fades in is what stays.
    func applyPendingPosition() {
        guard let position = pendingPosition, configured, let textView, let scroll = textView.enclosingScrollView,
              textView.window != nil, scroll.contentView.bounds.height > 0 else { return }
        pendingPosition = nil
        let index = currentLineIndex
        let clip = scroll.contentView
        let insets = scroll.contentInsets
        let start = position.topOffset(in: index)
        // Let AppKit lay the line out (it is out of sight), then put it at
        // the top of what shows.
        textView.scrollRangeToVisible(NSRange(location: start, length: 0))
        textView.layoutSubtreeIfNeeded()
        guard let tlm = textView.textLayoutManager else { return }
        tlm.textViewportLayoutController.layoutViewport()
        // (Measured from the viewport, never from the head of a possibly
        // huge document.)
        guard let visible = textView.visibleCharacters(),
              let location = tlm.location(visible.start, offsetBy: start - visible.range.lowerBound),
              let fragment = tlm.textLayoutFragment(for: location) else { return }
        var origin = clip.bounds.origin
        origin.y = fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y + position.topDelta - insets.top
        let lowest = max(-insets.top, textView.frame.height - clip.bounds.height + insets.bottom)
        origin.y = min(max(origin.y, -insets.top), lowest)
        if textView.textContainer?.widthTracksTextView == true {
            origin.x = 0
        } else {
            let room = max(0, textView.frame.width - clip.bounds.width), x = min(max(0, position.scrollX), room)
            origin.x = look.lines == .rightToLeft ? room - x : x
        }
        if origin != clip.bounds.origin {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
    }
}
