import Foundation

/// The rules of Expand Selection for the text itself: words, sentences,
/// paragraphs and lines. (The parts of code and of Markdown come from the
/// syntax tree, `SyntaxSnapshot.steps`.) Each rule finds one part around the
/// selection, and `next` takes the smallest that is larger than it.
///
/// Offsets are UTF-16. A rule reads only the text near the selection, and at
/// most `proseLimit` units to each side, so a press takes no longer in a
/// large file.
public enum SelectionSteps {
    /// How far to each side the ends of a word, a sentence or a paragraph
    /// are looked for (UTF-16 units).
    public static let proseLimit = 262_144

    /// The smallest of `candidates` that contains `selection` and is longer;
    /// nil if none is. A caret takes `word` first: at the end of a name, what
    /// starts there (`(x)`, `.y`) can be shorter.
    public static func next(after selection: Range<Int>, in candidates: [Range<Int>], word: Range<Int>? = nil) -> Range<Int>? {
        if selection.isEmpty, let word, !word.isEmpty { return word }
        return (candidates + [word].compactMap(\.self)).lazy
            .filter { contains($0, selection) && $0.count > selection.count }
            .min { $0.count < $1.count }
    }

    /// (`Range.contains` says no for an empty range at the end.)
    static func contains(_ range: Range<Int>, _ other: Range<Int>) -> Bool {
        range.lowerBound <= other.lowerBound && range.upperBound >= other.upperBound
    }

    // MARK: Words

    /// The run of letters, digits and `_` that touches `selection` on either
    /// side or contains it. Nil if there is none, or no end of it near.
    public static func identifier(around selection: Range<Int>, in text: NSString) -> Range<Int>? {
        TextPieces.read(text) { pieces in
            var end = selection.lowerBound
            while end < text.length, let next = pieces.wordCharacter(at: end) {
                end = next.upperBound
                if end - selection.lowerBound > proseLimit { return nil }
            }
            guard end >= selection.upperBound else { return nil }
            var start = selection.lowerBound
            while start > 0, let previous = pieces.wordCharacter(at: start - 1) {
                start = previous.lowerBound
                if selection.lowerBound - start > proseLimit { return nil }
            }
            // An accent belongs to the character before it, which is no
            // letter here (the second half of ❤️).
            while start < end, let first = pieces.wordCharacter(at: start), pieces.isMark(first) { start = first.upperBound }
            return start < end && start <= selection.lowerBound ? start..<end : nil
        }
    }

    /// Whether the unit at `offset` is a letter, a digit or `_`, or half of one.
    public static func isWord(at offset: Int, in text: NSString) -> Bool {
        offset < text.length && TextPieces.read(text) { $0.wordCharacter(at: offset) != nil }
    }

    // MARK: Sentences

    /// The sentence in `bounds` that contains `selection`, without the white
    /// space around it; more than one if the selection is in more than one.
    /// Nil if it has no start or end near.
    ///
    /// A sentence ends after `.`, `!`, `?` or `…` and the closing quotes and
    /// brackets after it, if white space follows and then no small letter
    /// ("e.g. this"). The marks of Chinese and Japanese need no white space.
    /// `marks` are at the start of each line in `bounds`, and count as white space.
    public static func sentence(around selection: Range<Int>, in text: NSString, within bounds: Range<Int>,
                                marks: LineMarks = .none) -> Range<Int>? {
        guard !bounds.isEmpty, contains(bounds, selection) else { return nil }
        return TextPieces.read(text) { pieces in
            guard let bounds = marks.isOfComment ? pieces.paragraph(around: selection, in: bounds, marks: marks) : bounds,
                  contains(bounds, selection) else { return nil }
            var start = bounds.lowerBound
            var at = selection.lowerBound
            while let mark = pieces.lastEndMark(in: max(bounds.lowerBound, selection.lowerBound - proseLimit)..<at) {
                if let end = pieces.sentenceEnd(after: mark, limit: bounds.upperBound, marks: marks), end.next <= selection.lowerBound {
                    start = end.next
                    break
                }
                at = mark
            }
            if start == bounds.lowerBound, selection.lowerBound - start > proseLimit { return nil }

            // (The selection can end after the mark, or after the quote after it.)
            at = selection.upperBound
            while at > start, pieces.isClosing(pieces[at - 1]) { at -= 1 }
            if at > start, pieces.isEndMark(pieces[at - 1]) { at -= 1 }
            var end = bounds.upperBound
            let reach = min(bounds.upperBound, selection.upperBound + proseLimit)
            var found = false
            while let mark = pieces.firstEndMark(in: at..<reach) {
                if let sentence = pieces.sentenceEnd(after: mark, limit: bounds.upperBound, marks: marks),
                   sentence.end >= selection.upperBound, sentence.end > start {
                    end = sentence.end
                    found = true
                    break
                }
                at = mark + 1
            }
            if !found, reach < bounds.upperBound { return nil }

            let sentence = trimmed(start..<end, pieces: &pieces)
            return !sentence.isEmpty && contains(sentence, selection) ? sentence : nil
        }
    }

