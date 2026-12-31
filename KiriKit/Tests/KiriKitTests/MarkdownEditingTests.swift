import Foundation
import Testing
@testable import KiriKit

/// "|" is the caret in the texts here, and two of them are a selection.
@Suite struct MarkdownEditingTests {
    private struct Place {
        let text: NSString
        let lines: LineIndex
        let selection: Range<Int>
        var editing: MarkdownEditing { MarkdownEditing(text: text, lines: lines) }

        init(_ marked: String) {
            let parts = marked.components(separatedBy: "|")
            let text = parts.joined()
            self.text = NSString(string: text)
            lines = LineIndex(text)
            let start = parts[0].utf16.count
            selection = start..<(start + (parts.count > 2 ? parts[1].utf16.count : 0))
        }

        /// The text after `edit`, with the caret in it; nil for none.
        func after(_ edit: TextEdit?) -> String? {
            edit.map { TextEdits([TextEdit($0.range, $0.text + "|")]).applied(to: text) }
        }
    }

    private func newline(_ marked: String) -> String? {
        let place = Place(marked)
        return place.after(place.editing.newline(replacing: place.selection))
    }

    private func tab(_ marked: String, deeper: Bool = true, _ indent: IndentStyle = .spaces(2)) -> String? {
        let place = Place(marked)
        guard place.editing.isEmptyItem(at: place.selection.lowerBound) else { return "no empty item" }
        return place.after(place.editing.nesting(at: place.selection.lowerBound, deeper: deeper, indent: indent))
    }

    private func backspace(_ marked: String) -> String? {
        let place = Place(marked)
        return place.after(place.editing.markup(before: place.selection.lowerBound).map { TextEdit($0, "") })
    }

    private func paste(_ marked: String, _ pasted: String) -> String? {
        let place = Place(marked)
        return place.editing.link(place.selection, to: pasted)
    }

    // MARK: Return

    @Test func returnGoesOnWithAList() {
        #expect(newline("- item|") == "- item\n- |")
        #expect(newline("* item|") == "* item\n* |")
        #expect(newline("+ item|") == "+ item\n+ |")
        #expect(newline("  - item|") == "  - item\n  - |")
        #expect(newline("\t- item|") == "\t- item\n\t- |")
        #expect(newline("-   item|") == "-   item\n-   |")
        #expect(newline("- one|\n- two") == "- one\n- |\n- two")
        #expect(newline("- å🙂|") == "- å🙂\n- |")
        #expect(newline("- [link](x)|") == "- [link](x)\n- |")
    }

    @Test func returnCounts() {
        #expect(newline("1. a|") == "1. a\n2. |")
        #expect(newline("1) a|") == "1) a\n2) |")
        #expect(newline("9. a|") == "9. a\n10. |")
        #expect(newline("01. a|") == "01. a\n02. |")
        #expect(newline("09. a|") == "09. a\n10. |")
        #expect(newline("999999999. a|") == "999999999. a\n999999999. |")
        // The same number at every item stays.
        #expect(newline("1. a\n1. b|") == "1. a\n1. b\n1. |")
        #expect(newline("1. a\n   - x\n\n   more\n1. b|") == "1. a\n   - x\n\n   more\n1. b\n1. |")
        #expect(newline("1. a\n2. b|") == "1. a\n2. b\n3. |")
        // Of another list it says nothing.
        #expect(newline("1. a\n\nText\n\n1. b|") == "1. a\n\nText\n\n1. b\n2. |")
    }

    @Test func returnOpensANewTask() {
        #expect(newline("- [ ] a|") == "- [ ] a\n- [ ] |")
        #expect(newline("- [x] a|") == "- [x] a\n- [ ] |")
        #expect(newline("1. [X] a|") == "1. [X] a\n2. [ ] |")
        #expect(newline("- [y] a|") == "- [y] a\n- |")
    }

    @Test func returnGoesOnWithAQuote() {
        #expect(newline("> a|") == "> a\n> |")
        #expect(newline(">a|") == ">a\n>|")
        #expect(newline("> > a|") == "> > a\n> > |")
        #expect(newline("> - a|") == "> - a\n> - |")
        #expect(newline("> - [x] a|") == "> - [x] a\n> - [ ] |")
    }

    @Test func returnSplitsAnItem() {
        #expect(newline("- it|em") == "- it\n- |em")
        #expect(newline("- one| two") == "- one\n- |two")
        #expect(newline("- |item") == "- \n- |item")
        #expect(newline("- a |bc| d") == "- a \n- |d")
        #expect(newline("- a|b\nc|d") == "- a\n- |d")
    }

