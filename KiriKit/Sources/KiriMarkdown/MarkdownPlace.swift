import Foundation
import KiriKit
import Markdown

/// A place in the text of a Markdown file, both from 1; the column counts
/// UTF-16 units, as the editor does.
public struct MarkdownPlace: Equatable, Sendable {
    public let line: Int
    public let column: Int

    public init(line: Int, column: Int = 1) {
        self.line = line
        self.column = column
    }
}

extension MarkdownHTML {
    /// Where a word of the preview is in `text`. The page knows only the
    /// line its block starts on (`data-line`), and how many times the same
    /// word stands before it in that block (`preview.js`, which cuts the
    /// text of a block into words as `PageWords` does).
    ///
    /// The same block is read again with the same parser. Its text is put
    /// beside its lines in the file, so that what the page does not show (an
    /// address, a mark, the text of a picture) is never taken for the word.
    /// When the word is not there: the start of the block.
    public static func place(of word: String, after count: Int, inBlockAt line: Int, of text: String) -> MarkdownPlace {
        let start = MarkdownPlace(line: max(1, line))
        guard !word.isEmpty, count >= 0 else { return start }
        let body = FrontMatter.split(text).body
        let place = MarkdownDepth.read(body) { document -> MarkdownPlace? in
            var finder = BlockFinder(line: line)
            finder.visit(document)
            guard let block = finder.block else { return nil }
            var reader = BlockReader(source: body, line: line)
            reader.read(block)
            return reader.place(of: word, after: count)
        }.flatMap(\.self)
        return place ?? start
    }
}

/// The words of a block of the page: runs of letters, digits and `_`, and
/// runs of other signs. (`preview.js` has the same rule in `words`.)
enum PageWords {
    private enum Kind { case space, word, sign }

    private static func kind(_ c: Unicode.Scalar) -> Kind {
        if c.isASCII {
            switch c {
            case "a"..."z", "A"..."Z", "0"..."9", "_": return .word
            case " ", "\t"..."\r": return .space
            default: return .sign
            }
        }
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber: return .word
        default: return c.properties.isWhitespace ? .space : .sign
        }
    }

    static func ranges(in text: [Unicode.Scalar]) -> [Range<Int>] {
        var found: [Range<Int>] = []
        var start = 0
        var before = Kind.space
        for (i, c) in text.enumerated() {
            let kind = kind(c)
            guard kind != before else { continue }
            if before != .space { found.append(start..<i) }
            start = i
            before = kind
        }
        if before != .space { found.append(start..<text.count) }
        return found
    }

    /// The one of the words `word` that has `count` of them before it.
    static func range(of word: String, after count: Int, in text: [Unicode.Scalar]) -> Range<Int>? {
        let word = Array(word.unicodeScalars)
        var left = count
        for range in ranges(in: text) where range.count == word.count && text[range].elementsEqual(word) {
            if left == 0 { return range }
            left -= 1
        }
        return nil
    }
}

/// The paragraph, heading, table or code that starts on a line. (No two of
/// them start on the same one; the lists and quotes around them do.)
private struct BlockFinder: MarkupWalker {
    let line: Int
    var block: Markup?

    mutating func defaultVisit(_ markup: Markup) {
        // (What starts below the line has nothing on it.)
        guard block == nil, markup.range.map({ $0.lowerBound.line <= line }) ?? true else { return }
        descendInto(markup)
    }

    private mutating func look(at markup: Markup) {
        if block == nil, markup.range?.lowerBound.line == line { block = markup }
    }

    mutating func visitParagraph(_ paragraph: Paragraph) { look(at: paragraph) }
    mutating func visitHeading(_ heading: Heading) { look(at: heading) }
    mutating func visitTable(_ table: Table) { look(at: table) }
    mutating func visitCodeBlock(_ codeBlock: CodeBlock) { look(at: codeBlock) }
}

