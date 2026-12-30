import Foundation

/// A paragraph of a Markdown text that can get other line breaks. (Also the
/// text of a list item or of a quote.)
struct MarkdownParagraph: Equatable {
    /// The text of each line, in bytes: from its first letter to the line
    /// break, with the blanks at its end.
    var lines: [Range<Int>]
    /// What the first line has before its text ("  > - ").
    var prefix: Range<Int>
    /// What a line after it starts with ("  >   ").
    var continuation: [UInt8]
}

/// Finds the paragraphs of a Markdown text, line by line, with the rules of
/// CommonMark for what is in what: quotes, list items, code, HTML.
///
/// It only has to be sure of what is a paragraph. All that it does not
/// return stays as it is, so a line that could be something else is never in
/// a paragraph: tables, footnotes, math, and what only some programs know
/// (`::: note`, `!!! note`, `{: .class}`, `{% if a %}`).
struct MarkdownBlocks {
    private enum Container {
        case quote
        /// A list item or a footnote: what is in it is `width` columns in.
        case item(width: Int, isEmpty: Bool)
    }

    /// The block that the last line was in and the next one can go on with.
    private enum Leaf: Equatable {
        case closed, paragraph
        case fence(mark: UInt8, count: Int)
        /// Ends in the line with one of these, or at an empty line.
        case html(end: [String])
        /// `$$` up to the next `$$`.
        case math
        /// The names over ": a definition", which starts in this line.
        case definition
        /// Lines that stay, up to an empty line or another block.
        case opaque
    }

    /// `prettier-ignore`: the next block at `depth` stays.
    private struct Ignore {
        var depth: Int
        var isStarted = false
        var isList = false
    }

    let source: [UInt8]
    /// Markdown with JSX.
    private let isMDX: Bool
    private(set) var paragraphs: [MarkdownParagraph] = []
    private var containers: [Container] = []
    private var leaf = Leaf.closed
    private var open: (paragraph: MarkdownParagraph, stays: Bool)?
    private var ignore: Ignore?
    private var ignoresAll = false

    init(_ source: [UInt8], isMDX: Bool = false) {
        self.source = source
        self.isMDX = isMDX
        var start = frontMatterEnd()
        while start < source.count {
            let end = source[start...].firstIndex(of: 0x0A) ?? source.count
            read(start..<end)
            start = end + 1
        }
        closeParagraph()
    }

