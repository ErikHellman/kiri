import Foundation
import Testing
@testable import KiriKit

@Suite struct EditorConfigTests {
    private func matches(_ pattern: String, _ path: String) -> Bool { EditorConfig.Pattern(pattern).matches(Array(path)) }

    @Test func aPatternWithoutASlashMatchesTheNameInAnyFolder() {
        #expect(matches("*", "a.swift"))
        #expect(matches("*", "a/b/c.swift"))
        #expect(matches("*.swift", "a.swift"))
        #expect(matches("*.swift", "a/b/c.swift"))
        #expect(!matches("*.swift", "a.swiftx"))
        #expect(matches("Makefile", "sub/Makefile"))
        #expect(!matches("Makefile", "sub/MyMakefile"))
        #expect(matches("?.c", "sub/a.c"))
        #expect(!matches("?.c", "sub/ab.c"))
    }

    @Test func aPatternWithASlashStartsAtTheFolder() {
        #expect(matches("/a.c", "a.c"))
        #expect(!matches("/a.c", "sub/a.c"))
        #expect(matches("src/*.c", "src/a.c"))
        #expect(!matches("src/*.c", "src/sub/a.c"))
        #expect(!matches("src/*.c", "x/src/a.c"))
        #expect(matches("src/**.c", "src/sub/a.c"))
        #expect(matches("src/**/a.c", "src/a.c"))
        #expect(matches("src/**/a.c", "src/x/y/a.c"))
        #expect(!matches("src/**/a.c", "src/xa.c"))
        #expect(matches("**/a.c", "a.c"))
    }

    @Test func sets() {
        #expect(matches("[ab].c", "a.c"))
        #expect(!matches("[ab].c", "c.c"))
        #expect(matches("[!ab].c", "c.c"))
        #expect(!matches("[!ab].c", "a.c"))
        #expect(matches("[a-c0-9].c", "b.c"))
        #expect(matches("[a-c0-9].c", "7.c"))
        #expect(!matches("[a-c].c", "d.c"))
        // Without an end they are characters.
        #expect(matches("[ab.c", "[ab.c"))
        #expect(matches("[]", "[]"))
    }

    @Test func braces() {
        #expect(matches("*.{js,ts}", "a.ts"))
        #expect(!matches("*.{js,ts}", "a.tsx"))
        #expect(matches("{Makefile,*.mk}", "sub/b.mk"))
        #expect(matches("*.{js,ts{,x}}", "a.tsx"))
        #expect(matches("*.{js,ts{,x}}", "a.ts"))
        #expect(matches("{src,lib}/**.js", "lib/a/b.js"))
        // One choice is none, and braces without an end are characters.
        #expect(matches("{single}.b", "{single}.b"))
        #expect(!matches("{single}.b", "single.b"))
        #expect(matches("{a,b", "{a,b"))
        #expect(matches("{}", "{}"))
    }

    @Test func numbers() {
        #expect(matches("a{1..12}.c", "a7.c"))
        #expect(matches("a{1..12}.c", "a12.c"))
        #expect(!matches("a{1..12}.c", "a13.c"))
        #expect(matches("a{-3..3}.c", "a-2.c"))
        #expect(matches("a{3..1}.c", "a2.c"))
        #expect(!matches("a{1..12}.c", "a99999999999999999999999999.c"))
    }

    @Test func escapes() {
        #expect(matches("a\\*.c", "a*.c"))
        #expect(!matches("a\\*.c", "ab.c"))
        #expect(matches("\\{a,b\\}", "{a,b}"))
        #expect(matches("a\\", "a\\"))
    }

    @Test func aPatternMadeToBeSlowIsnt() {
        let path = String(repeating: "a", count: 1000)
        let took = ContinuousClock().measure {
            #expect(!matches(String(repeating: "*a", count: 500) + "b", path))
            #expect(!matches(String(repeating: "{", count: 1000), path))
            #expect(!matches(String(repeating: "{a,", count: 200) + String(repeating: "}", count: 200), path))
            #expect(!matches(String(repeating: "*", count: 100_000), path))
        }
        #expect(took < timeLimit(.seconds(2)))
    }

    // MARK: Files

    private func indent(_ path: String, _ files: [String: String]) -> EditorConfig.Indent {
        EditorConfig.indent(for: path) { files[$0] }
    }

    @Test func sections() {
        let files = ["/p/.editorconfig": """
        \u{FEFF}# A comment
        root = true
        indent_size = 7

        [*]
        indent_style = space
        indent_size = 4
        end_of_line = lf

        ; Another
        [*.{yml,json}]
        Indent_Size=2 ; two

        [Makefile]
        indent_style = TAB
        """]
        #expect(indent("/p/a.swift", files) == .init(style: .space, size: 4))
        #expect(indent("/p/sub/a.yml", files) == .init(style: .space, size: 2))
        #expect(indent("/p/Makefile", files) == .init(style: .tab, size: 4))
        #expect(indent("/other/a.swift", files) == .init())
    }

    @Test func nearerFilesWinUpToTheRoot() {
        let files = [
            "/.editorconfig": "[*]\nindent_style = tab\nindent_size = 8",
            "/p/.editorconfig": "root = true\n[*]\nindent_style = space\nindent_size = 4",
            "/p/a/.editorconfig": "[*.js]\nindent_size = 2",
        ]
        #expect(indent("/p/a/x.js", files) == .init(style: .space, size: 2))
        #expect(indent("/p/a/x.py", files) == .init(style: .space, size: 4))
        #expect(indent("/q/x.py", files) == .init(style: .tab, size: 8))
    }

    @Test func sizes() {
        func size(_ text: String) -> Int? { indent("/a.c", ["/.editorconfig": "[*]\n" + text]).size }
        #expect(size("indent_size = tab\ntab_width = 3") == 3)
        #expect(size("indent_size = tab") == nil)
        #expect(size("tab_width = 3") == nil)
        #expect(size("indent_size = 40") == 8)
        #expect(size("indent_size = 0") == nil)
        #expect(size("indent_size = -2") == nil)
        #expect(size("indent_size = many") == nil)
        #expect(size("indent_size = 2\nindent_size = unset") == nil)
        #expect(size("indent_size =") == nil)
    }

    @Test func filesOnDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-editorconfig-\(UUID().uuidString)")
        let sub = folder.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = sub.appendingPathComponent("a.rs"), config = folder.appendingPathComponent(".editorconfig")
        try Data("root = true\r\n[*.rs]\r\nindent_style = space\r\nindent_size = 3\r\n".utf8).write(to: config)
        #expect(EditorConfig.indent(for: file) == .init(style: .space, size: 3))
        // Too large to be one, and a folder with its name.
        try Data(repeating: 0x20, count: EditorConfig.largestFile + 1).write(to: config)
        try FileManager.default.createDirectory(at: sub.appendingPathComponent(".editorconfig"), withIntermediateDirectories: true)
        #expect(EditorConfig.indent(for: file).size != 3)
    }
}