    // MARK: Comments and quotes

    /// What is at the start of each line and is not text.
    public enum LineMarks: Equatable, Sendable {
        case none
        /// `>`, in a quote of Markdown.
        case quote
        /// `*`, in `/* */`.
        case star
        /// A comment without marks in it, `<!-- -->`.
        case block
        /// `//`, `///`, `#` or `--`, by their character.
        case line(unichar)

        /// In a comment, an empty line ends a sentence.
        var isOfComment: Bool { self != .none && self != .quote }
    }

    public struct Comment: Equatable, Sendable {
        public let range: Range<Int>
        /// Without the marks at the start and the end.
        public let text: Range<Int>
        public let marks: LineMarks
    }

    /// All of the comment that the comment `range` of the syntax tree is in:
    /// line comments one below the other are one comment for a reader, but
    /// not for a grammar.
    public static func comment(_ range: Range<Int>, in text: NSString, lines: LineIndex) -> Comment {
        TextPieces.read(text) { pieces in
            let range = trimmed(range, pieces: &pieces)
            guard range.count > 1 else { return Comment(range: range, text: range, marks: .none) }
            let first = pieces[range.lowerBound], second = pieces[range.lowerBound + 1]
            var start = range.lowerBound + 2, end = range.upperBound
            switch (first, second) {
            case (0x2F, 0x2A): // /*
                while start < end, pieces[start] == 0x2A { start += 1 }
                if start < end, pieces[start] == 0x21 { start += 1 } // !
                if end - start > 1, pieces[end - 1] == 0x2F, pieces[end - 2] == 0x2A {
                    end -= 2
                    while end > start, pieces[end - 1] == 0x2A { end -= 1 }
                }
                // (The text can start on the next line, after its own mark.)
                while start < end, isSpace(pieces[start]) {
                    start += 1
                    if pieces[start - 1] == 0x0A { start = pieces.textStart(ofLine: start, limit: end, marks: .star) }
                }
                return Comment(range: range, text: trimmed(start..<end, pieces: &pieces), marks: .star)
            case (0x3C, 0x21): // <!
                while start < end, pieces[start] == 0x2D { start += 1 } // -
                if end - start > 1, pieces[end - 1] == 0x3E, pieces[end - 2] == 0x2D { // ->
                    end -= 2
                    while end > start, pieces[end - 1] == 0x2D { end -= 1 }
                }
                return Comment(range: range, text: trimmed(start..<end, pieces: &pieces), marks: .block)
            case (0x2F, 0x2F), (0x2D, 0x2D), (0x23, _): // // -- #
                let all = lineComments(around: range, mark: first, lines: lines, pieces: &pieces)
                let start = pieces.textStart(ofLine: all.lowerBound, limit: all.upperBound, marks: .line(first))
                return Comment(range: all, text: start..<all.upperBound, marks: .line(first))
            default:
                return Comment(range: range, text: range, marks: .none)
            }
        }
    }

