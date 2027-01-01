import AppKit
import KiriKit
import KiriMarkdown
import WebKit

/// An HTML file as the page it is, in the editor's place or beside its text
/// (`TextPreview`), drawn by the WebKit of macOS as Safari would.
///
/// The page has the text of the editor, saved or not, and the styles,
/// pictures and fonts of the file's folder (`HTMLPageFiles`). Its scripts,
/// the internet and files outside the folder wait until the person accepts
/// them for this file, in the tab's notice (`HTMLPage` has the rules).
///
/// Each change of the text loads the page again, as a reload in a browser:
/// WebKit keeps the place, and shows the page before until the new one is
/// there. No line of the file is a place on the page, so the text and the
/// page don't scroll together.
final class HTMLPreview: NSObject, TextPreview {
    /// Holds the web view, which can be replaced (`replaceIfStuck`).
    let view = NSView()
    private(set) var webView: PreviewWebView
    var keyView: NSView { webView }
    private(set) var isReady = false
    let topLine = 1
    let enteredLine = 1

    private weak var tab: DocumentTab?
    /// The document shown: another one has an answer of its own.
    private weak var document: KiriDocument?
    private let files: HTMLPageFiles
    /// The file (and name) that `files.page` was made for: once for each,
    /// because that asks the disk, and a slow one takes long to answer.
    private var pageOf: (file: URL?, name: String)?
    /// The page is loaded with its scripts and the internet.
    private var accepted = false
    /// What the notice says is held back, and what this loading has told of
    /// so far: the notice doesn't come and go with each key typed.
    private var held = PreviewHeldBack(isPage: true)
    private var told = PreviewHeldBack(isPage: true)
    /// The answer for a document that has no place yet.
    private var untitledAnswer: Bool?
    /// The page the web view has, to be loaded again rather than anew.
    private var loadedURL: URL?
    /// A loading is on its way, and another is to follow it.
    private var isLoading = false
    private var loadsAgain = false
    /// Counts the loadings; and the last one that the web view has begun.
    private var loading = 0
    private var begun = 0
    /// The page's process ended by itself since the text last changed.
    private var hasRestarted = false
    private var waiting: [() -> Void] = []

