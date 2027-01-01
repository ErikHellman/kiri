import AppKit
import KiriKit
import KiriMarkdown
import SwiftUI
import WebKit

/// An article of the help, drawn as the Markdown preview draws a file, with
/// the same colors, font and text size (`MarkdownPage`).
///
/// The page runs no script at all and loads nothing but the pictures in the
/// help's own folder. A link to another article opens it here, and a web
/// page opens in the browser.
struct HelpPage: NSViewRepresentable {
    let article: HelpArticle
    let open: (String) -> Void

    func makeCoordinator() -> HelpPageController { HelpPageController() }

    func makeNSView(context: Context) -> PreviewWebView { context.coordinator.webView }

    func updateNSView(_ webView: PreviewWebView, context: Context) {
        context.coordinator.open = open
        context.coordinator.show(article)
    }
}

final class HelpPageController: NSObject {
    let webView: PreviewWebView
    var open: ((String) -> Void)?
    private var article: HelpArticle?
    private var style: MarkdownPage.Style?
    private let files = PreviewFiles()
    private let baseURL = MarkdownPage.baseURL(folder: HelpLibrary.folder)

    /// In the window's panel, not over a status bar; a picture has an edge,
    /// as its background is often that of the page.
    private static let css = """

        .page { max-width: 40rem; padding: 2rem 2.25rem 2.5rem; }
        .page img { border: 1px solid var(--line); }
        .page .see-also { margin-top: 2rem; padding-top: 1rem; border-top: 1px solid var(--line); }
        .page .see-also a { display: block; margin: 0.25rem 0; }
        """

    override init() {
        let config = WKWebViewConfiguration()
        files.folder = HelpLibrary.folder
        config.setURLSchemeHandler(files, forURLScheme: MarkdownPage.scheme)
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = PreviewWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.onAppearanceChange = { [weak self] in self?.restyle() }
        webView.onZoomGesture = { TextZoom.gesture($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .honeyThemeDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .honeyTypefaceDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    func show(_ article: HelpArticle) {
        guard article != self.article else { return }
        self.article = article
        webView.setAccessibilityLabel(article.title)
        load()
    }

    private func load() {
        guard let article else { return }
        let style = MarkdownPage.Style.current(webView.effectiveAppearance, width: .standard)
        self.style = style
        webView.loadHTMLString(MarkdownPage.shell(style: style, content: Self.html(article), css: Self.css), baseURL: baseURL)
    }

    /// The text with the keys that the commands have now, and the articles
    /// to read next.
    static func html(_ article: HelpArticle) -> String {
        MainMenu.refresh()
        let text = article.markdown(naming: HelpCommands.html)
        let related = article.related.compactMap { HelpLibrary.shared.book?[$0] }.map { "[\($0.title)](\($0.id).md)" }
        let html = MarkdownHTML.render(text, highlight: MarkdownPreview.highlight).html
        guard !related.isEmpty else { return html }
        let links = related.map { MarkdownHTML.render($0, highlight: nil).html }.joined()
        return html + "<div class=\"see-also\"><strong>See also</strong>\(links)</div>"
    }

    /// (Preferences can be written, and so this called, on any thread.)
    @objc private nonisolated func settingsChanged() {
        Task { @MainActor [weak self] in self?.restyle() }
    }

    private func restyle() {
        guard style != nil, MarkdownPage.Style.current(webView.effectiveAppearance, width: .standard) != style else { return }
        load()
    }
}

extension HelpPageController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        guard navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil else {
            return url == baseURL ? .allow : .cancel
        }
        if url.scheme == MarkdownPage.scheme {
            let id = url.deletingPathExtension().lastPathComponent
            if url.pathExtension == "md", HelpLibrary.shared.book?[id] != nil { open?(id) }
        } else {
            DocumentLink.open(url, from: webView.window)
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }
}
