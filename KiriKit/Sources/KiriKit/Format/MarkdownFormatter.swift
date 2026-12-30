import Foundation

/// Formats Markdown (`TextFormatter`): the paragraphs, list items and quotes
/// filled up to the length that a line may have.
///
/// Only their line breaks change, and only where Markdown reads one as a
/// space. `MarkdownBlocks` finds them; all the other lines, such as code and
/// tables, stay letter for letter.
public struct MarkdownFormatter: TextFormatter {
    public init() {}

    public var selectionScope: FormatScope { .blocks }

    public func format(_ source: FormatSource, options: FormatOptions) async throws -> String {
        try formatted(source, options: options)
    }

    func formatted(_ source: FormatSource, options: FormatOptions) throws -> String {
        var out = source.text
        if let fill = options.proseWrap, fill != .preserve {
            let width = fill == .always ? options.width : Int.max
            let text = Array(source.text.utf8)
            let blocks = MarkdownBlocks(text, isMDX: source.fileName.lowercased().hasSuffix(".mdx"))
            var bytes: [UInt8] = []
            bytes.reserveCapacity(text.count + text.count / 16)
            var done = 0
            for paragraph in blocks.paragraphs {
                guard let first = paragraph.lines.first, let last = paragraph.lines.last,
                      source.selection?.overlaps(paragraph.prefix.lowerBound..<(last.upperBound + 1)) ?? true,
                      var inline = MarkdownInline(text, paragraph) else { continue }
                bytes += text[done..<first.lowerBound]
                inline.fill(width, after: text[paragraph.prefix], continuation: paragraph.continuation, into: &bytes)
                // (Blanks at the end stay: after them can be a line that shows them.)
                done = last.upperBound - inline.blanksAtEnd
            }
            bytes += text[done...]
            out = String(decoding: bytes, as: UTF8.self)
        }
        out = ending(out, isPart: source.selection != nil, options)
        if options.proseWrap == nil, out == source.text, options.lineEnding == nil {
            throw FormatError("Kiri found no line length for this Markdown file. Set max_line_length in the .editorconfig file of its folder")
        }
        return out
    }

    /// With a line break at the end, or without one, if the rules say so.
    /// (Else the end stays: it can be in a code block.)
    private func ending(_ text: String, isPart: Bool, _ options: FormatOptions) -> String {
        guard !isPart, !text.isEmpty, let wanted = options.finalNewline, wanted != text.hasSuffix("\n") else { return text }
        guard !wanted else { return text + "\n" }
        var end = text.utf8.endIndex
        while end > text.startIndex, text.utf8[text.utf8.index(before: end)] == 0x0A { end = text.utf8.index(before: end) }
        return String(text[..<end])
    }
}

/// The words of a paragraph, and what may be a line break between them.
///
/// Code, HTML tags, links and pictures stay in one line, as in Prettier.
struct MarkdownInline {
    private struct Word {
        var range: Range<Int>
        /// It starts a line: the break before it is meant.
        var isForced = false
        /// It stays on the line of the word before it.
        var isGlued = false
        /// The blanks that make the line break after it one that shows.
        var blanks = 0
    }

    private var text: [UInt8] = []
    private var words: [Word] = []
    private(set) var blanksAtEnd = 0
    /// It starts with "[ ]": its lines start under the text after that.
    private(set) var isTask = false

    // What the reading has found so far.
    /// The word of each "[" that is open.
    private var openBrackets: [Int] = []
    /// The first and the last word of each link.
    private var links: [Range<Int>] = []
    /// Lengths of "`" that no other closes.
    private var singleTicks: Set<Int> = []
    private var hasNoCommentEnd = false
    /// How far there is no `closing` (`shortEnd`), and no "]" of a picture.
    private var searched: [UInt: Int] = [:]
    private var searchedPicture = 0

    /// Nil for a paragraph that stays as it is: a break in it is in
    /// something that is one, or it is a row of pictures.
    init?(_ source: [UInt8], _ paragraph: MarkdownParagraph) {
        for line in paragraph.lines {
            if !text.isEmpty { text.append(0x0A) }
            text += source[line]
        }
        while text.last?.isBlank == true {
            text.removeLast()
            blanksAtEnd += 1
        }
        guard !text.contains(0x0D), read() else { return nil }
        if words.allSatisfy({ text[$0.range].starts(with: "![") || text[$0.range].starts(with: "[![") }) { return nil }
        // (Far in, a "#" after such a break is text. Moved out, it is not.)
        guard words.allSatisfy({ !$0.isForced || canStartLine($0.range) }) else { return nil }
        glue(after: source[paragraph.prefix].last { !$0.isBlank })
    }