    init(tab: DocumentTab) {
        self.tab = tab
        files = HTMLPageFiles()
        webView = Self.makeWebView(files: files)
        super.init()
        files.owner = self
        adopt(webView)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: UserDefaults.didChangeNotification, object: nil)
    }

    private static func makeWebView(files: HTMLPageFiles) -> PreviewWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(files, forURLScheme: MarkdownPage.scheme)
        // Nothing of it is kept on disk.
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.addUserScript(WKUserScript(source: HTMLPage.script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: false, in: .defaultClient))
        return PreviewWebView(frame: .zero, configuration: config)
    }

    private func adopt(_ webView: PreviewWebView) {
        let messages = MessageProxy()
        messages.owner = self
        webView.configuration.userContentController.add(messages, contentWorld: .defaultClient, name: "kiri")
        webView.navigationDelegate = self
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.setAccessibilityLabel(TextPreviewKind.html.title)
        webView.onZoomGesture = { TextZoom.gesture($0) }
        webView.frame = view.bounds
        webView.autoresizingMask = [.width, .height]
        view.addSubview(webView)
        restyle()
    }

    func show(text: String, file: URL?, line: Int?, ready: (() -> Void)?) {
        if let ready { waiting.append(ready) }
        let document = tab?.document
        if document !== self.document {
            self.document = document
            // (Until `start` reads its answer: a loading of the document
            // before can still ask for the page.)
            accepted = false
            files.accepted = false
            untitledAnswer = nil
            held = PreviewHeldBack(isPage: true)
        }
        hasRestarted = false
        let name = document?.place?.lastPathComponent ?? "Untitled.html"
        if pageOf == nil || pageOf?.file != file || pageOf?.name != name {
            pageOf = (file, name)
            files.page = HTMLPage.url(file: file, name: name)
        }
        files.text = Data(text.utf8)
        files.type = HTMLPage.pageType(name)
        files.folder = file?.deletingLastPathComponent()
        restyle()
        load()
    }

    /// The text size makes all of the page larger. The page is clear of the
    /// status bar, which is over the editor's place only.
    func restyle() {
        let scale = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1
        if webView.pageZoom != scale { webView.pageZoom = scale }
        webView.obscuredContentInsets.bottom = tab?.previewsBeside == true ? 0 : 52
    }

    // MARK: Loading

    /// Loads the page as the text is now. One at a time: a loading that is
    /// cut short would lose the page's place.
    private func load() {
        guard !isLoading else { loadsAgain = true; return }
        isLoading = true
        loading += 1
        let loading = loading
        Task { @MainActor [weak self] in
            // Compiled once, and a moment's work: before the first page.
            let rules = await Self.rules()
            guard let text = self?.files.text else { return }
            let scripts = await HTMLPageFiles.scripts(in: text)
            self?.start(loading, rules: rules, scripts: scripts)
        }
    }

    private func start(_ loading: Int, rules: WKContentRuleList?, scripts: HTMLScripts) {
        guard loading == self.loading, let page = files.page else { return }
        accepted = Self.policy.acceptsPage(answer: answer)
        files.accepted = accepted
        told = PreviewHeldBack(isPage: true)
        holdsBack(scripts)
        let content = webView.configuration.userContentController
        content.removeAllContentRuleLists()
        if !accepted, let rules { content.add(rules) }
        if loadedURL == page {
            webView.evaluateJavaScript("kiriStays()", in: nil, in: .defaultClient)
            webView.reload()
        } else {
            webView.load(URLRequest(url: page))
        }
        tellNotice()
        // A page may wait for a slow server for long: the next change of the
        // text doesn't.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, loading == self.loading, isLoading else { return }
            becameReady()
            ended(loading)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.replaceIfStuck(loading) }
    }

    /// The loading is over, or has had its time.
    private func ended(_ loading: Int) {
        guard loading == self.loading, isLoading else { return }
        isLoading = false
        guard loadsAgain else { return }
        loadsAgain = false
        load()
    }

    /// The page can be put in the slot.
    private func becameReady() {
        isReady = true
        let waiting = waiting
        self.waiting = []
        for ready in waiting { ready() }
    }

    /// A script that never ends (one that is half written, say) keeps the
    /// page's process from beginning the next loading. The page then gets a
    /// new web view, with a process of its own.
    private func replaceIfStuck(_ loading: Int) {
        guard loading == self.loading, begun < loading else { return }
        let old = webView
        let hadKeyboard = (old.window?.firstResponder as? NSView)?.isDescendant(of: old) == true
        old.navigationDelegate = nil
        old.configuration.userContentController.removeAllScriptMessageHandlers()
        old.removeFromSuperview()
        webView = Self.makeWebView(files: files)
        adopt(webView)
        if hadKeyboard { webView.window?.makeFirstResponder(webView) }
        loadedURL = nil
        isLoading = false
        loadsAgain = false
        load()
    }

    /// `HTMLPage.blockList`, for WebKit.
    private static var compiledRules: WKContentRuleList?
    private static func rules() async -> WKContentRuleList? {
        if let compiledRules { return compiledRules }
        compiledRules = try? await WKContentRuleListStore.default()
            .compileContentRuleList(forIdentifier: "se.hellsoft.kiri.html", encodedContentRuleList: HTMLPage.blockList)
        return compiledRules
    }

    // MARK: What the person lets it do

    /// The setting (Settings ▸ General ▸ Privacy).
    private static var policy: PreviewExternalContent { MarkdownPreview.policy }

    /// What the person answered on the notice, by the document's place: kept
    /// until Kiri quits. (Not with the Markdown preview's: that answer was
    /// about pictures.)
    private static var answers: [URL: Bool] = [:]

    private var answer: Bool? {
        get {
            guard let place = document?.place else { return untitledAnswer }
            return Self.answers[place.standardized]
        }
        set {
            guard let place = document?.place else { untitledAnswer = newValue; return }
            Self.answers[place.standardized] = newValue
        }
    }

    /// The notice's Accept (the page loads again, with all of it) or Deny.
    func answerNotice(accept: Bool) {
        answer = accept
        settle()
    }

    /// (Preferences can be written, and so this called, on any thread.)
    @objc private nonisolated func settingsChanged() {
        Task { @MainActor [weak self] in
            self?.restyle()
            self?.settle()
        }
    }

    /// The setting or the answer may have changed.
    private func settle() {
        if loadedURL != nil, Self.policy.acceptsPage(answer: answer) != accepted { load() }
        tellNotice()
    }

    private func tellNotice() {
        guard let tab, tab.textPreview === self else { return }
        let notice = !held.isEmpty && Self.policy.asksForPage(answer: answer) ? held : nil
        if tab.previewNotice != notice { tab.previewNotice = notice }
    }

    fileprivate func holdsBack(_ what: PreviewHeldBack) {
        guard !accepted else { return }
        told = told.union(what)
        held = held.union(told)
        tellNotice()
    }

    /// The scripts of the page, or of a frame in it.
    fileprivate func holdsBack(_ scripts: HTMLScripts) {
        holdsBack(PreviewHeldBack(remote: scripts.remote, scripts: scripts.any, isPage: true))
    }

    fileprivate func received(_ body: Any) {
        guard let message = body as? [String: Any] else { return }
        if message["held"] as? String == "remote" { holdsBack(PreviewHeldBack(remote: true, isPage: true)) }
        if message["ready"] as? Bool == true { becameReady() }
    }

    /// The page's script posts to `kiri`; the content controller keeps
    /// this, not the preview.
    private final class MessageProxy: NSObject, WKScriptMessageHandler {
        weak var owner: HTMLPreview?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            owner?.received(message.body)
        }
    }

    #if DEBUG || KIRI_SELFTEST
    /// Forgets the answers, as after a new launch.
    static func forgetAnswersForTests() { answers = [:] }
    #endif
}