    /// Where the text starts after the metadata (as `FrontMatter` in
    /// KiriMarkdown has it).
    private func frontMatterEnd() -> Int {
        var start = 0, opener = "", isEmpty = true
        while start < source.count {
            let end = source[start...].firstIndex(of: 0x0A) ?? source.count
            let line = String(decoding: source[start..<end].prefix(16), as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if start == 0 {
                guard line == "---" || line == "+++" else { return 0 }
                opener = line
            } else if line == opener || (line == "..." && opener == "---") {
                return isEmpty && opener == "---" ? 0 : min(end + 1, source.count)
            } else {
                isEmpty = false
            }
            start = end + 1
        }
        return 0
    }

    // MARK: A line

    /// A place in a line. A tab goes to the next fourth column, and a
    /// container can take only a part of it.
    private struct Cursor {
        var at: Int
        var column = 0
        let end: Int

        /// The next place that is not blank.
        func text(in source: [UInt8]) -> Cursor {
            var next = self
            while next.at < end, source[next.at].isBlank { next.step(source) }
            return next
        }

        private mutating func step(_ source: [UInt8]) {
            column = source[at] == 0x09 ? (column / 4 + 1) * 4 : column + 1
            at += 1
        }

        /// Over blanks that take `count` columns.
        mutating func skip(_ count: Int, in source: [UInt8]) {
            let goal = column + count
            while column < goal, at < end, source[at].isBlank {
                if source[at] == 0x09, (column / 4 + 1) * 4 > goal { column = goal; return }
                step(source)
            }
        }

        /// Over `count` letters of markup.
        mutating func pass(_ count: Int) {
            at += count
            column += count
        }
    }

    private mutating func read(_ line: Range<Int>) {
        var cursor = Cursor(at: line.lowerBound, end: line.upperBound)
        var matched = 0
        while matched < containers.count, enter(containers[matched], &cursor) { matched += 1 }
        let isInside = matched == containers.count
        if isInside, goesOn(line, cursor) { return }
        if leaf != .paragraph {
            leave(to: matched)
            if leaf != .opaque || !isInside { leaf = .closed }
        }

        while true {
            let text = cursor.text(in: source)
            guard text.at < line.upperBound else {
                closeParagraph()
                leave(to: matched)
                leaf = .closed
                return
            }
            let indent = text.column - cursor.column
            // (Of the paragraph itself, not of one in a container that this
            // line doesn't have the marker of.)
            let isDirect = leaf == .paragraph && matched == containers.count
            if indent > 3 {
                if leaf == .paragraph { break }
                start(matched)
                fillContainers()
                return
            }
            // (What is opaque can be a paragraph for Markdown.)
            let isInText = isDirect || (leaf == .opaque && matched == containers.count)
            if let next = container(at: text, indent: indent, isInText: isInText, line: line) {
                start(matched, isItem: next.isItem)
                containers.append(next.container)
                matched += 1
                cursor = next.cursor
                continue
            }
            if block(at: text, isDirect: isDirect, matched: matched, line: line) {
                fillContainers()
                return
            }
            break
        }
        addText(at: cursor, matched: matched, line: line)
        fillContainers()
    }

    /// Whether the line is in `container`, with the cursor after its markup.
    private func enter(_ container: Container, _ cursor: inout Cursor) -> Bool {
        var text = cursor.text(in: source)
        let indent = text.column - cursor.column
        switch container {
        case .quote:
            guard indent <= 3, text.at < text.end, source[text.at] == 0x3E else { return false }
            text.pass(1)
            text.skip(1, in: source)
            cursor = text
        case .item(let width, let isEmpty):
            if indent >= width {
                cursor.skip(width, in: source)
            } else if text.at == text.end, !isEmpty {
                cursor = text
            } else {
                return false
            }
        }
        return true
    }

    /// The line is all in the block before it: code, HTML, math.
    private mutating func goesOn(_ line: Range<Int>, _ cursor: Cursor) -> Bool {
        let text = cursor.text(in: source)
        switch leaf {
        case .closed, .paragraph, .opaque, .definition: return false
        case .fence(let mark, let count):
            let run = run(of: mark, from: text.at, to: line.upperBound)
            if text.column - cursor.column <= 3, run >= count, source[(text.at + run)..<line.upperBound].allSatisfy(\.isBlank) { leaf = .closed }
        case .html(let ends):
            if ends.isEmpty {
                guard text.at < line.upperBound else { return false }
            } else if contains(ends, in: line) {
                leaf = .closed
            }
        case .math:
            if contains(["$$"], in: line) { leaf = .closed }
        }
        return true
    }

    private mutating func addText(at cursor: Cursor, matched: Int, line: Range<Int>) {
        let text = cursor.text(in: source)
        if leaf == .paragraph {
            // What looks like a list to a reader and is none for Markdown
            // ("2." in a paragraph, "-" too far in) is not joined.
            let isOdd = marker(at: text.at, to: line.upperBound) != nil
                || (text.column - cursor.column > 3 && [0x23, 0x3E, 0x60, 0x7E].contains(source[text.at]))
            open?.paragraph.lines.append(text.at..<line.upperBound)
            if isOdd { open?.stays = true }
            return
        }
        // (The rest of a table, with lines that look like text.)
        guard leaf != .opaque else { return }
        let isDefinition = leaf == .definition
        start(matched)
        leaf = .paragraph
        let prefix = line.lowerBound..<text.at
        open = (MarkdownParagraph(lines: [text.at..<line.upperBound], prefix: prefix,
                                  continuation: continuation(of: prefix) + (isDefinition ? [0x20, 0x20] : [])),
                ignore != nil || ignoresAll)
    }

    /// The same columns, with the quotes and without the list markers.
    private func continuation(of prefix: Range<Int>) -> [UInt8] {
        var out: [UInt8] = [], at = prefix.lowerBound
        while at < prefix.upperBound {
            if source[at].isBlank || source[at] == 0x3E {
                out.append(source[at])
                at += 1
                continue
            }
            // (">- a": the first space after ">" is a part of the quote.)
            if out.last == 0x3E { out.append(0x20) }
            if source[at] == 0x5B, let end = footnoteEnd(at: at, to: prefix.upperBound) {
                out += Array(repeating: 0x20, count: 4)
                at = end
                while at < prefix.upperBound, source[at].isBlank { at += 1 }
            } else {
                out.append(0x20)
                at += 1
            }
        }
        return out
    }

    // MARK: What is open

    /// A new block, in the first `depth` containers.
    private mutating func start(_ depth: Int, isItem: Bool = false) {
        closeParagraph()
        leave(to: depth)
        leaf = .closed
        guard let started = ignore, started.depth == depth else { return }
        if started.isStarted, !(isItem && started.isList) {
            ignore = nil
        } else {
            ignore?.isStarted = true
            ignore?.isList = isItem
        }
    }

    private mutating func leave(to depth: Int) {
        if depth < containers.count { containers.removeSubrange(depth...) }
        if let depth = ignore?.depth, depth > containers.count { ignore = nil }
    }

    private mutating func closeParagraph(stays: Bool = false) {
        if let open, !open.stays, !stays { paragraphs.append(open.paragraph) }
        open = nil
    }

    /// The line had a text, so no item that it is in is empty.
    private mutating func fillContainers() {
        for i in containers.indices {
            if case .item(let width, true) = containers[i] { containers[i] = .item(width: width, isEmpty: false) }
        }
    }

    // MARK: Containers

    private func container(at text: Cursor, indent: Int, isInText: Bool, line: Range<Int>) -> (container: Container, cursor: Cursor, isItem: Bool)? {
        var cursor = text
        if source[text.at] == 0x3E {
            cursor.pass(1)
            cursor.skip(1, in: source)
            return (.quote, cursor, false)
        }
        if source[text.at] == 0x5B, let end = footnoteEnd(at: text.at, to: line.upperBound) {
            cursor.pass(end - text.at)
            return (.item(width: 4, isEmpty: false), cursor, false)
        }
        guard !isRule(at: text.at, to: line.upperBound), !isDashedTable(at: text.at, to: line.upperBound),
              let marker = marker(at: text.at, to: line.upperBound) else { return nil }
        cursor.pass(marker.length)
        let content = cursor.text(in: source), isEmpty = content.at == line.upperBound
        // A paragraph goes on with "2." and with "-" alone.
        if isInText, isEmpty || marker.number ?? 1 != 1 { return nil }
        let gap = content.column - cursor.column
        let width = isEmpty || gap > 4 ? 1 : gap
        cursor.skip(width, in: source)
        return (.item(width: indent + marker.length + width, isEmpty: isEmpty), cursor, true)
    }

    /// "-", "*", "+", or up to nine digits and "." or ")".
    private func marker(at start: Int, to end: Int) -> (length: Int, number: Int?)? {
        var at = start, number: Int?
        if [0x2D, 0x2A, 0x2B].contains(source[at]) {
            at += 1
        } else {
            while at < end, at - start < 9, source[at].isDigit {
                number = (number ?? 0) * 10 + Int(source[at] - 0x30)
                at += 1
            }
            guard at > start, at < end, source[at] == 0x2E || source[at] == 0x29 else { return nil }
            at += 1
        }
        guard at == end || source[at].isBlank else { return nil }
        return (at - start, number)
    }

    /// The end of "[^name]:".
    private func footnoteEnd(at start: Int, to end: Int) -> Int? {
        guard start + 1 < end, source[start + 1] == 0x5E, let close = source[start..<end].firstIndex(where: { $0 == 0x5D || $0.isBlank || $0 == 0x0A }),
              source[close] == 0x5D, close > start + 2, close + 1 < end, source[close + 1] == 0x3A else { return nil }
        return close + 2
    }

    // MARK: Other blocks

    /// The line starts something that is no paragraph (or is all of it).
    private mutating func block(at text: Cursor, isDirect: Bool, matched: Int, line: Range<Int>) -> Bool {
        let rest = text.at..<line.upperBound
        let wasParagraph = leaf == .paragraph, wasOpaque = leaf == .opaque
        func starts(_ word: StaticString) -> Bool { source[rest].starts(with: word) }

        var next = Leaf.closed
        // The lines before this one are a part of it.
        var takesParagraph = false
        if isHeading(rest) || isRule(at: rest.lowerBound, to: rest.upperBound) && !(isDirect && isUnderline(rest)) {
            // One line.
        } else if isDirect, isUnderline(rest) {
            takesParagraph = true
        } else if let fence = fence(rest) {
            next = fence
        } else if let html = html(rest, isDirect: isDirect) {
            next = html
        } else if isTableRule(rest) || isDashedTable(at: rest.lowerBound, to: rest.upperBound) {
            next = .opaque
            takesParagraph = true
        } else if starts("$$") {
            next = contains(["$$"], in: (rest.lowerBound + 2)..<rest.upperBound) ? .opaque : .math
        } else if starts(":::") || starts("!!!") || starts("???") || starts("===") || starts("{:") || isTemplate(rest) || (!wasParagraph && isAlert(rest)) {
            // One line, and what is after it is a block of its own.
        } else if wasParagraph, starts(": ") {
            // A definition. Its text can have other lines, but the names over it can't.
            closeParagraph(stays: true)
            leaf = .definition
            return false
        } else if starts("|") || (!wasParagraph && !wasOpaque && isOpaqueStart(rest)) {
            next = .opaque
        } else {
            return false
        }
        if takesParagraph { closeParagraph(stays: true) }
        if !(wasOpaque && next == .opaque) { start(matched) }
        leaf = next
        if next == .closed { readIgnore(rest) }
        return true
    }

    /// `<!-- prettier-ignore -->`, and its `-start` and `-end`.
    private mutating func readIgnore(_ line: Range<Int>) {
        guard source[line.lowerBound] == 0x3C, line.count < 80 else { return }
        let words = String(decoding: source[line], as: UTF8.self).split(separator: " ")
        guard words.count == 3, words[0] == "<!--", words[2] == "-->" else { return }
        switch words[1] {
        case "prettier-ignore": ignore = Ignore(depth: containers.count)
        case "prettier-ignore-start": ignoresAll = true
        case "prettier-ignore-end": ignoresAll = false
        default: break
        }
    }

    private func isHeading(_ line: Range<Int>) -> Bool {
        let count = run(of: 0x23, from: line.lowerBound, to: line.upperBound)
        return (1...6).contains(count) && (count == line.count || source[line.lowerBound + count].isBlank)
    }

    /// "---", "* * *"
    private func isRule(at start: Int, to end: Int) -> Bool {
        let mark = source[start]
        guard mark == 0x2D || mark == 0x2A || mark == 0x5F else { return false }
        var count = 0
        for byte in source[start..<end] {
            if byte == mark { count += 1 } else if !byte.isBlank { return false }
        }
        return count > 2 && !isDashedTable(at: start, to: end)
    }

    /// The "===" or "---" that makes a heading of the paragraph over it.
    private func isUnderline(_ line: Range<Int>) -> Bool {
        let mark = source[line.lowerBound]
        guard mark == 0x3D || mark == 0x2D else { return false }
        return source[(line.lowerBound + run(of: mark, from: line.lowerBound, to: line.upperBound))..<line.upperBound].allSatisfy(\.isBlank)
    }

    /// "|---|:-:|", also without the outer "|".
    private func isTableRule(_ line: Range<Int>) -> Bool {
        var dashes = 0, others = 0
        for byte in source[line] {
            switch byte {
            case 0x2D: dashes += 1
            case 0x7C, 0x3A: others += 1
            case 0x20, 0x09: break
            default: return false
            }
        }
        return dashes > 0 && others > 0
    }

    /// "-----  ---": the columns of a table in Pandoc.
    private func isDashedTable(at start: Int, to end: Int) -> Bool {
        guard source[start] == 0x2D, source[start..<end].allSatisfy({ $0 == 0x2D || $0.isBlank }) else { return false }
        let columns = source[start..<end].split(whereSeparator: \.isBlank)
        return columns.count > 1 && columns.allSatisfy { $0.count > 1 }
    }

    /// "[!NOTE]" and "[!tip] Title", the first line of a quote.
    private func isAlert(_ line: Range<Int>) -> Bool {
        guard source[line].starts(with: "[!"), let close = source[line].firstIndex(of: 0x5D) else { return false }
        return close > line.lowerBound + 2 && source[(line.lowerBound + 2)..<close].allSatisfy { $0.isLetter || $0 == 0x2D }
    }

    /// "{% if a %}", "{{ a }}": nothing else is in the line.
    private func isTemplate(_ line: Range<Int>) -> Bool {
        let line = source[line].prefix { $0 != 0x0D }
        guard line.first == 0x7B, let end = line.lastIndex(where: { !$0.isBlank }), end > line.startIndex + 3, source[end] == 0x7D else { return false }
        let mark = source[line.startIndex + 1]
        guard mark == 0x25 && source[end - 1] == 0x25 || mark == 0x7B && source[end - 1] == 0x7D else { return false }
        return !line[(line.startIndex + 2)..<(end - 1)].contains(0x7D)
    }

    /// The first line of what is no text, though it could be a paragraph:
    /// the address of a link, a table of Pandoc, LaTeX, code in MDX.
    private func isOpaqueStart(_ line: Range<Int>) -> Bool {
        func starts(_ word: StaticString) -> Bool { source[line].starts(with: word) }
        if starts("```") || starts("~~~") || starts("%") || starts("+-") || starts("+=") || starts("\\begin") { return true }
        // (A template over more than this line, or JSON.)
        if starts("{{") || starts("{%") || line.count == 1, starts("{"), !source[line].contains(0x7D) { return true }
        if isMDX, starts("<") || starts("{") || starts("import ") || starts("export ") { return true }
        guard starts("["), let close = source[line].indices.first(where: { source[$0] == 0x5D && source[$0 - 1] != 0x5C }) else { return false }
        return close + 1 < line.upperBound && source[close + 1] == 0x3A
    }

    private func fence(_ line: Range<Int>) -> Leaf? {
        let mark = source[line.lowerBound]
        guard mark == 0x60 || mark == 0x7E else { return nil }
        let count = run(of: mark, from: line.lowerBound, to: line.upperBound)
        guard count > 2, mark == 0x7E || !source[(line.lowerBound + count)..<line.upperBound].contains(0x60) else { return nil }
        return .fence(mark: mark, count: count)
    }

    // MARK: HTML

    /// The blocks of HTML in CommonMark (their start conditions 1 to 7).
    private func html(_ line: Range<Int>, isDirect: Bool) -> Leaf? {
        guard source[line.lowerBound] == 0x3C else { return nil }
        let start = String(decoding: source[line].prefix(64), as: UTF8.self).lowercased()
        func leaf(_ ends: [String]) -> Leaf { contains(ends, in: line) ? .closed : .html(end: ends) }
        if start.hasPrefix("<!--") { return leaf(["-->"]) }
        if start.hasPrefix("<?") { return leaf(["?>"]) }
        if start.hasPrefix("<![cdata[") { return leaf(["]]>"]) }
        if start.hasPrefix("<!") { return line.count > 2 && source[line.lowerBound + 2].isLetter ? leaf([">"]) : nil }

        let isClosing = start.hasPrefix("</")
        let name = start.dropFirst(isClosing ? 2 : 1).prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        guard let after = start.dropFirst((isClosing ? 2 : 1) + name.count).first ?? (line.count < 64 ? " " : nil) else { return nil }
        if !isClosing, Self.rawTags.contains(String(name)), " \t>".contains(after) { return leaf(Self.rawTags.map { "</\($0)>" }) }
        if Self.blockTags.contains(String(name)), " \t>/".contains(after) { return .html(end: []) }
        // One tag alone in its line, but not in a paragraph.
        guard !isDirect, let end = MarkdownInline.tagEnd(in: source[line], at: line.lowerBound),
              source[end..<line.upperBound].allSatisfy(\.isBlank) else { return nil }
        return .html(end: [])
    }

    private static let rawTags = ["pre", "script", "style", "textarea"]

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd",
        "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset",
        "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu",
        "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "source", "summary", "table",
        "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
    ]