    @Test func returnEndsAListAtAnEmptyItem() {
        #expect(newline("- a\n- |") == "- a\n|")
        #expect(newline("- [ ] |") == "|")
        #expect(newline("1. a\n2. |\ntext") == "1. a\n|\ntext")
        #expect(newline("> |") == "|")
        #expect(newline("> a\n> - |") == "> a\n> |")
        // One level at a time.
        #expect(newline("- a\n  - |") == "- a\n- |")
        #expect(newline("1. a\n   - b\n   - |") == "1. a\n   - b\n2. |")
        #expect(newline("- [x] a\n  1. b\n  2. |") == "- [x] a\n  1. b\n- [ ] |")
        #expect(newline("> - a\n>   - |") == "> - a\n> - |")
        // The list over it is another one.
        #expect(newline("- a\n\nText\n\n  - |") == "- a\n\nText\n\n|")
    }

    @Test func returnIsALineBreakElsewhere() {
        for marked in ["|", "text|", "-| item", "|- item", "-item|", "-|", "**bold**|", "---|", "- - -|", "* * *|", "***|", "2026 was|",
                       "1.5 kg|", "-5|", "1234567890. a|", ". a|", "|> a", "# - a|", "| a | b", "a\n|"] {
            #expect(newline(marked) == nil, "\(marked)")
        }
        // Two are not yet a line across the page.
        #expect(newline("- -|") == "- -\n- |")
    }

    // MARK: Code

    @Test func codeHasNoLists() {
        #expect(newline("```\n- a|") == nil)
        #expect(newline("~~~\n```\n- a|") == nil)
        #expect(newline("````\n```\n- a|") == nil)
        #expect(newline("- x\n  ```yaml\n  - a|") == nil)
        #expect(newline("- ```yaml\n  - a|") == nil)
        #expect(newline("1. ```\n   - a|") == nil)
        #expect(newline("> ```\n> - a|") == nil)
        #expect(backspace("```\n- |") == nil)
        #expect(tab("```\n- a\n- |") == "no empty item")
        #expect(paste("```\n|a|", "https://kiri.hellsoft.se") == nil)
    }

    @Test func afterCodeThereAreLists() {
        #expect(newline("```\nx\n```\n- a|") == "```\nx\n```\n- a\n- |")
        #expect(newline("- ```sh\n  - x\n  ```\n- a|") == "- ```sh\n  - x\n  ```\n- a\n- |")
        #expect(newline("```\nx\n`````  \n- a|") == "```\nx\n`````  \n- a\n- |")
        // Not fences.
        #expect(newline("``` a ``` b\n- a|") == "``` a ``` b\n- a\n- |")
        #expect(newline("-```\n- a|") == "-```\n- a\n- |")
        #expect(newline("2026```\n- a|") == "2026```\n- a\n- |")
        #expect(newline("text ```\n- a|") == "text ```\n- a\n- |")
    }

    @Test func aFenceAcrossTheBlocksThatAreRead() {
        // The text over the caret is read in blocks of 16,384.
        for shift in -8...8 {
            let filler = String(repeating: "x", count: (1 << 14) + shift - 1) + "\n"
            #expect(newline(filler + "   ```\n- a|") == nil, "\(shift)")
            #expect(newline("```\n" + filler + "   ```\n- a|") != nil, "\(shift)")
        }
    }

    @Test func aFenceAfterALineLongerThanABlock() {
        for length in [(1 << 14) - 1, 1 << 14, 3 << 14, (3 << 14) + 5] {
            let long = String(repeating: "x", count: length) + "\n"
            #expect(newline(long + "```\n- a|") == nil, "\(length)")
            #expect(newline("```\n" + long + "```\n- a|") != nil, "\(length)")
            // Blanks go on into the next block, up to a fence or to none.
            let blanks = String(repeating: " ", count: length)
            #expect(newline(blanks + "```\n- a|") == nil, "\(length)")
            #expect(newline(blanks + "\n- a|") != nil, "\(length)")
        }
    }

    @Test func farIntoATextNoCodeIsLookedFor() {
        let place = Place("```\n" + String(repeating: "word\n", count: MarkdownEditing.codeLimit / 5 + 1) + "- a|")
        #expect(place.editing.newline(replacing: place.selection)?.text == "\n- ")
    }

    // MARK: Tab

