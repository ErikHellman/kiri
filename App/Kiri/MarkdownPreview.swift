import AppKit
import KiriKit
import KiriMarkdown
import KiriSyntax
import UniformTypeIdentifiers
import WebKit

/// A Markdown tab's preview: the file rendered (`MarkdownHTML`), its front
/// matter as a table and its Mermaid diagrams drawn, in the editor's place
/// on the paper (`TabEditorSlot`). View ▸ Markdown Preview (⌃⌘P) and the
/// Text / Preview switch in the top bar turn it on and off.
///
/// Made the first time a tab shows its preview, never at launch: the web
/// view, and Mermaid (only for a file with a diagram), load then. The page
/// is loaded once (`MarkdownPage.shell`); each rendering goes into it, so
/// the place, and Mermaid, stay. Switching keeps the place: the preview
/// opens at the block at the top of the text, and the text comes back at
/// the block at the top of the preview if it was scrolled.
///
/// Pictures and media from the internet, and files outside the document's
/// folder, load only once the person lets them (`PreviewExternalContent`,
/// Settings ▸ General ▸ Privacy): until then the page's policy and `PreviewFiles`
/// hold them back, and the tab shows a notice with Accept and Deny
/// (`DocumentTab.previewNotice`).
///
/// It also shows an SVG file's picture, the events of a calendar file
/// (`CalendarPage`) and a mail (`MailPage`), on the same page.
///
/// A pinch, or a scroll with ⌘ held, over a diagram (or an SVG's picture)
/// zooms it by itself (the page script's `zoomAt`); anywhere else on the
/// page it changes the text size, which the page follows.
final class MarkdownPreview: NSObject, TextPreview {
    let webView: PreviewWebView
    var view: NSView { webView }
    private weak var tab: DocumentTab?
    /// It shows a rendering: the slot can put it in the editor's place.
    private(set) var isReady = false
    /// The line of the block at the top of the preview.
    private(set) var topLine = 1
    /// `topLine` when the preview was last switched to: if it is still
    /// that, the text stays where it was.
    private(set) var enteredLine = 1

    private var baseURL: URL?
    /// The document's file (nil until it has one): its folder is what
    /// pictures load from without a question.
    private var file: URL?
    /// `MarkdownPage.folderPrefix` of that folder: asked once for each file,
    /// and not with each rendering, because a slow disk takes long to answer.
    private var inFolder: String?
    /// The document shown, and its place (`KiriDocument.place`): what the
    /// person's answer belongs to. A file on a host has no `file`.
    private weak var document: KiriDocument?
    private var place: URL?
    /// What the answer is kept by: the place, standardized if it is a file.
    /// (On a host, only the host knows where a ".." leads.)
    private var answerKey: URL?
    private let files = PreviewFiles()
    /// The page is loaded letting the web, and files outside the folder, in.
    private var loadsExternal = false
    /// What the page holds back: as its script counts it in the rendering,
    /// and as the page's policy and `PreviewFiles` say they refused.
    private var counted = PreviewHeldBack()
    private var refused = PreviewHeldBack()
    /// The answer for a document that has no place yet.
    private var untitledAnswer: Bool?
    private var shellLoaded = false
    /// Mermaid on its way into this page, or there (nil: no diagram yet).
    private var mermaidLoad: Task<Void, Never>?
    private var style: MarkdownPage.Style
    /// The text rendered (and as what), and its HTML.
    private var renderedText: String?
    private var renderedKind = TextPreviewKind.markdown
    private var html: String?
    private var hasMermaid = false
    /// Bumped by each `show`: an older rendering that finishes late is dropped.
    private var generation = 0
    /// What the next time the page is filled scrolls to (nil: keeps its place).
    private var pendingLine: Int?
    /// The page is on its way to a place of the text (`follow`), and the
    /// one to go to after that.
    private var isFollowing = false
    private var nextPlace: (place: ScrollPlace, lines: Int)?
    private var waiting: [() -> Void] = []
    /// Bumped by each double-click on a word: only the last one counts.
    private var clicks = 0

