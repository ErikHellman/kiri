import Foundation
import KiriKit
import Testing
@testable import KiriMarkdown

/// Where a word of the preview is in the text (`MarkdownHTML.place`).
@Suite struct MarkdownPlaceTests {
    /// The word `word` with `count` of them before it, in the block at
    /// `line`, is at the mark `‸` of `marked`. (Without a mark: nowhere, so
    /// the answer is the start of the block.)
    private func check(_ marked: String, _ word: String, after count: Int = 0, block line: Int = 1,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let text = marked.replacingOccurrences(of: "‸", with: "")
        var expected = MarkdownPlace(line: line)
        if let mark = marked.range(of: "‸") {
            let before = marked[..<mark.lowerBound].replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            expected = MarkdownPlace(line: before.count, column: before.last!.utf16.count + 1)
        }
        #expect(MarkdownHTML.place(of: word, after: count, inBlockAt: line, of: text) == expected, sourceLocation: sourceLocation)
    }

    @Test func repeatedWords() {
        check("one ‸two three two", "two")
        check("one two three ‸two", "two", after: 1)
        check("one two\nthree ‸two two", "two", after: 1)
        check("cat concat ‸cat", "cat", after: 1)
        check("# A ‸word\n\nA word", "word")
        check("# A word\n\nA ‸word", "word", block: 3)
        check("Setext ‸word\n===", "word")
    }

    @Test func markup() {
        check("**bold** and *‸bold*", "bold", after: 1)
        check("*a*\\‸*", "*")
        check("‸un**believ**able", "unbelievable")
        check("`code` and `` a ‸code ` ``", "code", after: 1)
        check("a `b\n  c ‸d` d", "d")
        check("5 \\* 3 &amp; ‸3 &lt; 5", "3", after: 1)
        check("&copy; me &#x41; ‸me", "me", after: 1)
        check("~~old~~ ‸old", "old", after: 1)
        check("a  \n‸a", "a", after: 1)
        check("a<br>‸a", "a", after: 1)
        check("<b title=\"word\">a</b> ‸word", "word")
    }

    @Test func linksWhoseAddressHasTheWord() {
        check("[see](http://word.com/word \"a word\") ‸word", "word")
        check("[the ‸word](word.md) word", "word")
        check("<http://word.com> ‸word", "word", after: 1)
        check("![word](word.png) ‸word", "word")
        check("[a][word] ‸word\n\n[word]: http://word.com", "word")
        check("[a](<word (word>) ‸word", "word")
        check("[a](word(word)word\n'word') ‸word", "word")
    }

    @Test func linksToNotes() {
        check("[[word]] ‸word", "word", after: 1)
        check("[[word|label]] ‸word", "word")
        check("[[a|word]] and ‸word", "word", after: 1)
        check("\\[[word|word]] ‸word", "word", after: 2)
        check("| a |\n|---|\n| [[word\\|x]] ‸word |", "word")
    }

    @Test func tables() {
        let table = "| a \\| b | word |\n|:--|--:|\n| x \\| y \\| z | word ‸word |\n| word | |"
        check(table, "word", after: 2)
        check("| `a \\| a` | ‸a |\n|---|---|\n", "a", after: 2)
        check("> | a | b |\n> |---|---|\n> | 1 | ‸a |", "a", after: 1)
        check("a | b\n--|--\nword | ‸word", "word", after: 1)
    }

    @Test func lists() {
        let list = "- one word\n  - two word\n    more ‸word\n  - three word\n\n    a word\n"
        check(list, "word", after: 1, block: 2)
        check("- one\n  1. two\n\n     ‸word", "word", block: 4)
        check("1. ‸1", "1")
        check("- [x] ‸x", "x")
        check("   indented word\n      and ‸word", "word", after: 1)
        check("- a\nlazy ‸a", "a", after: 1)
        check("> 1.   a\\\n>     ‸a", "a", after: 1)
    }

    @Test func quotes() {
        check("> a word\n> *another* ‸word", "word", after: 1)
        check("> > a\n> > ‸a", "a", after: 1)
        check("> [!NOTE]\n> A ‸note", "note")
        check("- > a\n  > ‸a", "a", after: 1)
    }

