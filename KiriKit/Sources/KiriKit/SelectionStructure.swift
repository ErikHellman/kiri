import Foundation

/// The rules of Expand Selection for a file without a syntax tree: a format
/// without a grammar, or a text above the limit of Tree-sitter. They read
/// only the text near the selection, and know no language.
extension SelectionSteps {
    /// How far to each side the ends of a pair of brackets, a block, a
    /// section or an element are looked for (UTF-16 units).
    public static let pairLimit = 1_048_576

    /// All parts around `selection`, in no order, by the rules for `language`.
    public static func structure(around selection: Range<Int>, in text: NSString, lines: LineIndex, language: Language) -> [Range<Int>] {
        let pairs = pairs(around: selection, in: text, within: 0..<text.length)
        if language.id == Language.xml.id {
            // (A bracket in one element has nothing to do with one in another.)
            let inText = TextPieces.read(text) { pieces in
                pairs.prefix { pair in
                    let tag = pieces.firstIndex(of: 0x3C, in: pair) // <
                    return tag == nil
                }
            }
            return inText + elements(around: selection, in: text)
        }
        let hasSections = [Language.toml.id, Language.ini.id].contains(language.id)
        // (Without the indentation of the first line: that alone is no step.)
        return pairs + indentation(around: selection, in: text, lines: lines).map { trimmed($0, in: text, keeping: selection) }
            + (hasSections ? [section(around: selection, in: text, lines: lines)].compactMap(\.self) : [])
    }

    // MARK: Quotes and brackets

    /// The text in each pair of quotes and brackets around `selection`, and
    /// the same with the marks, from small to large.
    ///
    /// `()`, `[]` and `{}` nest. One without its other half is left out.
    /// Quotes (`"`, `'` and a backtick) end on their line, and brackets in
    /// them don't count for the text around them. A `\` escapes what follows.
    public static func pairs(around selection: Range<Int>, in text: NSString, within bounds: Range<Int>) -> [Range<Int>] {
        guard contains(bounds, selection), selection.count <= pairLimit else { return [] }
        let near = max(bounds.lowerBound, selection.lowerBound - pairLimit)..<min(bounds.upperBound, selection.upperBound + pairLimit)
        return TextPieces.read(text) { pieces in
            // (Stable: what is between the marks comes before the marks.)
            pairs(around: selection, in: near, pieces: &pieces).sorted { $0.count < $1.count }
        }
    }

    private static func pairs(around selection: Range<Int>, in bounds: Range<Int>, pieces: inout TextPieces) -> [Range<Int>] {
        var found: [Range<Int>] = []
        func add(_ inner: Range<Int>, _ outer: Range<Int>) {
            let inner = trimmed(inner, pieces: &pieces)
            if !inner.isEmpty, contains(inner, selection) { found.append(inner) }
            found.append(outer)
        }
        // The brackets on the lines of the selection.
        let start = pieces.lastIndex(of: 0x0A, in: bounds.lowerBound..<selection.lowerBound).map { $0 + 1 } ?? bounds.lowerBound
        var end = start
        var brackets: [Bracket] = []
        var around = selection
        repeat {
            let line = end..<(pieces.firstIndex(of: 0x0A, in: end..<bounds.upperBound) ?? bounds.upperBound)
            let marks = pieces.marks(in: line)
            brackets += marks.brackets
            for quoted in marks.quotes where contains(quoted, selection) {
                let inner = quoted.lowerBound + 1..<quoted.upperBound - 1
                if contains(inner, selection) {
                    found += pairs(around: selection, in: inner, pieces: &pieces)
                    around = quoted
                }
                add(inner, quoted)
            }
            end = min(line.upperBound + 1, bounds.upperBound)
            if line.upperBound >= selection.upperBound {
                end = line.upperBound
                break
            }
        } while end < bounds.upperBound

        let first = brackets.firstIndex { $0.offset >= around.lowerBound } ?? brackets.endIndex
        let after = brackets[first...].firstIndex { $0.offset >= around.upperBound } ?? brackets.endIndex
        var left = BracketSide(isLeft: true, edge: start, limit: bounds.lowerBound, found: brackets[..<first])
        var right = BracketSide(isLeft: false, edge: end, limit: bounds.upperBound, found: brackets[after...])
        // What a bracket in the selection belongs to is no pair around it.
        let inside = brackets[first..<after]
        var inLeft = BracketSide(isLeft: false, edge: 0, limit: 0, found: inside)
        var inRight = BracketSide(isLeft: true, edge: 0, limit: 0, found: inside)
        var halves: [Int] = []
        while let closing = inLeft.next(&pieces) { halves.append(closing.kind) }
        for kind in halves.reversed() { left.nest(kind) }
        halves = []
        while let opening = inRight.next(&pieces) { halves.append(opening.kind) }
        for kind in halves.reversed() { right.nest(kind) }

        // A caret beside a bracket: also that pair.
        if selection.isEmpty, around == selection {
            if let last = left.nearest, last.offset == selection.lowerBound - 1, !last.isOpening {
                var side = left
                if let opening = side.other(&pieces) { add(opening + 1..<last.offset, opening..<selection.lowerBound) }
            }
            if let first = right.nearest, first.offset == selection.lowerBound, first.isOpening {
                var side = right
                if let closing = side.other(&pieces) { add(first.offset + 1..<closing, first.offset..<closing + 1) }
            }
        }

        // Each closing one takes the nearest opening one of its kind, and
        // what is open between the two has no end.
        var openings: [Bracket] = [], next = 0, counts = [0, 0, 0]
        while let closing = right.next(&pieces) {
            while counts[closing.kind] == 0, let opening = left.next(&pieces) {
                openings.append(opening)
                counts[opening.kind] += 1
            }
            guard counts[closing.kind] > 0 else { continue }
            while openings[next].kind != closing.kind {
                counts[openings[next].kind] -= 1
                next += 1
            }
            let opening = openings[next]
            counts[opening.kind] -= 1
            next += 1
            add(opening.offset + 1..<closing.offset, opening.offset..<closing.offset + 1)
        }
        return found
    }