    init(tab: DocumentTab) {
        self.tab = tab
        style = MarkdownPage.Style()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(files, forURLScheme: MarkdownPage.scheme)
        // Nothing of it is kept on disk.
        config.websiteDataStore = .nonPersistent()
        // The file's own scripts never run; Kiri's run in a world of their own.
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let messages = MessageProxy()
        config.userContentController.add(messages, contentWorld: .defaultClient, name: "kiri")
        config.userContentController.addUserScript(WKUserScript(source: MarkdownPage.script, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: .defaultClient))
        webView = PreviewWebView(frame: .zero, configuration: config)
        super.init()
        messages.owner = self
        files.owner = self
        webView.navigationDelegate = self
        // The paper of the editor's panel shows through.
        webView.setValue(false, forKey: "drawsBackground")
        // (The boxes around code, notes and tables are on paper too.)
        webView.configuration.preferences.shouldPrintBackgrounds = true
        webView.underPageBackgroundColor = .clear
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.setAccessibilityLabel("Markdown preview")
        webView.onAppearanceChange = { [weak self] in self?.restyle() }
        webView.onZoomGesture = { [weak self] event in self?.zoomGesture(event) }
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .honeyThemeDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .honeyTypefaceDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: UserDefaults.didChangeNotification, object: nil)
    }

    @objc private func themeChanged() { restyle() }

    /// Renders `text` (the text of `file`, whose folder images resolve
    /// against and load from) and calls `ready` once the page shows it,
    /// scrolled to the block at `line` (1-based) if given. An SVG file's
    /// text shows as its picture (`MarkdownPage.svgHTML`).
    func show(text: String, file: URL?, line: Int?, ready: (() -> Void)? = nil) {
        let kind = tab?.isSVG == true ? .svg : tab?.previewKind ?? .markdown
        webView.setAccessibilityLabel(kind.title)
        generation += 1
        let generation = generation
        if let ready { waiting.append(ready) }
        pendingLine = line
        style = currentStyle()
        let folder = file?.deletingLastPathComponent()
        if file != self.file {
            self.file = file
            inFolder = MarkdownPage.folderPrefix(folder)
        }
        if tab?.document !== document || tab?.document.place != place {
            // Another document: its own answer, and nothing held back yet.
            // The rendering of the one before goes, so that it never shows
            // on a page loaded with this one's answer.
            document = tab?.document
            place = document?.place
            answerKey = place?.isFileURL == true ? document?.standardPlace : place
            html = nil
            untitledAnswer = nil
            counted = PreviewHeldBack()
            refused = PreviewHeldBack()
        }
        let base = MarkdownPage.baseURL(folderPrefix: inFolder)
        let loads = Self.policy.loads(answer: answer)
        if base != baseURL || loads != loadsExternal {
            baseURL = base
            loadsExternal = loads
            files.folder = folder
            files.allowsOutside = loads
            loadShell()
        }
        tellNotice()
        guard text != renderedText || kind != renderedKind || html == nil else {
            fill()
            return
        }
        if kind == .svg {
            rendered(html: MarkdownPage.svgHTML(text), hasMermaid: false, of: text, as: kind, generation: generation)
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let html: String, hasMermaid: Bool
            switch kind {
            case .calendar: (html, hasMermaid) = (CalendarPage.html(text), false)
            case .mail: (html, hasMermaid) = (MailPage.html(text), false)
            case .markdown, .html, .svg, .table, .richText:
                let rendering = MarkdownHTML.render(text, highlight: MarkdownPreview.highlight)
                (html, hasMermaid) = (rendering.html, rendering.hasMermaid)
            }
            await self?.rendered(html: html, hasMermaid: hasMermaid, of: text, as: kind, generation: generation)
        }
    }

    private func rendered(html: String, hasMermaid: Bool, of text: String, as kind: TextPreviewKind, generation: Int) {
        guard generation == self.generation else { return }
        renderedText = text
        renderedKind = kind
        self.html = html
        if hasMermaid, !self.hasMermaid { Telemetry.track("markdown_mermaid") }
        self.hasMermaid = hasMermaid
        fill()
    }

    /// The editor's text size or font, or the window's appearance, may
    /// have changed: the page follows.
    func restyle() {
        let new = currentStyle()
        guard new != style else { return }
        style = new
        guard shellLoaded, html != nil else { return }
        call("return await kiriPreview.show(null, style, null)", ["style": style.css])
    }

    // MARK: The page

    private func loadShell() {
        shellLoaded = false
        tab?.scrollSync.pageStarts()
        forgetMermaid()
        refused = PreviewHeldBack()
        webView.loadHTMLString(MarkdownPage.shell(style: style, allowsRemote: loadsExternal), baseURL: baseURL)
    }

    /// Puts the latest rendering in the page, once both are there.
    private func fill() {
        guard shellLoaded, let html else { return }
        let line = pendingLine
        pendingLine = nil
        call("return await kiriPreview.show(html, style, line, inFolder)",
             ["html": html, "style": style.css, "line": line.map { $0 as Any } ?? NSNull(),
              "inFolder": inFolder.map { $0 as Any } ?? NSNull()], scrolled: line != nil)
    }

    /// Runs `body` in Kiri's world of the page; a `{top, waiting, remote,
    /// outside}` result says where the page is, whether its diagrams wait
    /// for Mermaid, and how many pictures and media come from the web and
    /// from outside the document's folder.
    private func call(_ body: String, _ arguments: [String: Any], scrolled: Bool = false) {
        let generation = generation
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                let answer = (try? result.get()) as? [String: Any]
                if let top = answer?["top"] as? Int {
                    self.topLine = top
                    if scrolled { self.enteredLine = top }
                }
                if let remote = answer?["remote"] as? Int, let outside = answer?["outside"] as? Int {
                    self.counted = PreviewHeldBack(remote: remote > 0, outside: outside > 0)
                    self.tellNotice()
                }
                guard generation == self.generation else { return }
                if !self.isReady || !self.waiting.isEmpty {
                    self.isReady = true
                    let waiting = self.waiting
                    self.waiting = []
                    for ready in waiting { ready() }
                }
                if answer?["waiting"] as? Bool == true { self.loadMermaid() }
                self.tab?.scrollSync.pageChanged(filled: true)
            }
        }
    }

    /// Scrolls the page to where the text beside it is (`ScrollSync`), a
    /// text of `lines` lines. While the page is on its way, only the latest
    /// place waits.
    func follow(_ place: ScrollPlace, lines: Int) {
        guard shellLoaded, html != nil else { return }
        guard !isFollowing else { nextPlace = (place, lines); return }
        isFollowing = true
        webView.callAsyncJavaScript("kiriPreview.follow(line, rest, lines)",
                                    arguments: ["line": place.line, "rest": place.rest, "lines": lines],
                                    in: nil, in: .defaultClient) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isFollowing = false
                guard let next = self.nextPlace else { return }
                self.nextPlace = nil
                self.follow(next.place, lines: next.lines)
            }
        }
    }

    /// Mermaid, into the page's Kiri world, then the diagrams drawn.
    private func loadMermaid() {
        guard mermaidLoad == nil else { return }
        mermaidLoad = Task { [weak self] in
            let source = await Self.mermaidSource.value
            guard !Task.isCancelled, let self, let source else { return }
            webView.evaluateJavaScript(source, in: nil, in: .defaultClient) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.shellLoaded else { return }
                    self.call("return await kiriPreview.redraw(null)", [:])
                }
            }
        }
    }

    /// Another page: it has no Mermaid, and gets none that was for the page
    /// before it.
    private func forgetMermaid() {
        mermaidLoad?.cancel()
        mermaidLoad = nil
    }

    /// DOMPurify, then Mermaid's script (5 MB), read the first time a file
    /// has a diagram; the page script cleans each drawing with DOMPurify.
    /// Read off the main thread: the disk can take seconds.
    /// (`;true`: its value, Mermaid itself, can't come back to the app.)
    private static let mermaidSource = Task.detached(priority: .userInitiated) { readMermaid() }

    private nonisolated static func readMermaid() -> String? {
        let read = { (url: URL?) in url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
        guard let purify = read(MarkdownPage.purifyURL), let mermaid = read(MarkdownPage.mermaidURL) else { return nil }
        return purify + "\n;\n" + mermaid + "\n;true"
    }

    private func currentStyle() -> MarkdownPage.Style {
        .current(tab?.window?.effectiveAppearance ?? webView.effectiveAppearance, width: Self.width)
    }

    /// The setting (Settings ▸ Editor ▸ Preview width).
    private static var width: PreviewWidth {
        #if DEBUG || KIRI_SELFTEST
        if let width = widthForTests { return width }
        #endif
        return PreviewWidth(saved: UserDefaults.standard.string(forKey: Prefs.previewWidthKey))
    }

    /// Code blocks colored as the editor colors them: Tree-sitter where
    /// Kiri has the grammar, the small lexer for the rest.
    nonisolated static let highlight: CodeHighlighter = { code, language in
        guard language != .plainText else { return nil }
        if SyntaxGrammar.supportedIDs.contains(language.id), let grammar = SyntaxGrammar.forLanguage(id: language.id),
           let parser = SyntaxParser(grammar: grammar), let snapshot = parser.parse(code as NSString) {
            return snapshot.spans(in: 0..<(code as NSString).length)
        }
        return FallbackHighlighter.spans(in: code, language: language)
    }

    // MARK: Printing

    /// Before the page prints: the diagrams of a dark theme are drawn in
    /// light colors too, and the wide tables are found, for the paper only.
    func startPrinting() async {
        guard shellLoaded else { return }
        _ = try? await webView.callAsyncJavaScript("return await kiriPreview.startPrinting()", arguments: [:], in: nil, contentWorld: .defaultClient)
    }

    func endPrinting() {
        guard shellLoaded else { return }
        webView.callAsyncJavaScript("kiriPreview.endPrinting()", arguments: [:], in: nil, in: .defaultClient) { _ in }
    }

    // MARK: Zoom

    /// A pinch or a ⌘-scroll over the page: the page script zooms the
    /// diagram under the pointer, or, when there is none, says so and the
    /// text size changes.
    fileprivate func zoomGesture(_ event: NSEvent) {
        let pinch = event.type == .magnify
        if ZoomGestures.isMomentum(event) { return }
        let phase = event.phase
        let began = pinch ? phase.contains(.began) || phase.contains(.mayBegin) : phase.contains(.began) || phase == []
        let amount = ZoomGestures.magnification(event)
        // (Only a scroll has scrolling deltas: AppKit throws on a pinch's.)
        let scroll = ZoomGestures.scrollAmount(event)
        let precise = !pinch && event.hasPreciseScrollingDeltas
        let textZoom = {
            if pinch { TextZoom.pinch(amount, phase: phase) } else { TextZoom.scroll(scroll, precise: precise, phase: phase) }
        }
        guard shellLoaded, html != nil else { return textZoom() }
        let point = webView.convert(event.locationInWindow, from: nil)
        let y = webView.isFlipped ? point.y : webView.bounds.height - point.y
        webView.callAsyncJavaScript("return kiriPreview.zoomAt(x, y, amount, began)",
                                    arguments: ["x": Double(point.x), "y": Double(y), "amount": Double(amount), "began": began],
                                    in: nil, in: .defaultClient) { result in
            MainActor.assumeIsolated {
                let answer = (try? result.get()) as? [String: Any]
                if answer?["figure"] as? Bool != true { textZoom() }
            }
        }
    }

    /// View ▸ Bigger Text (1), Smaller Text (-1) and Actual Size (0) for
    /// an SVG file's picture.
    func zoomPicture(_ step: MediaZoom) {
        let number: Int = switch step {
        case .bigger: 1
        case .smaller: -1
        case .actualSize: 0
        }
        guard shellLoaded else { return }
        webView.callAsyncJavaScript("return kiriPreview.zoomPicture(step)", arguments: ["step": number], in: nil,
                                    in: .defaultClient) { _ in }
    }

    // MARK: Pictures and media from elsewhere

    /// The setting (Settings ▸ General ▸ Privacy).
    static var policy: PreviewExternalContent {
        #if DEBUG || KIRI_SELFTEST
        if let policy = policyForTests { return policy }
        #endif
        return PreviewExternalContent(saved: UserDefaults.standard.string(forKey: Prefs.previewExternalKey))
    }

    /// What the person answered on the notice, by the document's place:
    /// kept until Kiri quits, so the same file doesn't ask in every tab.
    private static var answers: [URL: Bool] = [:]

    private var answer: Bool? {
        get {
            guard let answerKey else { return untitledAnswer }
            return Self.answers[answerKey]
        }
        set {
            guard let answerKey else { untitledAnswer = newValue; return }
            Self.answers[answerKey] = newValue
        }
    }

    /// The notice's Accept (the page loads again, with what it held back)
    /// or Deny (the notice goes, and nothing loads), for this document.
    func answerExternal(accept: Bool) {
        answer = accept
        externalChanged()
    }

    /// (Preferences can be written, and so this called, on any thread.)
    @objc private nonisolated func settingsChanged() {
        Task { @MainActor [weak self] in
            self?.externalChanged()
            self?.restyle()
            self?.tab?.scrollSync.pageChanged(filled: false)
        }
    }

    /// The setting or the answer may have changed: the page is loaded
    /// again if it now lets other things in, and the notice follows.
    private func externalChanged() {
        let loads = Self.policy.loads(answer: answer)
        if loads != loadsExternal, baseURL != nil {
            loadsExternal = loads
            files.allowsOutside = loads
            loadShell()
        }
        tellNotice()
    }

    /// The tab's notice: what the page holds back, while the person is
    /// still to be asked about it.
    private func tellNotice() {
        // (The tab may show an HTML page now, whose notice it is then.)
        guard tab?.textPreview === self else { return }
        let held = PreviewHeldBack(remote: counted.remote || refused.remote, outside: counted.outside || refused.outside)
        let notice = !loadsExternal && !held.isEmpty && Self.policy.asks(answer: answer) ? held : nil
        if tab?.previewNotice != notice { tab?.previewNotice = notice }
    }

    /// `PreviewFiles` refused a file outside the document's folder.
    fileprivate func refusedOutside() {
        guard !refused.outside else { return }
        refused.outside = true
        tellNotice()
    }

    // MARK: Messages from the page

    fileprivate func received(_ body: Any) {
        guard let message = body as? [String: Any] else { return }
        if let top = message["top"] as? Int { topLine = top }
        if let place = message["place"] as? [String: Any], let line = place["line"] as? Double, let rest = place["rest"] as? Double {
            tab?.scrollSync.pageMoved(to: ScrollPlace(line: line, rest: rest))
        }
        if message["blocked"] as? String == "remote", !refused.remote {
            refused.remote = true
            tellNotice()
        }
        if let text = message["copy"] as? String {
            let board = Self.pasteboard
            board.clearContents()
            board.setString(text, forType: .string)
        }
        if let clicked = message["clicked"] as? [String: Any], let line = clicked["line"] as? Int,
           let word = clicked["word"] as? String, let before = clicked["before"] as? Int {
            goToText(word: word, after: before, inBlockAt: line)
        }
    }

    // MARK: To the text

    /// A double-click on `word`, which `count` of the same word are before
    /// in its block: the text shows it (`DocumentTab.showText`). Only
    /// Markdown has its lines on the page.
    private func goToText(word: String, after count: Int, inBlockAt line: Int) {
        guard renderedKind == .markdown, let tab, tab.previewKind == .markdown, let renderedText, let document else { return }
        clicks += 1
        let click = clicks
        let text = tab.previewText
        Task { [weak self] in
            let place = await Self.place(of: word, after: count, inBlockAt: line, of: text, rendered: renderedText)
            guard let self, click == clicks, let tab = self.tab, tab.document === document else { return }
            tab.showText(at: place)
        }
    }

    /// (A text that changed since the page was made has its words elsewhere:
    /// then the start of the block has to do.)
    @concurrent private nonisolated static func place(of word: String, after count: Int, inBlockAt line: Int, of text: String,
                                                      rendered: String) async -> MarkdownPlace {
        guard text == rendered else { return MarkdownPlace(line: line) }
        return MarkdownHTML.place(of: word, after: count, inBlockAt: line, of: text)
    }

    /// Where Copy puts a code block.
    private static var pasteboard: NSPasteboard {
        #if DEBUG || KIRI_SELFTEST
        if let board = pasteboardForTests { return board }
        #endif
        return .general
    }

    #if DEBUG || KIRI_SELFTEST
    /// A self-test's own pasteboard for Copy (the person's stays as it is),
    /// and its setting for pictures from elsewhere (the saved one stays as
    /// it is).
    static var pasteboardForTests: NSPasteboard?
    static var policyForTests: PreviewExternalContent?
    /// Its width of the page (the saved one stays as it is).
    static var widthForTests: PreviewWidth?
    /// Forgets the answers, as after a new launch.
    static func forgetAnswersForTests() { answers = [:] }
    #endif

    /// The page's script posts to `kiri`; the content controller keeps
    /// this, not the preview.
    private final class MessageProxy: NSObject, WKScriptMessageHandler {
        weak var owner: MarkdownPreview?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            owner?.received(message.body)
        }
    }
}