    @Test func codeBlocks() {
        check("```swift\nlet a = 1\n\n  let ‸a = 2\n```", "a", after: 1)
        check("text\n\n    code\n      ‸code", "code", after: 1, block: 3)
        check("- x\n\n  ~~~\n  code\n    ‸code\n  ~~~", "code", after: 1, block: 3)
        check("> ```\n> a **a**\n> ‸a\n> ```", "a", after: 2)
        check("```\na\n```\n\na", "b")
    }

    @Test func otherCharacters() {
        check("😀 one 👩‍👩‍👧 ‸one", "one", after: 1)
        check("😀 ‸👍🏽!", "👍🏽!")
        check("日本 ‸日本", "日本", after: 1)
        check("e\u{301}a ‸e\u{301}a", "e\u{301}a", after: 1)
        check("a\r\nb\r\n\r\nc a\r\n‸a", "a", after: 1, block: 4)
        check("---\r\na: 1\r\n---\r\na\r\n‸a", "a", after: 1, block: 4)
    }

    @Test func notThere() {
        check("one two", "three")
        check("one two", "two", after: 1)
        check("a\n\nb", "a", block: 3)
        check("a\n\nb", "a", block: 40)
        check("<div>\nword\n</div>\n\nword", "word")
        check("a", "")
        check("---\ntitle: word\n---\n\nword", "word")
        #expect(MarkdownHTML.place(of: "a", after: -1, inBlockAt: -3, of: "") == MarkdownPlace(line: 1))
    }

    /// Brackets that look like the address of a link or the text of a
    /// picture, and never close.
    @Test func bracketsThatDoNotClose() {
        Self.stopping(after: 10) {
            check("![a `[` b](a.png) ‸word", "word")
            check("![a `[` word](a.png) ‸word", "word")
            check("![a ``[ ` [`` word](a.png)\n‸word", "word")
            check("![a \\[ ` word](a.png) ‸word", "word")
            check("[name](some ‸words\n\n[name]: http://a.com", "words")
            check("[name](some words\nand ‸words\n\n[name]: http://a.com", "words", after: 1)
            check("[name](some ‸words) words\n\n[name]: http://a.com", "words")
            check("[name](some words\nand) ‸words\n\n[name]: http://a.com", "words", after: 1)
            check("[name](some 'words\n\nother) words\n\n[name]: http://a.com\n\n‸words", "words", block: 7)
            check("[name][some ‸words\n\n[name]: http://a.com", "words")
            check("![name](some ‸words\n\n[name]: http://a.com", "words")
            check("> [name](some ‸words\n>\n> [name]: http://a.com", "words")
        }
    }

    /// Texts full of brackets, quotes and backquotes without their other
    /// half: the search ends, at a place that is in the file.
    @Test func anyMarksEnd() {
        let marks: [String] = ["[", "]", "(", ")", "![", "](", "][", "<", ">", "\"", "'", "`", "``", "\\", "*", "**", "_", "~~", "[[", "]]", "|",
                     " ", " ", "\n", "\n> ", "\n- ", "\n\n", "\n# ", "\n|-|-|\n", "```", "&", "&amp;", "<b>", "<!--", "😀",
                     "word", "word", "word", "name", "[name]", "[name](", "![name]", "![`[`]("]
        Self.stopping(after: 30) {
            for seed in 1...200 {
                var maker = TextMaker(seed: UInt64(seed))
                var text = ""
                for _ in 0..<40 { text += maker.one(of: marks) }
                if seed % 2 == 1 { text += "\n\n[name]: http://a.com" }
                let lines = text.components(separatedBy: "\n")
                for line in 1...lines.count {
                    for word in ["word", "name", "("] {
                        for count in 0...2 {
                            let place = MarkdownHTML.place(of: word, after: count, inBlockAt: line, of: text)
                            var isInFile = place.line >= line && place.line <= lines.count && place.column >= 1
                            if isInFile {
                                let length: Int = lines[place.line - 1].utf16.count
                                isInFile = place.column <= length + 1
                            }
                            #expect(isInFile, "seed \(seed), \(word) \(count) in the block at \(line): \(place) of:\n\(text)")
                            guard isInFile else { return }
                        }
                    }
                }
            }
        }
    }

