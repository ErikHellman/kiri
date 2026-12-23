import Foundation
import Testing
@testable import KiriKit

/// Several carets at once: where they are added, how they move, and what a
/// key does at each of them.
struct MultiCaretTests {
    func document(_ text: String, tab: Int = 4) -> MultiCaret.Document {
        MultiCaret.Document(text: NSString(string: text), lines: LineIndex(text), tabWidth: tab)
    }

    /// The text with the carets in it: `|` for one, `[` and `]` around a selection.
    func shown(_ carets: MultiCaret, _ text: String) -> String {
        let out = NSMutableString(string: text)
        for caret in carets.ordered.reversed() {
            if caret.isEmpty {
                out.insert("|", at: caret.head)
            } else {
                out.insert("]", at: caret.range.upperBound)
                out.insert("[", at: caret.range.lowerBound)
            }
        }
        return String(out)
    }

    func shown(_ change: MultiCaret.Change?, _ text: String) -> String? {
        change.map { shown($0.carets, $0.edits.applied(to: NSString(string: text))) }
    }

    /// Carets at `offset` and on `below` lines under it.
    func column(_ text: String, at offset: Int, below: Int) -> MultiCaret {
        var carets = MultiCaret(anchor: offset, head: offset)
        for _ in 0..<below { _ = carets.add(.below, in: document(text)) }
        return carets
    }

    // MARK: Adding