    @Test func tabNests() {
        #expect(tab("- a\n- |") == "- a\n  - |")
        #expect(tab("- a\n- |", .spaces(4)) == "- a\n    - |")
        #expect(tab("- a\n- |", .tabs) == "- a\n\t- |")
        #expect(tab("- [x] a\n- [ ] |") == "- [x] a\n  - [ ] |")
        #expect(tab("> - a\n> - |") == "> - a\n>   - |")
        // Under the text of a numbered item, which two spaces are not.
        #expect(tab("1. a\n2. |") == "1. a\n   1. |")
        #expect(tab("10. a\n11. |") == "10. a\n    1. |")
        #expect(tab("1. a\n2. |", .spaces(4)) == "1. a\n    1. |")
        // Eight are too many: that would be code.
        #expect(tab("- a\n- |", .spaces(8)) == "- a\n  - |")
        #expect(tab("- a\n  - b\n  - |") == "- a\n  - b\n    - |")
    }

    @Test func tabGoesOnWithTheListThatIsThere() {
        #expect(tab("- a\n   * b\n- |") == "- a\n   * b\n   * |")
        #expect(tab("1. a\n   1. b\n   2. c\n2. |") == "1. a\n   1. b\n   2. c\n   3. |")
        #expect(tab("- a\n  - b\n    - c\n- |") == "- a\n  - b\n    - c\n  - |")
    }

    @Test func tabHasNothingToNestIn() {
        #expect(tab("- |") == nil)
        #expect(tab("- a\n  - |") == nil)
        #expect(tab("Text\n- |") == nil)
    }

    @Test func shiftTabGoesOut() {
        #expect(tab("- a\n  - |", deeper: false) == "- a\n- |")
        #expect(tab("1. a\n   1. |", deeper: false) == "1. a\n2. |")
        #expect(tab("- |", deeper: false) == nil)
        // There and back.
        #expect(tab("1. a\n   - b\n2. |") == "1. a\n   - b\n   - |")
        #expect(tab("1. a\n   - b\n   - |", deeper: false) == "1. a\n   - b\n2. |")
    }

