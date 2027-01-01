import Foundation
import Testing
@testable import KiriKit

/// `text` as `formatter` lays it out.
func laidOut(_ text: String, by formatter: any TextFormatter, name: String, options: FormatOptions = FormatOptions(),
             isFragment: Bool = false) async throws -> String {
    try await formatter.format(FormatSource(text: text, fileName: name, isFragment: isFragment), options: options)
}

/// The error for `text`, which has to give one.
func refusal(_ text: String, by formatter: any TextFormatter, name: String, isFragment: Bool = false) async -> FormatError? {
    do {
        let out = try await laidOut(text, by: formatter, name: name, isFragment: isFragment)
        Issue.record("no error, but: \(out)")
        return nil
    } catch {
        return error as? FormatError
    }
}

extension FormatOptions {
    static func prettier(width: Int = 80, _ change: (inout PrettierStyle) -> Void = { _ in }) -> FormatOptions {
        var options = FormatOptions()
        options.width = width
        var style = PrettierStyle()
        change(&style)
        options.prettier = style
        return options
    }
}

@Suite struct JSONFormatterTests {
    private func json(_ text: String, name: String = "a.json", _ options: FormatOptions = FormatOptions()) async throws -> String {
        try await laidOut(text, by: JSONFormatter(), name: name, options: options)
    }

    @Test func oneLineOpensUp() async throws {
        #expect(try await json(#"{"b":1,"a":{"c":[1,2,3],"d":[],"e":{}},"f":[{"x":null}]}"#) == """
        {
          "b": 1,
          "a": {
            "c": [1, 2, 3],
            "d": [],
            "e": {}
          },
          "f": [
            {
              "x": null
            }
          ]
        }
        """)
    }

    @Test func aListThatIsTooLongHasAnItemPerLine() async throws {
        let word = String(repeating: "a", count: 30)
        #expect(try await json(#"["\#(word)","\#(word)","\#(word)"]"#) == """
        [
          "\(word)",
          "\(word)",
          "\(word)"
        ]
        """)
        var options = FormatOptions()
        options.width = .max
        #expect(try await json(#"["\#(word)","\#(word)","\#(word)"]"#, options) == #"["\#(word)", "\#(word)", "\#(word)"]"#)
    }

    @Test func tokensStayLetterForLetter() async throws {
        let text = #"{"z":1.0,"a":1e5,"big":12345678901234567890.10,"z":"\u00e9\/ é","neg":-0}"#
        let out = try await json(text)
        for token in [#""z": 1.0"#, #""a": 1e5"#, "12345678901234567890.10", #""\u00e9\/ é""#, "-0"] { #expect(out.contains(token)) }
        #expect(out.filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace })
    }

    @Test func indentation() async throws {
        #expect(try await json(#"{"a":[{}]}"#, FormatOptions(indent: .tabs)) == "{\n\t\"a\": [{}]\n}")
        #expect(try await json(#"{"a":1}"#, FormatOptions(indent: .spaces(4))) == "{\n    \"a\": 1\n}")
    }

    @Test func theLineBreakAtTheEnd() async throws {
        #expect(try await json("[1]\n\n") == "[1]\n")
        #expect(try await json("[1]") == "[1]")
        var options = FormatOptions()
        options.finalNewline = true
        #expect(try await json("[1]", options) == "[1]\n")
        options.finalNewline = false
        #expect(try await json("[1]\n", options) == "[1]")
        #expect(try await json("[1]", .prettier()) == "[1]\n")
    }

    @Test func prettierKeepsAShortObjectOnItsLine() async throws {
        #expect(try await json(#"{"a":{"b":1}}"#, .prettier()) == "{ \"a\": { \"b\": 1 } }\n")
        #expect(try await json(#"{"a":1}"#, .prettier { $0.bracketSpacing = false }) == "{\"a\": 1}\n")
        #expect(try await json("{\n\"a\":1}", .prettier()) == "{\n  \"a\": 1\n}\n")
    }

    @Test func commentsStayWithTheirItems() async throws {
        #expect(try await json("""
        // first
        {"a":1, // one
        /* two */ "b":2,

        // three
        "c":[
        // none
        ]}
        """, name: "a.jsonc") == """
        // first
        {
          "a": 1, // one
          /* two */ "b": 2,

          // three
          "c": [
            // none
          ]
        }
        """)
    }

    @Test func json5() async throws {
        #expect(try await json("{a:'x',b:+.5,c:[0xFF,],}", name: "a.json5") == "{\n  a: 'x',\n  b: +.5,\n  c: [0xFF],\n}")
    }

    @Test func errorsNameThePlace() async {
        let missing = await refusal("{\"a\": 1,\n \"é\": 2 \"c\": 3}", by: JSONFormatter(), name: "a.json")
        // (In bytes: é is two.)
        #expect(missing?.offset == 18)
        #expect(missing?.message.isEmpty == false)
        for bad in ["{", "[1", "[1,,2]", "{\"a\"}", "{a:1}", "[1] 2", "\"a", "[nul]", "[01]", "[1.]", "{\"a\":1]", "[\"\\x\"]"] {
            let error = await refusal(bad, by: JSONFormatter(), name: "a.json")
            #expect(error != nil, "\(bad)")
        }
    }

    @Test func jsonLinesStay() async {
        let error = await refusal("{\"a\":1}\n{\"a\":2}\n", by: JSONFormatter(), name: "log.jsonl")
        #expect(error?.message.contains("JSON Lines") == true)
    }

    @Test func aPartOfAFile() async throws {
        var options = FormatOptions()
        options.base = "  "
        #expect(try await laidOut(#""a":{"b":1},"c":2"#, by: JSONFormatter(), name: "a.json", options: options, isFragment: true)
            == "\"a\": {\n    \"b\": 1\n  },\n  \"c\": 2")
    }

    @Test func deepNestingIsRefusedAndNotACrash() async {
        for (deep, isFine) in [(JSONParser.deepest - 1, true), (100_000, false)] {
            let text = String(repeating: "[", count: deep) + String(repeating: "]", count: deep)
            let objects = String(repeating: "{\"a\":", count: deep) + "1" + String(repeating: "}", count: deep)
            for text in [text, objects] {
                let isDone = await onAQuarterOfTheStack { (try? JSONFormatter().formatted(FormatSource(text: text, fileName: "a.json"), options: FormatOptions())) != nil }
                #expect(isDone == isFine)
            }
        }
    }

    @Test func aLargeFileIsQuick() async throws {
        let item = #"{"id":123456,"name":"Something","tags":["a","b","c"],"nested":{"x":1.5,"y":null}}"#
        let text = "[" + repeatElement(item, count: 25_000).joined(separator: ",") + "]"
        let (out, time) = try await onLargeStack {
            try processorTime { try JSONFormatter().formatted(FormatSource(text: text, fileName: "a.json"), options: FormatOptions()) }
        }
        #expect(time < timeLimit(.seconds(5)), "\(time)")
        #expect(out.hasPrefix("[\n  {\n    \"id\": 123456,"))
    }
}

/// Runs `work` with a quarter of the stack that the formatters get.
func onAQuarterOfTheStack<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
    try? await onLargeStack(4 << 20, work)
}
