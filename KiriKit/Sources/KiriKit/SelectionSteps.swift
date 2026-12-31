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
    /// nil if none is.
    public static func next(after selection: Range<Int>, in candidates: [Range<Int>]) -> Range<Int>? {
        candidates.lazy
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
    public static func sentence(around selection: Range<Int>, in text: NSString, within bounds: Range<Int>) -> Range<Int>? {
        guard !bounds.isEmpty, contains(bounds, selection) else { return nil }
        return TextPieces.read(text) { pieces in
            var start = bounds.lowerBound
            var at = selection.lowerBound
            while let mark = pieces.lastEndMark(in: max(bounds.lowerBound, selection.lowerBound - proseLimit)..<at) {
                if let end = pieces.sentenceEnd(after: mark, limit: bounds.upperBound), end.next <= selection.lowerBound {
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
                if let sentence = pieces.sentenceEnd(after: mark, limit: bounds.upperBound),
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

    /// The comment `range` without the marks around its text (`//`, `/*`,
    /// `#`, `--`, `<!--`): its first sentence starts after them. All of
    /// `range` if `keeping` is in the marks.
    public static func commentText(_ range: Range<Int>, in text: NSString, keeping: Range<Int>) -> Range<Int> {
        TextPieces.read(text) { pieces in
            func isMark(_ unit: unichar) -> Bool {
                switch unit {
                case 0x21, 0x23, 0x2A, 0x2D, 0x2F, 0x3B, 0x3C, 0x3E: true // ! # * - / ; < >
                default: pieces.isSpace(unit)
                }
            }
            var start = range.lowerBound, end = range.upperBound
            while start < end, isMark(pieces[start]) { start += 1 }
            // (A `!` ends a sentence.)
            while end > start, pieces[end - 1] != 0x21, isMark(pieces[end - 1]) { end -= 1 }
            return start < end && contains(start..<end, keeping) ? start..<end : range
        }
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
    private static func touched(by selection: Range<Int>, lines: LineIndex) -> (first: Int, last: Int) {
        (lines.line(at: selection.lowerBound),
         lines.line(at: selection.isEmpty ? selection.upperBound : selection.upperBound - 1))
    }

    private static func whole(_ first: Int, _ last: Int, around selection: Range<Int>, lines: LineIndex,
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

    private static func trimmed(_ range: Range<Int>, pieces: inout TextPieces) -> Range<Int> {
        var start = range.lowerBound, end = range.upperBound
        while start < end, isSpace(pieces[start]) { start += 1 }
        while end > start, isSpace(pieces[end - 1]) { end -= 1 }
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
    mutating func sentenceEnd(after mark: Int, limit: Int) -> (end: Int, next: Int)? {
        var end = mark + 1
        while end < limit, isClosing(self[end]) { end += 1 }
        var next = end
        while next < limit, isSpace(self[next]) { next += 1 }
        if next == limit || isWideEndMark(self[mark]) {
            // ("。。" is one end.)
            return next < limit && next == end && isEndMark(self[next]) ? nil : (end, next)
        }
        guard next > end else { return nil }
        if let (scalar, _) = scalar(at: next), CharacterSet.lowercaseLetters.contains(scalar) { return nil }
        return (end, next)
    }
}
