import AppKit
import KiriKit
import PDFKit
import SwiftUI

/// A PDF (`MediaKind.pdf`): its pages one under the other on the paper, as
/// wide as the panel. Text is selected and copied (when the file lets it),
/// links inside the file go to their page, and web links open as a Markdown
/// preview's do. It zooms as a picture does (`ImageViewer`): a pinch or a
/// scroll while ⌘ is held around the pointer, ⌘+ and ⌘−, ⌘0 for the actual
/// size, and a double-click beside the text fits the width again.
///
/// The document is `PDFFile`'s, which belongs to the `KiriDocument`; this
/// only shows it, and what is marked on it (`PDFMarking`). Find (`FindController`) and Go to Page (`GoToLineController`)
/// work through it. Where it is, and how large, is kept for the next time
/// the file opens (`FilePositions`).
final class PDFViewer: NSObject, MediaContent {
    let file: PDFFile
    private(set) weak var model: EditorModel?
    let pdfView = PagesView()
    private let root: ViewerContainer
    /// What the note card is a part of.
    var container: NSView { root }
    var onDetails: (([String]) -> Void)?

    private var url: URL?
    /// The document that shows is this one.
    private weak var shown: PDFDocument?
    /// Where it opens, still to be gone to once the panel has a size.
    private var pending: PagePosition?
    /// As wide as the panel (as it opens): it fits again as the panel
    /// changes size.
    private(set) var fitted = true
    /// Where it was scrolled to last, for what changes the size of things
    /// around it.
    private var place = PagePosition(page: 0)
    /// Kiri is scrolling, not the person.
    fileprivate var scrolling = false
    /// The page Go to Page went to, until the next scroll: a short last
    /// page never reaches the top.
    private var pinned: Int?
    private var saidPage: Int?
    private var remembering: DispatchWorkItem?
    private var observers: [any NSObjectProtocol] = []
    /// What floats over the top of the panel (the find bar).
    private(set) var topRoom: CGFloat = 0
    /// Showing in place of the pages.
    private var password: PasswordModel?
    private var waiting: DispatchWorkItem?

    /// The pages with something drawn over them: those near what shows.
    private var overlays: [ObjectIdentifier: PageOverlay] = [:]
    private var matches: [Range<Int>] = []
    private var currentMatch: Range<Int>?
    /// The annotation that is selected.
    var selectedMark: PDFFile.Mark?
    /// The open card of a note (`PDFWriting`), and what it is the card of.
    var card: NoteCard?
    var cardMark: PDFFile.Mark?
    /// The text of a text box, while it is typed.
    var boxText: PageTextView?
    /// The line that the pen is drawing (`PDFDrawing`).
    var line: LineBeingDrawn?

