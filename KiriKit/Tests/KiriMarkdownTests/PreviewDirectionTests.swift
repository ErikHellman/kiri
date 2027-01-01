import Foundation
import KiriKit
import Testing
@testable import KiriMarkdown

/// The direction of the blocks in the previews (`PreviewDirection`): right
/// to left where the first letter is, and nothing said otherwise.
@Suite struct PreviewDirectionTests {
    private func html(_ text: String) -> String { MarkdownHTML.render(text).html }

    @Test(arguments: [
        ("# שלום", "<h1 id=\"שלום\" data-line=\"1\" dir=\"rtl\">"),
        ("שלום world", "<p data-line=\"1\" dir=\"rtl\">"),
        ("مرحبا", "<p data-line=\"1\" dir=\"rtl\">"),
        ("123 **שלום**", "<p data-line=\"1\" dir=\"rtl\">"),
        ("- אחת\n- שתיים", "<ul data-line=\"1\" dir=\"rtl\">"),
        ("1. אחת", "<ol data-line=\"1\" dir=\"rtl\">"),
        ("- [ ] משימה", "<ul class=\"tasks\" data-line=\"1\" dir=\"rtl\">"),
        ("> ציטוט", "<blockquote data-line=\"1\" dir=\"rtl\">"),
        ("> [!NOTE]\n> הערה", "<div class=\"alert alert-note\" data-line=\"1\" dir=\"rtl\">"),
        ("| שם | גיל |\n|---|---|\n| דנה | 9 |", "<div class=\"table\" data-line=\"1\" dir=\"rtl\">"),
    ])
    func aBlockFollowsItsFirstLetter(_ text: String, _ tag: String) {
        #expect(html(text).contains(tag), "\(html(text))")
        #expect(html(text).components(separatedBy: " dir=").count == 2, "once is enough: what is in it follows (\(html(text)))")
    }

    /// Code at the start of a sentence says nothing about the sentence.
    @Test func codePicturesAndTagsDoNotCount() {
        #expect(html("`git add` שומר").hasPrefix("<p data-line=\"1\" dir=\"rtl\">"))
        #expect(html("![picture](a.png) תמונה").hasPrefix("<p data-line=\"1\" dir=\"rtl\">"))
        #expect(html("<b>שלום</b> world").hasPrefix("<p data-line=\"1\" dir=\"rtl\">"))
        #expect(!html("`שלום` is a word").contains("dir="))
        #expect(!html("```\nשלום\n```").contains("dir="))
    }

    @Test func aBlockInsideAnotherSaysOnlyADifference() {
        let quote = html("> ציטוט\n>\n> English\n>\n> עוד")
        #expect(quote.contains("<p data-line=\"1\">ציטוט"))
        #expect(quote.contains("<p data-line=\"3\" dir=\"ltr\">English"))
        #expect(quote.contains("<p data-line=\"5\">עוד"))
        let other = html("> English\n>\n> ציטוט\n\nafter")
        #expect(other.contains("<blockquote data-line=\"1\">"))
        #expect(other.contains("<p data-line=\"3\" dir=\"rtl\">ציטוט"))
        #expect(other.contains("<p data-line=\"5\">after"))
        #expect(html("> ציטוט\n>\n> 123").contains("<p data-line=\"3\">123"), "no letter: as what it is in")
    }

    /// The bullets of a list, and of the lists in it, are on one side.
    @Test func aListInAListKeepsItsSide() {
        let list = html("- אחת\n  - two\n    - three\n- ארבע")
        #expect(list.components(separatedBy: "<ul").count == 4)
        #expect(list.components(separatedBy: "<ul data-line=\"1\" dir=\"rtl\">").count == 2)
        #expect(!list.contains("<ul data-line=\"2\" dir"))
        #expect(list.contains("dir=\"ltr\">two"))
    }

