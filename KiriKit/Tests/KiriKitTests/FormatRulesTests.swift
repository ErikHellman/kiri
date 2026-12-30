import Foundation
import Testing
@testable import KiriKit

@Suite struct FormatRulesTests {
    /// The options for a file in a folder with `files`.
    private func options(for path: String = "/p/a.json", _ files: [String: String], detected: IndentStyle? = nil, picked: IndentStyle? = nil) -> FormatOptions {
        let rules = FormatRules(for: path, read: { files[$0] }, exists: { files[$0] != nil })
        let language = Language.detect(fileName: path)
        var indentation = Indentation(setting: .tabs)
        indentation.detected = detected
        indentation.picked = picked
        indentation.language = language.indent
        return rules.options(for: language, indentation: indentation)
    }

    @Test func withoutRules() {
        #expect(options([:]) == FormatOptions(indent: .spaces(2)))
        #expect(options([:], detected: .spaces(4)) == FormatOptions(indent: .spaces(4)))
        #expect(options([:], detected: .spaces(4), picked: .tabs).indent == .tabs)
        #expect(options(for: "/p/a.toml", [:]).indent == .spaces(2))
        #expect(options(for: "/p/a.yaml", [:], picked: .tabs).indent == .spaces(2))
    }

    @Test func editorConfig() {
        let files = ["/.editorconfig": """
        [*]
        indent_style = space
        indent_size = 4
        max_line_length = 120
        insert_final_newline = true
        end_of_line = CRLF
        [*.yaml]
        indent_size = 2
        max_line_length = off
        insert_final_newline = false
        """]
        let json = options(files, detected: .spaces(3))
        #expect(json.indent == .spaces(4))
        #expect(json.width == 120)
        #expect(json.finalNewline == true)
        #expect(json.lineEnding == .crlf)
        #expect(json.prettier == nil)
        let yaml = options(for: "/p/a.yaml", files)
        #expect(yaml.indent == .spaces(2))
        #expect(yaml.width == FormatRules.anyWidth)
        #expect(yaml.finalNewline == false)
        #expect(options(files, picked: .spaces(8)).indent == .spaces(8))
        // Tabs are not for YAML: there it stays as it is.
        let tabs = ["/p/.editorconfig": "[*]\nindent_style = tab\n"]
        #expect(options(tabs).indent == .tabs)
        #expect(options(for: "/p/a.yaml", tabs, detected: .spaces(4)).indent == .spaces(4))
        // Nonsense is nothing.
        #expect(options(["/p/.editorconfig": "[*]\nmax_line_length = wide\nend_of_line = x\ninsert_final_newline = unset\n"]) == FormatOptions(indent: .spaces(2)))
    }

    @Test func prettierInEachForm() {
        for (name, text) in [
            (".prettierrc", "{ \"tabWidth\": 4, \"printWidth\": 100, \"singleQuote\": true }"),
            (".prettierrc", "# ours\ntabWidth: 4\nprintWidth: 100\nsingleQuote: true\n"),
            (".prettierrc.json", "{\"tabWidth\":4,\"printWidth\":100,\"singleQuote\":true}"),
            (".prettierrc.yaml", "tabWidth: 4\nprintWidth: 100\nsingleQuote: true\n"),
            (".prettierrc.json5", "// ours\n{tabWidth: 4, printWidth: 100, singleQuote: true,}"),
            ("package.json", "{\"name\":\"x\",\"prettier\":{\"tabWidth\":4,\"printWidth\":100,\"singleQuote\":true}}"),
            ("package.yaml", "name: x\nprettier:\n  tabWidth: 4\n  printWidth: 100\n  singleQuote: true\n"),
        ] {
            let options = options(for: "/p/sub/a.json", ["/p/" + name: text], detected: .tabs)
            #expect(options.indent == .spaces(4), "\(name)")
            #expect(options.width == 100, "\(name)")
            #expect(options.prettier?.singleQuote == true, "\(name)")
            #expect(options.finalNewline == true)
        }
    }

