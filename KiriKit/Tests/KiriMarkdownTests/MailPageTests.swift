import Foundation
import Testing
@testable import KiriMarkdown

@Suite struct MailPageTests {
    private func page(_ text: String) -> String {
        MailPage.html(text.replacingOccurrences(of: "\n", with: "\r\n"), timeZone: TimeZone(secondsFromGMT: 3600)!, locale: Locale(identifier: "en_GB"))
    }

    @Test func showsAPlainMail() {
        let html = page("""
        From: "Ada, L." <ada@example.com>
        To: bo@example.com,
         =?utf-8?Q?=C3=85sa_B?= <asa@example.com>
        Subject: =?utf-8?B?SGVqIA==?= =?utf-8?B?ZMOlIQ==?=
        Date: Thu, 24 Dec 2026 09:05:00 +0000 (UTC)

        Hello <b>, see https://example.com.

        > what you
        > wrote
        >> before
        Bye
        """)
        #expect(html.contains("<h1>Hej då!</h1>"))
        #expect(html.contains("<b>Ada, L.</b>") && html.contains("mailto:bo@example.com") && html.contains("<b>Åsa B</b>"))
        #expect(html.contains("24 December 2026") && html.contains("10:05"))
        #expect(html.contains("Hello &lt;b&gt;, see <a href=\"https://example.com\">https://example.com</a>."))
        #expect(html.contains("<blockquote><div class=\"lines\">what you\nwrote</div><blockquote><div class=\"lines\">before</div></blockquote></blockquote><div class=\"lines\">Bye</div>"))
        #expect(html.contains("data-line=\"7\""))
    }

    private let mixed = """
    Subject: Parts
    Content-Type: multipart/mixed; boundary="outer"

    ignored
    --outer
    Content-Type: multipart/related; boundary=inner

    --inner
    Content-Type: multipart/alternative; boundary="alt"

    --alt
    Content-Type: text/plain

    only text
    --alt
    Content-Type: text/html; charset=iso-8859-1
    Content-Transfer-Encoding: quoted-printable

    <html><head><style>p { color: red }</style><title>T</title></head><body style=3D"background:#eee" onload=3D"x()">=
    <p>caf=E9 <img src=3D"cid:pic@1"></p><script>bad()</script></body></html>
    --alt--
    --inner
    Content-Type: image/png; name="dot.png"
    Content-ID: <pic@1>
    Content-Transfer-Encoding: base64

    iVBORw==
    --inner--
    --outer
    Content-Type: application/pdf
    Content-Disposition: attachment; filename*0*=utf-8''r%C3%A5; filename*1="port.pdf"
    Content-Transfer-Encoding: base64

    AAAAAAAAAAAA
    --outer--
    """

    @Test func showsTheBestPartAndListsTheRest() {
        let html = page(mixed)
        #expect(!html.contains("only text") && html.contains("café") && !html.contains("bad()") && !html.contains("onload"))
        #expect(html.contains("&lt;style&gt;p { color: red }&lt;/style&gt;") && html.contains("&lt;div style=&quot;background:#eee&quot;"))
        #expect(html.contains("data:image/png;base64,iVBORw==") && !html.contains("dot.png"))
        #expect(html.contains("1 attachment") && html.contains("råport.pdf") && html.contains("application/pdf · 9 bytes"))
    }

    /// Nothing in the message can end the attribute it is in.
    @Test func keepsTheMessageInItsPlace() {
        let html = page("Content-Type: text/html\n\n\"></div><h1>Out</h1><!-- <p> --><!--><b>in</b><style>a{}</styLE ><p title='")
        #expect(!html.contains("<h1>Out") && !html.contains("<p>") && html.contains("&lt;b&gt;in&lt;/b&gt;"))
        #expect(html.contains("&lt;style&gt;a{}&lt;/style&gt;&amp;lt;p title=&#39;"))
    }

    @Test func readsFlowedText() {
        #expect(MailPage.plain("One line \nthat goes on.\nTwo\n-- \nMe", isFlowed: true) == "<div class=\"lines\">One line that goes on.\nTwo\n-- \nMe</div>")
    }

    @Test func survivesWhatIsNoMail() {
        #expect(page("").contains("No subject"))
        #expect(page("Content-Type: multipart/mixed; boundary=a\n\n--a").contains("no message"))
        let nested = (0..<200).map { "Content-Type: multipart/mixed; boundary=b\($0)\n\n--b\($0)\n" }.joined()
        _ = page(nested)
        for length in stride(from: 0, to: mixed.count, by: 7) { _ = page(String(mixed.prefix(length))) }
    }

    @Test func readsFields() {
        #expect(MailText.decodeWords("a =?x?= b =?utf-8?Q?c_d?=") == "a =?x?= b c d")
        #expect(MailText.people("Team: a@b.c, \"D; E\" <d@e.f>;").map(\.address) == ["a@b.c", "d@e.f"])
        #expect(MailText.date("1 Feb 2026 10:00 +0100") != nil && MailText.date("soon") == nil)
        #expect(MailPage.size(1) == "1 byte" && MailPage.size(1500) == "1.5 KB" && MailPage.size(25_000_000) == "25 MB")
    }
}