extension MarkdownPage.Style {
    /// How a page looks now, in `appearance`: the theme, the interface's
    /// font, and the editor's text size and font.
    static func current(_ appearance: NSAppearance, width: PreviewWidth) -> MarkdownPage.Style {
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                                .accessibilityHighContrastDarkAqua])
        let scale = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1
        return MarkdownPage.Style(theme: Honey.theme,
                                  dark: match == .darkAqua || match == .accessibilityHighContrastDarkAqua,
                                  highContrast: match == .accessibilityHighContrastAqua
                                      || match == .accessibilityHighContrastDarkAqua,
                                  typeface: Honey.typeface, textScale: scale, codeFont: EditorFont.shared.shown, width: width)
    }
}

// MARK: Links

extension MarkdownPreview: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let isPage = Self.withoutFragment(url) == baseURL.map(Self.withoutFragment)
        // The page itself (loading, a reload), and a jump within it (`#heading`).
        if isPage, navigationAction.navigationType != .linkActivated || url.fragment != nil,
           navigationAction.targetFrame?.isMainFrame == true {
            return .allow
        }
        if navigationAction.navigationType == .linkActivated, let link = WikiLink(url: url), let tab {
            NoteLink.open(link, from: tab)
        } else if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
            DocumentLink.open(url, from: webView.window)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // (Also after a reload from the page's menu.)
        shellLoaded = true
        forgetMermaid()
        // The page is filled again, where it was.
        if pendingLine == nil, isReady { pendingLine = topLine }
        fill()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadShell()
    }

    private static func withoutFragment(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.string ?? url.absoluteString
    }
}