    @Test func prettierGoesBeforeEditorConfig() {
        let editorConfig = "[*]\nindent_style = tab\nindent_size = 3\nmax_line_length = 90\nend_of_line = crlf\n"
        let both = options(["/p/.editorconfig": editorConfig, "/p/.prettierrc": "{\"useTabs\": false, \"endOfLine\": \"lf\"}"], detected: .spaces(8))
        #expect(both.indent == .spaces(3))
        #expect(both.width == 90)
        #expect(both.lineEnding == .lf)
        // What neither says is Prettier's own, not what the text has.
        #expect(options(["/p/.prettierrc": "{}"], detected: .spaces(8)).indent == .spaces(2))
        #expect(options(["/p/.prettierrc": "useTabs: true"]).indent == .tabs)
        #expect(options(for: "/p/a.yaml", ["/p/.prettierrc": "useTabs: true\ntabWidth: 4"]).indent == .spaces(4))
        #expect(options(["/p/.prettierrc": "{}"], picked: .tabs).indent == .tabs)
    }

    @Test func theNearestPrettierConfigurationCounts() {
        let files = ["/p/.prettierrc": "tabWidth: 4", "/p/sub/package.json": "{\"name\": \"x\"}", "/p/sub/.prettierrc.yml": "tabWidth: 8"]
        #expect(options(for: "/p/sub/a.json", files).indent == .spaces(8))
        #expect(options(for: "/p/other/a.json", files).indent == .spaces(4))
        #expect(options(for: "/a.json", files).prettier == nil)
    }

    @Test func overrides() {
        let files = ["/p/.prettierrc": """
        {"tabWidth": 2, "overrides": [
          {"files": "*.json", "options": {"tabWidth": 4}},
          {"files": ["legacy/**/*.json", "./x/*.json"], "excludeFiles": "legacy/new/*.json", "options": {"tabWidth": 8}}
        ]}
        """]
        #expect(options(for: "/p/a.yaml", files).indent == .spaces(2))
        #expect(options(for: "/p/b/a.json", files).indent == .spaces(4))
        #expect(options(for: "/p/legacy/b/a.json", files).indent == .spaces(8))
        #expect(options(for: "/p/legacy/new/a.json", files).indent == .spaces(4))
        #expect(options(for: "/p/x/a.json", files).indent == .spaces(8))
    }

    @Test func aConfigurationThatIsAProgramIsNotRun() {
        for (name, text) in [("prettier.config.js", "module.exports = { tabWidth: 8 }"), (".prettierrc.toml", "tabWidth = 8"),
                             ("package.json", "{\"prettier\": \"@company/prettier-config\"}"), (".prettierrc", "{ broken"), (".prettierrc.mjs", "")] {
            let options = options(["/p/" + name: text], detected: .spaces(4))
            #expect(options.prettier == PrettierStyle(), "\(name)")
            #expect(options.indent == .spaces(4), "\(name)")
        }
    }

    @Test func theLinesOfMarkdown() {
        func wrap(_ files: [String: String]) -> (ProseWrap?, Int) {
            let options = options(for: "/p/a.md", files)
            return (options.proseWrap, options.width)
        }
        #expect(wrap([:]) == (nil, 80))
        #expect(wrap(["/p/.editorconfig": "[*.md]\nmax_line_length = 100\n"]) == (.always, 100))
        #expect(wrap(["/p/.editorconfig": "[*.json]\nmax_line_length = 100\n"]) == (nil, 80))
        #expect(wrap(["/p/.editorconfig": "[*]\nmax_line_length = off\n"]).0 == .preserve)
        // Prettier leaves the lines, unless it is told not to.
        #expect(wrap(["/p/.prettierrc": "printWidth: 90"]) == (nil, 90))
        #expect(wrap(["/p/.prettierrc": "{\"printWidth\": 90, \"proseWrap\": \"always\"}"]) == (.always, 90))
        #expect(wrap(["/p/.prettierrc": "proseWrap: never"]).0 == .never)
        let editorConfig = "[*]\nmax_line_length = 70\n"
        #expect(wrap(["/p/.editorconfig": editorConfig, "/p/.prettierrc": "proseWrap: preserve"]).0 == .preserve)
        #expect(wrap(["/p/.editorconfig": editorConfig, "/p/.prettierrc": "proseWrap: always"]) == (.always, 70))
        #expect(wrap(["/p/.editorconfig": editorConfig, "/p/.prettierrc": "printWidth: 90"]) == (.always, 70))
    }

    @Test func onDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "KiriFormatRules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("root = true\n[*]\nindent_size = 3\nindent_style = space\n".utf8).write(to: folder.appending(path: ".editorconfig"))
        try Data("printWidth: 77\n".utf8).write(to: folder.appending(path: ".prettierrc"))
        let options = FormatRules(for: folder.appending(path: "sub/untitled.json")).options(for: .json, indentation: Indentation())
        #expect(options.indent == .spaces(3))
        #expect(options.width == 77)
    }
}