    init(file: PDFFile, model: EditorModel) {
        self.file = file
        self.model = model
        root = ViewerContainer(content: pdfView)
        super.init()
        pdfView.viewer = self
        pdfView.model = model
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.pageBreakMargins = NSEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
        pdfView.backgroundColor = .clear
        pdfView.autoScales = false
        pdfView.minScaleFactor = Self.steps[0]
        pdfView.maxScaleFactor = Self.steps[Self.steps.count - 1]
        pdfView.delegate = self
        pdfView.pageOverlayViewProvider = self
        observers = [
            NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model?.find.selectionChanged() }
            },
            NotificationCenter.default.addObserver(forName: .honeyThemeDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appearanceChanged() }
            }
        ]
    }

    var view: NSView { root }
    var keyView: NSView { password == nil ? pdfView : root.message ?? pdfView }

    // MARK: The file

    func load(_ url: URL) {
        self.url = url
        file.onChange = { [weak self] in self?.fileChanged() }
        file.onMarksChange = { [weak self] in self?.marksChanged(on: $0) }
        file.onTypingEnd = { [weak self] in self?.closeWriting() }
        file.onReplace = { [weak self] in self?.replaced($0, with: $1) }
        fileChanged()
    }

    /// The same file, somewhere else (Save As).
    func moved(to url: URL) { self.url = url }

    func stop() {
        finishLine()
        finishWriting()
        rememberPosition()
        remembering?.cancel()
        waiting?.cancel()
        file.onChange = nil
        file.onMarksChange = nil
        file.onTypingEnd = nil
        file.onReplace = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        pdfView.stop()
        model?.find.pdfGone()
        model?.annotate.pagesGone()
    }

    private func fileChanged() {
        waiting?.cancel()
        waiting = nil
        switch file.state {
        case .reading(let pages):
            // (Most are read before anyone could see that they are.)
            guard let pages else { break }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.show(ViewerMessage(symbol: FileIcon.pdf.symbol, title: "Opening…",
                                             detail: "This PDF has \(pages.formatted()) pages.").hosted())
                }
            }
            waiting = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        case .locked(let wrong):
            forget()
            if let password, root.message != nil {
                password.failed(wrong)
            } else {
                askForPassword()
            }
            onDetails?(["Password needed"])
        case .damaged:
            forget()
            show(ViewerMessage(symbol: "exclamationmark.triangle", title: "Kiri can’t show this PDF",
                               detail: "The file can’t be read. It may be damaged, or not all there yet.", url: url).hosted())
            onDetails?([])
        case .ready:
            showPages()
        }
    }

    /// The document that showed is gone.
    private func forget() {
        guard shown != nil else { return }
        shown = nil
        pdfView.document = nil
        overlays = [:]
        saidPage = nil
        selectedMark = nil
        model?.find.pdfGone()
        model?.annotate.pagesGone()
    }

    private func showPages() {
        guard let document = file.document, shown !== document else { return }
        let again = shown != nil
        shown = document
        selectedMark = nil
        model?.annotate.select(nil)
        overlays = [:]
        matches = []
        currentMatch = nil
        pinned = nil
        saidPage = nil
        let start = again ? place : file.place ?? url.flatMap(FilePositions.page(for:)) ?? PagePosition(page: 0)
        scrolling = true
        pdfView.document = document
        scrolling = false
        pdfView.pagesArrived()
        pdfView.setAccessibilityLabel("PDF, \(document.pageCount == 1 ? "1 page" : "\(document.pageCount.formatted()) pages")")
        show(nil)
        fitted = start.zoom == nil
        pending = start
        goToPending()
        pageChanged()
        model?.annotate.pagesShown(limit: file.limit)
        model?.find.pdfReplaced()
    }

    /// Puts `message` in the pages' place (nil brings them back). The
    /// keyboard follows, if it was here.
    private func show(_ message: NSView?) {
        let window = root.window
        let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: root) == true
        if message == nil || !(message is PasswordHost) { password = nil }
        root.show(message: message)
        if hadKeyboard { window?.makeFirstResponder(keyView) }
    }

    // MARK: Password

    private func askForPassword() {
        let model = PasswordModel { [weak self] in self?.file.unlock(with: $0) }
        password = model
        show(PasswordHost(model: model))
    }

    #if DEBUG || KIRI_SELFTEST
    var passwordForTests: PasswordModel? { password }
    /// How many links were clicked, and how many of the file's actions
    /// weren't run.
    private(set) var followedForTests = 0
    private(set) var refusedForTests = 0
    var pagesForTests: PagesView { pdfView }
    var overlaysForTests: [PageOverlay] { Array(overlays.values) }
    /// How many times text was typed on a page.
    var writtenForTests = 0
    #endif

    // MARK: Pages

    /// The pages can be read and searched.
    var isReady: Bool { shown != nil }
    var pageCount: Int { shown?.pageCount ?? 0 }

    /// The page in the middle of the panel (0-based), or the first and the
    /// last at either end.
    var currentPage: Int {
        guard let shown, let scroll = pdfView.scroll, let pages = pdfView.documentView else { return 0 }
        if let pinned { return pinned }
        let seen = scroll.contentView.bounds
        let limits = scrollLimits(scroll)
        if seen.minY <= limits.lowerBound + 1 { return 0 }
        if seen.minY >= limits.upperBound - 1 { return shown.pageCount - 1 }
        let inset = scroll.contentInsets, scale = pdfView.scaleFactor
        let middle = (seen.minY + inset.top / scale + seen.maxY - inset.bottom / scale) / 2
        return page(at: NSPoint(x: seen.midX, y: middle), in: pages)
    }

    private func page(at point: NSPoint, in pages: NSView) -> Int {
        guard let page = pdfView.page(for: pdfView.convert(point, from: pages), nearest: true) else { return 0 }
        return shown?.index(for: page) ?? 0
    }

    /// Says the page in the status bar when it is another one.
    private func pageChanged() {
        guard isReady, pending == nil else { return }
        let page = currentPage
        guard page != saidPage else { return }
        saidPage = page
        publishDetails()
    }

    /// "Page 3 of 12", "4 annotations".
    func publishDetails() {
        guard isReady, let page = saidPage else { return }
        onDetails?([MediaText.page(page + 1, of: pageCount)] + (file.annotationCount > 0 ? [MediaText.annotations(file.annotationCount)] : []))
    }

    /// Where page `index` is among the pages.
    private func frame(ofPage index: Int) -> NSRect? {
        guard let page = shown?.page(at: index), let pages = pdfView.documentView else { return nil }
        return pages.convert(pdfView.convert(page.bounds(for: pdfView.displayBox), from: page), from: pdfView)
    }

    /// Go to Page: its top at the top of the panel.
    func go(toPage index: Int) {
        go(toPage: min(max(0, index), max(0, pageCount - 1)), y: nil)
    }

    /// `y` is from the page's top.
    private func go(toPage index: Int, y: CGFloat?) {
        guard let frame = frame(ofPage: index), let scroll = pdfView.scroll else { return }
        let gap = 8 / pdfView.scaleFactor
        let top = frame.minY + max(0, y ?? 0) - gap - scroll.contentInsets.top / pdfView.scaleFactor
        scrollTo(NSPoint(x: scroll.contentView.bounds.minX, y: top))
        pinned = index
        pageChanged()
    }

    /// A link inside the file.
    fileprivate func go(to destination: PDFDestination) {
        guard let page = destination.page, let index = shown?.index(for: page), index != NSNotFound else { return }
        let point = destination.point
        let unspecified = CGFloat(kPDFDestinationUnspecifiedValue)
        guard point.y != unspecified, let pages = pdfView.documentView, let frame = frame(ofPage: index) else {
            go(toPage: index, y: nil)
            return
        }
        // (A turned page: its own top left corner is another side of what shows.)
        let x = point.x == unspecified ? page.bounds(for: pdfView.displayBox).minX : point.x
        let there = pages.convert(pdfView.convert(NSPoint(x: x, y: point.y), from: page), from: pdfView)
        go(toPage: index, y: min(frame.height, there.y - frame.minY))
    }

    /// Where it is, for coming back to it.
    var position: PagePosition { pending ?? place }

    /// `closingBar`: from before a bar opened over the top that is about to
    /// close, so its room isn't kept.
    func go(to position: PagePosition, closingBar: Bool = false) {
        guard isReady else { return }
        pending = position
        fitted = position.zoom == nil
        goToPending(closingBar: closingBar)
        pageChanged()
    }

    // MARK: Scrolling

    /// Room kept beside pages that fit, and above the status bar.
    private static let margin: CGFloat = 20
    private static let statusRoom: CGFloat = 48

    private var hasRoom: Bool {
        guard let scroll = pdfView.scroll else { return false }
        return scroll.contentView.frame.width > 4 * Self.margin && scroll.contentView.frame.height > 2 * Self.statusRoom
    }

    /// Goes where the file is to open, once the panel has a size (a tab
    /// that isn't laid out yet has none).
    private func goToPending(closingBar: Bool = false) {
        guard let pending, isReady, hasRoom, let scroll = pdfView.scroll else { return }
        self.pending = nil
        scroll.contentInsets = NSEdgeInsets(top: topRoom, left: 0, bottom: Self.statusRoom, right: 0)
        setScale(pending.zoom.map { CGFloat($0) } ?? fittingScale)
        goBack(to: pending, room: closingBar ? 0 : topRoom)
    }

    private func goBack(to wanted: PagePosition, room: CGFloat? = nil) {
        guard let scroll = pdfView.scroll else { return }
        pinned = nil
        let page = min(max(0, wanted.page), max(0, pageCount - 1))
        if wanted.isStart {
            scrollTo(NSPoint(x: 0, y: scrollLimits(scroll).lowerBound))
        } else if let frame = frame(ofPage: page) {
            // (Fewer pages than there were: the last one.)
            scrollTo(NSPoint(x: frame.minX + wanted.x,
                             y: frame.minY + (wanted.page > page ? 0 : wanted.y) - (room ?? topRoom) / pdfView.scaleFactor))
        }
    }

    /// Scrolls so `origin` is at the top left, as far as there is anything
    /// to scroll to.
    private func scrollTo(_ origin: NSPoint) {
        guard let scroll = pdfView.scroll, let pages = pdfView.documentView else { return }
        let clip = scroll.contentView
        let limits = scrollLimits(scroll)
        var rect = NSRect(origin: origin, size: clip.bounds.size)
        rect.origin.y = min(max(limits.lowerBound, origin.y), limits.upperBound)
        rect.origin.x = min(max(0, origin.x), max(0, pages.frame.width - rect.width))
        let to = clip.constrainBoundsRect(rect).origin
        scrolling = true
        if to != clip.bounds.origin {
            clip.scroll(to: to)
            scroll.reflectScrolledClipView(clip)
        }
        scrolling = false
        notePlace()
    }

    /// How far up and down it scrolls.
    private func scrollLimits(_ scroll: NSScrollView) -> ClosedRange<CGFloat> {
        let scale = pdfView.scaleFactor
        let top = -scroll.contentInsets.top / scale
        let height = pdfView.documentView?.frame.height ?? 0
        return top...max(top, height + scroll.contentInsets.bottom / scale - scroll.contentView.bounds.height)
    }

    /// It scrolled: by the person, or because Kiri did.
    fileprivate func scrolled() {
        placeWriting()
        guard !scrolling, pending == nil, isReady, hasRoom else { return }
        pinned = nil
        notePlace()
        pageChanged()
    }

    private func notePlace() {
        guard isReady, let scroll = pdfView.scroll, let pages = pdfView.documentView else { return }
        let seen = scroll.contentView.bounds
        let top = seen.minY + scroll.contentInsets.top / pdfView.scaleFactor
        let index = page(at: NSPoint(x: seen.midX, y: top + 1), in: pages)
        guard let frame = frame(ofPage: index) else { return }
        place = PagePosition(page: index, x: fitted ? 0 : seen.minX - frame.minX, y: top - frame.minY,
                             zoom: fitted ? nil : pdfView.scaleFactor)
        file.place = place
        guard remembering == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.remembering = nil
                self?.rememberPosition()
            }
        }
        remembering = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Notes where the file is, for the next time it opens.
    func rememberPosition() {
        guard isReady, pending == nil, let url else { return }
        FilePositions.set(place, for: url)
    }

    /// The panel changed size: the width fits again, at the same place.
    fileprivate func panelResized() {
        guard isReady else { return }
        defer { placeWriting() }
        if pending != nil {
            goToPending()
            pageChanged()
            return
        }
        guard hasRoom else { return }
        let keep = place, page = pinned
        if fitted { setScale(fittingScale) }
        goBack(to: keep)
        pinned = page
        pageChanged()
    }

    /// A bar opened over the top, or closed.
    func setTopObstruction(_ height: CGFloat) {
        guard topRoom != height else { return }
        topRoom = height
        defer { placeWriting() }
        guard isReady, pending == nil, let scroll = pdfView.scroll else { return }
        // What shows stays put; the head of the file comes out from under it.
        let page = pinned
        let origin = scroll.contentView.bounds.origin
        let atTop = origin.y <= scrollLimits(scroll).lowerBound + 1
        scrolling = true
        scroll.contentInsets.top = height
        scrolling = false
        scrollTo(atTop ? NSPoint(x: origin.x, y: -height / pdfView.scaleFactor) : origin)
        pinned = page
        pageChanged()
    }

    // MARK: Zoom

    private static let steps: [CGFloat] = [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8, 10]
    /// A narrow page in a wide window isn't blown up without end.
    private static let widest: CGFloat = 4

    /// The widest page as wide as the panel, with a little paper beside it.
    private var fittingScale: CGFloat {
        guard let scroll = pdfView.scroll, let pages = pdfView.documentView else { return 1 }
        let margins = pdfView.pageBreakMargins
        let width = pages.frame.width - margins.left - margins.right
        guard width > 0 else { return 1 }
        return min(Self.widest, max(Self.steps[0], (scroll.contentView.frame.width - 2 * Self.margin) / width))
    }

    var scale: CGFloat { pdfView.scaleFactor }

    private func setScale(_ scale: CGFloat) {
        guard abs(pdfView.scaleFactor - scale) > 0.0001 else { return }
        scrolling = true
        pdfView.scaleFactor = scale
        scrolling = false
        for overlay in overlays.values { overlay.show(at: scale) }
        placeWriting()
    }

    /// Zooms to `scale` with `point` (among the pages) staying where it is.
    private func zoom(to scale: CGFloat, around point: NSPoint) {
        guard let scroll = pdfView.scroll else { return }
        let before = scroll.contentView.bounds
        guard before.width > 0, before.height > 0 else { return }
        let across = (point.x - before.minX) / before.width, down = (point.y - before.minY) / before.height
        fitted = false
        let page = pinned
        setScale(scale)
        let now = scroll.contentView.bounds.size
        scrollTo(NSPoint(x: point.x - across * now.width, y: point.y - down * now.height))
        pinned = page
        pageChanged()
    }

    func zoomGesture(_ event: NSEvent) -> Bool? {
        guard isReady, pending == nil, !ZoomGestures.isMomentum(event), let pages = pdfView.documentView else { return true }
        let now = pdfView.scaleFactor
        let to = min(pdfView.maxScaleFactor, max(pdfView.minScaleFactor, now * (1 + ZoomGestures.magnification(event))))
        guard abs(to - now) > 0.0001 else { return true }
        zoom(to: to, around: pages.convert(event.locationInWindow, from: nil))
        return true
    }

    func zoom(_ step: MediaZoom) -> Bool {
        guard isReady, pending == nil, let scroll = pdfView.scroll else { return true }
        let now = pdfView.scaleFactor
        let to: CGFloat
        switch step {
        case .bigger: to = Self.steps.first { $0 > now * 1.01 } ?? now
        case .smaller: to = Self.steps.last { $0 < now / 1.01 } ?? now
        case .actualSize:
            // At the actual size already: back to the width.
            if abs(now - 1) < 0.001, !fitted {
                fitWidth()
                return true
            }
            to = 1
        }
        let seen = scroll.contentView.bounds
        zoom(to: to, around: NSPoint(x: seen.midX, y: seen.midY))
        return true
    }

    /// A double-click beside the text: as wide as the panel, at the same place.
    @objc func fitWidth() {
        guard isReady, pending == nil, !fitted else { return }
        let page = pinned
        fitted = true
        setScale(fittingScale)
        goBack(to: PagePosition(page: place.page, y: place.y))
        pinned = page
        pageChanged()
    }

    @objc fileprivate func showActualSize() { if abs(pdfView.scaleFactor - 1) > 0.001 || fitted { _ = zoom(.actualSize) } }

    // MARK: Text

    /// The text may be copied, and there is some selected.
    var canCopy: Bool { file.allowsCopying && pdfView.currentSelection?.string?.isEmpty == false }

    /// The selection as a place in the file's text (`PageOffset`); without
    /// one, an empty range at the start of the page that shows.
    var selectedRange: Range<Int> {
        guard let shown, let selection = pdfView.currentSelection, let first = selection.pages.first, let last = selection.pages.last,
              selection.numberOfTextRanges(on: first) > 0, selection.numberOfTextRanges(on: last) > 0 else {
            let start = PageOffset.pack(page: currentPage, offset: 0)
            return start..<start
        }
        let from = selection.range(at: 0, on: first)
        let to = selection.range(at: selection.numberOfTextRanges(on: last) - 1, on: last)
        let start = PageOffset.pack(page: shown.index(for: first), offset: from.location)
        return start..<max(start, PageOffset.pack(page: shown.index(for: last), offset: NSMaxRange(to)))
    }

    /// The selected text, for find; nil when the file doesn't let it out.
    var selectedText: String? { canCopy ? pdfView.currentSelection?.string : nil }

    private func selection(for range: Range<Int>) -> PDFSelection? {
        shown?.page(at: PageOffset.page(of: range.lowerBound))?
            .selection(for: NSRange(location: PageOffset.offset(of: range.lowerBound), length: range.count))
    }

    /// Selects a match.
    func select(_ range: Range<Int>) { pdfView.setCurrentSelection(selection(for: range), animate: false) }

    /// ⌘J.
    func showSelection() {
        guard let selection = pdfView.currentSelection, let page = selection.pages.first else { return }
        reveal(selection.bounds(for: page), on: page)
    }

    /// Brings a match into sight, clear of what floats over the pages. One
    /// that is in sight stays put.
    func reveal(_ range: Range<Int>) {
        guard let selection = selection(for: range), let page = selection.pages.first else { return }
        reveal(selection.bounds(for: page), on: page)
    }

    func reveal(_ rect: NSRect, on page: PDFPage) {
        guard let scroll = pdfView.scroll, let pages = pdfView.documentView else { return }
        let target = pages.convert(pdfView.convert(rect, from: page), from: pdfView)
        let scale = pdfView.scaleFactor, inset = scroll.contentInsets
        var seen = scroll.contentView.bounds
        var origin = seen.origin
        seen.origin.y += inset.top / scale
        seen.size.height -= (inset.top + inset.bottom) / scale
        let air = 12 / scale
        if target.minY < seen.minY + air || target.maxY > seen.maxY - air {
            origin.y += target.midY - seen.midY
        }
        if target.minX < seen.minX + air || target.maxX > seen.maxX - air { origin.x += target.midX - seen.midX }
        guard origin != scroll.contentView.bounds.origin else { return }
        scrollTo(origin)
        pinned = nil
        pageChanged()
    }

    /// The matches to mark, in order, and the one find is on.
    func show(matches: [Range<Int>], current: Range<Int>?) {
        self.matches = matches
        currentMatch = current
        for overlay in overlays.values { mark(overlay) }
    }

    /// The most matches marked on one page.
    private static let marksPerPage = 2000

    private func mark(_ overlay: PageOverlay) {
        guard let shown else { return }
        let page = shown.index(for: overlay.page)
        guard page != NSNotFound else { return }
        let end = PageOffset.pack(page: page + 1, offset: 0)
        var i = TextSearch.index(startingAtOrAfter: PageOffset.pack(page: page, offset: 0), in: matches) ?? matches.count
        var rects: [NSRect] = [], current: [NSRect] = []
        while i < matches.count, matches[i].lowerBound < end, rects.count < Self.marksPerPage {
            let lines = selection(for: matches[i])?.selectionsByLine().map { $0.bounds(for: overlay.page) } ?? []
            if matches[i] == currentMatch { current = lines } else { rects += lines }
            i += 1
        }
        overlay.mark(rects, current: current)
    }
}