/// Reads a block as `HTMLWalker` writes it, and notes for each character
/// where it is in the file.
///
/// cmark says which line a text is on, but its columns are not exact (they
/// are off after a `\|` in a table, and in a paragraph that is indented).
/// So the reader goes along the lines itself: each text is the next one in
/// the file that reads the same, and what the page does not show is passed
/// over.
private struct BlockReader: MarkupWalker {
    private struct Point: Equatable {
        /// (From 1, as in the file.)
        var line: Int
        /// Characters (Unicode scalars) of the line before it.
        var index: Int
    }

    private let first: Int
    private let last: Int
    /// The file's lines from `first` on, and those read so far.
    private var source: ArraySlice<Substring.UTF8View.SubSequence>
    private var lines: [[Unicode.Scalar]] = []
    private var links: NoteLinkReader

    /// The block's text on the page, and where each of its characters is.
    private var text: [Unicode.Scalar] = []
    private var points: [Point?] = []
    /// What comes next is here in the file, or after it.
    private var at: Point
    /// Where the text of the line starts, after its indentation. (cmark
    /// leaves the indentation in the text of a line that only goes on with a
    /// paragraph of a list or a quote, without its marks.)
    private var lineStart: Point?
    /// Where the bracket after a link or a picture is, until the next text:
    /// what reads like an address can be text (`[name](some words)`).
    private var bracket: Point?
    private var inTable = false
    private var inLink = false
    /// How many quotes the block is in: each line can start with that many `>`.
    private var quotes = 0