    @Test func tabTypesInText() {
        for marked in ["- a|", "|- ", "-| ", "text|", "|", "> |"] { #expect(tab(marked) == "no empty item", "\(marked)") }
    }

    // MARK: Backspace

    @Test func backspaceTakesTheMarker() {
        #expect(backspace("- |") == "|")
        #expect(backspace("- a\n- [ ] |") == "- a\n|")
        #expect(backspace("12. |text") == "|text")
        #expect(backspace("  - |text") == "  |text")
        #expect(backspace("> |") == "|")
        #expect(backspace("> > |a") == "> |a")
        #expect(backspace("> - |a") == "> |a")
    }

    @Test func backspaceElsewhereDeletesACharacter() {
        for marked in ["|", "- a|", "-|", "- [ ]| a", "a |", "\n|", "  |", "- a\n|"] { #expect(backspace(marked) == nil, "\(marked)") }
    }

    // MARK: Links

    @Test func anAddressMakesALink() {
        #expect(paste("See |the site| now", "https://kiri.hellsoft.se") == "[the site](https://kiri.hellsoft.se)")
        #expect(paste("|a|", " HTTP://a.se/b?c=d#e\n") == "[a](HTTP://a.se/b?c=d#e)")
        #expect(paste("|a|", "https://en.wikipedia.org/wiki/Swift_(bird)") == "[a](<https://en.wikipedia.org/wiki/Swift_(bird)>)")
    }

    @Test func anythingElseIsPasted() {
        let address = "https://kiri.hellsoft.se"
        #expect(paste("a|", address) == nil)
        #expect(paste("|a\nb|", address) == nil)
        #expect(paste("|a|", "text") == nil)
        #expect(paste("|a|", "https://") == nil)
        #expect(paste("|a|", "file:///etc/hosts") == nil)
        #expect(paste("|a|", "https://a.se https://b.se") == nil)
        #expect(paste("|a|", "https://a.se\nhttps://b.se") == nil)
        // In place of another address, and in a link that is there.
        #expect(paste("|http://a.se|", address) == nil)
        #expect(paste("[a](|b.md|)", address) == nil)
        #expect(paste("|[a](b)|", address) == nil)
        #expect(paste("| |", address) == nil)
    }

    // MARK: Several carets

    @Test func everyCaretGoesOnWithItsList() {
        let text = "- a\n1. b\ntext\n```\n- c"
        let document = MultiCaret.Document(text: NSString(string: text), lines: LineIndex(text), tabWidth: 4)
        var carets = MultiCaret(anchor: 21, head: 21)
        for offset in [3, 8, 13] { carets.toggle(at: offset) }
        let editing = MarkdownEditing(text: document.text, lines: document.lines)
        let change = carets.replacing { editing.newline(replacing: $0.range) ?? TextEdit($0.range, "\n") }
        #expect(change?.edits.applied(to: document.text) == "- a\n- \n1. b\n2. \ntext\n\n```\n- c\n")
        #expect(change?.carets.ordered.map(\.head) == [6, 15, 21, 30])
    }

    // MARK: Bold and italic

    /// The text after Bold or Italic, with the caret or the selection in it;
    /// "same" when nothing changes. Two "|" are a selection, or carets
    /// without `selects`.
    private func emphasize(_ emphasis: MarkdownEditing.Emphasis, _ marked: String, selects: Bool = true, times: Int = 1) -> String {
        let parts = marked.components(separatedBy: "|")
        let selects = parts.count == 3 && selects
        var text = parts.joined(), offsets: [Int] = [], at = 0
        for part in parts.dropLast() { at += part.utf16.count; offsets.append(at) }
        var carets = MultiCaret(anchor: offsets[0], head: selects ? offsets[1] : offsets[0])
        if !selects { for offset in offsets.dropFirst() { carets.toggle(at: offset) } }
        for _ in 0..<times {
            let string = NSString(string: text)
            guard let change = carets.emphasizing(emphasis, in: MarkdownEditing(text: string, lines: LineIndex(text))) else { return "same" }
            text = change.edits.applied(to: string)
            carets = change.carets
        }
        let out = NSMutableString(string: text)
        for range in carets.ordered.map(\.range).reversed() {
            if !range.isEmpty { out.insert("|", at: range.upperBound) }
            out.insert("|", at: range.lowerBound)
        }
        return out as String
    }
    private func bold(_ marked: String) -> String { emphasize(.bold, marked) }
    private func italic(_ marked: String) -> String { emphasize(.italic, marked) }

    @Test func marksGoAroundTheSelection() {
        #expect(bold("a |word| b") == "a **|word|** b")
        #expect(italic("a |word| b") == "a *|word|* b")
        #expect(bold("a |two words| b") == "a **|two words|** b")
        // The spaces at its ends stay outside.
        #expect(bold("a| word |b") == "a **|word|** b")
        #expect(italic("|\tword\t|") == "\t*|word|*\t")
        #expect(bold("|å🙂|") == "**|å🙂|**")
        #expect(bold("a |   | b") == "same")
    }

    @Test func theSameKeyTakesTheMarksAway() {
        #expect(bold("a **|word|** b") == "a |word| b")
        #expect(bold("a |**word**| b") == "a |word| b")
        #expect(bold("a |__word__| b") == "a |word| b")
        #expect(bold("a __|word|__ b") == "a |word| b")
        #expect(italic("a *|word|* b") == "a |word| b")
        #expect(italic("a _|word|_ b") == "a |word| b")
        #expect(italic("a |_word_| b") == "a |word| b")
        #expect(bold("a| **word** |b") == "a |word| b")
        // Not two words that are each bold.
        #expect(bold("|**a** and **b**|") == "**|a and b|**")
        // Marks that Markdown does not take for marks, but the person does.
        #expect(bold("foo**|(bar)|**") == "foo|(bar)|")
        #expect(bold("foo|**(bar)**|") == "foo|(bar)|")
    }

    @Test func eachKeyTakesItsOwnMarks() {
        #expect(italic("**|word|**") == "***|word|***")
        #expect(bold("*|word|*") == "***|word|***")
        #expect(italic("***|word|***") == "**|word|**")
        #expect(bold("***|word|***") == "*|word|*")
        #expect(bold("|***word***|") == "*|word|*")
        #expect(bold("_|word|_") == "_**|word|**_")
        #expect(bold("**_|word|_**") == "_|word|_")
        #expect(italic("**_|word|_**") == "**|word|**")
        #expect(bold("_**wo|rd**_") == "_wo|rd_")
    }

    @Test func aCaretTakesItsWord() {
        #expect(bold("a wo|rd b") == "a **wo|rd** b")
        #expect(bold("a |word b") == "a **|word** b")
        #expect(bold("a word| b") == "a **word|** b")
        #expect(italic("don|'t") == "*don|'t*")
        #expect(bold("snake_ca|se") == "**snake_ca|se**")
        #expect(bold("3.1|4, x") == "**3.1|4**, x")
        #expect(bold("(wo|rd)") == "(**wo|rd**)")
        #expect(bold("e\u{301}t|é") == "**e\u{301}t|é**")
        #expect(bold("a **wo|rd** b") == "a wo|rd b")
        #expect(bold("a **word|** b") == "a word| b")
        #expect(bold("a **|word** b") == "a |word b")
        #expect(italic("_wo|rd_") == "wo|rd")
        #expect(italic("**wo|rd**") == "***wo|rd***")
        // A word in a longer bold text: that is what is bold.
        #expect(bold("a **one tw|o three** b") == "a one tw|o three b")
        #expect(bold("**one\ntw|o** three") == "one\ntw|o three")
        #expect(italic("**one tw|o three**") == "**one *tw|o* three**")
    }

    @Test func aCaretInNoWordGetsAPair() {
        #expect(bold("a | b") == "a **|** b")
        #expect(italic("|") == "*|*")
        #expect(bold("- |") == "- **|**")
        #expect(bold("a **|** b") == "a | b")
        #expect(italic("*|*") == "|")
        #expect(bold("**|**") == "|")
        #expect(bold("__|__") == "|")
        #expect(italic("**|**") == "***|***")
        #expect(bold("***|***") == "*|*")
        #expect(italic("***|***") == "**|**")
        #expect(bold("**a**|") == "**a****|**")
        #expect(emphasize(.bold, "**a**|", times: 2) == "**a**|")
        #expect(emphasize(.bold, "🙂 |", times: 2) == "🙂 |")
    }

    @Test func eachLineGetsItsOwnMarks() {
        #expect(bold("|one\ntwo|") == "**|one**\n**two|**")
        #expect(bold("|- one\n\n  2. two\n> three\n> - [ ] four\n## five ##\nsi|x")
            == "- **|one**\n\n  2. **two**\n> **three**\n> - [ ] **four**\n## **five** ##\n**si|**x")
        #expect(bold("- **|one**\n- **two|**") == "- |one\n- two|")
        // Some are bold: the others get it too.
        #expect(bold("|- **one**\n- two|") == "- **|one**\n- **two|**")
        #expect(bold("|one\n|two") == "**|one|**\ntwo")
        #expect(bold("|- item|") == "- **|item|**")
        #expect(bold("|# Title\n|") == "# **|Title|**\n")
        #expect(emphasize(.italic, "|* one\n* two|", times: 2) == "* |one\n* two|")
        // Lines across the page are no text, nor are the lines of a fence.
        #expect(bold("|a\n---\nb\n***\n```\nc\n```\nd|") == "**|a**\n---\n**b**\n***\n```\nc\n```\n**d|**")
    }

    @Test func tableCellsKeepTheirWalls() {
        let text = "| a b | c \\| d |\n|---|:-:|\n| e |  |"
        let string = NSString(string: text)
        let change = MultiCaret(anchor: 0, head: string.length).emphasizing(.bold, in: MarkdownEditing(text: string, lines: LineIndex(text)))
        #expect(change?.edits.applied(to: string) == "| **a b** | **c \\| d** |\n|---|:-:|\n| **e** |  |")
    }

    @Test func codeStaysAsItIs() {
        #expect(bold("```\nwo|rd\n```") == "same")
        #expect(bold("```sw|ift\nword\n```") == "same")
        #expect(bold("~~~\n|word|\n~~~") == "same")
        #expect(bold("a `wo|rd` b") == "same")
        #expect(bold("a `|word|` b") == "same")
        #expect(bold("a |b `wo|rd`") == "same")
        #expect(bold("a `| |` b") == "same")
        #expect(bold("a ``wo`r|d`` b") == "same")
        // Around the code it is text again.
        #expect(bold("a |`word`| b") == "a **|`word`|** b")
        #expect(bold("|a `b` c|") == "**|a `b` c|**")
        #expect(bold("a `b wo|rd") == "a `b **wo|rd**")
        #expect(bold("`**` wo|rd `**`") == "`**` **wo|rd** `**`")
    }

    @Test func addressesStayAsTheyAre() {
        #expect(bold("[text](https://a.se/wo|rd)") == "same")
        #expect(bold("<https://a.se/wo|rd>") == "same")
        #expect(bold("[te|xt](https://a.se)") == "[**te|xt**](https://a.se)")
        #expect(bold("|[text](a_b)|") == "**|[text](a_b)|**")
        // A link to a note is bold whole: its text is the note's name.
        #expect(bold("see [[My no|te]] now") == "see **[[My no|te]]** now")
        #expect(bold("see **[[My no|te]]** now") == "see [[My no|te]] now")
    }

    @Test func whatIsNoMarkStays() {
        #expect(italic("\\*wo|rd\\*") == "\\**wo|rd*\\*")
        #expect(italic("\\*|word|\\*") == "\\**|word|*\\*")
        #expect(italic("* wo|rd*") == "* *wo|rd**")
        #expect(italic("2 * |3| * 4") == "2 * *|3|* * 4")
        // A backslash at the end does not take the mark's meaning away.
        #expect(bold("|word\\|") == "**|word|**\\")
        #expect(bold("\\|") == "same")
    }

    @Test func marksDoNotCross() {
        #expect(bold("|a **b| c**") == "**|a b| c**")
        #expect(bold("a |b *c| d*") == "a **|b *c| d***")
        #expect(bold("|a **b** c|") == "**|a b c|**")
        #expect(italic("|a **b** c|") == "*|a **b** c|*")
    }

    @Test func eachCaretByItself() {
        #expect(emphasize(.bold, "o|ne two th|ree", selects: false) == "**o|ne** two **th|ree**")
        #expect(emphasize(.bold, "**o|ne** tw|o", selects: false) == "o|ne **tw|o**")
        #expect(emphasize(.bold, "|\n|", selects: false) == "**|**\n**|**")
        // Two in one bold text, and two side by side.
        #expect(emphasize(.bold, "**o|ne tw|o**", selects: false) == "o|ne tw|o")
        #expect(emphasize(.bold, "o|n|e", selects: false) == "**o|n|e**")
        let text = NSString("abc"), lines = LineIndex("abc")
        var carets = MultiCaret(anchor: 0, head: 0)
        carets.toggle(at: 1)
        carets.move(.right, extending: true, in: MultiCaret.Document(text: text, lines: lines, tabWidth: 4))
        let change = carets.emphasizing(.bold, in: MarkdownEditing(text: text, lines: lines))
        #expect(change?.edits.applied(to: text) == "**a****b**c")
        #expect(change?.carets.ordered.map(\.range) == [2..<3, 7..<8])
    }

    @Test func aWholeLongTextIsNoWait() {
        let block = "## Heading\n\nSome *text* as long as a line in a README often is, with **some** words\nand `more` of it.\n\n- one item\n\n```swift\nlet a = 1\n```\n\n"
        let text = String(repeating: block, count: 200_000 / block.utf16.count), string = NSString(string: text)
        let editing = MarkdownEditing(text: string, lines: LineIndex(text))
        let clock = ContinuousClock()
        var change: MultiCaret.Change?
        let time = clock.measure { change = MultiCaret(anchor: 0, head: string.length).emphasizing(.bold, in: editing) }
        #expect(change != nil)
        #expect(time < timeLimit(.seconds(2)), "\(time)")
        // A line of nothing but marks.
        let marks = String(repeating: "a*b**c_", count: 20_000), line = NSString(string: marks)
        let long = clock.measure { _ = MultiCaret(anchor: 0, head: line.length).emphasizing(.bold, in: MarkdownEditing(text: line, lines: LineIndex(marks))) }
        #expect(long < timeLimit(.seconds(2)), "\(long)")
    }

    // MARK: Speed

    @Test func returnIsFastInALongText() {
        let block = "## Heading\n\nSome text as long as a line in a README often is, with *some* words.\n\n- one item\n- [ ] another\n\n```swift\nlet a = 1\n```\n\n"
        let place = Place(String(repeating: block, count: MarkdownEditing.codeLimit / block.utf16.count) + "- last|")
        let clock = ContinuousClock()
        var edit: TextEdit?
        let times = (0..<20).map { _ in clock.measure { edit = place.editing.newline(replacing: place.selection) } }.sorted()
        #expect(edit?.text == "\n- ")
        #expect(times[10] < timeLimit(.milliseconds(40)), "\(times[10])")
    }

    @Test func aThousandCaretsReadTheTextOnce() {
        let text = String(repeating: "- an item in a very long list\n", count: 8000)
        let lines = LineIndex(text), string = NSString(string: text)
        let clock = ContinuousClock()
        let editing = MarkdownEditing(text: string, lines: lines)
        let time = clock.measure {
            for line in 6000..<7000 { _ = editing.newline(replacing: lines.range(ofLine: line).upperBound..<lines.range(ofLine: line).upperBound) }
        }
        #expect(time < timeLimit(.milliseconds(500)), "\(time)")
    }
}
