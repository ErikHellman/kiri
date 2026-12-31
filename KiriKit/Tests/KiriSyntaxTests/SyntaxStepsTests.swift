#if os(macOS)
import Foundation
import KiriKit
import Testing
@testable import KiriSyntax

/// The steps of Expand Selection that come from the syntax tree.
@Suite struct SyntaxStepsTests {
    private struct Step: Equatable, CustomStringConvertible {
        let text: String
        let kind: SyntaxStep.Kind
        var description: String { "\(kind) \(text.debugDescription)" }
    }

    private func snapshot(_ id: String, _ text: String, timeout: TimeInterval = 2) throws -> SyntaxSnapshot {
        let grammar = try #require(SyntaxGrammar.forLanguage(id: id))
        return try #require(SyntaxParser(grammar: grammar, timeout: timeout)?.parse(NSString(string: text)))
    }

    /// The steps around the first `needle`, or around the caret `offset`
    /// units after its start.
    private func steps(_ id: String, _ text: String, _ needle: String, caret offset: Int? = nil) throws -> [Step] {
        let snapshot = try snapshot(id, text)
        let found = snapshot.text.range(of: needle)
        try #require(found.location != NSNotFound)
        let selection = offset.map { found.location + $0..<found.location + $0 } ?? found.location..<NSMaxRange(found)
        return snapshot.steps(around: selection).map {
            Step(text: snapshot.text.substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)), kind: $0.kind)
        }
    }

    private func texts(_ id: String, _ text: String, _ needle: String, caret: Int? = nil) throws -> [String] {
        try steps(id, text, needle, caret: caret).map(\.text)
    }

    @Test func json() throws {
        let text = #"{"a": {"b": [1, {"c": "hello world"}]}}"#
        #expect(try steps("json", text, "hello") == [
            Step(text: "hello world", kind: .inside),
            Step(text: #""hello world""#, kind: .string),
            Step(text: #""c": "hello world""#, kind: .inside),
            Step(text: #"{"c": "hello world"}"#, kind: .node),
            Step(text: #"1, {"c": "hello world"}"#, kind: .inside),
            Step(text: #"[1, {"c": "hello world"}]"#, kind: .node),
            Step(text: #""b": [1, {"c": "hello world"}]"#, kind: .inside),
            Step(text: #"{"b": [1, {"c": "hello world"}]}"#, kind: .node),
            Step(text: #""a": {"b": [1, {"c": "hello world"}]}"#, kind: .inside),
            Step(text: text, kind: .node),
        ])
    }

    @Test func yaml() throws {
        let text = "name: x\nlist:\n  - id: one\n    note: \"some words\"\n  - id: two\nend: 1\n"
        let item = "id: one\n    note: \"some words\""
        let list = "- \(item)\n  - id: two"
        let all = "name: x\nlist:\n  \(list)\nend: 1"
        #expect(try texts("yaml", text, "one") == ["one", "id: one", item, "- \(item)", list, "list:\n  \(list)", all])
        #expect(try steps("yaml", text, "words").prefix(3) == [
            Step(text: "some words", kind: .inside), Step(text: "\"some words\"", kind: .string),
            Step(text: "note: \"some words\"", kind: .node),
        ])
    }

    @Test func markdown() throws {
        let list = "- one two\n- three"
        let sub = "### Sub A1\n\nDeep."
        let part = "## Part A\n\nText one. Text two\nand three.\n\n\(list)\n\n\(sub)"
        let title = "# Title\n\nIntro.\n\n\(part)\n\n## Part B\n\nEnd."
        let text = title + "\n"
        #expect(try steps("markdown", text, "two\n-") .map(\.text) == [list, part, title])
        #expect(try steps("markdown", text, "one two").prefix(3) == [
            Step(text: "one two", kind: .prose), Step(text: "- one two", kind: .node), Step(text: list, kind: .node),
        ])
        #expect(try steps("markdown", text, "Text two") == [
            Step(text: "Text one. Text two\nand three.", kind: .prose), Step(text: part, kind: .node), Step(text: title, kind: .node),
        ])
        #expect(try texts("markdown", text, "Deep") == ["Deep.", sub, part, title])
    }

    @Test func python() throws {
        let line = "return self.g(x + NEEDLE, \"s\")"
        let branch = "if x:\n            \(line)"
        let function = "def f(self, x):\n        \(branch)"
        let text = "class A:\n    \(function)\n\nend = 1\n"
        let all = "class A:\n    \(function)"
        #expect(try steps("python", text, "NEEDLE") == [
            Step(text: "NEEDLE", kind: .node), Step(text: "x + NEEDLE", kind: .node),
            Step(text: "x + NEEDLE, \"s\"", kind: .inside), Step(text: "(x + NEEDLE, \"s\")", kind: .node),
            Step(text: "self.g(x + NEEDLE, \"s\")", kind: .node), Step(text: line, kind: .node),
            Step(text: branch, kind: .node), Step(text: function, kind: .node), Step(text: all, kind: .node),
            Step(text: "\(all)\n\nend = 1", kind: .node),
        ])
        // The marks of a string are named nodes here, with a letter before them.
        #expect(try steps("python", "a = f'b {c} d'\n", "b").prefix(3).suffix(2) == [
            Step(text: "b {c} d", kind: .inside), Step(text: "f'b {c} d'", kind: .string),
        ])
    }

    @Test func swift() throws {
        let text = "// Some words. More.\nfunc f() {\n    g(\"a b\")\n    h()\n}\n"
        #expect(try steps("swift", text, "words").first == Step(text: "// Some words. More.", kind: .prose))
        let body = "g(\"a b\")\n    h()"
        #expect(try steps("swift", text, "g(\"").suffix(4) == [
            Step(text: body, kind: .inside), Step(text: "{\n    \(body)\n}", kind: .node),
            Step(text: "func f() {\n    \(body)\n}", kind: .node), Step(text: String(text.dropLast()), kind: .node),
        ])
    }

    @Test func hcl() throws {
        let text = "a \"b\" {\n  c = \"some words\"\n}\n"
        let steps = try steps("hcl", text, "words")
        #expect(steps.prefix(3) == [
            Step(text: "some words", kind: .string), Step(text: "\"some words\"", kind: .node),
            Step(text: "c = \"some words\"", kind: .node),
        ])
    }

    /// A string that the grammar has no parts for, and one that is in the text of a page.
    @Test func quotes() throws {
        #expect(try texts("bash", "echo 'c d' e\n", "d'", caret: 0).prefix(3) == ["c d", "'c d'", "echo 'c d' e"])
        #expect(try texts("html", "<p class=\"a b\">x</p>\n", "a b", caret: 1).prefix(4)
            == ["a b", "\"a b\"", "class=\"a b\"", "p class=\"a b\""])
        // Not `a) + (b`.
        #expect(try texts("python", "(a) + (b)\n", "+") == ["(a) + (b)"])
    }

    /// The text in the quotes, then with them, also if there is only a `,`.
    @Test(arguments: [
        ("bash", "IFS=','\n", "'", ",", "','"), ("go", "package a\nvar b = ','\n", "'", nil, "','"),
        ("java", "class A { char c = ','; }\n", "'", nil, "','"), ("rust", "fn f() { let c = '-'; }\n", "'", "-", "'-'"),
        ("kotlin", "val e = \",\"\n", "\"", ",", "\",\""), ("swift", "let a = \"\"\n", "\"", nil, "\"\""),
        ("csharp", "var a = $\"hi {b} there\";\n", " there", "hi {b} there", "$\"hi {b} there\""),
        ("csharp", "var a = @\"raw text\";\n", "aw", "raw text", "@\"raw text\""),
        ("swift", "let a = #\"raw text\"#\n", "aw", "raw text", "#\"raw text\"#"),
        ("kotlin", "val a = \"hi ${b.c} there\"\n", " there", "hi ${b.c} there", "\"hi ${b.c} there\""),
        ("rust", "fn f() { let c = r#\"raw text\"#; }\n", "aw", "raw text", "r#\"raw text\"#"),
    ] as [(String, String, String, String?, String)])
    func strings(_ id: String, _ text: String, _ needle: String, _ inner: String?, _ outer: String) throws {
        let steps = try texts(id, text, needle, caret: 1)
        let at = try #require(steps.firstIndex(of: outer), "\(steps)")
        if let inner { #expect(at > 0 && steps[at - 1] == inner, "\(steps)") }
    }

    /// The parser counts the `>` of the empty line to the paragraph.
    @Test func aParagraphInAQuote() throws {
        let text = "> A quote. Two.\n> More quote.\n>\n> - in a list\n"
        #expect(try texts("markdown", text, "Two") == ["A quote. Two.\n> More quote.", String(text.dropLast())])
        #expect(try texts("markdown", "> a <b>\n", "a") == ["a <b>", "> a <b>"])
    }

    /// Where the parser failed, the line is a step.
    @Test(arguments: [
        ("yaml", "{{- if .a }}\nreplicas: 12\n{{- end }}\nb: 1\n", "replicas: 12", true), ("python", "def f():\n    y = g(1, 2\n    z = 3\n", "y = g(1, 2", true),
        ("yaml", "a: 1\nreplicas: 12\n", "replicas: 12", false), ("swift", "func f( {\n}\nfunc g() {\n  h()\n}\n", "h()", false),
    ])
    func linesWhereTheParserFailed(_ id: String, _ text: String, _ line: String, _ expected: Bool) throws {
        let snapshot = try snapshot(id, text)
        let found = snapshot.text.range(of: line)
        let range = found.location..<NSMaxRange(found)
        #expect(SyntaxStep.needsLine(range, in: snapshot.steps(around: range.upperBound - 1..<range.upperBound - 1)) == expected)
    }

    @Test func aCaretAtABorder() throws {
        let text = "f(g(1), x)\n"
        // After `g(1)`: that call, and no part that is only a mark.
        #expect(try texts("python", text, "g(1)", caret: 4) == ["(1)", "g(1)", "g(1), x", "(g(1), x)", "f(g(1), x)"])
        #expect(try texts("python", text, "x)", caret: 1).prefix(2) == ["x", "g(1), x"])
        #expect(try texts("python", text, "f(", caret: 0) == ["f", "f(g(1), x)"])
        // In the empty line, and at the end: nothing of the line before.
        #expect(try texts("python", "a = 1\n\nb = 2\n", "\nb", caret: 0) == ["a = 1\n\nb = 2"])
        #expect(try texts("markdown", "One.\n\nTwo.\n", "\nTwo", caret: 0) == ["One.\n\nTwo."])
    }

    @Test(arguments: SyntaxGrammar.supportedIDs)
    func everyPlaceHasGoodSteps(_ id: String) throws {
        let sample = try #require(samples.first { $0.id == id })
        for text in [sample.text, "", "\n", "👍 " + sample.text.replacingOccurrences(of: "\n", with: "\r\n"), String(sample.text.dropLast(9))] {
            let snapshot = try snapshot(id, text)
            for caret in 0...snapshot.text.length {
                let steps = snapshot.steps(around: caret..<caret)
                var last = 0
                for step in steps {
                    #expect(step.range.lowerBound <= caret && step.range.upperBound >= caret && !step.range.isEmpty)
                    #expect(step.range.lowerBound >= 0 && step.range.upperBound <= snapshot.text.length)
                    #expect(step.range.count >= last)
                    last = step.range.count
                }
                #expect(Set(steps.map(\.range)).count == steps.count, "\(caret) in \(text.debugDescription): \(steps)")
            }
        }
    }

    @Test func errorsAreNoSteps() throws {
        let text = "let a = 1\nfunc f( {\n  let b = [1, 2\n"
        let snapshot = try snapshot("swift", text)
        #expect(snapshot.tree.rootNode?.hasError == true)
        let errors = errorRanges(try #require(snapshot.tree.rootNode))
        #expect(!errors.isEmpty)
        let caret = snapshot.text.range(of: "1, 2").location
        let steps = snapshot.steps(around: caret..<caret)
        #expect(!steps.isEmpty)
        let named = steps.map(\.range)
        for error in errors where !error.sameAsANode { #expect(!named.contains(error.range)) }
    }

    /// The nodes that are an error, and whether a real node has the same range.
    private func errorRanges(_ node: SyntaxNode) -> [(range: Range<Int>, sameAsANode: Bool)] {
        var found: [(range: Range<Int>, sameAsANode: Bool)] = []
        for i in 0..<node.childCount {
            guard let child = node.child(at: i) else { continue }
            if child.nodeType == "ERROR" {
                let range = child.range.location..<NSMaxRange(child.range)
                let same = (0..<child.childCount).contains { child.child(at: $0)?.range == child.range } || child.range == node.range
                found.append((range, same))
            }
            found += errorRanges(child)
        }
        return found
    }

    /// (A press in the app has 16 ms. This is a debug build, in which each
    /// level takes a few times as long as in a release build.)
    @Test func deepNesting() throws {
        let depth = 20_000
        let text = String(repeating: "[", count: depth) + "1" + String(repeating: "]", count: depth)
        let snapshot = try snapshot("json", text, timeout: 20)
        let took = (0..<5).map { _ in
            ContinuousClock().measure { #expect(snapshot.steps(around: depth..<depth).count >= depth + 1) }
        }.min() ?? .zero
        #expect(took < timeLimit(.milliseconds(60)), "\(took)")
    }

    @Test func aLargeFileTakesNoTime() throws {
        let line = "  {\"id\": 1, \"name\": \"some words\", \"list\": [1, 2, 3]},\n"
        let text = "[\n" + String(repeating: line, count: 3_000_000 / line.utf16.count) + "  0\n]\n"
        let snapshot = try snapshot("json", text, timeout: 20)
        let caret = snapshot.text.range(of: "words", range: NSRange(location: 1_500_000, length: 1000)).location
        // (A selection of nearly all of the text, as after some steps.)
        for (selection, least) in [(caret..<caret, 6), (2..<snapshot.text.length - 2, 1)] {
            var count = 0
            let took = (0..<3).map { _ in ContinuousClock().measure { count = snapshot.steps(around: selection).count } }.min() ?? .zero
            #expect(count >= least)
            #expect(took < timeLimit(.milliseconds(16)), "\(selection): \(took)")
        }
    }
}
#endif