    // MARK: Words

    /// False for a text that has to stay.
    private mutating func read() -> Bool {
        var at = 0, start = 0
        /// What the next word is, from the gap before it.
        var word = Word(range: 0..<0)
        while at < text.count {
            guard text[at].isBlank || text[at] == 0x0A else {
                guard let next = end(ofPartAt: at) else { return false }
                at = next
                continue
            }
            let gap = at
            var newline: Int?
            while at < text.count, text[at].isBlank || text[at] == 0x0A {
                if text[at] == 0x0A { newline = at }
                at += 1
            }
            word.range = start..<gap
            var next = Word(range: at..<at)
            if let newline {
                if newline - gap > 1, text[newline - 1] == 0x20, text[newline - 2] == 0x20 {
                    next.isForced = true
                    word.blanks = newline - gap
                } else {
                    next.isForced = (newline == gap && endsInBackslash(start..<gap)) || endsInBreakTag(start..<gap) || isBetweenIdeographs(gap, at)
                }
            }
            words.append(word)
            word = next
            start = at
        }
        word.range = start..<text.count
        words.append(word)
        return true
    }

    /// The end of the letter at `at`, or of what has to stay in one line.
    /// Nil if that is over a line break which can't be a space.
    private mutating func end(ofPartAt at: Int) -> Int? {
        let next = at + 1 < text.count ? text[at + 1] : 0x0A
        var end: Int?
        // A line break in it says the same as a space.
        var joins = true
        switch text[at] {
        case 0x5C: // \
            return next.isPunctuation ? at + 2 : at + 1
        case 0x60: // `
            var ticks = at
            while ticks < text.count, text[ticks] == 0x60 { ticks += 1 }
            guard let close = codeEnd(from: ticks, count: ticks - at) else { return ticks }
            end = close
        case 0x3C: // <
            if next == 0x21, hasNoCommentEnd { return at + 1 }
            end = Self.autolinkEnd(in: text[...], at: at) ?? Self.tagEnd(in: text[...], at: at)
            if end == nil, next == 0x21 { hasNoCommentEnd = true }
            joins = false
        case 0x21 where next == 0x5B: // ![
            guard let close = pictureEnd(from: at + 2) else { return at + 1 }
            end = close
        case 0x5B: // [
            end = next == 0x5B ? shortEnd(from: at + 2, closing: "]]") : nil
            if end == nil { openBrackets.append(words.count) }
        case 0x5D: // ]
            guard let open = openBrackets.popLast() else { return at + 1 }
            end = next == 0x28 ? Self.addressEnd(in: text[...], at: at + 1) : next == 0x5B ? shortEnd(from: at + 1, closing: "]") : nil
            joins = false
            if end != nil {
                links.append(open..<words.count)
                // (A link has no link in it.)
                openBrackets.removeAll(keepingCapacity: true)
            }
        case 0x24: // $
            guard next != 0x24, !next.isBlank, next != 0x0A else { return next == 0x24 ? at + 2 : at + 1 }
            end = mathEnd(from: at + 1)
        case 0x7B: // {
            let before = at > 0 ? text[at - 1] : 0x20
            if next == 0x7B {
                end = shortEnd(from: at + 2, closing: "}}")
            } else if next == 0x25 {
                end = shortEnd(from: at + 2, closing: "%}")
            } else if next == 0x3A || [0x5D, 0x29, 0x60].contains(before) {
                end = shortEnd(from: at + 1, closing: "}")
            }
        default: break
        }
        guard let end else { return at + 1 }
        for i in at..<end where text[i] == 0x0A {
            guard joins else { return nil }
            text[i] = 0x20
        }
        return end
    }

    private mutating func codeEnd(from start: Int, count: Int) -> Int? {
        guard !singleTicks.contains(count) else { return nil }
        var at = start
        while let tick = text[at...].firstIndex(of: 0x60) {
            at = tick
            while at < text.count, text[at] == 0x60 { at += 1 }
            if at - tick == count { return at }
        }
        singleTicks.insert(count)
        return nil
    }