    @Test func addsACaretInTheSameColumn() {
        let text = "one\ntwo\nthree\n"
        var carets = MultiCaret(anchor: 5, head: 5)
        do { let done = carets.add(.below, in: document(text)); #expect(done) }
        #expect(shown(carets, text) == "one\nt|wo\nt|hree\n")
        #expect(carets.newest.parent == carets.main.id)
        #expect(carets.main.head == 5)
        #expect(carets.caretLines(LineIndex(text)) == [1, 2])
    }

    @Test func theOtherWayTakesTheNewestBackFirst() {
        let text = "a\nb\nc\nd\ne"
        var carets = column(text, at: 4, below: 2)
        #expect(shown(carets, text) == "a\nb\n|c\n|d\n|e")
        for expected in ["a\nb\n|c\n|d\ne", "a\nb\n|c\nd\ne", "a\n|b\n|c\nd\ne", "|a\n|b\n|c\nd\ne"] {
            do { let done = carets.add(.above, in: document(text)); #expect(done) }
            #expect(shown(carets, text) == expected)
        }
        do { let done = carets.add(.above, in: document(text)); #expect(!done) }
        do { let done = carets.add(.below, in: document(text)); #expect(done) }
        #expect(shown(carets, text) == "a\n|b\n|c\nd\ne")
    }

    @Test func noCaretPastTheEnds() {
        let text = "a\nb"
        var carets = MultiCaret(anchor: 2, head: 2)
        do { let done = carets.add(.below, in: document(text)); #expect(!done) }
        #expect(carets.carets.count == 1)
        // The empty line after a final line break is a line.
        carets = MultiCaret(anchor: 0, head: 0)
        do { let done = carets.add(.below, in: document("a\n")); #expect(done) }
        #expect(shown(carets, "a\n") == "|a\n|")
    }

    @Test func aShortLineGetsItAtItsEndAndTheColumnComesBack() {
        let text = "long line\nab\n\nlong line"
        #expect(shown(column(text, at: 6, below: 3), text) == "long l|ine\nab|\n|\nlong l|ine")
    }

    @Test func columnsAreAsSeenWithTabs() {
        let text = "    four\n\tfour\n  \tfour"
        #expect(shown(column(text, at: 5, below: 2), text) == "    f|our\n\tf|our\n  \tf|our")
        // In the middle of a tab: the nearer side.
        #expect(shown(column(text, at: 1, below: 1), text) == " |   four\n|\tfour\n  \tfour")
        #expect(shown(column(text, at: 3, below: 1), text) == "   | four\n\t|four\n  \tfour")
        let narrow = "  two\n\ttwo"
        var carets = MultiCaret(anchor: 3, head: 3)
        _ = carets.add(.below, in: document(narrow, tab: 2))
        #expect(shown(carets, narrow) == "  t|wo\n\tt|wo")
    }

    @Test func aCharacterIsOneColumnAndNeverCut() {
        let text = "👩‍👩‍👧é=1\nab=2"
        let equals = NSString(string: text).range(of: "=").location
        #expect(shown(column(text, at: equals, below: 1), text) == "👩‍👩‍👧é|=1\nab|=2")
        let back = "ab\n👩‍👩‍👧x"
        #expect(shown(column(back, at: 1, below: 1), back) == "a|b\n👩‍👩‍👧|x")
    }

    @Test func aSelectionIsRepeatedOnTheNextLine() {
        let text = "abcd\nabcd\na\nabcd"
        var carets = MultiCaret(anchor: 1, head: 3)
        for _ in 0..<3 { _ = carets.add(.below, in: document(text)) }
        #expect(shown(carets, text) == "a[bc]d\na[bc]d\na|\na[bc]d")
        // One over several lines gives a caret under its end.
        carets = MultiCaret(anchor: 1, head: 7)
        _ = carets.add(.below, in: document("abcd\nabcd\nabcd"))
        #expect(shown(carets, "abcd\nabcd\nabcd") == "a[bcd\nab]cd\nab|cd")
    }

    @Test func aClickAddsACaretOrTakesItAway() {
        let text = "abcdef"
        var carets = MultiCaret(anchor: 1, head: 1)
        carets.toggle(at: 4)
        #expect(shown(carets, text) == "a|bcd|ef")
        carets.toggle(at: 1)
        #expect(shown(carets, text) == "abcd|ef")
        // The last one stays.
        carets.toggle(at: 4)
        #expect(shown(carets, text) == "abcd|ef")
    }

    // MARK: Moving

    @Test func everyCaretMoves() {
        let text = "ab cd\nx\nab cd"
        var carets = column(text, at: 3, below: 2)
        carets.move(.right, in: document(text))
        // (The one at the end of "x" goes on to the next line.)
        #expect(shown(carets, text) == "ab c|d\nx\n|ab c|d")
        carets = column(text, at: 3, below: 2)
        carets.move(.lineEnd, in: document(text))
        #expect(shown(carets, text) == "ab cd|\nx|\nab cd|")
        carets.move(.left, extending: true, in: document(text))
        #expect(shown(carets, text) == "ab c[d]\n[x]\nab c[d]")
        carets.move(.left, in: document(text))
        #expect(shown(carets, text) == "ab c|d\n|x\nab c|d")
        carets.move(.lineStart, extending: true, in: document(text))
        #expect(shown(carets, text) == "[ab c]d\n|x\n[ab c]d")
        // To the end of a selection; a caret without one moves on.
        carets.move(.right, in: document(text))
        #expect(shown(carets, text) == "ab c|d\nx|\nab c|d")
    }

    @Test func upAndDownKeepTheColumnAndTheShape() {
        let text = "abcd\nabcd\na\nabcd\nabcd"
        var carets = column(text, at: 3, below: 1)
        carets.move(.down, in: document(text))
        #expect(shown(carets, text) == "abcd\nabc|d\na|\nabcd\nabcd")
        carets.move(.down, in: document(text))
        #expect(shown(carets, text) == "abcd\nabcd\na|\nabc|d\nabcd")
        carets.move(.down, in: document(text))
        #expect(shown(carets, text) == "abcd\nabcd\na\nabc|d\nabc|d")
        // No line under the lowest: they all stay.
        carets.move(.down, in: document(text))
        #expect(shown(carets, text) == "abcd\nabcd\na\nabc|d\nabc|d")
    }

    @Test func caretsThatMeetBecomeOne() {
        let text = "ab"
        var carets = MultiCaret(anchor: 2, head: 2)
        carets.toggle(at: 1)
        carets.move(.lineStart, in: document(text))
        #expect(carets.carets.count == 1)
        #expect(carets.main.id == 0)
        // Selections that overlap are one, with the older caret's end moving.
        carets = MultiCaret(anchor: 0, head: 0)
        carets.toggle(at: 2)
        carets.move(.lineEnd, extending: true, in: document("abcd"))
        #expect(shown(carets, "abcd") == "[abcd]")
        #expect(carets.main.head == 4)
    }

    // MARK: Editing

    @Test func typingGoesInAtEveryCaret() {
        let text = "a\nb\nc"
        let carets = column(text, at: 0, below: 2)
        #expect(shown(carets.replacing(with: ["- "]), text) == "- |a\n- |b\n- |c")
        #expect(shown(carets.replacing(with: ["1", "2", "3"]), text) == "1|a\n2|b\n3|c")
        var selected = carets
        selected.move(.right, extending: true, in: document(text))
        #expect(shown(selected.replacing(with: ["xy"]), text) == "xy|\nxy|\nxy|")
        #expect(shown(selected.replacing(with: ["xy"], selecting: true), text) == "[xy]\n[xy]\n[xy]")
    }

    @Test func deletingAtEveryCaret() {
        let text = "ab\nab\nab"
        let document = document(text)
        let carets = column(text, at: 1, below: 2)
        #expect(shown(carets.deleting { document.before($0.head)..<$0.head }, text) == "|b\n|b\n|b")
        #expect(shown(carets.deleting { $0.head..<document.after($0.head) }, text) == "a|\na|\na|")
        // At the start of the lines: their line breaks, and the first has none.
        let starts = column(text, at: 0, below: 2)
        #expect(shown(starts.deleting { document.before($0.head)..<$0.head }, text) == "|ab|ab|ab")
        // Nothing to delete is no change.
        #expect(carets.deleting { $0.head..<$0.head } == nil)
    }

    @Test func deletionsThatOverlapAreMadeOnce() {
        // ⌥⌫ twice in the same word, and ⌘⌫ twice on one line.
        let text = "hello world"
        var carets = MultiCaret(anchor: 9, head: 9)
        carets.toggle(at: 11)
        #expect(shown(carets.deleting { 6..<$0.head }, text) == "hello |")
        #expect(shown(carets.deleting { 0..<$0.head }, text) == "|")
        carets.toggle(at: 3)
        let change = carets.deleting { _ in 0..<11 }
        #expect(shown(change, text) == "|")
        #expect(change?.edits.edits.allSatisfy { !$0.range.isEmpty } == true)
    }

    @Test func changingTheTextItIsIn() {
        // Upper case: two carets in one word change it once.
        let text = "one two"
        var carets = MultiCaret(anchor: 1, head: 1)
        carets.toggle(at: 2)
        carets.toggle(at: 5)
        let change = carets.replacing(selecting: true, range: { $0.head < 4 ? 0..<3 : 4..<7 },
                                      with: { range, _ in NSString(string: text).substring(with: NSRange(range)).uppercased() })
        #expect(shown(change, text) == "ONE| TWO|")
    }

    @Test func undoPutsTheTextBack() {
        let text = "one\ntwo\nthree"
        let carets = column(text, at: 1, below: 2)
        for change in [carets.replacing(with: ["abc"]), carets.deleting { ($0.head - 1)..<$0.head },
                       carets.replacing(with: ["x", "", "yyy"], range: { ($0.head - 1)..<($0.head + 1) })] {
            guard let change else { Issue.record("a change"); continue }
            let new = NSString(string: change.edits.applied(to: NSString(string: text)))
            let undo = change.edits.inverse(in: NSString(string: text))
            #expect(undo.applied(to: new) == text)
            // And redo.
            #expect(undo.inverse(in: new) == change.edits)
        }
        // Line breaks deleted between lines: both inverses go in at one place.
        let all = TextEdits([TextEdit(0..<1, ""), TextEdit(1..<2, "")])
        #expect(all.inverse(in: "ab").applied(to: "") == "ab")
    }

    @Test func typingOnIsOneUndo() {
        var text = "a\nbb\n"
        let original = text
        var carets = column(text, at: 1, below: 1)
        var undo: TextEdits?
        for key in ["x", "yz", "\n"] {
            guard let change = carets.replacing(with: [key]) else { Issue.record("a change"); return }
            let before = NSString(string: text)
            if undo == nil {
                undo = change.edits.inverse(in: before)
            } else {
                let done = undo?.absorb(change.edits, in: before)
                #expect(done == true)
            }
            text = change.edits.applied(to: before)
            carets = change.carets
        }
        #expect(text == "axyz\n\nbxyz\nb\n")
        #expect(undo?.applied(to: NSString(string: text)) == original)
    }

    @Test func deletingOnIsOneUndoAndOtherEditsAreNot() {
        let original = "abcd\nabcd"
        for forward in [false, true] {
            var text = original
            var carets = column(text, at: 2, below: 1)
            var undo = TextEdits([])
            for n in 0..<2 {
                let document = document(text)
                guard let change = carets.deleting({ forward ? $0.head..<document.after($0.head) : document.before($0.head)..<$0.head })
                else { Issue.record("a change"); return }
                if n == 0 { undo = change.edits.inverse(in: document.text) } else { let done = undo.absorb(change.edits, in: document.text); #expect(done) }
                text = change.edits.applied(to: document.text)
                carets = change.carets
            }
            #expect(text == (forward ? "ab\nab" : "cd\ncd"))
            #expect(undo.applied(to: NSString(string: text)) == original)
            // Typing somewhere else is an undo of its own.
            let before = undo
            do { let done = undo.absorb(TextEdits([TextEdit(1..<1, "x"), TextEdit(4..<4, "x")]), in: NSString(string: text)); #expect(!done) }
            do { let done = undo.absorb(TextEdits([TextEdit(0..<0, "x")]), in: NSString(string: text)); #expect(!done) }
            #expect(undo == before)
        }
    }

    @Test func caretsFollowAnEditMadeElsewhere() {
        // An input method composing at the main caret, the topmost.
        let text = "ab\nab\nab"
        var carets = column(text, at: 1, below: 2)
        carets.textEdited(old: 1..<1, newLength: 2)
        #expect(carets.carets.map(\.head) == [3, 6, 9])
        carets.textEdited(old: 1..<3, newLength: 1)
        #expect(carets.carets.map(\.head) == [2, 5, 8])
    }

    // MARK: Copy and paste

    @Test func copyJoinsTheSelections() {
        let text = "abc\nabc\na"
        var carets = column(text, at: 1, below: 2)
        #expect(carets.selectedText(in: NSString(string: text)) == nil)
        carets.move(.right, extending: true, in: document(text))
        #expect(carets.selectedText(in: NSString(string: text)) == "b\nb\n")
        #expect(MultiCaret.spread("b\nb\n", over: 3) == ["b", "b", ""])
    }

    @Test func pasteGivesEachCaretItsLine() {
        #expect(MultiCaret.spread("1\n2\n3", over: 3) == ["1", "2", "3"])
        #expect(MultiCaret.spread("1\r\n2\r\n3\r\n", over: 3) == ["1", "2", "3"])
        #expect(MultiCaret.spread("1\n2", over: 3) == ["1\n2"])
        #expect(MultiCaret.spread("1\n2\n", over: 3) == ["1", "2", ""])
        #expect(MultiCaret.spread("word", over: 3) == ["word"])
        #expect(MultiCaret.spread("1\n2\n3\n4\n", over: 2) == ["1\n2\n3\n4\n"])
    }

    // MARK: Whole lines

    @Test func shiftingIndentsEachLineOnce() {
        let text = "a\n\n  b\nc"
        let carets = column(text, at: 0, below: 3)
        #expect(shown(carets.shifting(right: true, indent: .spaces(2), in: document(text)), text) == "  |a\n|\n  |  b\n  |c")
        #expect(shown(carets.shifting(right: false, indent: .spaces(2), in: document(text)), text) == "|a\n|\n|b\n|c")
        // Two carets on one line indent it once, and tabs come off too.
        var two = MultiCaret(anchor: 1, head: 1)
        two.toggle(at: 3)
        #expect(shown(two.shifting(right: true, indent: .tabs, in: document("abcd")), "abcd") == "\ta|bc|d")
        #expect(shown(two.shifting(right: false, indent: .tabs, in: document("\tabcd")), "\tabcd") == "|ab|cd")
        // Only blank lines: they are what is indented.
        #expect(shown(column("\n", at: 0, below: 1).shifting(right: true, indent: .spaces(2), in: document("\n")), "\n") == "  |\n  |")
        // Selections stay on their text.
        var selected = column("ab\nab", at: 0, below: 1)
        selected.move(.right, extending: true, in: document("ab\nab"))
        #expect(shown(selected.shifting(right: true, indent: .spaces(2), in: document("ab\nab")), "ab\nab") == "[  a]b\n[  a]b")
    }

    @Test func tabTypesToTheNextLevel() {
        let text = "a\nabc\n    b\n"
        var carets = MultiCaret(anchor: 1, head: 1)
        carets.toggle(at: 5)
        carets.toggle(at: 10)
        #expect(shown(carets.tabbing(indent: .spaces(4), in: document(text)), text) == "a   |\nabc |\n        |b\n")
        #expect(shown(carets.tabbing(indent: .tabs, in: document(text)), text) == "a\t|\nabc\t|\n    \t|b\n")
        // Two on one line: the first pushes the second along.
        var two = MultiCaret(anchor: 1, head: 1)
        two.toggle(at: 2)
        #expect(shown(two.tabbing(indent: .spaces(4), in: document("abc")), "abc") == "a   |b   |c")
        // In place of a selection, and after a tab.
        let selected = MultiCaret(anchor: 2, head: 4)
        #expect(shown(selected.tabbing(indent: .spaces(2), in: document("\tabcd")), "\tabcd") == "\ta |d")
    }

    @Test func tabIndentsWholeLines() {
        func indents(_ anchor: Int, _ head: Int, _ text: String) -> Bool {
            MultiCaret(anchor: anchor, head: head).tabIndentsLines(in: document(text))
        }
        #expect(!indents(1, 1, "ab\ncd"))
        #expect(!indents(0, 1, "ab\ncd"))
        #expect(!indents(1, 2, "ab\ncd"))
        #expect(indents(1, 4, "ab\ncd"))
        #expect(indents(4, 1, "ab\ncd"))
        #expect(indents(0, 2, "ab\ncd"))
        #expect(indents(0, 3, "ab\ncd"))
        #expect(indents(2, 4, "  ab\ncd"))
        #expect(!indents(1, 1, ""))
    }

    @Test func commentingTakesEveryCaretsLineOneWay() {
        // Lines apart from each other, one of them commented already.
        let text = "  a()\nb\n    c()\n"
        var carets = MultiCaret(anchor: 3, head: 3)
        carets.toggle(at: 13)
        let commented = carets.togglingComment(.line("//"), in: document(text))
        #expect(shown(commented, text) == "  // a|()\nb\n  //   c|()\n")
        guard let commented else { return }
        let new = commented.edits.applied(to: NSString(string: text))
        #expect(shown(commented.carets.togglingComment(.line("//"), in: document(new)), new) == "  a|()\nb\n    c|()\n")
        let html = "<p>\n<b>"
        #expect(shown(column(html, at: 1, below: 1).togglingComment(.block(open: "<!--", close: "-->"), in: document(html)), html)
                == "<!-- <|p> -->\n<!-- <|b> -->")
    }
}
