import Foundation
import KiriKit
import Testing
@testable import KiriMarkdown

@Suite struct WikiLinkTests {
    private func html(_ text: String) -> String { MarkdownHTML.render(text).html }
    private func link(_ inner: String) throws -> WikiLink { try #require(WikiLink(inner)) }

    // MARK: Reading

    @Test func partsOfALink() throws {
        let plain = try link("Note")
        #expect(plain.note == "Note" && plain.heading == nil && plain.label == "Note")
        let all = try link("Folder/My Note#Some Heading|the label")
        #expect(all.note == "Folder/My Note" && all.heading == "Some Heading" && all.label == "the label")
        #expect(try link("Note#Heading").label == "Note > Heading")
        #expect(try link("Note | label ").label == "label")
        #expect(try link("Note|").label == "Note")
        #expect(try link("Note#Chapter#Part").heading == "Part")
        #expect(try link("Note#^4f2a").heading == nil)
        let here = try link("#Heading")
        #expect(here.note.isEmpty && here.heading == "Heading" && here.label == "Heading")
    }

    @Test(arguments: ["", "|label", "#", " -f file ", "a\nb", "\u{0}"])
    func noLink(_ inner: String) {
        #expect(WikiLink(inner) == nil)
    }

    @Test(arguments: ["Note", "Folder/Ångström & co", "a?b=c&d", "../up", "100% #Part one", "日本語#見出し", "C++ notes.md"])
    func addressAndBack(_ inner: String) throws {
        let link = try link(inner)
        let url = try #require(URL(string: link.address))
        #expect(WikiLink(url: url) == link)
        // The preview's other addresses are something else, and so is this one to them.
        #expect(MarkdownPage.fileURL(for: url) == nil)
    }

    @Test func otherAddressesAreNoNotes() throws {
        for text in ["https://note/?Note", "kiri-preview://file/Note.md", "kiri-preview://note/", "kiri-preview://note/?", "kiri-preview://note/?%20x"] {
            #expect(WikiLink(url: try #require(URL(string: text))) == nil, "\(text)")
        }
    }

    // MARK: In the page

    @Test func linksInAText() {
        #expect(html("See [[Note]] and [[Other|that]].")
                == "<p data-line=\"1\">See <a href=\"kiri-preview://note/?Note\">Note</a> and <a href=\"kiri-preview://note/?Other\">that</a>.</p>\n")
        #expect(html("[[#Far *Below*]]").contains("[[#Far <em>Below</em>]]"))
        #expect(html("[[#Far Below!]]").contains("<a href=\"#far-below\">Far Below!</a>"))
        #expect(html("# On [[Note]]").contains("<h1 id=\"on-note\" data-line=\"1\">On <a href="))
        #expect(html("- [ ] [[my_long_name]]").contains(">my_long_name</a>"))
        #expect(html("[[A & <b>|x < y]]").contains("[[A &amp; <b>"))
        #expect(html("[[A & B|x \"y\"]]").contains("<a href=\"kiri-preview://note/?A%20%26%20B\">x &quot;y&quot;</a>"))
    }

    @Test func linksInATable() {
        let table = html("| a | b |\n|---|---|\n| [[Note\\|label]] | [[Other]] |\n")
        #expect(table.contains("<td><a href=\"kiri-preview://note/?Note\">label</a></td>"))
        #expect(table.contains("<td><a href=\"kiri-preview://note/?Other\">Other</a></td>"))
    }

    @Test(arguments: ["`[[Note]]`", "```\n[[Note]]\n```", "![[Note]]", "[[ -f x ]]", "[[]]", "[[a], [b]]", "[[1, 2], [3, 4]]", "[[open", "a]] b"])
    func notALink(_ text: String) {
        #expect(!html(text).contains("<a "))
    }

    @Test func otherLinksStay() {
        // A link has no link in it, and one with a definition is Markdown's own.
        #expect(html("[see [[Note]] here](a.md)") == "<p data-line=\"1\"><a href=\"a.md\">see [[Note]] here</a></p>\n")
        #expect(html("[[1]](a.md)") == "<p data-line=\"1\"><a href=\"a.md\">[1]</a></p>\n")
        #expect(html("[[Note]]\n\n[Note]: a.md") == "<p data-line=\"1\">[<a href=\"a.md\">Note</a>]</p>\n")
        #expect(html("[[[Note]]]").contains(">[<a href=\"kiri-preview://note/?Note\">Note</a>]</p>"))
    }