// MARK: Navigation

extension HTMLPreview: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.allowsContentJavaScript = accepted
        return (policy(for: navigationAction), preferences)
    }

    /// The page stays the page: a link in it opens as one in a Markdown
    /// preview does, and anything else that would go elsewhere (a script, a
    /// form, a `<meta>` refresh) goes nowhere.
    private func policy(for action: WKNavigationAction) -> WKNavigationActionPolicy {
        guard let url = action.request.url, let page = files.page else { return .cancel }
        let isLink = action.navigationType == .linkActivated
        if let frame = action.targetFrame {
            if frame.isMainFrame {
                if HTMLPage.isPage(url, page), action.navigationType != .formSubmitted, !isLink || url.fragment != nil {
                    begun = loading
                    return .allow
                }
            } else if HTMLPage.allowsFrame(url, accepted: accepted) {
                return .allow
            }
        }
        if isLink { DocumentLink.open(url, from: webView.window) }
        return .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { loadedURL = files.page }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finished() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // (A link or a script that goes nowhere is one too, while the page is there.)
        if isLoading { finished() }
    }

    private func finished() {
        // What isn't in the file any more isn't held back.
        held = told
        tellNotice()
        becameReady()
        ended(loading)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Once: a page that ends its process each time stays empty until the
        // text changes.
        loadedURL = nil
        isLoading = false
        guard !hasRestarted else { return finished() }
        hasRestarted = true
        load()
    }
}

/// What an HTML page loads from `kiri-preview:` URLs: itself, as the text
/// is now, and the files of the kinds that `HTMLPage.type(of:)` has, from
/// the document's folder. A file outside the folder waits until the page is
/// accepted. A document without a folder has no files.
final class HTMLPageFiles: NSObject, WKURLSchemeHandler {
    weak var owner: HTMLPreview?
    /// The page's URL, text and type.
    var page: URL?
    var text = Data()
    var type = ""
    /// The document's folder.
    var folder: URL?
    var accepted = false
    /// What WebKit still waits for: it must not be told of any other.
    private var waiting: Set<ObjectIdentifier> = []

    /// Bigger files aren't read.
    nonisolated static let limit = 64 * 1024 * 1024

    /// What came of reading a file.
    private nonisolated enum Read: Sendable {
        case data(Data), outside, missing
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task) }
        if let page, HTMLPage.isPage(url, page) { return answer(task, url, text, type: type) }
        guard let folder, let file = MarkdownPage.fileURL(for: url), let type = HTMLPage.type(of: file) else { return fail(task) }
        let id = ObjectIdentifier(task)
        waiting.insert(id)
        let accepted = accepted
        Task { @MainActor [weak self] in
            // (Not on the main thread: a disk can be slow, and a file large.)
            let read = await Self.read(file, folder: folder, outside: accepted)
            guard let self, waiting.remove(id) != nil else { return }
            switch read {
            case .data(let data):
                answer(task, url, data, type: type)
                if !accepted, HTMLPage.isHTML(type) { await self.owner?.holdsBack(Self.scripts(in: data)) }
            case .outside:
                owner?.holdsBack(PreviewHeldBack(outside: true, isPage: true))
                fail(task)
            case .missing: fail(task)
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { waiting.remove(ObjectIdentifier(task)) }

    /// (A file that isn't there is missing wherever it would be: nothing to
    /// ask the person about.)
    @concurrent private nonisolated static func read(_ file: URL, folder: URL, outside: Bool) async -> Read {
        guard let values = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= limit else { return .missing }
        guard outside || MarkdownPage.isInside(file, folder: folder) else { return .outside }
        guard let data = try? Data(contentsOf: file) else { return .missing }
        return .data(data)
    }

    @concurrent nonisolated static func scripts(in html: Data) async -> HTMLScripts { HTMLScripts(in: html) }

    private func answer(_ task: any WKURLSchemeTask, _ url: URL, _ data: Data, type: String) {
        let headers = HTMLPage.headers(type: type, length: data.count, accepted: accepted)
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            return fail(task)
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: any WKURLSchemeTask) { task.didFailWithError(URLError(.fileDoesNotExist)) }
}