    /// Does `work`, and stops the tests if it takes longer than `seconds`: a
    /// search that never ends would fill the memory, and a time limit of
    /// Swift Testing can't stop it.
    private static func stopping(after seconds: Double, _ work: () -> Void) {
        let isDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            if isDone.wait(timeout: .now() + seconds) == .timedOut { fatalError("The search for a word does not end") }
        }
        work()
        isDone.signal()
    }

    /// `preview.js` cuts a text in the same way (`words`).
    @Test func wordsOfAPage() {
        let text = Array("It's 3.5 m² — naïve_x, 日本😀!\u{A0}ok".unicodeScalars)
        #expect(PageWords.ranges(in: text).map { String(String.UnicodeScalarView(text[$0])) }
                == ["It", "'", "s", "3", ".", "5", "m²", "—", "naïve_x", ",", "日本", "😀!", "ok"])
    }

    /// Texts made by chance, each word in them once: so it is known where
    /// each is. Then the same texts with only four words, many of each.
    @Test func eachWordOfManyTexts() {
        var failures = 0, checked = 0, skipped = 0
        for seed in 1...150 {
            var maker = TextMaker(seed: UInt64(seed))
            let (single, repeated) = maker.text()
            let blocks = Self.blocks(of: MarkdownHTML.render(single).html)
            let others = Self.blocks(of: MarkdownHTML.render(repeated).html)
            for ((line, shown), other) in zip(blocks, others) {
                // (With the same name twice in a line, `[[Note]]` can show as
                // written in one of the two: another page.)
                guard shown.map(TextMaker.repeated) == other.words else { skipped += 1; continue }
                var seen: [String: Int] = [:]
                for word in shown {
                    guard let place = Self.place(of: word, in: single) else { continue }
                    let name = TextMaker.repeated(word)
                    let count = seen[name, default: 0]
                    seen[name] = count + 1
                    // (Signs, and the `http` of an address, are there many times.)
                    guard word.hasPrefix("q") else { continue }
                    let found = MarkdownHTML.place(of: name, after: count, inBlockAt: line, of: repeated)
                    #expect(found == place, "seed \(seed), \(name) \(count) (\(word)) in the block at \(line) of:\n\(repeated)")
                    checked += 1
                    if found != place { failures += 1 }
                    if failures > 5 { return }
                }
            }
        }
        #expect(checked > 4_000 && skipped < 3, "\(checked) words, \(skipped) blocks left out")
    }

    private static func place(of word: String, in text: String) -> MarkdownPlace? {
        // (Marks can be inside a word: then only its start is in the file.)
        guard let start = text.range(of: word.count > 4 ? String(word.prefix(4)) : word) else { return nil }
        let before = text[..<start.lowerBound].components(separatedBy: "\n")
        return MarkdownPlace(line: before.count, column: before.last!.utf16.count + 1)
    }

    /// The words of each block of the page, as the page's script reads them.
    private static func blocks(of html: String) -> [(line: Int, words: [String])] {
        var found: [(Int, [String])] = []
        for (open, close) in [("<p data-line=\"", "</p>"), ("<div class=\"table\" data-line=\"", "</table>"),
                              ("<div class=\"code\" data-line=\"", "</code>"), ("<h1 id=\"[^\"]*\" data-line=\"", "</h1>")] {
            var rest = html[...]
            while let start = rest.range(of: open, options: .regularExpression), let end = rest[start.upperBound...].range(of: close) {
                let block = rest[start.upperBound..<end.lowerBound]
                let line = Int(block.prefix { $0.isNumber })!
                let text = block.drop { $0 != ">" }.dropFirst()
                    .replacingOccurrences(of: "<br>|<img[^>]*>", with: " ", options: .regularExpression)
                    .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
                    .replacingOccurrences(of: "&amp;", with: "&")
                let scalars = Array(text.unicodeScalars)
                found.append((line, PageWords.ranges(in: scalars).map { String(String.UnicodeScalarView(scalars[$0])) }))
                rest = rest[end.upperBound...]
            }
        }
        return found
    }
}

