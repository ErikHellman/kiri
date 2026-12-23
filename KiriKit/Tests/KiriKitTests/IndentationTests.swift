import Foundation
import Testing
@testable import KiriKit

@Suite struct IndentStyleTests {
    @Test func labels() {
        #expect(IndentStyle.tabs.label == "Tabs")
        #expect(IndentStyle.spaces(4).label == "Spaces: 4")
        #expect(IndentStyle.spaces(2).choice == "2 spaces")
        #expect(IndentStyle.spaces(1).choice == "1 space")
        #expect(IndentStyle.widestLabel == "Spaces: 8")
    }

    @Test func unitsAndWidths() {
        #expect(IndentStyle.tabs.unit == "\t")
        #expect(IndentStyle.tabs.width == 4)
        #expect(IndentStyle.spaces(2).unit == "  ")
        #expect(IndentStyle.spaces(2).width == 2)
    }

    @Test func thePreferenceKeepsANumber() {
        for style in IndentStyle.choices { #expect(IndentStyle(stored: style.stored) == style) }
        // Nothing stored, and nonsense.
        #expect(IndentStyle(stored: 0) == .tabs)
        #expect(IndentStyle(stored: -3) == .tabs)
        #expect(IndentStyle(stored: 400) == .tabs)
    }

    @Test func noIndentedLineSaysNothing() {
        #expect(IndentStyle.detect(in: "") == nil)
        #expect(IndentStyle.detect(in: "one\ntwo\n") == nil)
        // Nor do lines of nothing but spaces.
        #expect(IndentStyle.detect(in: "one\n    \ntwo\n") == nil)
    }

    @Test func theMostCommonStep() {
        #expect(IndentStyle.detect(in: "struct A {\n    let a = 1\n        let b = 2\n}\n") == .spaces(4))
        #expect(IndentStyle.detect(in: "a:\n  b:\n    c: 1\n") == .spaces(2))
        #expect(IndentStyle.detect(in: "a:\n   b:\n      c: 1\n") == .spaces(3))
        #expect(IndentStyle.detect(in: "{\n \"a\": {\n  \"b\": 1\n }\n}\n") == .spaces(1))
        // One line that is off doesn't count for the file.
        #expect(IndentStyle.detect(in: "a\n    b\nc\n    d\ne\n  f\n") == .spaces(4))
        #expect(IndentStyle.detect(in: "a\n    b\n     c\nd\n    e\n") == .spaces(4))
        // Nor do lines lined up with something in the line over them.
        #expect(IndentStyle.detect(in: "f(a,\n  b)\nlong(a,\n     b)\nif x\n  y\n") == .spaces(2))
        // Deeper than a level can be.
        #expect(IndentStyle.detect(in: "a\n            deep\n") == .spaces(8))
        // Spaces before a tab still count as the line's spaces.
        #expect(IndentStyle.detect(in: "a\n  \tb\n") == .spaces(2))
    }

    @Test func blockCommentsDontCount() {
        #expect(IndentStyle.detect(in: "/*\n * Text\n * More\n */\nclass A {\n    int b;\n}\n") == .spaces(4))
        #expect(IndentStyle.detect(in: "/*\n * Text\n */\nfunc a() {\n\tb()\n}\n") == .tabs)
        #expect(IndentStyle.detect(in: "class A {\n    /**\n     * Text\n     */\n    int b;\n}\n") == .spaces(4))
        #expect(IndentStyle.detect(in: "/*\n * Text\n */\n") == nil)
        // A list in Markdown does.
        #expect(IndentStyle.detect(in: "* a\n  * b\n") == .spaces(2))
    }

    @Test func tabsWhenAtLeastHalfTheLinesHaveThem() {
        #expect(IndentStyle.detect(in: "func a() {\n\treturn\n}\n") == .tabs)
        #expect(IndentStyle.detect(in: "a\n\tb\n    c\n") == .tabs)
        #expect(IndentStyle.detect(in: "a\n    b\n\tc\n\td\n") == .tabs)
        #expect(IndentStyle.detect(in: "a\n    b\n\tc\n  d\n") == .spaces(4))
        #expect(IndentStyle.detect(in: "a\n\tb\nc\n  d\ne\n  f\n") == .spaces(2))
    }

    @Test func onlyTheHeadOfALongTextIsRead() {
        let filler = String(repeating: "x\n", count: IndentStyle.head)
        #expect(IndentStyle.detect(in: filler + "  indented\n") == nil)
        #expect(IndentStyle.detect(in: "  indented\n" + filler) == .spaces(2))
        // And so many indented lines are enough.
        let lines = String(repeating: "a\n  b\n", count: IndentStyle.sample) + String(repeating: "\tc\n", count: IndentStyle.sample * 3)
        #expect(IndentStyle.detect(in: lines) == .spaces(2))
    }

    @Test func windowsAndOldMacLineEndings() {
        #expect(IndentStyle.detect(in: "a\r\n  b\r\n") == .spaces(2))
        #expect(IndentStyle.detect(in: "a\r\tb\r") == .tabs)
    }
}

@Suite struct IndentationTests {
    private func known(config: EditorConfig.Indent = .init(), detected: IndentStyle? = nil, language: Language? = nil,
                       setting: IndentStyle = .tabs) -> Indentation {
        var all = Indentation(setting: setting)
        all.config = config
        all.detected = detected
        all.language = language?.indent
        return all
    }