// MARK: Links

extension PDFViewer: PDFViewDelegate {
    /// What a link does. Going somewhere in this file is all it does by
    /// itself; an address outside it goes through `DocumentLink`, which
    /// asks before anything opens but a web page. A PDF's other actions (it
    /// can start a program, run a script, send a form, print) are never run.
    fileprivate func follow(_ action: PDFAction) {
        #if DEBUG || KIRI_SELFTEST
        followedForTests += 1
        #endif
        switch action {
        case let action as PDFActionGoTo:
            go(to: action.destination)
        case let action as PDFActionURL where action.type == "URI":
            if let url = action.url { open(url) } else { NSSound.beep() }
        case let action as PDFActionRemoteGoTo:
            open(action.url)
        case let action as PDFActionNamed:
            switch action.name {
            case .nextPage: go(toPage: currentPage + 1)
            case .previousPage: go(toPage: currentPage - 1)
            case .firstPage: go(toPage: 0)
            case .lastPage: go(toPage: pageCount - 1)
            default: refuse()
            }
        default:
            refuse()
        }
    }

    private func refuse() {
        #if DEBUG || KIRI_SELFTEST
        refusedForTests += 1
        if DocumentLink.openedForTests != nil { return }
        #endif
        NSSound.beep()
    }

    /// An address without a scheme is a file beside this one, or a web
    /// page someone wrote without its "https://".
    private func open(_ link: URL) {
        var target = link
        if link.scheme == nil {
            let text = link.relativeString
            if text.lowercased().hasPrefix("www."), let web = URL(string: "https://" + text) {
                target = web
            } else if let folder = url?.deletingLastPathComponent() {
                target = folder.appendingPathComponent(text.removingPercentEncoding ?? text)
            }
        }
        DocumentLink.open(target, from: root.window, asksForFiles: true)
    }