    /// Whether the line of `offset` looks like a line comment and nothing else.
    public static func isLineComment(at offset: Int, in text: NSString, lines: LineIndex) -> Bool {
        TextPieces.read(text) { pieces in
            let line = lines.line(at: offset)
            return [0x2F, 0x23, 0x2D].contains { lineComment(line, mark: $0, lines: lines, pieces: &pieces) != nil } // / # -
        }
    }

    /// Where the comment of a line starts, if there is nothing before it.
    private static func lineComment(_ line: Int, mark: unichar, lines: LineIndex, pieces: inout TextPieces) -> Int? {
        let line = lines.range(ofLine: line)
        var at = line.lowerBound
        while at < line.upperBound, isSpace(pieces[at]) { at += 1 }
        guard at < line.upperBound, pieces[at] == mark,
              mark == 0x23 || at + 1 < line.upperBound && pieces[at + 1] == mark else { return nil }
        return at
    }

    /// The line comment `range` with those on the lines directly above and
    /// below; only `range` if there is code before it, or no end near.
    private static func lineComments(around range: Range<Int>, mark: unichar, lines: LineIndex, pieces: inout TextPieces) -> Range<Int> {
        func start(_ line: Int) -> Int? { lineComment(line, mark: mark, lines: lines, pieces: &pieces) }
        var first = lines.line(at: range.lowerBound), last = lines.line(at: range.upperBound - 1)
        guard var from = start(first), from == range.lowerBound else { return range }
        while first > 0, let before = start(first - 1) {
            first -= 1
            from = before
            if range.lowerBound - from > proseLimit { return range }
        }
        while last + 1 < lines.lineCount, start(last + 1) != nil {
            last += 1
            if lines.starts[last] - range.upperBound > proseLimit { return range }
        }
        return trimmed(from..<max(range.upperBound, lines.range(ofLine: last).upperBound), pieces: &pieces)
    }

    // MARK: Paragraphs and lines

    /// The lines around `selection` up to the nearest empty lines, without
    /// the last line break (but with all of the selection). Nil if a side
    /// has no end within `proseLimit`.
    public static func paragraph(around selection: Range<Int>, in text: NSString, lines: LineIndex) -> Range<Int>? {
        TextPieces.read(text) { pieces in
            var (first, last) = touched(by: selection, lines: lines)
            func isBlank(_ line: Int) -> Bool {
                let range = lines.range(ofLine: line)
                var at = range.lowerBound
                while at < range.upperBound, pieces.isSpace(pieces[at]) { at += 1 }
                return at == range.upperBound
            }
            if !isBlank(first) {
                while first > 0, !isBlank(first - 1) {
                    first -= 1
                    if selection.lowerBound - lines.starts[first] > proseLimit { return nil }
                }
            }
            if !isBlank(last) {
                while last + 1 < lines.lineCount, !isBlank(last + 1) {
                    last += 1
                    if lines.starts[last] - selection.upperBound > proseLimit { return nil }
                }
            }
            let range = whole(first, last, around: selection, lines: lines, pieces: &pieces)
            // (A single line can be as long.)
            guard selection.lowerBound - range.lowerBound <= proseLimit,
                  range.upperBound - selection.upperBound <= proseLimit else { return nil }
            return range
        }
    }

    /// The whole lines that `selection` touches, without the last line break
    /// (but with all of the selection).
    public static func lines(around selection: Range<Int>, in text: NSString, lines: LineIndex) -> Range<Int> {
        TextPieces.read(text) { pieces in
            let (first, last) = touched(by: selection, lines: lines)
            return whole(first, last, around: selection, lines: lines, pieces: &pieces)
        }
    }

    /// The first and the last line of `selection`. One that ends with a line
    /// break doesn't touch the line after it.
    static func touched(by selection: Range<Int>, lines: LineIndex) -> (first: Int, last: Int) {
        (lines.line(at: selection.lowerBound),
         lines.line(at: selection.isEmpty ? selection.upperBound : selection.upperBound - 1))
    }