    // MARK: Indentation

    /// The lines around `selection` that are indented as much as its least
    /// indented line, or more, without empty lines at the ends; then the same
    /// with the line above them that is indented less. Nothing if that is all
    /// of the text, or has no end near.
    public static func indentation(around selection: Range<Int>, in text: NSString, lines: LineIndex,
                                   limit: Int = pairLimit) -> [Range<Int>] {
        guard selection.count <= limit else { return [] }
        return TextPieces.read(text) { pieces in
            var (first, last) = touched(by: selection, lines: lines)
            var level = Int.max
            for line in first...last { level = min(level, pieces.indentation(of: lines.range(ofLine: line)) ?? .max) }
            guard level > 0, level < .max else { return [] }
            /// The last lines that are not empty.
            var top = first, bottom = last
            var header: Int?
            while first > 0 {
                first -= 1
                if selection.lowerBound - lines.starts[first] > limit { return [] }
                guard let indentation = pieces.indentation(of: lines.range(ofLine: first)) else { continue }
                if indentation < level {
                    header = first
                    break
                }
                top = first
            }
            var hasMore = false
            while last + 1 < lines.lineCount {
                last += 1
                if lines.starts[last] - selection.upperBound > limit { return [] }
                guard let indentation = pieces.indentation(of: lines.range(ofLine: last)) else { continue }
                if indentation < level {
                    hasMore = true
                    break
                }
                bottom = last
            }
            guard header != nil || hasMore else { return [] }
            return [top, header].compactMap(\.self).map { whole($0, bottom, around: selection, lines: lines, pieces: &pieces) }
                .filter { contains($0, selection) }
        }
    }

    // MARK: Sections

    /// The section of TOML or INI that `selection` is in: its `[name]` line
    /// and the lines up to the next one, without empty lines at the end. Nil
    /// before the first section, or without an end near.
    public static func section(around selection: Range<Int>, in text: NSString, lines: LineIndex,
                               limit: Int = pairLimit) -> Range<Int>? {
        TextPieces.read(text) { pieces in
            var (first, last) = touched(by: selection, lines: lines)
            while !pieces.isHeader(lines.range(ofLine: first)) {
                guard first > 0, selection.lowerBound - lines.starts[first] <= limit else { return nil }
                first -= 1
            }
            var bottom = last
            while last + 1 < lines.lineCount, !pieces.isHeader(lines.range(ofLine: last + 1)) {
                last += 1
                if lines.starts[last] - selection.upperBound > limit { return nil }
                if pieces.indentation(of: lines.range(ofLine: last)) != nil { bottom = last }
            }
            while bottom > first, lines.starts[bottom] >= selection.upperBound,
                  pieces.indentation(of: lines.range(ofLine: bottom)) == nil { bottom -= 1 }
            return whole(first, bottom, around: selection, lines: lines, pieces: &pieces)
        }
    }

