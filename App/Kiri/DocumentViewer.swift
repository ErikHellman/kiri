import AppKit
import KiriKit
import SwiftUI
import WebKit

/// A Word, Excel, PowerPoint, Pages, Numbers or Keynote document
/// (`MediaKind.document`), drawn by macOS Quick Look (`QLPreviewView`), as
/// Finder's preview draws it. Read-only.
///
/// - Nothing is made at launch: `QuickLookView` loads Quick Look and makes
///   the view when the first document shows, and a document in a tab that
///   has not shown yet is not read. Other processes of macOS read the file and draw most of it.
/// - Quick Look has no way to say that it failed: it shows the file's icon.
///   So `DocumentCheck` looks first for what is known to fail, off the main
///   thread, and the viewer then says so.
/// - Quick Look shows its own progress for a slow file, and asks for the
///   password of a protected one. Kiri never sees the password.
final class DocumentViewer: MediaContent {
    let format: DocumentFormat
    private let root: DocumentPreviewHost
    private var url: URL?
    /// The preview, once the file has shown.
    private var preview: QuickLookView?
    /// Opens the links of the page inside.
    private let links = DocumentLinks()
    /// Waits for the web view of a file that begins to show.
    private var listening: Task<Void, Never>?
    /// The load going on; a new one, or `stop`, ends it.
    private var loading: Task<Void, Never>?
    private var stopped = false
    var onDetails: (([String]) -> Void)?
    /// Called with what Quick Look leaves out of the file (nil for nothing).
    var onGaps: ((String?) -> Void)?
    private var looking: Task<Void, Never>?

    /// When the last document began to show, in any tab.
    private static var lastShown: ContinuousClock.Instant?
    /// Documents that follow each other faster than this (clicks through a
    /// folder) wait this long, so that only the one that stays is drawn.
    private static let burst: Duration = .milliseconds(300)

    init(format: DocumentFormat) {
        self.format = format
        root = DocumentPreviewHost()
        root.onWindow = { [weak self] in self?.showIfNeeded() }
        root.shield.onPress = { [weak self] in self?.listenForLinks() }
    }

    var view: NSView { root }
    /// The page inside, to scroll with the keys, once there is one.
    var keyView: NSView { web ?? preview?.view ?? root }

    /// The file on disk is not what shows yet.
    private var needsShow = false

    func load(_ url: URL) {
        self.url = url
        needsShow = true
        showIfNeeded()
    }

    /// Shows the file, if its tab shows. (A tab in the back waits until it
    /// comes to the front.)
    private func showIfNeeded() {
        guard needsShow, !stopped, root.window != nil, let url else { return }
        needsShow = false
        loading?.cancel()
        let now = ContinuousClock.now
        let wait = preview == nil && Self.lastShown.map { now - $0 < Self.burst } == true
        Self.lastShown = now
        loading = Task { [weak self, format] in
            if wait { try? await Task.sleep(for: Self.burst) }
            guard !Task.isCancelled else { return }
            let check = await Self.check(url, format: format)
            guard !Task.isCancelled else { return }
            self?.show(url, check)
        }
    }

    /// (A file that can't be read is left to Quick Look.)
    @concurrent nonisolated private static func check(_ url: URL, format: DocumentFormat) async -> DocumentCheck {
        (try? DocumentCheck(of: url, format: format)) ?? DocumentCheck()
    }

    private func show(_ url: URL, _ check: DocumentCheck) {
        // Its tab went to the back meanwhile.
        guard root.window != nil else { needsShow = true; return }
        looking?.cancel()
        if let problem = check.problem {
            onGaps?(nil)
            closePreview()
            root.show(message: message(for: problem, url: url))
            return
        }
        lookForGaps(url)
        root.show(message: nil)
        root.shield.takesClicks = check.showsOwnPDF
        if let preview, preview.url == url {
            // It changed on disk. Slides stay at their place; Quick Look
            // shows any other document from its top.
            preview.refresh()
            return
        }
        #if DEBUG || KIRI_SELFTEST
        if preview == nil { Self.previewsMade += 1 }
        #endif
        guard let shown = preview ?? QuickLookView(frame: root.bounds) else {
            root.show(message: ViewerMessage(symbol: FileIcon.document(format.family).symbol, title: "Kiri can’t show this document",
                                             detail: "Quick Look isn’t available on this Mac.", url: url).hosted())
            return
        }
        preview = shown
        root.show(preview: shown.view)
        shown.show(url)
        listenAsItLoads()
    }

    /// Off the main thread, while Quick Look draws.
    private func lookForGaps(_ url: URL) {
        looking = Task { [weak self, format] in
            let gaps = await Self.gaps(url, format: format)
            guard !Task.isCancelled else { return }
            self?.onGaps?(gaps.notice)
        }
    }

    @concurrent nonisolated private static func gaps(_ url: URL, format: DocumentFormat) async -> DocumentGaps {
        DocumentGaps.of(url, format: format, isCancelled: { Task.isCancelled })
    }

    private func message(for problem: DocumentProblem, url: URL) -> NSView {
        let detail = switch problem {
        case .damaged: "It looks damaged, or it isn’t \(article) \(format.name) document."
        case .tooOld(let version): "It is from \(version), which macOS doesn’t show."
        }
        return ViewerMessage(symbol: FileIcon.document(format.family).symbol, title: "Kiri can’t show this document",
                             detail: detail, url: url).hosted()
    }

    private var article: String { format.name == "Excel" ? "an" : "a" }

    func stop() {
        stopped = true
        loading?.cancel()
        loading = nil
        looking?.cancel()
        closePreview()
    }

    private func listenForLinks() {
        if let web { links.listen(in: web) }
    }

