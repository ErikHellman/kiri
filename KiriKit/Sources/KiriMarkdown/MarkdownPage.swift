import Foundation
import KiriKit

/// The Markdown preview's web page. The app loads `shell` once into its
/// web view, then puts each rendering in with the page script's `update`
/// (`preview.js`), so scrolling, and Mermaid once it has loaded, stay.
///
/// The page runs none of the file's scripts: the web view has page
/// JavaScript off, and the Content Security Policy below lets nothing load
/// but images (from the file's folder, through the app) and the app's own
/// fonts; images and media from the web only once the person has let them
/// (`PreviewExternalContent`). Kiri's scripts run in a world of their own.
public enum MarkdownPage {
    /// The URL scheme the app serves the page's files under:
    /// `kiri-preview://file/<path>` for files next to the document,
    /// `kiri-preview://app/fonts/<name>` for Nunito.
    public static let scheme = "kiri-preview"

    /// How the page looks: the theme's colors, the interface's font, and
    /// the editor's text size and font.
    public struct Style: Equatable, Sendable {
        public var theme: Honey.Theme
        public var dark: Bool
        public var highContrast: Bool
        /// The font of the text, as the interface has it.
        public var typeface: Honey.Typeface
        /// The editor's text size, 1 = 100%.
        public var textScale: Double
        /// The editor's font family, "" for SF Mono.
        public var codeFont: String
        public var width: PreviewWidth

        public init(theme: Honey.Theme = .honey, dark: Bool = false, highContrast: Bool = false,
                    typeface: Honey.Typeface = .nunito, textScale: Double = 1, codeFont: String = "", width: PreviewWidth = .standard) {
            self.theme = theme
            self.dark = dark
            self.highContrast = highContrast
            self.typeface = typeface
            self.textScale = textScale
            self.codeFont = codeFont
            self.width = width
        }