    /// The end of what Markdown has no rules for: "[[a page]]", "{{ a value }}".
    /// It is short, and has no code and no line break that shows.
    private mutating func shortEnd(from start: Int, closing: StaticString) -> Int? {
        let key = UInt(closing.utf8Start.pointee) << 8 | UInt(closing.utf8CodeUnitCount)
        guard start >= searched[key] ?? 0 else { return nil }
        var at = start
        let limit = min(text.count, start + 1000)
        while at < limit, !isEndOfShort(at) {
            if at > start, text[at...].starts(with: closing) { return at + closing.utf8CodeUnitCount }
            at += 1
        }
        if at == limit { searched[key] = limit }
        return nil
    }

    private func isBreak(_ at: Int) -> Bool { at < text.count && text[at] == 0x0A }

    private func isEndOfShort(_ at: Int) -> Bool {
        text[at] == 0x60 || (text[at] == 0x0A && at > 1 && (text[at - 1] == 0x5C || (text[at - 1] == 0x20 && text[at - 2] == 0x20)))
    }

    /// "$a + b$", and not the "$" of "$5 or $6".
    private func mathEnd(from start: Int) -> Int? {
        var at = start
        let limit = min(text.count, start + 1000)
        while at < limit, !isEndOfShort(at) {
            if text[at] == 0x5C { at += isBreak(at + 1) ? 1 : 2; continue }
            if text[at] == 0x24 {
                guard at > start, !text[at - 1].isBlank, text[at - 1] != 0x0A, at + 1 == text.count || !text[at + 1].isDigit else { return nil }
                return at + 1
            }
            at += 1
        }
        return nil
    }

    /// The "]" of a picture's text, if that has nothing but text in it.
    private mutating func pictureEnd(from start: Int) -> Int? {
        guard start >= searchedPicture else { return nil }
        var at = start, depth = 0, isClosed = false
        let limit = min(text.count, start + 1000)
        while at < limit, !isEndOfShort(at), text[at] != 0x3C {
            switch text[at] {
            case 0x5C: at += isBreak(at + 1) ? 0 : 1
            case 0x5B: depth += 1
            case 0x5D:
                if depth == 0 {
                    guard at + 1 < text.count, text[at + 1] == 0x28 || text[at + 1] == 0x5B else { return nil }
                    guard text[at + 1] == 0x28 else { return at + 1 }
                    guard let end = Self.addressEnd(in: text[...], at: at + 1), !text[at..<end].contains(0x0A) else { return nil }
                    return end
                }
                depth -= 1
                isClosed = true
            default: break
            }
            at += 1
        }
        if at >= limit, !isClosed { searchedPicture = limit }
        return nil
    }

    // MARK: Links and HTML

    private static let longest = 1 << 14

    /// The end of "(address "title")" of a link.
    private static func addressEnd(in text: ArraySlice<UInt8>, at start: Int) -> Int? {
        let limit = min(text.endIndex, start + longest)
        var at = start + 1
        func skipBlanks() { while at < limit, text[at].isBlank || text[at] == 0x0A { at += 1 } }
        skipBlanks()
        guard at < limit else { return nil }
        if text[at] == 0x3C {
            at += 1
            while at < limit, text[at] != 0x3E {
                guard text[at] != 0x0A, text[at] != 0x3C else { return nil }
                at += text[at] == 0x5C ? 2 : 1
            }
            at += 1
        } else {
            var depth = 0
            while at < limit, !text[at].isBlank, text[at] != 0x0A {
                if text[at] == 0x28 { depth += 1 }
                if text[at] == 0x29 {
                    if depth == 0 { break }
                    depth -= 1
                }
                at += text[at] == 0x5C && at + 1 < limit && text[at + 1].isPunctuation ? 2 : 1
            }
            guard depth == 0 else { return nil }
        }
        let end = at
        skipBlanks()
        guard at < limit else { return nil }
        if at > end, let close: UInt8 = [0x22: 0x22, 0x27: 0x27, 0x28: 0x29][text[at]] {
            at += 1
            while at < limit, text[at] != close { at += text[at] == 0x5C ? 2 : 1 }
            at += 1
            skipBlanks()
        }
        return at < limit && text[at] == 0x29 ? at + 1 : nil
    }

    /// The end of "<https://…>" or "<name@host>".
    private static func autolinkEnd(in text: ArraySlice<UInt8>, at start: Int) -> Int? {
        guard start + 1 < text.endIndex, text[start + 1] != 0x2F, text[start + 1] != 0x21,
              let end = text[start...].prefix(longest).dropFirst().firstIndex(where: { $0 <= 0x20 || $0 == 0x3C || $0 == 0x3E }), text[end] == 0x3E,
              text[start..<end].contains(where: { $0 == 0x3A || $0 == 0x40 }) else { return nil }
        // (Not "<a:b>": no scheme has one letter.)
        return text[start..<end].contains(0x40) || (text[start..<end].firstIndex(of: 0x3A) ?? start) > start + 2 ? end + 1 : nil
    }

