import Foundation
import KiriKit
import Markdown
import Testing

/// What a Markdown text says is the same after Format Document, for the
/// parser of the preview: it reads the text before and after.
@Suite struct MarkdownFormatterMeaningTests {
    /// The blocks and the texts, where all the blanks between two words of a
    /// paragraph are one space.
    private func meaning(of text: String) -> String {
        func write(_ markup: any Markup, to out: inout String) {
            switch markup {
            case let text as Text: out += text.string.replacingOccurrences(of: "\t", with: " ")
            case is SoftBreak: out += " "
            case is LineBreak: out += "[break]"
            case let code as InlineCode: out += "`\(code.code)`"
            case let code as CodeBlock: out += "[code \(code.language ?? "")]" + code.code.replacingOccurrences(of: " ", with: "·")
            case let html as HTMLBlock: out += "[html]" + html.rawHTML.replacingOccurrences(of: " ", with: "·")
            case let html as InlineHTML: out += html.rawHTML
            default:
                out += "[\(type(of: markup))"
                if let link = markup as? Link { out += " \(link.destination ?? "") \(link.title ?? "")" }
                if let image = markup as? Image { out += " \(image.source ?? "") \(image.title ?? "")" }
                if let heading = markup as? Heading { out += " \(heading.level)" }
                out += "]"
                for child in markup.children { write(child, to: &out) }
                out += "[/]"
            }
        }
        var out = ""
        write(Document(parsing: text), to: &out)
        return out.split(separator: " ").joined(separator: " ").replacingOccurrences(of: "[break] ", with: "[break]")
    }

    private func check(_ text: String, _ name: String) async throws {
        let before = meaning(of: text)
        for (width, wrap) in [(1, ProseWrap.always), (30, .always), (80, .always), (0, .never)] {
            var options = FormatOptions()
            options.width = width
            options.proseWrap = wrap
            let out = try await MarkdownFormatter().format(FormatSource(text: text, fileName: name), options: options)
            #expect(meaning(of: out) == before, "\(name) in \(width) columns")
            let again = try await MarkdownFormatter().format(FormatSource(text: out, fileName: name), options: options)
            #expect(again == out, "\(name) in \(width) columns, a second time")
        }
    }

    @Test func theDocumentsOfKiri() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var files = ["README.md", "ARCHITECTURE.md", "AGENTS.md"].map { root.appendingPathComponent($0) }
        for folder in ["docs", "docs/help", "docs/release-notes"] {
            files += try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "md" }
        }
        #expect(files.count > 60)
        for file in files { try await check(String(contentsOf: file, encoding: .utf8), file.lastPathComponent) }
    }

    /// Texts of pieces of markup, the same in each run.
    @Test func mixedMarkup() async throws {
        let pieces = ["a", "foo", "bar baz", "- ", "* ", "1. ", "2) ", "> ", "# ", "---", "===", "-", "```", "`", "`a b`", "\\", "\\\n", "  \n", "\n", "\n", "\n\n",
                      " ", " ", "    ", "\t", "<div>", "</div>", "<b>", "<b x='c d'>", "<br>", "<!-- c d -->", "[", "]", "](", ")", "[a b](c)", "![a b](c \"d e\")",
                      "[x]: /u", "| a | b |\n|---|---|\n| c | d |\n", "***", "**", "_", "$", "{{ a b }}", "<http://a.b>", "é", "中文", "1.", ":", "+"]
        var state: UInt64 = 7
        func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % limit
        }
        for n in 0..<3000 {
            let text = (0..<(2 + next(12))).map { _ in pieces[next(pieces.count)] + (next(2) == 0 ? "" : " ") }.joined()
            try await check(text, "text \(n) \(text.debugDescription)")
        }
    }
}
