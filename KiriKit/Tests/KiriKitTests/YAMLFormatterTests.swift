import Foundation
import Testing
@testable import KiriKit

@Suite struct YAMLFormatterTests {
    private func yaml(_ text: String, _ options: FormatOptions = FormatOptions()) async throws -> String {
        try await laidOut(text, by: YAMLFormatter(), name: "a.yaml", options: options)
    }

    @Test func indentationAndBlanks() async throws {
        #expect(try await yaml("""
        a:
            b:   1
            c:
                 - x
                 -   y:   2
                     z: 3


        d:    [1,2,   3]
        e: {a: 1,b: 2}

        """) == """
        a:
          b: 1
          c:
            - x
            - y: 2
              z: 3

        d: [1, 2, 3]
        e: { a: 1, b: 2 }

        """)
    }

    @Test func aListUnderItsNameStaysWhereTheFileHasIt() async throws {
        #expect(try await yaml("a:\n- 1\n- 2\n") == "a:\n- 1\n- 2\n")
        #expect(try await yaml("a:\n    - 1\n    - 2\n") == "a:\n  - 1\n  - 2\n")
        #expect(try await yaml("a:\n- 1\n- 2\n", .prettier()) == "a:\n  - 1\n  - 2\n")
    }

    @Test func fourSpaces() async throws {
        #expect(try await yaml("a:\n  b:\n    c: 1\n", FormatOptions(indent: .spaces(4))) == "a:\n    b:\n        c: 1\n")
        // YAML has no tabs.
        #expect(try await yaml("a:\n    b: 1\n", FormatOptions(indent: .tabs)) == "a:\n  b: 1\n")
    }

    @Test func textsUnderABarKeepTheirLines() async throws {
        #expect(try await yaml("a: |\n     one\n       two\n\n     three\nb: >-\n    x\n    y\n")
            == "a: |\n  one\n    two\n\n  three\nb: >-\n  x\n  y\n")
        // The line break at the end belongs to the text.
        var options = FormatOptions()
        options.finalNewline = true
        #expect(try await yaml("a: |\n   x", options) == "a: |\n  x")
    }

    @Test func commentsAnchorsAndDocuments() async throws {
        let text = """
        # top
        ---
        base: &base   # the base
            a: 1
        # about b
        b:
            <<: *base
            c: !!str 5   # five
        ---
        second

        """
        #expect(try await yaml(text) == """
        # top
        ---
        base: &base # the base
          a: 1
        # about b
        b:
          <<: *base
          c: !!str 5 # five
        ---
        second

        """)
    }

    @Test func quotesChangeOnlyWithPrettier() async throws {
        #expect(try await yaml("a: 'x'\nb: \"y\"\n") == "a: 'x'\nb: \"y\"\n")
        #expect(try await yaml("a: 'x'\nb: 'say \"hi\"'\n", .prettier()) == "a: \"x\"\nb: 'say \"hi\"'\n")
        #expect(try await yaml("a: \"x\"\n", .prettier { $0.singleQuote = true }) == "a: 'x'\n")
    }

    @Test func aLongListOpensUp() async throws {
        let word = String(repeating: "a", count: 30)
        #expect(try await yaml("a: [\(word), \(word), \(word)]\n") == "a:\n  [\n    \(word),\n    \(word),\n    \(word),\n  ]\n")
    }

    @Test func whatItCantReadStays() async {
        let template = await refusal("a: 1\nb: {{ .Values.x }}\n", by: YAMLFormatter(), name: "a.yaml")
        #expect(template?.offset == 8)
        #expect(template?.message.contains("template") == true)
        for bad in ["a: 1\n  b: 2\n", "a:\n\tb: 1\n", "a: [1, 2\n", "a: \"x\n", "? a\n: b\n", "a: b: c\n", "- a\nb: 1\n"] {
            let error = await refusal(bad, by: YAMLFormatter(), name: "a.yaml")
            #expect(error != nil, "\(bad)")
        }
    }

    @Test func aPartOfAFile() async throws {
        var options = FormatOptions()
        options.base = "    "
        #expect(try await laidOut("a:   1\n    b:\n          - 2", by: YAMLFormatter(), name: "a.yaml", options: options, isFragment: true)
            == "a: 1\n    b:\n      - 2")
    }

    @Test func theMeaningSeesEveryChange() throws {
        func meaning(_ text: String) throws -> [UInt8] {
            let parser = YAMLParser(text)
            return YAMLMeaning.of(try parser.parse(), in: parser.source)
        }
        #expect(try meaning("a:   1\nb: [x,y]\n") == meaning("a: 1\nb:\n  [\n   x, y\n  ]\n"))
        #expect(try meaning("a: 'it''s'\n") == meaning("a: \"it's\"\n"))
        for (a, b) in [("a: 1\n", "a: 2\n"), ("a: 1\n", "a: '1'\n"), ("a:\n  b: 1\n", "a:\nb: 1\n"), ("- 1\n- 2\n", "- 1\n"),
                       ("a: |\n  x\n", "a: |-\n  x\n"), ("a: 1 # x\n", "a: 1\n"), ("a: &x 1\n", "a: 1\n"), ("a: b c\n", "a: b\n\n c\n")] {
            #expect(try meaning(a) != meaning(b), "\(a)\(b)")
        }
    }

    @Test func deepNestingIsRefusedAndNotACrash() async {
        for (deep, isFine) in [(YAMLParser.deepest - 1, true), (50_000, false)] {
            let flow = String(repeating: "[", count: deep) + String(repeating: "]", count: deep)
            let dashes = String(repeating: "- ", count: deep) + "a\n"
            for text in [flow, dashes] {
                let isDone = await onAQuarterOfTheStack { (try? YAMLFormatter().formatted(FormatSource(text: text, fileName: "a.yaml"), options: FormatOptions())) != nil }
                #expect(isDone == isFine)
            }
        }
        let names = (0..<(YAMLParser.deepest - 1)).map { String(repeating: "  ", count: $0) + "a:\n" }.joined()
        let isDone = await onAQuarterOfTheStack { (try? YAMLFormatter().formatted(FormatSource(text: names, fileName: "a.yaml"), options: FormatOptions())) != nil }
        #expect(isDone == true)
    }

    @Test func aLargeFileIsQuick() async throws {
        let item = "- id: 123456\n  name: Something\n  tags: [a, b, c]\n  nested:\n      x: 1.5\n      y: 'text'\n"
        let text = String(repeating: item, count: 12_000)
        let (out, time) = try await onLargeStack {
            try processorTime { try YAMLFormatter().formatted(FormatSource(text: text, fileName: "a.yaml"), options: FormatOptions()) }
        }
        #expect(time < timeLimit(.seconds(8)), "\(time)")
        #expect(out.hasPrefix("- id: 123456\n  name: Something\n  tags: [a, b, c]\n  nested:\n    x: 1.5\n"))
    }
}