    // MARK: Elements

    /// The text in each XML element around `selection`, and the same with
    /// its tags, from small to large. An element without its end tag is none.
    public static func elements(around selection: Range<Int>, in text: NSString, limit: Int = pairLimit) -> [Range<Int>] {
        guard selection.count <= limit else { return [] }
        return TextPieces.read(text) { pieces in
            var found: [Range<Int>] = []
            var open: [XMLTag] = []
            /// How often each name is open.
            var names: [Int: Int] = [:]
            var at = max(0, selection.lowerBound - limit)
            let end = min(text.length, selection.upperBound + limit)
            while let start = pieces.firstIndex(of: 0x3C, in: at..<end) { // <
                // What opens from here on starts after the selection.
                if start >= selection.upperBound, open.first.map({ $0.range.lowerBound > selection.lowerBound }) ?? (start > selection.lowerBound) { break }
                guard let tag = pieces.xmlTag(at: start, limit: end) else { break }
                at = tag.range.upperBound
                switch tag.kind {
                case .other: break
                case .empty:
                    if contains(tag.range, selection) { found.append(tag.range) }
                case .start:
                    open.append(tag)
                    names[tag.name, default: 0] += 1
                case .end:
                    guard names[tag.name, default: 0] > 0 else { continue }
                    while let last = open.popLast() {
                        names[last.name, default: 0] -= 1
                        guard last.name == tag.name else { continue }
                        let element = last.range.lowerBound..<tag.range.upperBound
                        guard contains(element, selection) else { break }
                        let inner = trimmed(last.range.upperBound..<tag.range.lowerBound, pieces: &pieces)
                        if !inner.isEmpty, inner != found.last, contains(inner, selection) { found.append(inner) }
                        found.append(element)
                        break
                    }
                }
            }
            return found
        }
    }
}

/// `(`, `[`, `{` or the other half of one.
private struct Bracket {
    let offset: Int
    /// 0 to 2.
    private let type: UInt8
    var kind: Int { Int(type) }
    let isOpening: Bool

    init?(_ unit: unichar, at offset: Int) {
        switch unit {
        case 0x28: (type, isOpening) = (0, true)
        case 0x29: (type, isOpening) = (0, false)
        case 0x5B: (type, isOpening) = (1, true)
        case 0x5D: (type, isOpening) = (1, false)
        case 0x7B: (type, isOpening) = (2, true)
        case 0x7D: (type, isOpening) = (2, false)
        default: return nil
        }
        self.offset = offset
    }
}

/// The brackets to one side of a selection, from the nearest on, read one
/// line at a time.
private struct BracketSide {
    let isLeft: Bool
    /// How far the text is read.
    private var edge: Int
    private let limit: Int
    /// What is read and not used yet, in the order of the text.
    private var found: ArraySlice<Bracket>
    /// Pairs that are complete on this side: the kinds of their first halves.
    private var nested: [Int] = []
    private var counts = [0, 0, 0]

    init(isLeft: Bool, edge: Int, limit: Int, found: ArraySlice<Bracket>) {
        self.isLeft = isLeft
        self.edge = edge
        self.limit = limit
        self.found = found
    }

    var nearest: Bracket? { isLeft ? found.last : found.first }

    mutating func nest(_ kind: Int) {
        nested.append(kind)
        counts[kind] += 1
    }

    /// Ends the last nested pair of `kind`, and those in it, which have no
    /// other half. Gives how many ended.
    private mutating func unnest(_ kind: Int) -> Int {
        var count = 0
        while let last = nested.popLast() {
            counts[last] -= 1
            count += 1
            if last == kind { break }
        }
        return count
    }

    /// The next bracket whose other half is not on this side.
    mutating func next(_ pieces: inout TextPieces) -> Bracket? {
        while let bracket = read(&pieces) {
            if bracket.isOpening != isLeft { nest(bracket.kind) } else if counts[bracket.kind] == 0 { return bracket } else { _ = unnest(bracket.kind) }
        }
        return nil
    }