    // MARK: Letters

    private func run(of mark: UInt8, from start: Int, to end: Int) -> Int {
        var at = start
        while at < end, source[at] == mark { at += 1 }
        return at - start
    }

    /// (In small letters.)
    private func contains(_ words: [String], in line: Range<Int>) -> Bool {
        words.contains { word in
            let word = Array(word.utf8)
            guard let first = word.first, line.count >= word.count else { return false }
            return (line.lowerBound...(line.upperBound - word.count)).contains { at in
                source[at] == first && zip(source[at...], word).allSatisfy { $0 == $1 || ($0.isLetter && $0 | 0x20 == $1) }
            }
        }
    }
}

extension UInt8 {
    /// A space or a tab.
    var isBlank: Bool { self == 0x20 || self == 0x09 }
    var isDigit: Bool { (0x30...0x39).contains(self) }
    /// Of ASCII.
    var isLetter: Bool { (0x61...0x7A).contains(self | 0x20) }
    /// Of ASCII, as Markdown can escape it.
    var isPunctuation: Bool { (0x21...0x7E).contains(self) && !isDigit && !isLetter }
}

extension ArraySlice<UInt8> {
    func starts(with word: StaticString) -> Bool {
        word.withUTF8Buffer { starts(with: $0) }
    }
}
