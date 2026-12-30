import Foundation
import Testing
@testable import KiriMarkdown

@Suite struct HTMLScriptsTests {
    private func scripts(_ html: String) -> HTMLScripts { HTMLScripts(in: Data(html.utf8)) }

    @Test func aScriptIsFound() {
        for html in ["<script>a()</script>", "<SCRIPT src=a.js></SCRIPT>", "<p>x<script type=module>", "<script\ntype = 'text/JavaScript'>",
                     "<body onload=\"a()\">", "<img src=x onerror=a()>", "<a href=' JavaScript:a()'>x</a>", "<svg><script href='a.js'/></svg>",
                     "<iframe srcdoc=\"<script>a()</script>\"></iframe>", "<p title='a > b' onclick='a()'>", "<!--> <script>a()</script> -->"] {
            #expect(scripts(html) == HTMLScripts(any: true), "\(html)")
        }
    }

    @Test func aScriptFromTheInternet() {
        for html in ["<script src=\"https://example.com/a.js\"></script>", "<script defer src='//example.com/a.js'></script>",
                     "<script src=HTTP://example.com/a.js></script>", "<script>a()</script><script src='https://example.com/a.js'></script>",
                     "<svg><script xlink:href='https://example.com/a.js'/></svg>"] {
            #expect(scripts(html) == HTMLScripts(any: true, remote: true), "\(html)")
        }
    }

    @Test func whatIsNoScript() {
        for html in ["", "<", "<p>on click</p>", "<!-- <script>a()</script> -->", "<style>/* <script> */</style>", "<title><script></title>",
                     "<textarea><b onclick='a()'></textarea>", "<script type=\"application/ld+json\">{}</script>", "<p on='a' data-onclick='a'>",
                     "<script type='text/template' src='https://example.com/a.html'></script>", "<img alt='<script>'>", "&lt;script&gt;", "a < b onclick=c",
                     "<img src='https://example.com/a.png'>", "</script onclick=a>"] {
            #expect(scripts(html) == HTMLScripts(), "\(html)")
        }
    }

    /// What is half written is read to its end, and what follows an
    /// element without an end tag is still found.
    @Test func brokenPages() {
        for html in ["<script", "<p onclick", "<p onclick=", "<p onclick='", "<title/><script>", "<p =onclick onclick>"] {
            #expect(scripts(html).any, "\(html)")
        }
        for html in ["<!--", "<!-- <script>", "<p a='", "<p a=", "<p =", "<title>"] { #expect(!scripts(html).any, "\(html)") }
    }

    /// (Far from a limit of speed: it catches reading to the end for each tag.)
    @Test func aLargePageIsReadOnce() {
        let html = Data((String(repeating: "<p class=\"row\">A row <b>of</b> text</p><title/>\n", count: 40_000)).utf8)
        let clock = ContinuousClock()
        let time = clock.measure { #expect(HTMLScripts(in: html) == HTMLScripts()) }
        #expect(time < .seconds(20))
    }
}