        /// The CSS that sets the page's colors (`--fg`, `--syn-keyword`…),
        /// fonts and sizes. On paper the colors are always the light ones, and
        /// the text is the same size whatever the editor's is.
        public var css: String {
            var out = ":root {\n" + colors(dark: dark) + font
            let family = codeFont.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "")
            out += "  --mono: \(family.isEmpty ? "" : "\"\(family)\", ")ui-monospace, \"SF Mono\", Menlo, monospace;\n"
            out += "  --page-width: \(width.css);\n"
            out += "  --scale: \(textScale);\n}\n"
            out += "@media print {\n:root {\n" + colors(dark: false) + font + "  --page-width: none;\n  --scale: 1;\n}\n}\n"
            return out
        }

        /// (On paper too: the diagrams read their font from there.)
        private var font: String { "  --text-font: \(typeface.css);\n  --title-weight: \(typeface.titleWeight);\n" }

        private func colors(dark: Bool) -> String {
            var out = "  color-scheme: \(dark ? "dark" : "light");\n"
            for (name, token) in Honey.allTokens {
                out += "  --\(name): \(Self.hex(theme[token].value(dark: dark, highContrast: highContrast)));\n"
            }
            return out
        }

        static func hex(_ rgb: UInt32) -> String { "#" + String(format: "%06X", rgb & 0xFFFFFF) }
    }

    /// The URL the page is loaded at, for a document in `folder` (nil when
    /// it has no file yet): images with relative paths resolve against it.
    public static func baseURL(folder: URL?) -> URL { baseURL(folderPrefix: folderPrefix(folder)) }

    /// The same for a folder whose `folderPrefix` is known: it asks the disk
    /// nothing.
    public static func baseURL(folderPrefix: String?) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "file"
        components.path = folderPrefix ?? "/"
        // swiftlint:disable:next force_unwrapping - the scheme and host make a URL
        return components.url ?? URL(string: "\(scheme)://file/")!
    }

    /// What the path of every file in `folder` starts with (nil without a
    /// folder): the page script tells files outside it by this. It asks the
    /// disk, which can take long: keep it.
    public static func folderPrefix(_ folder: URL?) -> String? {
        guard var path = folder?.standardizedFileURL.path else { return nil }
        if !path.hasSuffix("/") { path += "/" }
        return path
    }

    /// Whether `file` is in `folder` or a folder under it, where both
    /// really are (a link in the folder to a file elsewhere is outside).
    /// Nothing is inside a document that has no folder yet.
    public static func isInside(_ file: URL, folder: URL?) -> Bool {
        guard let folder else { return false }
        let parts = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL.path.split(separator: "/") }
        let inner = parts(file), outer = parts(folder)
        return inner.count > outer.count && inner.prefix(outer.count).elementsEqual(outer)
    }

    /// The file a `kiri-preview://file/…` URL stands for.
    public static func fileURL(for url: URL) -> URL? {
        guard url.scheme == scheme, url.host == "file" else { return nil }
        let path = url.path
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// What the page may load: images through the app (`PreviewFiles`
    /// keeps those to the document's folder) and inline, the app's fonts,
    /// and with `allowsRemote` images and media from the web. Nothing
    /// else, and never a script; no form is sent and no `<base>` moves
    /// links.
    public static func contentSecurityPolicy(allowsRemote: Bool) -> String {
        let web = allowsRemote ? " https: http:" : ""
        return "default-src 'none'; img-src \(scheme):\(web) data:; media-src \(scheme):\(web); "
            + "style-src 'unsafe-inline'; font-src \(scheme):"
            // Not covered by default-src: no form is sent, no <base> moves links.
            + "; form-action 'none'; base-uri 'none'"
    }

    /// The page, without its content: `update` puts that in. The policy is
    /// the page's for as long as it is loaded, so letting the web in (or
    /// out again) means loading the page again. A page that never changes
    /// (an article of the help) has its `content`, and `css` of its own, from
    /// the start.
    public static func shell(style: Style, allowsRemote: Bool = false, content: String = "", css: String = "") -> String {
        let csp = contentSecurityPolicy(allowsRemote: allowsRemote)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style id="kiri-fonts">\(fontFaces)</style>
        <style id="kiri-style">\(style.css)</style>
        <style>\(stylesheet)\(css)</style>
        </head>
        <body>
        <main class="page" id="kiri-page">\(content)</main>
        </body>
        </html>
        """
    }

    static var fontFaces: String {
        [(400, "400"), (600, "600"), (700, "700"), (800, "800")].map { weight, file in
            "@font-face { font-family: \"Nunito\"; font-weight: \(weight); font-style: normal; "
                + "src: url(\"\(scheme)://app/fonts/Nunito-\(file).ttf\") format(\"truetype\"); }"
        }.joined(separator: "\n")
    }

    // MARK: SVG

    /// What the page shows for an SVG file's `text`: the picture, drawn by
    /// WebKit as an image. As an image it runs none of the file's scripts
    /// and loads nothing it points to, whatever the file says. It fits
    /// the page, and a small one (an icon) shows larger: an SVG is sharp
    /// at any size.
    public static func svgHTML(_ text: String) -> String {
        let data = Data(text.utf8).base64EncodedString()
        return "<figure class=\"svg-view\" data-line=\"1\"><img src=\"data:image/svg+xml;base64,\(data)\" alt=\"\"></figure>"
    }

    // MARK: The page's files

    // The stylesheet and the script are in the program itself
    // (`.embedInCode` in Package.swift): a preview works, with the script of
    // its own version, also when the app was moved or updated while it runs.

    /// The stylesheet (`Page/preview.css`).
    public static let stylesheet = String(decoding: PackageResources.preview_css, as: UTF8.self)
    /// The page script (`Page/preview.js`), run in the app's own world.
    public static let script = String(decoding: PackageResources.preview_js, as: UTF8.self)
    /// Mermaid (`Web/mermaid.min.js`, MIT): only read when a file has a
    /// diagram, and then once. Nil when the app is gone from its place
    /// (`ResourceBundle`): a diagram then shows as its text.
    public static var mermaidURL: URL? { web("mermaid.min") }
    /// DOMPurify (`Web/purify.min.js`, Apache-2.0 or MPL-2.0), loaded with
    /// Mermaid: the page script cleans each drawing with it before it goes in.
    public static var purifyURL: URL? { web("purify.min") }

    private static func web(_ name: String) -> URL? {
        ResourceBundle.find("KiriMarkdown", or: .module)?.url(forResource: name, withExtension: "js", subdirectory: "Web")
    }
}
