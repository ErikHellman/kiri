import Foundation
import Testing
@testable import KiriKit

@Suite struct FormatRequestTests {
    private func language(_ id: String) throws -> Language { try #require(Language.all.first { $0.id == id }) }

    private func run(_ text: String, selecting part: String? = nil, as id: String = "json", options: FormatOptions = FormatOptions()) async throws -> TextEdit? {
        let selection = try part.map { try #require(Range((text as NSString).range(of: $0))) } ?? 0..<0
        return try await FormatRequest(text: text, language: language(id), fileName: "a.\(id)", selection: selection, options: options).run()
    }

    private func applied(_ edit: TextEdit?, to text: String) -> String {
        edit.map { TextEdits([$0]).applied(to: text as NSString) } ?? text
    }

    @Test func theLanguagesThatCanBeFormatted() throws {
        for id in ["json", "yaml", "toml", "xml", "markdown"] { #expect(TextFormatters.canFormat(try language(id))) }
        for id in ["swift", "csv"] { #expect(!TextFormatters.canFormat(try language(id))) }
    }

    @Test func aTextThatIsInOrderGetsNoEdit() async throws {
        #expect(try await run("{\n  \"a\": 1\n}\n") == nil)
    }

    @Test func onlyTheLinesThatDifferChange() async throws {
        let text = "{\n  \"a\": 1,\n  \"b\":2,\n  \"é😀\": 3\n}\n"
        let edit = try #require(try await run(text))
        #expect(edit.text == "  \"b\": 2,\n")
        #expect(applied(edit, to: text) == "{\n  \"a\": 1,\n  \"b\": 2,\n  \"é😀\": 3\n}\n")
    }

    @Test func aSelection() async throws {
        let text = "{\n  \"a\": {\"x\":1},\n  \"b\": {\"x\":1}\n}\n"
        let edit = try await run(text, selecting: " {\"x\":1}\n")
        #expect(applied(edit, to: text) == "{\n  \"a\": {\"x\":1},\n  \"b\": {\n    \"x\": 1\n  }\n}\n")
    }

    @Test func aSelectionInYAMLIsWholeLines() async throws {
        let text = "a:\n  b:   1\n  c:    2\nd:   3\n"
        let edit = try await run(text, selecting: "  1\n  c: ", as: "yaml")
        #expect(applied(edit, to: text) == "a:\n  b: 1\n  c: 2\nd:   3\n")
    }

    @Test func onlySpacesSelectedInALineOfYAMLIsThatLine() async throws {
        let text = "a:    1\n\nb:    2\n"
        #expect(applied(try await run(text, selecting: "  ", as: "yaml"), to: text) == "a: 1\n\nb:    2\n")
        // Over a line break it is no line's.
        await #expect(throws: FormatError.self) { try await run(text, selecting: "\n\n", as: "yaml") }
    }

    @Test func anErrorInASelectionIsInThePlaceOfTheText() async throws {
        let text = "{\"é\": 1, \"b\": [1 2]}"
        do {
            _ = try await run(text, selecting: "[1 2]")
            Issue.record("no error")
        } catch let error as FormatError {
            #expect(error.offset == text.utf8.count - 3)
        }
        await #expect(throws: FormatError.self) { try await run("{ \"a\": 1 }", selecting: " ") }
    }

    @Test func allSelectedIsTheWholeText() async throws {
        var options = FormatOptions()
        options.finalNewline = true
        let text = "{\"a\":1}"
        #expect(applied(try await run(text, selecting: text, options: options), to: text) == "{\n  \"a\": 1\n}\n")
    }

    @Test func theLanguageOfAPastedText() {
        #expect(TextFormatters.language(of: "\n  {\"a\": 1}") == .json)
        #expect(TextFormatters.language(of: "[1]") == .json)
        #expect(TextFormatters.language(of: "<?xml version=\"1.0\"?><a/>") == .xml)
        #expect(TextFormatters.language(of: "a: 1") == nil)
        #expect(TextFormatters.language(of: "") == nil)
    }

    @Test func aProblemSaysWhere() {
        let text = "{\n  \"é😀\": x\n}"
        let offset = text.utf8.count - 3
        let problem = FormatProblem(FormatError("This is no value", at: offset), in: text)
        #expect(problem.line == 2)
        #expect(problem.column == 10)
        #expect(problem.text == "Line 2, column 10: This is no value. The text stays as it is.")
        #expect(FormatProblem(FormatError("Too large"), in: text).text == "Too large. The text stays as it is.")
        #expect(FormatProblem(FormatError("x", at: 0), in: "").column == 1)
        #expect(FormatProblem(FormatError("x", at: 99), in: "a\nb").line == 2)
    }

    @Test func theCaretStaysAtItsLetter() async throws {
        let text = "{\"a\":1,\"b\":[1,2],\"c\":3}"
        let edit = try #require(try await run(text))
        let out = applied(edit, to: text) as NSString
        for word in ["\"a\"", "1,\"b", "\"b\"", "2]", "\"c\"", "3}"] {
            let before = (text as NSString).range(of: word).location
            let after = edit.caret(from: before, in: text as NSString)
            #expect(out.character(at: after) == (text as NSString).character(at: before)
                || out.character(at: after - 1) == (text as NSString).character(at: before - 1), "\(word)")
        }
        #expect(edit.caret(from: 0, in: text as NSString) == 0)
        #expect(edit.caret(from: (text as NSString).length, in: text as NSString) == out.length)
    }

    @Test func theCaretStaysAtItsWordInAQuote() async throws {
        var options = FormatOptions()
        options.width = 9
        options.proseWrap = .always
        let text = "> aa bb cc dd ee\n\n- > ff gg hh\n  > ii\n\nend\nlast words\n"
        let edit = try #require(try await run(text, as: "markdown", options: options))
        let out = applied(edit, to: text) as NSString
        #expect(out == "> aa bb\n> cc dd\n> ee\n\n- > ff gg\n  > hh ii\n\nend last\nwords\n")
        for word in ["bb", "cc", "ee", "gg", "ii", "last", "words"] {
            let before = (text as NSString).range(of: word).location
            #expect(edit.caret(from: before, in: text as NSString, hasQuotes: true) == out.range(of: word).location, "\(word)")
        }
    }

    @Test func aSelectionInMarkdownIsItsParagraphs() async throws {
        var options = FormatOptions()
        options.width = 5
        options.proseWrap = .always
        options.finalNewline = true
        let text = "é aa bb\n\ncc dd\nee ff\n\n```\ngg hh ii\n```\n\njj kk ll"
        func formatted(_ part: String) async throws -> String { applied(try await run(text, selecting: part, as: "markdown", options: options), to: text) }
        #expect(try await formatted("d") == text)
        #expect(try await formatted("aa") == text.replacingOccurrences(of: "aa bb", with: "aa\nbb"))
        // Of the code in a selection nothing changes: the lines around it say what it is.
        #expect(try await formatted("hh") == text)
        #expect(try await formatted("hh ii\n```\n\njj") == text.replacingOccurrences(of: "kk ll", with: "kk\nll"))
    }

    @Test func aFileWithAnIgnoreCommentStays() async {
        for (id, text) in [("json", "{\n// prettier-ignore\n\"a\":  1}"), ("yaml", "# prettier-ignore\na:   1\n")] {
            await #expect(throws: FormatError.self) { try await run(text, as: id) }
        }
    }

    @Test func twiceIsTheSameAsOnce() async throws {
        for (id, text) in [("json", "{\"a\":[1,{\"b\":2}]}"), ("yaml", "a:\n    - b:   1\n      c: [1,2]\n"),
                           ("toml", "a=[1,\n2]\n"), ("xml", "<a><b><c/></b></a>")] {
            let once = applied(try await run(text, as: id), to: text)
            #expect(once != text)
            #expect(try await run(once, as: id) == nil)
        }
    }
}