    // What PDFKit asks of its delegate for the same things, from wherever
    // it gets to them without `perform` (VoiceOver pressing a link).
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) { open(url) }
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) { open(action.url) }
    func pdfViewPerformPrint(_ sender: PDFView) { refuse() }
    func pdfViewPerformFind(_ sender: PDFView) { model?.find.perform(.show) }
    func pdfViewPerformGo(toPage sender: PDFView) { model?.goToLine.open() }
}

// MARK: Overlays

extension PDFViewer: PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> NSView? {
        let key = ObjectIdentifier(page)
        if let known = overlays[key] { return known }
        let overlay = PageOverlay(page: page)
        overlay.show(at: pdfView.scaleFactor)
        overlays[key] = overlay
        mark(overlay)
        if boxText != nil, let typing = file.typing, typing.mark.page === page { overlay.leaveOut(typing.shown.annotation) }
        if let selectedMark, selectedMark.page === page { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.refreshSelection() } } }
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: NSView, for page: PDFPage) {
        overlays[ObjectIdentifier(page)] = nil
    }

    var overlaysShown: [PageOverlay] { Array(overlays.values) }

    /// What is drawn over a page near what shows.
    func overlay(of page: PDFPage) -> PageOverlay? { overlays[ObjectIdentifier(page)] }

    /// The colors changed (another theme).
    fileprivate func appearanceChanged() {
        for overlay in overlays.values { overlay.updateColors() }
    }
}

