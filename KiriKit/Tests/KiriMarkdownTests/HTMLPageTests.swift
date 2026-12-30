import Foundation
import Testing
@testable import KiriMarkdown

@Suite struct HTMLPageTests {
    private let file = URL(fileURLWithPath: "/Users/me/My Site/index 1.html")

    /// The sources of each directive of the policy.
    private func directives(accepted: Bool) -> [String: [String]] {
        var all: [String: [String]] = [:]
        for part in HTMLPage.contentSecurityPolicy(accepted: accepted).split(separator: ";") {
            let words = part.split(separator: " ").map(String.init)
            all[words[0]] = Array(words.dropFirst())
        }
        return all
    }

    @Test func aPageThatIsNotAcceptedStaysInItsFolder() {
        let policy = directives(accepted: false)
        #expect(policy["default-src"] == ["'none'"])
        // Neither is named, so nothing of them is let in.
        #expect(policy["script-src"] == nil && policy["connect-src"] == nil && policy["object-src"] == nil)
        #expect(policy["form-action"] == ["'none'"])
        for directive in ["img-src", "media-src", "style-src", "font-src", "frame-src"] {
            #expect(policy[directive]?.contains("kiri-preview:") == true, "\(directive)")
        }
        #expect(!HTMLPage.contentSecurityPolicy(accepted: false).contains("http"))
        #expect(!HTMLPage.contentSecurityPolicy(accepted: false).contains("*"))
        // A frame of data would have no policy of its own.
        #expect(policy["frame-src"] == ["kiri-preview:"])
    }

    @Test func anAcceptedPageReadsNoFiles() {
        let policy = directives(accepted: true)
        #expect(policy["default-src"]?.contains("https:") == true)
        #expect(policy["connect-src"]?.contains("https:") == true)
        #expect(policy["connect-src"]?.contains("kiri-preview:") == false)
        for accepted in [true, false] {
            #expect(directives(accepted: accepted)["sandbox"]?.contains("allow-scripts") == true)
            #expect(directives(accepted: accepted)["sandbox"]?.contains("allow-same-origin") == false)
            #expect(directives(accepted: accepted)["sandbox"]?.contains { $0.contains("top-navigation") } == false)
        }
    }

    @Test func everyFileHasThePolicy() {
        for type in ["text/html; charset=utf-8", "text/css", "image/svg+xml", "font/woff2", "text/javascript"] {
            let headers = HTMLPage.headers(type: type, length: 12, accepted: false)
            #expect(headers["Content-Security-Policy"] == HTMLPage.contentSecurityPolicy(accepted: false))
            #expect(headers["Content-Type"] == type && headers["Content-Length"] == "12")
            #expect(headers["X-Content-Type-Options"] == "nosniff")
            // Only what can't be read as text by the page.
            #expect((headers["Access-Control-Allow-Origin"] != nil) == (type.hasPrefix("font/") || type == "text/javascript"))
        }
    }

    @Test func theBlockListIsJSON() throws {
        let rules = try #require(JSONSerialization.jsonObject(with: Data(HTMLPage.blockList.utf8)) as? [[String: [String: String]]])
        #expect(rules.compactMap { $0["trigger"]?["url-filter"] } == ["^https?:", "^wss?:"])
        #expect(rules.allSatisfy { $0["action"]?["type"] == "block" })
    }

    @Test func whereThePageIs() throws {
        let page = HTMLPage.url(file: file, name: "ignored")
        #expect(page.absoluteString == "kiri-preview://file/Users/me/My%20Site/index%201.html")
        #expect(MarkdownPage.fileURL(for: page) == file)
        // Files beside it, by a relative address.
        let style = try #require(URL(string: "css/main.css?v=2", relativeTo: page)?.absoluteURL)
        #expect(MarkdownPage.fileURL(for: style)?.path == "/Users/me/My Site/css/main.css")
        // A document without a file.
        #expect(HTMLPage.url(file: nil, name: "Untitled.html").absoluteString == "kiri-preview://file/Untitled.html")
    }

    @Test func onlyThePageIsThePage() throws {
        let page = HTMLPage.url(file: file, name: "")
        func url(_ text: String) throws -> URL { try #require(URL(string: text, relativeTo: page)?.absoluteURL) }
        #expect(HTMLPage.isPage(page, page))
        #expect(HTMLPage.isPage(try url("#part"), page))
        #expect(!HTMLPage.isPage(try url("?a=1"), page))
        #expect(!HTMLPage.isPage(try url("other.html"), page))
        #expect(!HTMLPage.isPage(try url("https://file/Users/me/My%20Site/index%201.html"), page))
        #expect(!HTMLPage.isPage(try url("kiri-preview://app/Users/me/My%20Site/index%201.html"), page))
    }

    @Test func whatAFrameShows() throws {
        func allows(_ text: String, _ accepted: Bool) throws -> Bool {
            HTMLPage.allowsFrame(try #require(URL(string: text)), accepted: accepted)
        }
        for accepted in [true, false] {
            #expect(try allows("kiri-preview://file/a.html", accepted))
            #expect(try allows("about:srcdoc", accepted))
            #expect(try !allows("file:///etc/passwd", accepted))
            #expect(try !allows("zoommtg://join", accepted))
        }
        for remote in ["https://example.com", "HTTP://example.com", "data:text/html,x"] {
            #expect(try allows(remote, true))
            #expect(try !allows(remote, false))
        }
    }

    @Test func theFilesOfAPage() {
        func type(_ name: String) -> String? { HTMLPage.type(of: URL(fileURLWithPath: "/site/\(name)")) }
        #expect(type("main.CSS") == "text/css")
        #expect(type("logo.svg") == "image/svg+xml")
        #expect(type("font.woff2") == "font/woff2")
        #expect(type("app.mjs") == "text/javascript")
        for name in [".env", "id_rsa", "data.json", "notes.txt", "keys.pem", "a.php", "css"] { #expect(type(name) == nil, "\(name)") }
        #expect(HTMLPage.pageType("a.html") == "text/html; charset=utf-8")
        #expect(HTMLPage.pageType("a.XHTML") == "application/xhtml+xml; charset=utf-8")
    }

    @Test func whatTheNoticeSays() {
        func notice(_ remote: Bool, _ outside: Bool, _ scripts: Bool) -> String {
            PreviewHeldBack(remote: remote, outside: outside, scripts: scripts, isPage: true).notice
        }
        #expect(notice(false, false, true) == "This page wants to run scripts.")
        #expect(notice(true, false, true) == "This page wants to run scripts and load content from the internet.")
        #expect(notice(true, true, true)
            == "This page wants to run scripts, load content from the internet and load files from outside its folder.")
        #expect(PreviewHeldBack(isPage: true).isEmpty)
        #expect(!PreviewHeldBack(scripts: true, isPage: true).isEmpty)
        #expect(PreviewHeldBack(remote: true, isPage: true).union(.init(scripts: true))
            == PreviewHeldBack(remote: true, scripts: true, isPage: true))
    }

    /// Always Allow is an answer for pictures, not for scripts.
    @Test func onlyThePersonAcceptsAPage() {
        for policy in PreviewExternalContent.allCases {
            #expect(!policy.acceptsPage(answer: nil))
            #expect(!policy.acceptsPage(answer: false))
            #expect(policy.acceptsPage(answer: true) == (policy != .deny))
            #expect(policy.asksForPage(answer: nil) == (policy != .deny))
            #expect(!policy.asksForPage(answer: true) && !policy.asksForPage(answer: false))
        }
    }
}