/// The preview's web view: tells the preview when the appearance changes
/// (light, dark, more contrast), and takes the keyboard to scroll.
final class PreviewWebView: WKWebView, ZoomTarget {
    var onAppearanceChange: (() -> Void)?
    /// A pinch or a ⌘-scroll over the page (`ZoomGestures`).
    var onZoomGesture: ((NSEvent) -> Void)?

    func zoomGesture(_ event: NSEvent) -> Bool? {
        onZoomGesture?(event)
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // (Another window may have another appearance.)
        if window != nil { onAppearanceChange?() }
    }

    // Files dragged over the preview go to the window, as over the text:
    // it knows which side of the editors they are over.
    private var filesWindow: (any NSDraggingInfo) -> DocumentNSWindow? {
        { [weak self] info in FileDrop.urls(info.draggingPasteboard).isEmpty ? nil : self?.window as? DocumentNSWindow }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        filesWindow(sender)?.draggingEntered(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        filesWindow(sender)?.draggingUpdated(sender) ?? super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if let sender, let window = filesWindow(sender) { window.draggingExited(sender) } else { super.draggingExited(sender) }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        filesWindow(sender)?.performDragOperation(sender) ?? super.performDragOperation(sender)
    }
}

/// What the page loads from `kiri-preview:` URLs: the images in the
/// document's folder (`kiri-preview://file/…`) and Nunito
/// (`kiri-preview://app/fonts/…`). No other kind of file is read, and an
/// image outside the folder (a document that has no file yet has none)
/// only once the person has let it (`allowsOutside`).
final class PreviewFiles: NSObject, WKURLSchemeHandler {
    weak var owner: MarkdownPreview?
    /// The document's folder.
    var folder: URL?
    var allowsOutside = false