    /// Where the other half of the nearest bracket is.
    mutating func other(_ pieces: inout TextPieces) -> Int? {
        while let bracket = read(&pieces) {
            if bracket.isOpening != isLeft { nest(bracket.kind); continue }
            guard counts[bracket.kind] > 0 else { return nil }
            let count = unnest(bracket.kind)
            if nested.isEmpty { return count == 1 ? bracket.offset : nil }
        }
        return nil
    }

    private mutating func read(_ pieces: inout TextPieces) -> Bracket? {
        while found.isEmpty {
            // (At the edge is the line break before or after what is read.)
            if isLeft {
                guard edge > limit else { return nil }
                let start = pieces.lastIndex(of: 0x0A, in: limit..<edge - 1).map { $0 + 1 } ?? limit
                found = pieces.marks(in: start..<edge - 1).brackets[...]
                edge = start
            } else {
                guard edge < limit else { return nil }
                let end = pieces.firstIndex(of: 0x0A, in: edge + 1..<limit) ?? limit
                found = pieces.marks(in: edge + 1..<end).brackets[...]
                edge = end
            }
        }
        return isLeft ? found.popLast() : found.popFirst()
    }
}

private struct XMLTag {
    enum Kind { case start, end, empty, other }

    let range: Range<Int>
    let kind: Kind
    /// A hash of the name.
    let name: Int
}

extension TextPieces {
    // MARK: Lines

    /// How far a line is indented, with a tab every eight columns; nil if
    /// there is only white space in it.
    fileprivate mutating func indentation(of line: Range<Int>) -> Int? {
        var column = 0
        for at in line {
            switch self[at] {
            case 0x20: column += 1
            case 0x09: column += 8 - column % 8
            case 0x0A, 0x0D: return nil
            default: return column
            }
        }
        return nil
    }

    /// `[name]` or `[[name]]`, with nothing after it but a comment. (A list
    /// in a list of TOML can be on such a line too, but then with a `,`.)
    fileprivate mutating func isHeader(_ line: Range<Int>) -> Bool {
        var at = line.lowerBound
        while at < line.upperBound, isSpace(self[at]) { at += 1 }
        guard at < line.upperBound, self[at] == 0x5B else { return false }
        // (No name is that long.)
        let end = min(line.upperBound, at + 1000)
        let count = at + 1 < end && self[at + 1] == 0x5B ? 2 : 1
        at += count
        let name = at
        var quote: unichar = 0
        while at < end, quote != 0 || self[at] != 0x5D {
            let unit = self[at]
            if quote != 0 {
                if unit == quote { quote = 0 }
            } else if unit == 0x22 || unit == 0x27 {
                quote = unit
            } else if unit == 0x5B || unit == 0x2C { // [ ,
                return false
            }
            at += 1
        }
        guard at > name, at + count <= end, self[at + count - 1] == 0x5D else { return false }
        at += count
        while at < end, isSpace(self[at]) { at += 1 }
        return at == line.upperBound || at < end && (self[at] == 0x23 || self[at] == 0x3B) // # ;
    }

    mutating func firstIndex(of unit: unichar, in range: Range<Int>) -> Int? {
        var at = range.lowerBound
        while at < range.upperBound {
            let part = part(from: at)
            let stop = min(part.count, range.upperBound - at)
            var i = 0
            while i < stop {
                if part[i] == unit { return at + i }
                i &+= 1
            }
            at += stop
        }
        return nil
    }

    /// The next quote, bracket or `\`.
    private mutating func firstMark(in range: Range<Int>) -> Int? {
        // One bit for each: " ' ( ) and, from 0x40 on, [ \ ] ` { }
        let low: UInt64 = 1 << 0x22 | 1 << 0x27 | 1 << 0x28 | 1 << 0x29
        let high: UInt64 = 1 << 0x1B | 1 << 0x1C | 1 << 0x1D | 1 << 0x20 | 1 << 0x3B | 1 << 0x3D
        var at = range.lowerBound
        while at < range.upperBound {
            let part = part(from: at)
            let stop = min(part.count, range.upperBound - at)
            var i = 0
            while i < stop {
                let unit = part[i]
                if unit < 0x80, (unit < 0x40 ? low : high) &>> UInt64(unit & 0x3F) & 1 == 1 { return at + i }
                i &+= 1
            }
            at += stop
        }
        return nil
    }