    /// The end of a tag, a comment or another thing of HTML.
    static func tagEnd(in text: ArraySlice<UInt8>, at start: Int) -> Int? {
        func after(_ word: StaticString, from: Int) -> Int? {
            var at = from
            while at < text.endIndex {
                if text[at...].starts(with: word) { return at + word.utf8CodeUnitCount }
                at += 1
            }
            return nil
        }
        let rest = text[start...]
        if rest.starts(with: "<!--") { return after("-->", from: start + 4) }
        if rest.starts(with: "<![CDATA[") { return after("]]>", from: start + 9) }
        if rest.starts(with: "<!") { return start + 2 < text.endIndex && text[start + 2].isLetter ? after(">", from: start + 2) : nil }
        let limit = min(text.endIndex, start + longest)
        if rest.starts(with: "<?") { return after("?>", from: start + 2) }

        var at = start + 1
        func skip(_ isPart: (UInt8) -> Bool) -> Bool {
            let from = at
            while at < limit, isPart(text[at]) { at += 1 }
            return at > from
        }
        func isSpace(_ byte: UInt8) -> Bool { byte.isBlank || byte == 0x0A }
        func isName(_ byte: UInt8) -> Bool { byte.isLetter || byte.isDigit || byte == 0x2D }
        func closes() -> Int? { at < limit && text[at] == 0x3E ? at + 1 : nil }
        let isClosing = at < limit && text[at] == 0x2F
        if isClosing { at += 1 }
        guard at < limit, text[at].isLetter, skip(isName) else { return nil }
        if isClosing {
            _ = skip(isSpace)
            return closes()
        }
        while skip(isSpace), at < limit, text[at].isLetter || text[at] == 0x5F || text[at] == 0x3A {
            _ = skip { isName($0) || [0x5F, 0x3A, 0x2E].contains($0) }
            let name = at
            _ = skip(isSpace)
            guard at < limit, text[at] == 0x3D else { at = name; continue }
            at += 1
            _ = skip(isSpace)
            guard at < limit else { return nil }
            let quote = text[at]
            if quote == 0x22 || quote == 0x27 {
                at += 1
                _ = skip { $0 != quote }
                at += 1
            } else {
                guard skip({ !isSpace($0) && ![0x22, 0x27, 0x3C, 0x3D, 0x3E, 0x60].contains($0) }) else { return nil }
            }
        }
        if at < limit, text[at] == 0x2F { at += 1 }
        return closes()
    }

    // MARK: Line breaks that stay

    private func endsInBackslash(_ word: Range<Int>) -> Bool {
        text[word].reversed().prefix { $0 == 0x5C }.count % 2 == 1
    }

    /// "<br>": it is there to end the line.
    private func endsInBreakTag(_ word: Range<Int>) -> Bool {
        let end = String(decoding: text[word].suffix(6), as: UTF8.self).lowercased()
        return end.hasSuffix("<br>") || end.hasSuffix("<br/>") || end.hasSuffix("<br />")
    }