    static func whole(_ first: Int, _ last: Int, around selection: Range<Int>, lines: LineIndex,
                              pieces: inout TextPieces) -> Range<Int> {
        let start = lines.starts[first]
        var end = lines.range(ofLine: last).upperBound
        // The other half of a CRLF.
        if last + 1 < lines.lineCount, end > start, pieces[end - 1] == 0x0D { end -= 1 }
        return start..<max(end, selection.upperBound)
    }

    // MARK: White space

    /// `range` without white space and line breaks at its ends; `range`
    /// itself if the result would not contain `keeping`.
    public static func trimmed(_ range: Range<Int>, in text: NSString, keeping: Range<Int>) -> Range<Int> {
        // (Most have none, and need no buffer.)
        guard !range.isEmpty, isSpace(text.character(at: range.lowerBound)) || isSpace(text.character(at: range.upperBound - 1)) else {
            return range
        }
        let inner = TextPieces.read(text) { trimmed(range, pieces: &$0) }
        return !inner.isEmpty && contains(inner, keeping) ? inner : range
    }

    /// (`range` itself if there is more white space than any file has.)
    static func trimmed(_ range: Range<Int>, pieces: inout TextPieces) -> Range<Int> {
        let limit = 65_536
        var start = range.lowerBound, end = range.upperBound
        while start < end, isSpace(pieces[start]) {
            start += 1
            if start - range.lowerBound > limit { return range }
        }
        while end > start, isSpace(pieces[end - 1]) {
            end -= 1
            if range.upperBound - end > limit { return range }
        }
        return start..<end
    }

    /// White space and line breaks, also the wide space of Chinese and Japanese.
    @inline(__always) static func isSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || (unit >= 0x09 && unit <= 0x0D) || unit == 0xA0 || unit == 0x3000 || unit == 0x2028 || unit == 0x2029
    }
}

/// The way back for Shrink Selection. The last element is the selection that
/// Expand made last.
public struct SelectionHistory: Sendable {
    private var steps: [Range<Int>] = []

    public init() {}

    /// Whether there is no step to go back.
    public var isEmpty: Bool { steps.count < 2 }

    /// Notes a step. A `from` that is not the last element starts a new list.
    public mutating func expanded(from: Range<Int>, to: Range<Int>) {
        if steps.last != from { steps = [from] }
        steps.append(to)
    }

    /// The selection before `current`; nil if `current` is not the last
    /// element, or no step is left.
    public mutating func shrunk(from current: Range<Int>) -> Range<Int>? {
        guard steps.count > 1, steps.last == current else { return nil }
        steps.removeLast()
        return steps.last
    }

    /// Whether `selection` is the last element.
    public func holds(_ selection: Range<Int>) -> Bool { steps.last == selection }

    public mutating func clear() { steps = [] }
}

/// A text, read near one place and to both sides of it. The text of an
/// editor is an `NSString`, which is slow to read one unit at a time.
struct TextPieces {
    /// How much is copied out of the text at a time (UTF-16 units).
    private static let size = 1 << 13

    private let text: NSString
    private let length: Int
    private let units: UnsafeMutablePointer<unichar>
    private var start = 0
    private var end = 0