    /// Bigger images aren't read.
    static let limit = 64 * 1024 * 1024

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task) }
        let file: URL
        let mime: String
        var outside = false
        if url.host == "app" {
            let name = url.lastPathComponent
            guard url.path.hasPrefix("/fonts/"), let font = Honey.fontURLs.first(where: { $0.lastPathComponent == name }) else {
                return fail(task)
            }
            file = font
            mime = "font/ttf"
        } else if let local = MarkdownPage.fileURL(for: url), serves(local),
                  let type = UTType(filenameExtension: local.pathExtension), type.conforms(to: .image),
                  let size = (try? local.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= Self.limit {
            file = local
            mime = type.preferredMIMEType ?? "application/octet-stream"
            outside = !MarkdownPage.isInside(local, folder: folder)
        } else {
            return fail(task)
        }
        guard let data = try? Data(contentsOf: file) else { return fail(task) }
        task.didReceive(response(url, mime: mime, length: data.count, kept: !outside))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    /// A file outside the folder isn't `kept`: WebKit keeps a picture it
    /// has loaded in memory and would show it again, without asking here,
    /// on a page loaded again after the person took the permission back.
    private func response(_ url: URL, mime: String, length: Int, kept: Bool) -> URLResponse {
        let headers = ["Content-Type": mime, "Content-Length": String(length), "Cache-Control": "no-store"]
        guard !kept, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            return URLResponse(url: url, mimeType: mime, expectedContentLength: length, textEncodingName: nil)
        }
        return response
    }

    /// Whether `file` may be read: it is in the document's folder, or the
    /// person has let files outside it. A refusal is told to the preview,
    /// for its notice.
    private func serves(_ file: URL) -> Bool {
        if allowsOutside || MarkdownPage.isInside(file, folder: folder) { return true }
        owner?.refusedOutside()
        return false
    }

    private func fail(_ task: any WKURLSchemeTask) {
        task.didFailWithError(URLError(.fileDoesNotExist))
    }
}