/// Markdown by chance.
private struct TextMaker {
    private var state: UInt64
    private var count = 0

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }

    private mutating func pick(_ n: Int) -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state >> 33) % n
    }

    mutating func one(of texts: [String]) -> String { texts[pick(texts.count)] }

    private mutating func word() -> String {
        count += 1
        return "q" + String(count + 1000).suffix(3)
    }

    /// One of four words of the same length for each `q123`.
    static func repeated(_ text: String) -> String {
        var out = ""
        var rest = text[...]
        while let next = rest.range(of: "q[0-9]{3}", options: .regularExpression) {
            out += rest[..<next.lowerBound]
            out += ["word", "name", "text", "link"][Int(rest[next].suffix(3))! % 4]
            rest = rest[next.upperBound...]
        }
        return out + rest
    }

    mutating func text() -> (single: String, repeated: String) {
        var parts: [String] = []
        for _ in 0...pick(4) { parts.append(block(0)) }
        let text = parts.joined(separator: "\n\n") + "\n"
        return (text, Self.repeated(text))
    }

    private mutating func block(_ depth: Int) -> String {
        switch pick(depth > 2 ? 6 : 10) {
        case 0, 1: return lines(1 + pick(3))
        case 2: return "# " + inline(2)
        case 3:
            let fences: [String] = ["```", "~~~~", "``` swift"]
            let fence = fences[pick(3)]
            let closing = String(fence.prefix { $0 != " " })
            let first = "\(word()) **\(word())**"
            let second = "  \(word())"
            let last = word()
            return "\(fence)\n\(first)\n\(second)\n\n\(last)\n\(closing)"
        case 4: return "    \(word()) \(word())\n      \(word())"
        case 5:
            let row = "| \(cell()) | \(cell()) |"
            return "\(row)\n|---|:-:|\n| \(cell()) | \(cell()) |\n| \(cell()) |"
        case 6: return indented(block(depth + 1), "> ", "> ")
        case 7:
            let note = indented(lines(2), "> ", "> ")
            return "> [!TIP]\n\(note)"
        case 8:
            let item = indented(block(depth + 1), "- ", "  ")
            let task = indented(lines(1), "- [x] ", "  ")
            return "\(item)\n\(task)"
        default:
            let first = block(depth + 1)
            let second = block(depth + 1)
            return indented("\(first)\n\n\(second)", "1. ", "   ")
        }
    }

    private func indented(_ text: String, _ first: String, _ rest: String) -> String {
        var out: [String] = []
        for line in text.components(separatedBy: "\n") { out.append((out.isEmpty ? first : rest) + line) }
        return out.joined(separator: "\n")
    }

    private mutating func lines(_ n: Int) -> String {
        var out: [String] = []
        for _ in 0..<n {
            let indentation = String(repeating: " ", count: pick(3))
            out.append(indentation + inline(2))
        }
        let breaks: [String] = ["\n", "  \n", "\\\n"]
        return out.joined(separator: breaks[pick(3)])
    }

    private mutating func cell() -> String {
        let text = inline(1).replacingOccurrences(of: "|", with: "\\|")
        let ends: [String] = ["", " \\| ", " `\(word()) \\| \(word())`"]
        return text + ends[pick(3)]
    }

    private mutating func inline(_ depth: Int) -> String {
        var out = word()
        for _ in 0...pick(4) {
            let signs: [String] = [" ", ", ", " \\* ", " &amp; ", " &copy; ", " 😀 ", " \\_ ", " &#35; ", " < ", " \\\\ "]
            out += signs[pick(10)]
            out += piece(depth)
        }
        return out
    }

    private mutating func piece(_ depth: Int) -> String {
        guard depth > 0 else { return word() }
        let inner = pick(2) == 0 ? word() : inline(depth - 1)
        switch pick(16) {
        case 0: return "*\(inner)*"
        case 1: return "**\(inner)**"
        case 2: return "~~\(inner)~~"
        case 3: return "`\(word()) \(word())`"
        case 4: return "`` \(word()) ` \(word()) ``"
        case 5: return "[\(word())](http://\(word()).com/\(word()) \"\(word())\")"
        case 6: return "[**\(word())** \(word())](<\(word()) \(word())>)"
        case 7: return "<http://\(word()).com/\(word())>"
        case 8: return "![\(word()) \(word())](\(word()).png)"
        case 9: return "<b title=\"\(word())\">\(word())</b>"
        case 10: return "\(word())<br>\(word())"
        case 11: return "[[\(word())|\(word())]]"
        case 12: return "\\[[\(word())]]"
        case 13: return "\(word())**\(word())**"
        default: return word()
        }
    }
}