    static func read<Result>(_ text: NSString, _ body: (inout TextPieces) -> Result) -> Result {
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: size) { buffer in
            // swiftlint:disable:next force_unwrapping - it has a size
            var pieces = TextPieces(text: text, units: buffer.baseAddress!)
            return body(&pieces)
        }
    }

    private init(text: NSString, units: UnsafeMutablePointer<unichar>) {
        self.text = text
        self.units = units
        length = text.length
    }

    /// The unit at `offset`, which is in the text.
    subscript(offset: Int) -> unichar {
        mutating get {
            if offset < start || offset >= end { load(around: offset) }
            return units[offset - start]
        }
    }

    /// What is read of the text from `offset` on, to go through it quickly.
    mutating func part(from offset: Int) -> UnsafeBufferPointer<unichar> {
        if offset < start || offset >= end { load(around: offset) }
        return UnsafeBufferPointer(start: units + (offset - start), count: end - offset)
    }

    /// The same up to `offset`.
    mutating func part(to offset: Int) -> UnsafeBufferPointer<unichar> {
        if offset - 1 < start || offset > end { load(around: offset - 1) }
        return UnsafeBufferPointer(start: units, count: offset - start)
    }

    private mutating func load(around offset: Int) {
        start = max(0, offset - Self.size / 2)
        end = min(length, start + Self.size)
        text.getCharacters(units, range: NSRange(location: start, length: end - start))
    }

    // MARK: Words

    /// The whole character of a word (a letter, a digit, an accent, `_`)
    /// that the unit at `offset` is or is half of; nil for another one.
    mutating func wordCharacter(at offset: Int) -> Range<Int>? {
        let unit = self[offset]
        if unit < 0x80 {
            let isWord = (unit | 0x20) >= 0x61 && (unit | 0x20) <= 0x7A || unit >= 0x30 && unit <= 0x39 || unit == 0x5F
            return isWord ? offset..<offset + 1 : nil
        }
        guard let (scalar, range) = scalar(at: offset), CharacterSet.alphanumerics.contains(scalar) else { return nil }
        return range
    }

    /// Whether the character in `range` only changes the one before it.
    mutating func isMark(_ range: Range<Int>) -> Bool {
        guard let (scalar, _) = scalar(at: range.lowerBound) else { return false }
        return CharacterSet.nonBaseCharacters.contains(scalar)
    }

    private mutating func scalar(at offset: Int) -> (Unicode.Scalar, Range<Int>)? {
        let unit = self[offset]
        if let scalar = Unicode.Scalar(unit) { return (scalar, offset..<offset + 1) }
        let first = UTF16.isTrailSurrogate(unit) ? offset - 1 : offset
        guard first >= 0, first + 1 < length else { return nil }
        let lead = self[first], trail = self[first + 1]
        guard UTF16.isLeadSurrogate(lead), UTF16.isTrailSurrogate(trail) else { return nil }
        let value = 0x10000 + (UInt32(lead) - 0xD800) << 10 + (UInt32(trail) - 0xDC00)
        return Unicode.Scalar(value).map { ($0, first..<first + 2) }
    }

    // MARK: Sentences

    @inline(__always) func isSpace(_ unit: unichar) -> Bool { SelectionSteps.isSpace(unit) }

    /// `.`, `!`, `?`, `…`, and those of Chinese and Japanese.
    @inline(__always) func isEndMark(_ unit: unichar) -> Bool {
        unit == 0x2E || unit == 0x21 || unit == 0x3F || unit == 0x2026 || isWideEndMark(unit)
    }

    /// `。`, `！` and `？`.
    @inline(__always) func isWideEndMark(_ unit: unichar) -> Bool { unit == 0x3002 || unit == 0xFF01 || unit == 0xFF1F }

    /// What can come after the mark and still be in the sentence.
    @inline(__always) func isClosing(_ unit: unichar) -> Bool {
        unit == 0x22 || unit == 0x27 || unit == 0x201D || unit == 0x2019 || unit == 0x29 || unit == 0x5D
    }

    /// A quick no for letters and spaces: nearly all of a text.
    @inline(__always) private static func canBeEndMark(_ unit: unichar) -> Bool { unit &- 0x21 < 0x1F || unit >= 0x2026 }

    mutating func firstEndMark(in range: Range<Int>) -> Int? {
        var at = range.lowerBound
        while at < range.upperBound {
            if at < start || at >= end { load(around: at) }
            let units = units, start = start, stop = min(end, range.upperBound) - start
            var i = at - start
            while i < stop {
                let unit = units[i]
                if Self.canBeEndMark(unit), isEndMark(unit) { return i + start }
                i &+= 1
            }
            at = stop + start
        }
        return nil
    }

    mutating func lastEndMark(in range: Range<Int>) -> Int? {
        var at = range.upperBound
        while at > range.lowerBound {
            if at - 1 < start || at > end { load(around: at - 1) }
            let units = units, start = start, stop = max(start, range.lowerBound) - start
            var i = at - start
            while i > stop {
                i &-= 1
                let unit = units[i]
                if Self.canBeEndMark(unit), isEndMark(unit) { return i + start }
            }
            at = stop + start
        }
        return nil
    }

    /// Where the sentence of the mark at `mark` ends, and where the next one
    /// starts; nil if the mark ends none.
    mutating func sentenceEnd(after mark: Int, limit: Int, marks: SelectionSteps.LineMarks) -> (end: Int, next: Int)? {
        var end = mark + 1
        while end < limit, isClosing(self[end]) { end += 1 }
        var next = end
        while next < limit, isSpace(self[next]) {
            next += 1
            if marks != .none, self[next - 1] == 0x0A { next = textStart(ofLine: next, limit: limit, marks: marks) }
        }
        if next == limit || isWideEndMark(self[mark]) {
            // ("。。" is one end.)
            return next < limit && next == end && isEndMark(self[next]) ? nil : (end, next)
        }
        guard next > end else { return nil }
        if let (scalar, _) = scalar(at: next), CharacterSet.lowercaseLetters.contains(scalar) { return nil }
        return (end, next)
    }

    // MARK: Comments and quotes

    /// Where the text of the line that starts at `line` is, after its marks.
    mutating func textStart(ofLine line: Int, limit: Int, marks: SelectionSteps.LineMarks) -> Int {
        var at = line
        func skip(_ isSkipped: (unichar) -> Bool) { while at < limit, isSkipped(self[at]) { at += 1 } }
        func isBlank(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 }
        if marks == .none { return at }
        skip(isBlank)
        switch marks {
        case .none, .block: break
        case .quote: skip { isBlank($0) || $0 == 0x3E }
        case .star:
            let mark = at
            skip { $0 == 0x2A }
            // (Not the `**` of a bold word.)
            if at - mark > 1, at < limit, !isSpace(self[at]) { return mark }
        case .line(let mark):
            skip { $0 == mark }
            if at < limit, self[at] == 0x21 { at += 1 } // //!
        }
        skip(isBlank)
        return at
    }

    /// The lines of a comment around `selection` that belong together: up to
    /// an empty line, a tag (`@param`) or an item of a list. Nil in an empty
    /// line, or without an end near.
    mutating func paragraph(around selection: Range<Int>, in bounds: Range<Int>, marks: SelectionSteps.LineMarks) -> Range<Int>? {
        let limit = SelectionSteps.proseLimit
        func text(_ line: Int) -> Int {
            line == bounds.lowerBound ? line : textStart(ofLine: line, limit: bounds.upperBound, marks: marks)
        }
        func isEmpty(_ at: Int) -> Bool { at == bounds.upperBound || self[at] == 0x0A || self[at] == 0x0D }
        func isPart(_ at: Int) -> Bool {
            switch self[at] {
            case 0x40: true // @
            case 0x2D, 0x2A, 0x2B: at + 1 < bounds.upperBound && isSpace(self[at + 1]) // - * +
            default: false
            }
        }
        func lineStart(_ offset: Int) -> Int? {
            var at = offset
            while at > bounds.lowerBound, self[at - 1] != 0x0A {
                at -= 1
                if selection.lowerBound - at > limit { return nil }
            }
            return at
        }
        guard var line = lineStart(selection.lowerBound) else { return nil }
        var start = text(line)
        guard !isEmpty(start) else { return nil }
        while line > bounds.lowerBound, !isPart(start) {
            guard let before = lineStart(line - 1) else { return nil }
            let at = text(before)
            if isEmpty(at) { break }
            (line, start) = (before, at)
        }
        var end = selection.upperBound
        while true {
            while end < bounds.upperBound, self[end] != 0x0A {
                end += 1
                if end - selection.upperBound > limit { return nil }
            }
            guard end < bounds.upperBound else { break }
            let next = text(end + 1)
            if isEmpty(next) || isPart(next) { break }
            end = next
        }
        return start <= end ? start..<end : nil
    }
}