    init(source: String, line: Int) {
        first = line
        self.source = source.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).dropFirst(line - 1)
        last = line + self.source.count - 1
        links = NoteLinkReader(source: source)
        at = Point(line: line, index: 0)
    }

    func place(of word: String, after count: Int) -> MarkdownPlace? {
        guard let range = PageWords.range(of: word, after: count, in: text), let point = points[range.lowerBound] else { return nil }
        let before = lines[point.line - first].prefix(point.index)
        return MarkdownPlace(line: point.line, column: 1 + before.reduce(0) { $0 + UTF16.width($1) })
    }

    // MARK: The file's lines

    /// The characters of `line`; none after the end of the file.
    private mutating func line(_ line: Int) -> [Unicode.Scalar] {
        while lines.count <= line - first {
            lines.append(source.popFirst().map { Array(String(Substring($0)).unicodeScalars) } ?? [])
        }
        return lines[line - first]
    }

    /// The character at `at`; nil at the end of a line.
    private mutating func next() -> Unicode.Scalar? {
        let line = line(at.line)
        return at.index < line.count ? line[at.index] : nil
    }

    private mutating func skip(_ signs: Set<Unicode.Scalar>, atMost count: Int) {
        for _ in 0..<count {
            guard let c = next(), signs.contains(c) else { return }
            at.index += 1
        }
    }

    private mutating func skipSpaces() { skip([" ", "\t"], atMost: .max) }

    /// To the text of the next line: past its indentation and the marks of
    /// the quotes.
    private mutating func goToNextLine() {
        at = Point(line: at.line + 1, index: 0)
        skipSpaces()
        for _ in 0..<quotes where next() == ">" {
            at.index += 1
            skipSpaces()
        }
        lineStart = at
    }

    // MARK: Blocks

    mutating func read(_ block: Markup) {
        var parent = block.parent
        while let markup = parent {
            if markup is BlockQuote { quotes += 1 }
            parent = markup.parent
        }
        // (The column of a block is exact: bytes of its first line.)
        let column = (block.range?.lowerBound.column ?? 1) - 1
        var bytes = 0
        for c in line(first) where bytes < column {
            bytes += UTF8.width(c)
            at.index += 1
        }
        switch block {
        case let code as CodeBlock: read(code)
        case let paragraph as Paragraph: read(paragraph)
        case let heading as Heading:
            skip(["#"], atMost: heading.level)
            descendInto(heading)
        default: visit(block)
        }
    }

    private mutating func read(_ paragraph: Paragraph) {
        if paragraph.indexInParent == 0, (paragraph.parent as? ListItem)?.checkbox != nil {
            skipSpaces()
            if next() == "[" { at.index += 3 }
        }
        // An alert's `[!NOTE]` line is no text of its paragraph.
        let alert = paragraph.indexInParent == 0 ? (paragraph.parent as? BlockQuote).flatMap(MarkdownHTML.alert) : nil
        if alert != nil { goToNextLine() }
        for child in paragraph.children.dropFirst(alert?.skip ?? 0) { visit(child) }
    }

    /// Code is in the file as it shows, line by line, after the line of its
    /// fence if it has one.
    private mutating func read(_ block: CodeBlock) {
        let opening = Array(line(first).dropFirst(at.index))
        let code = block.code.split(separator: "\n", omittingEmptySubsequences: false).map { Array($0.unicodeScalars) }
        let isFenced = (opening.starts(with: "```".unicodeScalars) || opening.starts(with: "~~~".unicodeScalars))
            && code.first != opening
        for (i, shown) in code.enumerated() {
            let number = first + i + (isFenced ? 1 : 0)
            let written = line(number)
            // (What is before it is its indentation and the marks of quotes.
            // With tabs in those, the line can differ: then only it counts.)
            let before = written.count - shown.count
            let isSame = before >= 0 && written.dropFirst(before).elementsEqual(shown)
            for (j, c) in shown.enumerated() { add(c, Point(line: number, index: isSame ? before + j : 0)) }
            add("\n", nil)
        }
    }

    mutating func visitTableHead(_ tableHead: Table.Head) { read(row: tableHead) }
    mutating func visitTableRow(_ tableRow: Table.Row) { read(row: tableRow) }

    private mutating func read(row: Markup) {
        guard let line = row.range?.lowerBound.line, line >= first else { return }
        at = Point(line: line, index: 0)
        inTable = true
        descendInto(row)
        inTable = false
    }

    mutating func visitTableCell(_ tableCell: Table.Cell) {
        guard tableCell.colspan > 0, tableCell.rowspan > 0 else { return }
        descendInto(tableCell)
        add("\n", nil)
    }

    // MARK: Text

    private mutating func add(_ c: Unicode.Scalar, _ point: Point?) {
        text.append(c)
        points.append(point)
    }

    mutating func visitText(_ text: Text) {
        let string = Array(text.string.unicodeScalars)
        defer { bracket = nil }
        // From the bracket, if it was no address. cmark's line, if the
        // reader has lost its way.
        let found = find(string) ?? bracket.flatMap { bracket -> [Point]? in
            let before = at
            at = bracket
            let found = find(string)
            if found == nil { at = before }
            return found
        } ?? text.range.flatMap { range -> [Point]? in
            guard range.lowerBound.line > at.line else { return nil }
            let before = at
            at = Point(line: range.lowerBound.line, index: 0)
            let found = find(string)
            if found == nil { at = before }
            return found
        }
        let pieces = links.pieces(of: text)
        guard let pieces, !inLink else {
            for (i, c) in string.enumerated() { add(c, found?[i]) }
            return
        }
        // A link to a note shows its label.
        var i = 0
        for piece in pieces {
            switch piece {
            case .text(let part):
                for c in part.unicodeScalars {
                    add(c, found?[i])
                    i += 1
                }
            case .link(let link):
                let start = i
                while i + 1 < string.count, string[i] != "]" || string[i + 1] != "]" { i += 1 }
                // (The label is at the end; `Note > Heading` is made up.)
                let label = Array(link.label.unicodeScalars)
                let first = stride(from: i - label.count, through: start, by: -1)
                    .first { string[$0..<($0 + label.count)].elementsEqual(label) }
                for (j, c) in label.enumerated() { add(c, found?[first.map { $0 + j } ?? start]) }
                i = min(i + 2, string.count)
            }
        }
    }

    /// Where each character of `string` is: in the first text of the line
    /// that reads the same. The next text comes after it.
    private mutating func find(_ string: [Unicode.Scalar]) -> [Point]? {
        let line = line(at.line)
        let indentation = at == lineStart ? string.prefix { $0 == " " || $0 == "\t" }.count : 0
        let string = Array(string.dropFirst(indentation))
        for start in at.index..<max(at.index, line.count) {
            guard let (places, end) = Self.match(string, in: line, from: start) else { continue }
            let number = at.line
            at.index = end
            return Array(repeating: Point(line: number, index: start), count: indentation)
                + places.map { Point(line: number, index: $0) }
        }
        return nil
    }

    /// `string` at `start` of a line as it is written: with escapes (`\*`)
    /// and entities (`&amp;`).
    private static func match(_ string: [Unicode.Scalar], in line: [Unicode.Scalar], from start: Int) -> (places: [Int], end: Int)? {
        var places: [Int] = []
        var i = start
        for c in string {
            guard i < line.count else { return nil }
            if line[i] == "\\", i + 1 < line.count, line[i + 1] == c, isPunctuation(c) {
                places.append(i + 1)
                i += 2
            } else if line[i] == "&", let (end, isIt) = entity(in: line, at: i, for: c) {
                guard isIt else { return nil }
                places.append(i)
                i = end
            } else if line[i] == c {
                places.append(i)
                i += 1
            } else {
                return nil
            }
        }
        return (places, i)
    }

    private static func isPunctuation(_ c: Unicode.Scalar) -> Bool {
        c.isASCII && c.value > 32 && c.value < 127 && !c.properties.isAlphabetic && !("0"..."9").contains(c)
    }

    /// The end of the entity at `start` of `line`, and whether it stands for
    /// `c`; nil when it is no entity. (Of a name that is not in the list
    /// here, only this is known: it isn't a letter or a digit.)
    private static func entity(in line: [Unicode.Scalar], at start: Int, for c: Unicode.Scalar) -> (end: Int, isIt: Bool)? {
        guard let end = line[start...].prefix(34).firstIndex(of: ";"), end > start + 1 else { return nil }
        var name = String(String.UnicodeScalarView(line[(start + 1)..<end]))
        if name.first == "#" {
            name.removeFirst()
            let isHex = name.first == "x" || name.first == "X"
            if isHex { name.removeFirst() }
            guard let value = UInt32(name, radix: isHex ? 16 : 10) else { return nil }
            return (end + 1, c == Unicode.Scalar(value) || c == "\u{FFFD}")
        }
        guard name.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) }) else { return nil }
        let known: [String: Unicode.Scalar] = ["amp": "&", "AMP": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}"]
        if let known = known[name] { return (end + 1, c == known) }
        // (A name that HTML doesn't have stays as it is written.)
        if c == "&" { return nil }
        return (end + 1, !c.isASCII || isPunctuation(c))
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) { endLine() }
    mutating func visitLineBreak(_ lineBreak: LineBreak) { endLine() }

    private mutating func endLine() {
        add("\n", nil)
        goToNextLine()
    }

    // MARK: Marks

    private mutating func inside(_ marks: Set<Unicode.Scalar>, _ count: Int, _ content: Markup) {
        skip(marks, atMost: count)
        descendInto(content)
        skip(marks, atMost: count)
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) { inside(["*", "_"], 1, emphasis) }
    mutating func visitStrong(_ strong: Strong) { inside(["*", "_"], 2, strong) }
    mutating func visitStrikethrough(_ strikethrough: Strikethrough) { inside(["~"], 2, strikethrough) }

    mutating func visitInlineCode(_ inlineCode: InlineCode) {
        let code = Array(inlineCode.code.unicodeScalars)
        let before = at
        while let c = next(), c != "`" { at.index += 1 }
        while next() == "`" { at.index += 1 }
        // (cmark takes a space away at both ends of some.)
        var points = find(code: code)
        if points == nil {
            if next() == nil { goToNextLine() } else { at.index += 1 }
            points = find(code: code)
        }
        if points == nil { at = before } else {
            while let c = next(), c != "`" { at.index += 1 }
            if next() == nil { goToNextLine() }
            while next() == "`" { at.index += 1 }
        }
        for (i, c) in code.enumerated() { add(c, points?[i]) }
    }

    /// Where each character of `code` is, from here on. A line break in it
    /// shows as a space.
    private mutating func find(code: [Unicode.Scalar]) -> [Point]? {
        let before = at
        var points: [Point] = []
        for c in code {
            if inTable, c == "|", next() == "\\" { at.index += 1 }
            if c == " ", at == lineStart {
                points.append(at)
            } else if let written = next() {
                guard written == c else { at = before; return nil }
                points.append(at)
                at.index += 1
            } else {
                guard c == " ", at.line < last else { at = before; return nil }
                points.append(at)
                goToNextLine()
            }
        }
        return points
    }

    mutating func visitLink(_ link: Link) {
        let isAddress = next() == "<"
        skip(["[", "<"], atMost: 1)
        inLink = true
        descendInto(link)
        inLink = false
        if isAddress { skip([">"], atMost: 1) } else { skipTarget() }
    }

    /// The page shows the picture, never its text.
    mutating func visitImage(_ image: Image) {
        add("\n", nil)
        while let c = next(), c != "!" { at.index += 1 }
        at.index += 1
        skip(upTo: "]", from: "[")
        skipTarget(isClosed: true)
    }

    /// What follows the text of a link: its address and title, or the name
    /// of a definition.
    private mutating func skipTarget(isClosed: Bool = false) {
        if !isClosed {
            guard next() == "]" else { return }
            at.index += 1
        }
        bracket = at
        switch next() {
        case "(": skip(upTo: ")", from: "(")
        case "[": skip(upTo: "]", from: "[")
        default: break
        }
    }

    /// From an opening bracket to after its closing one, over lines, escapes,
    /// pairs of the same brackets, code in the text of a picture, `<…>` and a
    /// title in quotes. Nowhere if it doesn't close before an empty line,
    /// where each paragraph ends, or the end of the file.
    private mutating func skip(upTo close: Unicode.Scalar, from open: Unicode.Scalar) {
        let start = at
        guard next() == open else { return }
        at.index += 1
        var depth = 1
        var quote: Unicode.Scalar?
        /// A title comes after a space; `<` after the opening bracket.
        var before = open
        while depth > 0 {
            guard let c = next() else {
                guard goToNextLineOfParagraph() else { at = start; return }
                before = " "
                continue
            }
            at.index += 1
            defer { before = c }
            if c == "\\" {
                if next() != nil { at.index += 1 }
            } else if open == "[", c == "`" {
                skipCode()
            } else if let end = quote {
                if c == end { quote = nil }
            } else if open == "(", c == "<", before == "(" {
                quote = ">"
            } else if open == "(", c == "\"" || c == "'", before == " " || before == "\t" {
                quote = c
            } else if c == open {
                depth += 1
            } else if c == close {
                depth -= 1
            }
        }
    }

    /// False when there is none.
    private mutating func goToNextLineOfParagraph() -> Bool {
        guard at.line < last else { return false }
        goToNextLine()
        return next() != nil
    }

    /// From after the first backquote to after the code, if as many close it.
    private mutating func skipCode() {
        var count = 1
        while next() == "`" { at.index += 1; count += 1 }
        let start = at
        var closing = 0
        while true {
            let c = next()
            if c == "`" {
                closing += 1
            } else {
                if closing == count { return }
                closing = 0
            }
            if c != nil { at.index += 1 } else if !goToNextLineOfParagraph() { at = start; return }
        }
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) {
        while let c = next(), c != "<" { at.index += 1 }
        let raw = inlineHTML.rawHTML
        for c in raw.unicodeScalars {
            if c == "\n" { goToNextLine() } else { at.index += 1 }
        }
        // (`preview.js` ends a word there too.)
        let name = raw.dropFirst().prefix { $0.isLetter }.lowercased()
        if name == "br" || name == "img" { add("\n", nil) }
    }

    mutating func visitSymbolLink(_ symbolLink: SymbolLink) {
        for c in (symbolLink.destination ?? "").unicodeScalars { add(c, nil) }
    }
}