    @Test func theCellsOfATableFollowTheirOwn() {
        let table = html("| Name | Age |\n|---|:-:|\n| דנה | 9 |\n| Sol | 8 |")
        #expect(table.contains("<div class=\"table\" data-line=\"1\">"))
        #expect(table.contains("<td dir=\"rtl\">דנה</td>"))
        #expect(table.contains("<td style=\"text-align: center\">9</td>"))
        #expect(table.contains("<td>Sol</td>"))
    }

    @Test func aFileWithoutSuchLettersSaysNothing() {
        let text = """
        ---
        title: Hello
        tags: [a, b]
        ---
        # Title
        Text `code` Ελληνικά 漢字 é 😀
        > [!TIP]
        > quote
        - [x] one
          1. two
        | a | b |
        |---|---|
        | 1 | c |
        """
        #expect(!html(text).contains("dir="))
    }

    /// The author's own.
    @Test func theDirectionInHTMLOfTheFileStays() {
        #expect(html("<div dir=\"rtl\">\n\nשלום\n\n</div>").contains("<div dir=\"rtl\">"))
    }

    @Test func frontMatterValues() {
        let front = html("---\ntitle: שלום עולם\nauthor: Dana\ntags: [גינה, bees]\n---\n")
        #expect(front.contains("<th scope=\"row\">title</th><td dir=\"rtl\">שלום עולם</td>"))
        #expect(front.contains("<th scope=\"row\">author</th><td>Dana</td>"))
        #expect(front.contains("<li dir=\"rtl\">גינה</li><li>bees</li>"))
    }

    @Test func mails() {
        let mail = "From: =?utf-8?B?15PXoNeU?= <dana@example.com>\nSubject: =?utf-8?B?16nXnNeV150=?=\nContent-Type: text/plain; charset=utf-8\n\nשלום\n> ציטוט\n"
        let page = MailPage.html(mail)
        #expect(page.contains("<h1 dir=\"rtl\">שלום</h1>"), "\(page)")
        #expect(page.contains("<blockquote dir=\"rtl\">"))
    }

    /// The first line of a quote can be one without a letter.
    @Test func quotesInAMailSayOnlyADifference() {
        let plain = MailPage.plain("Hi\n> \n> ציטוט\n>> English\n>> שלום\n> עוד\n> > 1\nBye\n> Quote")
        let tags = plain.matches(of: /<blockquote[^>]*>/).map { String($0.output) }
        #expect(tags == ["<blockquote dir=\"rtl\">", "<blockquote dir=\"ltr\">", "<blockquote>", "<blockquote>"], "\(plain)")
    }

    /// The letters of tags and entities don't show.
    @Test func htmlIsAskedForWhatItShows() {
        #expect(PreviewDirection.attribute(ofHTML: "<b>&quot;שלום&quot;</b> <a href=\"mailto:a@b.c\">a@b.c</a>") == " dir=\"rtl\"")
        #expect(PreviewDirection.attribute(ofHTML: "<b>Dana</b> שלום").isEmpty)
        #expect(PreviewDirection.attribute(ofHTML: "1 &amp; 2").isEmpty)
        #expect(PreviewDirection.attribute(ofHTML: "1 <b").isEmpty)
    }

    @Test func calendars() {
        let text = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:פגישה\nLOCATION:חיפה\nDTSTART:20260105T100000Z\nEND:VEVENT\n"
            + "BEGIN:VTODO\nSUMMARY:לקנות דבש\nEND:VTODO\nEND:VCALENDAR\n"
        let page = CalendarPage.html(text)
        #expect(page.contains("<h2 dir=\"rtl\">פגישה</h2>"), "\(page)")
        #expect(page.contains("<dd dir=\"rtl\">חיפה</dd>"))
        #expect(page.contains("<b dir=\"rtl\">לקנות דבש</b>"))
    }

    /// Each level asks for its first letter.
    @Test func deepQuotesTakeNoTime() {
        let text = String(repeating: "> ", count: 60) + "שלום\n" + String(repeating: "\nעוד שורה `a` **b**\n", count: 2000)
        let time = ContinuousClock().measure { _ = html(text) }
        #expect(time < .seconds(3), "\(time)")
    }
}