    @Test func theOrder() {
        #expect(known().style == .tabs)
        #expect(known(setting: .spaces(2)).style == .spaces(2))
        #expect(known(language: .swift, setting: .spaces(2)).style == .spaces(4))
        #expect(known(detected: .spaces(3), language: .swift).style == .spaces(3))
        #expect(known(config: .init(style: .tab), detected: .spaces(3)).style == .tabs)
        #expect(known(config: .init(style: .space, size: 2), detected: .tabs).style == .spaces(2))
        var picked = known(config: .init(style: .space, size: 2))
        picked.picked = .spaces(8)
        #expect(picked.style == .spaces(8))
        #expect(picked.automatic == .spaces(2))
    }

    @Test func anEditThatSkipsALevel() {
        // Tab twice on a line: one step of two levels.
        #expect(IndentStyle.detect(in: "if a {\n        one\n    two\n}\n") == .spaces(8))
        func after(_ detected: IndentStyle?, _ now: IndentStyle?) -> IndentStyle? {
            var all = known(detected: detected)
            all.textEdited(shows: now)
            return all.detected
        }
        #expect(after(.spaces(4), .spaces(8)) == .spaces(4))
        #expect(after(.spaces(2), .spaces(6)) == .spaces(2))
        // The last indented line outdented.
        #expect(after(.spaces(2), nil) == .spaces(2))
        #expect(after(.tabs, nil) == .tabs)
        // What can't be levels of the one before is another indentation.
        #expect(after(.spaces(4), .spaces(2)) == .spaces(2))
        #expect(after(.spaces(4), .tabs) == .tabs)
        #expect(after(.tabs, .spaces(4)) == .spaces(4))
        #expect(after(nil, .spaces(8)) == .spaces(8))
        #expect(after(.spaces(1), .spaces(4)) == .spaces(4))
    }

    @Test func anEditorConfigThatSaysHalf() {
        // Spaces, but not how many: what is known besides.
        #expect(known(config: .init(style: .space), detected: .spaces(2)).style == .spaces(2))
        #expect(known(config: .init(style: .space), detected: .tabs, language: .json).style == .spaces(2))
        #expect(known(config: .init(style: .space), setting: .spaces(8)).style == .spaces(8))
        #expect(known(config: .init(style: .space)).style == .spaces(4))
        // How many, but not that there are any.
        #expect(known(config: .init(size: 2), detected: .spaces(4)).style == .spaces(2))
        #expect(known(config: .init(size: 2), detected: .tabs).style == .tabs)
    }

    @Test func whereItComesFrom() {
        #expect(known().source == "from Settings")
        #expect(known(language: .go).source == "usual for the language")
        #expect(known(detected: .tabs, language: .go).source == "as in the file")
        #expect(known(config: .init(style: .tab), detected: .tabs).source == "from .editorconfig")
        #expect(known(config: .init(size: 2), detected: .tabs).source == "as in the file")
        var picked = known(detected: .tabs)
        picked.picked = .spaces(2)
        #expect(picked.source == "picked for this tab")
    }

    @Test func languages() {
        #expect(Language.python.indent == .spaces(4))
        #expect(Language.yaml.indent == .spaces(2))
        #expect(Language.makefile.indent == .tabs)
        #expect(Language.csv.indent == .tabs)
        #expect(Language.plainText.indent == nil)
    }
}