    /// Quick Look says nothing when it adds its web view, or takes another
    /// one for the next file. It loads the page 50 to 200 ms later.
    private func listenAsItLoads() {
        listening?.cancel()
        listening = Task { [weak self] in
            var last: WKWebView?
            for _ in 0..<250 {
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled, let self else { return }
                guard let web, web !== last else { continue }
                last = web
                links.listen(in: web)
            }
        }
    }

    private func closePreview() {
        guard let preview else { return }
        listening?.cancel()
        links.stop()
        self.preview = nil
        root.show(preview: nil)
        // (After this the view can't be used again.)
        preview.close()
    }

    // MARK: Zoom

    /// Quick Look draws Word, Excel and most iWork documents in a web view,
    /// which zooms as any does. It has no zoom of its own to ask for: slides
    /// zoom with a pinch only.
    private var web: WKWebView? { (preview?.view).flatMap(Self.web(in:)) }

    private static func web(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for subview in view.subviews {
            if let web = web(in: subview) { return web }
        }
        return nil
    }

    private static let zoomRange: ClosedRange<CGFloat> = 0.5...4

    func zoom(_ step: MediaZoom) -> Bool {
        // (True without a web view too: the text size is not what is meant.)
        guard let web else { return true }
        let scale = switch step {
        case .bigger: web.magnification * 1.25
        case .smaller: web.magnification / 1.25
        case .actualSize: CGFloat(1)
        }
        magnify(web, to: scale, at: NSPoint(x: web.bounds.midX, y: web.bounds.midY))
        return true
    }

    func zoomGesture(_ event: NSEvent) -> Bool? {
        // Quick Look's views take a pinch themselves.
        guard event.type != .magnify, let web else { return false }
        guard !ZoomGestures.isMomentum(event) else { return true }
        magnify(web, to: web.magnification * (1 + ZoomGestures.magnification(event)), at: web.convert(event.locationInWindow, from: nil))
        return true
    }

    private func magnify(_ web: WKWebView, to scale: CGFloat, at point: NSPoint) {
        web.setMagnification(min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, scale)), centeredAt: point)
    }

    #if DEBUG || KIRI_SELFTEST
    /// How many previews this launch has made.
    static var previewsMade = 0
    var previewForTests: NSView? { preview?.view }
    var webForTests: WKWebView? { web }
    var messageForTests: NSView? { root.message }
    func pressForTests() { root.shield.onPress?() }
    #endif
}

/// Quick Look's `QLPreviewView`, reached by name. The app does not link
/// QuickLookUI, so that it has nothing to do with Kiri's launch: it loads
/// here, when the first document shows. All that is used of it is public.
private final class QuickLookView {
    let view: NSView
    private(set) var url: URL?

    init?(frame: NSRect) {
        let framework = Bundle(path: "/System/Library/Frameworks/QuickLookUI.framework")
        guard let made = NSClassFromString("QLPreviewView") ?? (framework?.load() == true ? NSClassFromString("QLPreviewView") : nil),
              let type = made as? NSView.Type else { return nil }
        view = type.init(frame: frame)
        // (A tab moves between windows: the viewer closes the view, not the window.)
        view.setValue(false, forKey: "shouldCloseWithWindow")
        view.setValue(false, forKey: "autostarts")
    }

    func show(_ url: URL) {
        self.url = url
        view.setValue(url as NSURL, forKey: "previewItem")
    }

    func refresh() { _ = view.perform(NSSelectorFromString("refreshPreviewItem")) }
    func close() { _ = view.perform(NSSelectorFromString("close")) }
}

/// Where the preview sits, with a shield over it, or a message instead.
final class DocumentPreviewHost: NSView {
    /// Called when the view comes into a window.
    var onWindow: (() -> Void)?
    let shield = DocumentShield()
    private var preview: NSView?
    private(set) var message: NSView?

    init() {
        super.init(frame: .zero)
        addSubview(shield)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onWindow?() }
    }

    override func layout() {
        super.layout()
        for view in [preview, shield, message] { view?.frame = bounds }
    }

    func show(preview new: NSView?) {
        guard preview !== new else { return }
        preview?.removeFromSuperview()
        preview = new
        if let new {
            new.frame = bounds
            addSubview(new, positioned: .below, relativeTo: shield)
        }
    }

    func show(message new: NSView?) {
        message?.removeFromSuperview()
        message = new
        if let new {
            new.frame = bounds
            addSubview(new)
        }
    }
}

/// Over a preview, to keep three things from it. Files dropped on a document
/// open in Kiri (the web view of Quick Look would take the drop). And the
/// PDF inside an old iWork file gets no clicks: another process shows it,
/// and Kiri can't check what a link in it would open. A press on a web view
/// goes through, and is told first (`DocumentLinks`). All else goes through.
final class DocumentShield: NSView {
    var takesClicks = false
    /// The mouse goes down on the preview, which hasn't got it yet.
    var onPress: (() -> Void)?

    init() {
        super.init(frame: .zero)
        registerForDraggedTypes(FileDrop.types)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let type = NSApp.currentEvent?.type else { return nil }
        guard takesClicks else {
            if type == .leftMouseDown { onPress?() }
            return nil
        }
        let clicks: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                                              .otherMouseDown, .otherMouseUp]
        return clicks.contains(type) ? super.hitTest(point) : nil
    }

    // Dropped files are the viewer's (`ViewerContainer`).
    private var container: ViewerContainer? { superview?.superview as? ViewerContainer }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { container?.draggingEntered(sender) ?? [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { container?.draggingUpdated(sender) ?? [] }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { container?.draggingExited(sender) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { container?.prepareForDragOperation(sender) ?? false }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { container?.performDragOperation(sender) ?? false }
}