/// PDFKit's view of the pages, kept to showing them.
final class PagesView: PDFView, NSMenuItemValidation {
    weak var viewer: PDFViewer?
    weak var model: EditorModel?
    private var scrollObserver: NSObjectProtocol?

    /// The scroll view PDFKit keeps the pages in.
    var scroll: NSScrollView? { documentView?.enclosingScrollView }

    /// A document was given: PDFKit made its views.
    func pagesArrived() {
        // A file dropped here opens, as anywhere on the window: PDFKit
        // would show it in this one's place.
        unregisterDraggedTypes()
        updateAppearance()
        guard let scroll else { return }
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewer?.scrolled() }
        }
    }

    func stop() {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size != frame.size
        // (PDFKit's own idea of where to be then isn't the person's.)
        viewer?.scrolling = true
        super.setFrameSize(size)
        if changed { layoutSubtreeIfNeeded() }
        viewer?.scrolling = false
        if changed { viewer?.panelResized() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unregisterDraggedTypes()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
        viewer?.appearanceChanged()
    }

    /// The pages stay white in a dark theme, so what PDFKit draws on them
    /// (the selection) is for a light one; the scrollers are on the paper.
    private func updateAppearance() {
        documentView?.appearance = NSAppearance(named: .aqua)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        scroll?.scrollerKnobStyle = dark ? .light : .dark
    }

    // MARK: Clicks

    /// Clicks on the pages are this view's own: it knows where they may go.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let hit, let text = viewer?.boxText, hit.isDescendant(of: text) { return hit }
        if let hit, let documentView, hit.isDescendant(of: documentView) { return self }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        if viewer?.takeMouse(event) == true { return }
        window?.makeFirstResponder(self)
        let area = areaOfInterest(for: convert(event.locationInWindow, from: nil))
        // Forms show, and aren't filled in.
        if !area.isDisjoint(with: [.controlArea, .textFieldArea]) { return }
        if event.clickCount == 2, area.isDisjoint(with: [.textArea, .linkArea, .iconArea, .popupArea]),
           viewer?.annotation(at: event.locationInWindow) == nil {
            viewer?.fitWidth()
            return
        }
        pressed = event.locationInWindow
        super.mouseDown(with: event)
        // (Over text PDFKit follows the mouse itself, until it is let go.)
        if NSEvent.pressedMouseButtons & 1 == 0 { letGo() }
    }

    /// Where the mouse went down on the pages, until it is let go.
    private var pressed: NSPoint?

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        letGo()
    }

    private func letGo() {
        guard let point = pressed else { return }
        pressed = nil
        viewer?.clicked(at: point)
    }

    override func setCursorFor(_ area: PDFAreaOfInterest) {
        if let window, let cursor = viewer?.cursor(at: window.mouseLocationOutsideOfEventStream) { cursor.set() } else { super.setCursorFor(area) }
    }

    override func perform(_ action: PDFAction) { viewer?.follow(action) }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard viewer?.isReady == true else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "").target = self
        viewer?.addItems(to: menu, at: event.locationInWindow)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Actual Size", action: #selector(PDFViewer.showActualSize), keyEquivalent: "").target = viewer
        menu.addItem(withTitle: "Fit Width", action: #selector(PDFViewer.fitWidth), keyEquivalent: "").target = viewer
        return menu
    }

    // MARK: Copying

    #if DEBUG || KIRI_SELFTEST
    /// A self-test's own pasteboard: the person's stays as it is.
    static var pasteboardForTests: NSPasteboard?
    #endif

    override func copy(_ sender: Any?) {
        guard viewer?.canCopy == true, let selection = currentSelection else {
            NSSound.beep()
            return
        }
        #if DEBUG || KIRI_SELFTEST
        let board = Self.pasteboardForTests ?? .general
        #else
        let board = NSPasteboard.general
        #endif
        board.clearContents()
        write(selection, to: board, types: [.string, .rtf])
    }

    @discardableResult
    private func write(_ selection: PDFSelection, to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let text = selection.string else { return false }
        let rich = types.contains(.rtf) ? selection.attributedString.flatMap { $0.rtf(from: NSRange(location: 0, length: $0.length)) } : nil
        board.addTypes([.string] + (rich == nil ? [] : [.rtf]), owner: nil)
        if let rich { board.setData(rich, forType: .rtf) }
        return board.setString(text, forType: .string)
    }

    // Services take the text only where Copy does.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard viewer?.canCopy == true else { return nil }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): viewer?.canCopy == true
        case #selector(delete(_:)): viewer?.selectedMark != nil
        default: viewer?.isReady == true
        }
    }

    /// Edit ▸ Delete.
    @objc func delete(_ sender: Any?) { viewer?.deleteSelected() }

    /// The document's: what is done to a page is undone with it.
    override var undoManager: UndoManager? { viewer?.file.owner?.undoManager ?? super.undoManager }

    // MARK: VoiceOver

    override func accessibilityChildren() -> [Any]? { (super.accessibilityChildren() ?? []) + (viewer?.spokenMarks ?? []) }

    // MARK: Keys

    // Find is Kiri's own bar, as in the editor (`KiriTextView`).
    @objc func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    override func performTextFinderAction(_ sender: Any?) {
        guard let find = model?.find, let tag = (sender as? NSValidatedUserInterfaceItem)?.tag,
              let action = NSTextFinder.Action(rawValue: tag) else { return }
        switch action {
        case .showFindInterface: find.perform(.show)
        case .nextMatch: find.perform(.next)
        case .previousMatch: find.perform(.previous)
        case .setSearchString: find.perform(.useSelection)
        case .hideFindInterface: find.perform(.close)
        default: NSSound.beep()
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        // Escape; Delete and Forward Delete.
        case 53: cancelOperation(nil)
        // Return.
        case 36, 76: if let viewer, let mark = viewer.selectedMark, viewer.open(mark) { return } else { super.keyDown(with: event) }
        // The arrows: left, right, down, up.
        case 123...126:
            let far = event.modifierFlags.contains(.shift) ? PDFViewer.largeStep : PDFViewer.step
            let to = [123: CGVector(dx: -far, dy: 0), 124: CGVector(dx: far, dy: 0), 125: CGVector(dx: 0, dy: -far)][event.keyCode] ?? CGVector(dx: 0, dy: far)
            let plain = event.modifierFlags.isDisjoint(with: [.command, .option, .control])
            if !plain || viewer?.nudge(x: to.dx, y: to.dy) != true { super.keyDown(with: event) }
        case 51, 117: if viewer?.selectedMark != nil { viewer?.deleteSelected() } else { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        guard let model else { return }
        if model.find.isOpen {
            model.find.close()
        } else if model.palette.isOpen {
            model.palette.cancel()
        } else if model.goToLine.isOpen {
            model.goToLine.cancel()
        } else if viewer?.isWriting == true {
            viewer?.finishWriting(focusPages: true)
        } else if viewer?.selectedMark != nil {
            viewer?.deselectAnnotation()
        } else if model.annotate.isOpen {
            model.annotate.close()
        } else if WhatsNew.shared.shows(in: model) {
            WhatsNew.shared.close()
        }
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took {
            model?.find.editorFocusChanged(hasFocus: true)
            model?.palette.editorTookKeyboard()
        }
        return took
    }

    override func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave { model?.find.editorFocusChanged(hasFocus: false) }
        return gave
    }

    override func smartMagnify(with event: NSEvent) {
        guard let viewer else { return }
        if viewer.fitted { viewer.showActualSize() } else { viewer.fitWidth() }
    }
}