    mutating func lastIndex(of unit: unichar, in range: Range<Int>) -> Int? {
        var at = range.upperBound
        while at > range.lowerBound {
            let part = part(to: at)
            let stop = max(0, part.count - (at - range.lowerBound))
            var i = part.count
            while i > stop {
                i &-= 1
                if part[i] == unit { return at - part.count + i }
            }
            at -= part.count - stop
        }
        return nil
    }

    // MARK: Quotes and brackets

    /// The brackets of a line that are not in quotes, and what is in quotes,
    /// with them.
    fileprivate mutating func marks(in line: Range<Int>) -> (brackets: [Bracket], quotes: [Range<Int>]) {
        guard let first = firstMark(in: line) else { return ([], []) }
        /// Quotes that have no end on this line.
        var alone: [unichar] = []
        while true {
            var brackets: [Bracket] = [], quotes: [Range<Int>] = []
            var quote: (unit: unichar, start: Int, brackets: Int)?
            var next = first
            while let at = next < line.upperBound ? firstMark(in: next..<line.upperBound) : nil {
                let unit = self[at]
                next = at + 1
                if unit == 0x5C { // \
                    next = at + 2
                    continue
                }
                if unit == 0x22 || unit == 0x27 || unit == 0x60 {
                    if let open = quote {
                        if open.unit == unit {
                            brackets.removeLast(brackets.count - open.brackets)
                            quotes.append(open.start..<at + 1)
                            quote = nil
                        }
                    } else if !alone.contains(unit), unit != 0x27 || at == line.lowerBound || wordCharacter(at: at - 1) == nil {
                        // (Not the one of "don't".)
                        quote = (unit, at, brackets.count)
                    }
                } else if let bracket = Bracket(unit, at: at) {
                    brackets.append(bracket)
                }
            }
            guard let quote else { return (brackets, quotes) }
            alone.append(quote.unit)
        }
    }

    // MARK: XML

    /// The tag, the comment, … that starts with the `<` at `start`; nil if
    /// it has no end. (`.other` for a `<` that starts nothing.)
    fileprivate mutating func xmlTag(at start: Int, limit: Int) -> XMLTag? {
        guard start + 1 < limit else { return nil }
        func other(_ end: Int?) -> XMLTag? { end.map { XMLTag(range: start..<$0, kind: .other, name: 0) } }
        var at = start + 1
        if starts(with: "!--", at: at, limit: limit) { return other(end(of: "-->", from: at + 3, limit: limit)) }
        if starts(with: "![CDATA[", at: at, limit: limit) { return other(end(of: "]]>", from: at + 8, limit: limit)) }
        if self[at] == 0x3F { return other(end(of: "?>", from: at + 1, limit: limit)) } // ?
        let isEnd = self[at] == 0x2F // /
        if isEnd { at += 1 }
        let isDeclaration = self[at] == 0x21 // !
        guard at < limit, isDeclaration || wordCharacter(at: at) != nil || self[at] == 0x3A else { return other(start + 1) }

        var hash = Hasher()
        var isName = true
        var quote: unichar = 0
        // (The `[ ]` of a document type has declarations in it.)
        var depth = 0
        while at < limit {
            let unit = self[at]
            if quote != 0 {
                if unit == quote { quote = 0 }
            } else if unit == 0x3E, depth <= 0 { // >
                let isEmpty = !isEnd && self[at - 1] == 0x2F
                return XMLTag(range: start..<at + 1, kind: isDeclaration ? .other : isEnd ? .end : isEmpty ? .empty : .start, name: hash.finalize())
            } else if unit == 0x22 || unit == 0x27 {
                quote = unit
            } else if isDeclaration {
                if unit == 0x5B { depth += 1 } else if unit == 0x5D { depth -= 1 }
            }
            if isName, isSpace(unit) || unit == 0x2F { isName = false }
            if isName { hash.combine(unit) }
            at += 1
        }
        return nil
    }

    private mutating func starts(with mark: String, at offset: Int, limit: Int) -> Bool {
        guard offset + mark.utf16.count <= limit else { return false }
        for (i, unit) in mark.utf16.enumerated() where self[offset + i] != unit { return false }
        return true
    }

    /// After the first `mark`.
    private mutating func end(of mark: String, from offset: Int, limit: Int) -> Int? {
        let units = Array(mark.utf16)
        var at = offset
        while at + units.count <= limit {
            guard let first = firstIndex(of: units[0], in: at..<limit) else { return nil }
            if starts(with: mark, at: first, limit: limit) { return first + units.count }
            at = first + 1
        }
        return nil
    }
}
