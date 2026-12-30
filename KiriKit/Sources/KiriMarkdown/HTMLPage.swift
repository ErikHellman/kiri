import Foundation

/// An HTML file as a page: what the preview of it (`HTMLPreview` in the
/// app) may load, and as what. WebKit shows the file as it is written, so
/// nothing here changes its text.
///
/// The app serves the page itself (`MarkdownPage.scheme`), at the file's
/// own path, so that relative addresses in it work. Two layers keep a page
/// that nobody has accepted from running or reaching anything: the policy
/// below, which goes with each file as a header, and `blockList`, for what
/// a policy doesn't cover.
public enum HTMLPage {
    // MARK: Where the page is

    /// The URL of the page for `file`; with nil (an untitled document, or
    /// one on a host) a URL of its own with `name`, in no folder.
    public static func url(file: URL?, name: String) -> URL {
        guard let file else { return MarkdownPage.baseURL(folder: nil).appendingPathComponent(name) }
        return MarkdownPage.baseURL(folder: file.deletingLastPathComponent()).appendingPathComponent(file.lastPathComponent)
    }

    /// Whether `url` is the page at `page`, or a place in it (`#part`).
    /// (By what the two stand for: WebKit may escape a path in another way.)
    public static func isPage(_ url: URL, _ page: URL) -> Bool {
        url.scheme == page.scheme && url.host == page.host && url.path == page.path && url.query == nil
    }

    /// Whether a frame in the page may show `url`.
    public static func allowsFrame(_ url: URL, accepted: Bool) -> Bool {
        switch url.scheme?.lowercased() {
        case MarkdownPage.scheme, "about": true
        case "http", "https", "data", "blob": accepted
        default: false
        }
    }

    // MARK: What it may do

    /// The Content Security Policy that goes with the page and with every
    /// file it loads.
    ///
    /// Until the person accepts the page, it shows its styles, pictures,
    /// fonts, media and frames from its folder, and nothing runs or comes
    /// from the internet. Accepted, it does what a page in a browser does.
    ///
    /// Either way it is in a sandbox without `allow-same-origin`: it has an
    /// origin that nothing shares, as a file has in a browser. Its scripts
    /// can't read another file, not even one next to it, and `connect-src`
    /// has no `kiri-preview:` for the same reason.
    public static func contentSecurityPolicy(accepted: Bool) -> String {
        let own = "\(MarkdownPage.scheme):"
        guard accepted else {
            // (`allow-scripts` is for the app's own script. The page's are
            // off in the web view, and by `default-src`.)
            return "default-src 'none'; img-src \(own) data:; media-src \(own) data:; style-src \(own) data: 'unsafe-inline'; "
                + "font-src \(own) data:; frame-src \(own); form-action 'none'; sandbox allow-scripts"
        }
        let web = "http: https: data: blob:"
        return "default-src \(own) \(web) 'unsafe-inline' 'unsafe-eval'; connect-src \(web) ws: wss:; object-src 'none'; "
            + "sandbox allow-scripts allow-forms allow-popups"
    }

    /// WebKit's rules (`WKContentRuleList`) for a page that isn't accepted:
    /// nothing goes to the internet. The policy says so too, but it doesn't
    /// cover `<link rel="preconnect">`, which tells a server that the page
    /// was opened.
    public static let blockList = """
        [{ "trigger": { "url-filter": "^https?:" }, "action": { "type": "block" } },
         { "trigger": { "url-filter": "^wss?:" }, "action": { "type": "block" } }]
        """

    /// The headers for a file of the page.
    public static func headers(type: String, length: Int, accepted: Bool) -> [String: String] {
        var headers = [
            "Content-Type": type,
            "Content-Length": String(length),
            "Content-Security-Policy": contentSecurityPolicy(accepted: accepted),
            "X-Content-Type-Options": "nosniff",
            // A file that was changed shows with the next rendering.
            "Cache-Control": "no-store",
        ]
        // A font and a module are only used if they say that the page, whose
        // origin is its own, may have them.
        if type.hasPrefix("font/") || type.hasPrefix("text/javascript") { headers["Access-Control-Allow-Origin"] = "*" }
        return headers
    }

    // MARK: Its files

    /// The type of the page itself, by its file's name.
    public static func pageType(_ name: String) -> String {
        name.lowercased().hasSuffix(".xhtml") ? "application/xhtml+xml; charset=utf-8" : "text/html; charset=utf-8"
    }

    /// Whether a file of `type` is a page, such as one in a frame.
    public static func isHTML(_ type: String) -> Bool { type.hasPrefix("text/html") || type.hasPrefix("application/xhtml+xml") }

    /// The type of a file that the page may load; nil for any other file,
    /// which the app doesn't read.
    public static func type(of file: URL) -> String? { types[file.pathExtension.lowercased()] }

    private static let types: [String: String] = [
        "css": "text/css", "js": "text/javascript", "mjs": "text/javascript",
        "html": "text/html", "htm": "text/html", "xhtml": "application/xhtml+xml",
        "png": "image/png", "apng": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
        "webp": "image/webp", "avif": "image/avif", "heic": "image/heic", "svg": "image/svg+xml", "ico": "image/x-icon",
        "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "vtt": "text/vtt",
    ]

    /// The app's script in the page (`Page/html.js`), run in the app's own
    /// world: it says what the page would load if it were accepted.
    public static let script = String(decoding: PackageResources.html_js, as: UTF8.self)
}
