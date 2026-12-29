import Foundation
import Testing
@testable import KiriKit

@Suite struct TOMLFormatterTests {
    private func toml(_ text: String, _ options: FormatOptions = FormatOptions()) async throws -> String {
        try await laidOut(text, by: TOMLFormatter(), name: "Cargo.toml", options: options)
    }

    @Test func layout() async throws {
        #expect(try await toml("""
        a   =   1
        [ x . "y z" ]
          b=[1,2,
        3]   # c



        [[q]]
        c={a=1,b = [ ]}
        d=1979-05-27 07:32:00

        """) == """
        a = 1
        [x."y z"]
        b = [1, 2, 3] # c

        [[q]]
        c = { a = 1, b = [] }
        d = 1979-05-27 07:32:00

        """)
    }

    @Test func aListOverLinesStaysOpenWithItsComments() async throws {
        #expect(try await toml("a=[\n 1, # one\n # two\n 2\n]\n") == "a = [\n  1, # one\n  # two\n  2\n]\n")
        let word = String(repeating: "a", count: 40)
        #expect(try await toml("a = [\"\(word)\",\"\(word)\"]") == "a = [\n  \"\(word)\",\n  \"\(word)\",\n]")
    }

    @Test func textsOverLinesStay() async throws {
        let text = "a = \"\"\"\n  x   \n\n\n y = 1\"\"\"\nb = '''\n[t]\n'''\n"
        #expect(try await toml(text) == text)
    }

    @Test func errors() async {
        for bad in ["a = \n", "a\n", "[a\n", "a = [1, 2\n", "a = \"x\n", "a = 1 b = 2\n", "= 1\n", "a = { b = 1\n"] {
            let error = await refusal(bad, by: TOMLFormatter(), name: "a.toml")
            #expect(error != nil, "\(bad)")
        }
    }

    @Test func deepNestingIsRefusedAndNotACrash() async {
        let text = "a = " + String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)
        let isDone = await onAQuarterOfTheStack { (try? TOMLFormatter().formatted(FormatSource(text: text, fileName: "a.toml"), options: FormatOptions())) == nil }
        #expect(isDone == true)
    }
}

@Suite struct XMLFormatterTests {
    private func xml(_ text: String, _ options: FormatOptions = FormatOptions()) async throws -> String {
        try await laidOut(text, by: XMLFormatter(), name: "a.xml", options: options)
    }

    @Test func elementsOnTheirLines() async throws {
        #expect(try await xml(#"<?xml version="1.0"?><a x="1"   y = "2"><b/><!-- c --><d><e>1</e><f /></d></a>"#) == """
        <?xml version="1.0"?>
        <a x="1" y="2">
          <b/>
          <!-- c -->
          <d>
            <e>1</e>
            <f />
          </d>
        </a>
        """)
    }

    @Test func anElementWithTextStaysAsItIs() async throws {
        let text = "<a>\n  <p>One  <b>two</b>\n three</p>\n  <s>  </s>\n  <c><![CDATA[ <x> ]]></c>\n</a>\n"
        #expect(try await xml(text) == text)
        let preserved = "<a xml:space=\"preserve\"> <b/>  <c/></a>"
        #expect(try await xml(preserved) == preserved)
        // A space between two elements on a line can be one between words.
        let words = "<p><b>1</b> <i>2</i></p>"
        #expect(try await xml(words) == words)
    }

    @Test func attributesKeepTheirLines() async throws {
        #expect(try await xml("<a>\n<b x=\"1\"\n      y=\"2\"/>\n</a>", FormatOptions(indent: .spaces(4)))
            == "<a>\n    <b x=\"1\"\n        y=\"2\"/>\n</a>")
    }

    @Test func aPropertyListIsAsXcodeWritesIt() async throws {
        let text = "<plist version=\"1.0\">\n<dict>\n\t<key>a</key>\n\t<true/>\n</dict>\n</plist>\n"
        #expect(try await xml(text, FormatOptions(indent: .tabs)) == text)
        #expect(try await xml("<plist version=\"1.0\"><dict><key>a</key><true/></dict></plist>\n", FormatOptions(indent: .tabs)) == text)
    }

    @Test func errors() async {
        for bad in ["<a>", "<a></b>", "<a", "</a>", "<a/><b/>", "text", "<a x=1/>", "<a><!-- </a>", "<a x=\"1/>"] {
            let error = await refusal(bad, by: XMLFormatter(), name: "a.xml")
            #expect(error != nil, "\(bad)")
        }
    }

    @Test func deepNestingIsRefusedAndNotACrash() async {
        for (deep, isFine) in [(XMLParts.deepest - 1, true), (50_000, false)] {
            let text = String(repeating: "<a>", count: deep) + String(repeating: "</a>", count: deep)
            let isDone = await onAQuarterOfTheStack { (try? XMLFormatter().formatted(FormatSource(text: text, fileName: "a.xml"), options: FormatOptions())) != nil }
                #expect(isDone == isFine)
        }
    }
}