    /// Chinese, Japanese and Thai have no spaces between words: a space in
    /// place of the line break would be a new one.
    private func isBetweenIdeographs(_ before: Int, _ after: Int) -> Bool {
        guard before > 0, after < text.count, text[before - 1] > 0x7F, text[after] > 0x7F,
              let last = String(decoding: text[max(0, before - 4)..<before], as: UTF8.self).unicodeScalars.last,
              let first = String(decoding: text[after..<min(text.count, after + 4)], as: UTF8.self).unicodeScalars.first else { return false }
        func hasNoSpaces(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x2E80...0x312F, 0x31A0...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F,
                 0xFF00...0xFFEF, 0x20000...0x3FFFF: true
            default: false
            }
        }
        return hasNoSpaces(last) && hasNoSpaces(first)
    }

    // MARK: Words that stay together

    /// A word that would be something else at the start of a line stays with
    /// the word before it.
    ///
    /// - Parameter marker: the end of the markup before the paragraph.
    private mutating func glue(after marker: UInt8?) {
        for i in words.indices.dropFirst() where !words[i].isForced {
            let before = text[words[i - 1].range]
            words[i].isGlued = !canStartLine(words[i].range) || endsInBackslash(words[i - 1].range)
                // A tag alone in the first line makes HTML of all of it.
                || (i == 1 && before.first == 0x3C && Self.tagEnd(in: before, at: before.startIndex) == before.endIndex)
        }
        for link in links where !link.isEmpty {
            let inside = (link.lowerBound + 1)...link.upperBound
            if !inside.contains(where: { words[$0].isForced }) {
                for i in inside { words[i].isGlued = true }
            }
        }
        guard words.count > 1 else { return }
        // One word alone after "[^1]:" would be the address of a link.
        if marker == 0x3A, !words[1].isForced { words[1].isGlued = true }
        // [ ] and [x] in a list, and the text of the task.
        guard let marker, marker != 0x3A, marker != 0x3E else { return }
        let first = text[words[0].range]
        if first.elementsEqual([0x5B]), text[words[1].range].elementsEqual([0x5D]) {
            isTask = true
            for i in 1...2 where i < words.count && !words[i].isForced { words[i].isGlued = true }
        } else if first.count == 3, first.starts(with: "[x]") || first.starts(with: "[X]") {
            isTask = true
            if !words[1].isForced { words[1].isGlued = true }
        }
    }

    private static func isMark(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x2D, 0x3D, 0x5F, 0x2A, 0x3A, 0x7C, 0x23, 0x7E, 0x60, 0x2B: true // - = _ * : | # ~ ` +
        default: false
        }
    }

    /// (Each line that `MarkdownBlocks` doesn't take for text starts with a
    /// word that can't. So a second run reads the same paragraphs.)
    private func canStartLine(_ range: Range<Int>) -> Bool {
        let word = text[range]
        guard let first = word.first else { return true }
        func starts(_ mark: StaticString) -> Bool { word.starts(with: mark) }
        switch first {
        case 0x3E, 0x7C: return false // > |
        case 0x7B: return !starts("{:") // {
        case 0x3C: // <
            guard !starts("<!"), !starts("<?") else { return false }
            let name = word.dropFirst(starts("</") ? 2 : 1).prefix { $0.isLetter || $0.isDigit || $0 == 0x2D }
            return name.isEmpty || (name.endIndex < word.endIndex && [0x3A, 0x40, 0x2E].contains(word[name.endIndex]))
        case 0x5B: // [
            return !starts("[^") || !(word.firstIndex(of: 0x5D).map { $0 + 1 < word.endIndex && word[$0 + 1] == 0x3A } ?? false)
        case _ where first.isDigit:
            guard let last = word.last, last == 0x2E || last == 0x29 else { return true }
            return word.count > 10 || !word.dropLast().allSatisfy(\.isDigit)
        default:
            if starts("```") || starts("~~~") || starts(":::") || starts("!!!") || starts("???") || starts("===") || starts("$$") { return false }
            return !word.allSatisfy(Self.isMark)
        }
    }

    // MARK: Lines

    /// Writes the words in lines of at most `width` columns. The first line
    /// goes on after `prefix`.
    mutating func fill(_ width: Int, after prefix: ArraySlice<UInt8>, continuation: [UInt8], into out: inout [UInt8]) {
        /// The columns up to the text, with the tabs of Markdown.
        func columns(_ start: some Sequence<UInt8>) -> Int { start.reduce(0) { $1 == 0x09 ? ($0 / 4 + 1) * 4 : $0 + 1 } }
        let continuation = isTask ? continuation + Array(repeating: 0x20, count: 4) : continuation
        let indent = columns(continuation)
        var column = columns(prefix), i = 0
        // A line with nothing but "---" or "```" would not be text.
        var hasText = false
        while i < words.count {
            var end = i + 1
            while end < words.count, words[end].isGlued { end += 1 }
            let part = words[i..<end]
            let size = part.reduce(part.count - 1) { $0 + text[$1.range].columns }
            if i > 0 {
                if words[i].isForced || (column + 1 + size > width && hasText) {
                    if words[i].isForced { out += repeatElement(0x20, count: words[i - 1].blanks) }
                    out.append(0x0A)
                    out += continuation
                    column = indent
                    hasText = false
                } else {
                    out.append(0x20)
                    column += 1
                }
            }
            for (n, word) in part.enumerated() {
                if n > 0 { out.append(0x20) }
                out += text[word.range]
                hasText = hasText || !text[word.range].allSatisfy(Self.isMark)
            }
            column += size
            i = end
        }
    }
}