    @Test func escapedBracketsShow() {
        #expect(html("\\[[Note]] and \\[\\[Note]]") == "<p data-line=\"1\">[[Note]] and [[Note]]</p>\n")
        // The other links of such a file are links still, in a table too.
        let text = html("---\na: 1\n---\n\\[[No]] [[Yes]]\n\n| a | b |\n|---|---|\n| [[In|x]] [[In\\|label]] |\n")
        #expect(text.contains("[[No]] <a href=\"kiri-preview://note/?Yes\">Yes</a>"))
        #expect(text.contains("<a href=\"kiri-preview://note/?In\">label</a>"))
    }

    /// What each `[[N]]` of a line is in the page: a link, text or code.
    @Test(arguments: [
        ("`[[N]]` \\[[N]]", "code text"), ("\\[[N]] `[[N]]` [[N]]", "text code link"), ("[[N]] \\[[N]] [[N]]", "link text link"),
        ("``a ` [[N]]`` \\[[N]]", "code text"), ("\\`[[N]]\\` \\[[N]]", "link text"), ("` [[N]] `` \\[[N]]", "link text"),
        ("[[N]\\] [[N]]", "text link"), ("\\[\\[N]] [[N]]", "text link"), ("![[N]] \\[[N]] [[N]]", "text text link"),
        ("[a [[N]] b](a.md) \\[[N]]", "text text"), ("**\\[[N]]** *[[N]]*", "text link"),
        ("> - \\[[N]]\n>    [[N]] \\[[N]]", "text link text"),
        ("| a | b |\n|---|---|\n| `[[N]]` \\[[N]] | x \\| [[N]] `q` \\[[N]] |", "code text link text")
    ])
    func escapedAndNotInALine(_ text: String, _ kinds: String) {
        // (Each of them shows its name, so what is before the name tells them apart.)
        let page = html(text)
        let found = page.matches(of: /(<code>[^<]*\[\[|\[\[|note\/\?N">)N/).map {
            $0.output.1.hasPrefix("<code>") ? "code" : $0.output.1.hasPrefix("note") ? "link" : "text"
        }
        #expect(found.joined(separator: " ") == kinds, "\(page)")
    }

    @Test func aBackslashInANameStays() {
        #expect(html("\\[[No]] [[a\\b]]").contains("<a href=\"kiri-preview://note/?a%5Cb\">a\\b</a>"))
    }

    @Test func escapedBracketsShowWithWindowsLineEnds() {
        let text = html("One\r\n\r\n\\[[No]] [[Yes]]\r\n")
        #expect(text.contains("[[No]] <a href=\"kiri-preview://note/?Yes\">Yes</a>"), "\(text)")
    }

    @Test func whetherAFileMayHaveLinks() {
        for text in ["[[", "a [[b]]", "[a] [ [[", "é [[", "a[[[" ] { #expect(WikiLink.mayBe(in: text), "\(text)") }
        for text in ["", "[", "a [", "[a][b] [ [", "\\[\\[a]]", "]]"] { #expect(!WikiLink.mayBe(in: text), "\(text)") }
    }

    @Test func manyBracketsTakeNoTime() {
        let clock = ContinuousClock()
        let texts = [String(repeating: "[", count: 200_000), String(repeating: "[[a", count: 100_000),
                     String(repeating: "[[a]", count: 100_000), String(repeating: "[[Note]] ", count: 50_000)]
        for text in texts {
            let time = clock.measure { _ = WikiLink.pieces(of: text) }
            #expect(time < timeLimit(.seconds(1)), "\(text.prefix(8))…: \(time)")
        }
        for text in ["\\[[a]] [[b]] ", "\\[[a]] ` `` [[a]] ", "\\[[a ` "].map({ String(repeating: $0, count: 20_000) }) {
            let time = clock.measure { _ = html(text) }
            #expect(time < timeLimit(.seconds(1)), "\(text.prefix(12))…: \(time)")
        }
    }

    // MARK: The file

    private let paths = ["Home.md", "README", "plan.pdf", "Work/Plan.md", "Work/Log.markdown", "Home/Plan.md", "Home/Old/Deep.md", "Work/Old/Log.md"]

    @Test func findsTheNote() throws {
        #expect(try link("home").find(in: paths, from: "") == "Home.md")
        #expect(try link("Deep").find(in: paths, from: "Work") == "Home/Old/Deep.md")
        #expect(try link("old/deep").find(in: paths, from: nil) == "Home/Old/Deep.md")
        #expect(try link("Home.md").find(in: paths, from: "Work") == "Home.md")
        #expect(try link("plan.pdf").find(in: paths, from: "Work") == "plan.pdf")
        #expect(try link("readme").find(in: paths, from: "Work") == "README")
        #expect(try link("eep").find(in: paths, from: "") == nil)
        #expect(try link("Nothing").find(in: paths, from: "") == nil)
    }

    /// The order decides between `Log.md` and `Log.markdown`, so it is always the same.
    @Test func fileNamesHaveAnOrder() throws {
        #expect(try link("Log").fileNames == ["Log.md", "Log.markdown", "Log.mdown", "Log.mdx", "Log.mkd", "Log"])
        #expect(try link("/Log.MD").fileNames == ["Log.MD"])
    }

    @Test func theNearestNoteWins() throws {
        #expect(try link("Plan").find(in: paths, from: "Work") == "Work/Plan.md")
        #expect(try link("Plan").find(in: paths, from: "Home") == "Home/Plan.md")
        // Of two that are as near, the first of the list; `.md` before others.
        #expect(try link("Plan").find(in: paths, from: "") == "Work/Plan.md")
        #expect(try link("Log").find(in: paths, from: nil) == "Work/Old/Log.md")
        // A place from the top comes before the same name deeper down.
        #expect(try link("Home/Plan").find(in: ["Work/Home/Plan.md", "Home/Plan.md"], from: "Other") == "Home/Plan.md")
        #expect(try link("/Home").find(in: ["Work/Home.md", "Home.md"], from: "Work") == "Home.md")
    }

    @Test func upFromAFolderButNotOutOfTheTop() throws {
        #expect(try link("../Plan").find(in: paths, from: "Home/Old") == "Home/Plan.md")
        #expect(try link("./Deep").find(in: paths, from: "Home/Old") == "Home/Old/Deep.md")
        #expect(try link("../Home").find(in: paths, from: "Work") == "Home.md")
        #expect(try link("../../Home").find(in: paths, from: "Work") == nil)
        #expect(try link("../Home").find(in: paths, from: nil) == nil)
        #expect(try link("../Home").goesUp && !link("..Home").goesUp)
    }

    /// A Mac's disk can have "é" as two characters where the note has one.
    @Test func accentsAreTheSameInBothForms() throws {
        #expect(try link("Caf\u{E9}").find(in: ["x/Cafe\u{301}.md"], from: "") == "x/Cafe\u{301}.md")
    }

    @Test func aFullFolderIsQuick() throws {
        let paths = (0..<20_000).map { "Folder \($0 % 200)/Sub/Some note number \($0).md" }
        let link = try link("some note number 19999")
        let time = ContinuousClock().measure { #expect(link.find(in: paths, from: "Folder 3") == paths[19_999]) }
        #expect(time < timeLimit(.seconds(1)), "\(time)")
    }

    // MARK: The heading

    @Test func lineOfAHeading() {
        let text = "---\na: 1\n---\n# One\n\n```\n# Two\n```\n\n## Two, *again*!\n\nThree\n=====\n"
        #expect(MarkdownHTML.line(ofHeading: "one", in: text) == 4)
        #expect(MarkdownHTML.line(ofHeading: "Two, again", in: text) == 10)
        #expect(MarkdownHTML.line(ofHeading: "Three", in: text) == 12)
        #expect(MarkdownHTML.line(ofHeading: "Two", in: text) == nil)
    }
}
