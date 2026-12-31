import Foundation

/// The rules of Expand Selection for a file without a syntax tree: a format
/// without a grammar, or a text above the limit of Tree-sitter. They read
/// only the text near the selection, and know no language.
extension SelectionSteps {
    /// How far to each side the ends of a pair of brackets, a block, a
    /// section or an element are looked for (UTF-16 units).
    public static let pairLimit = 1_048_576
    /// How many brackets and lines are read to each side, and how many
    /// brackets in the lines of the selection. Only a text of hardly anything
    /// else has more, and there a press would take longer than a frame.
    static let bracketLimit = 500_000
    /// The same for the tags of XML.
    static let tagLimit = 400_000
    /// How much white space is read at one end of a line or a part, and how
    /// long the name of a section can be.
    fileprivate static let spaceLimit = 1000

    /// The nearest parts around `selection`, in no order, by the rules for
    /// `language`. The next larger ones come with the next selection: all
    /// levels of a deep text would take seconds.
    public static func structure(around selection: Range<Int>, in text: NSString, lines: LineIndex, language: Language) -> [Range<Int>] {
        let pairs = pairs(around: selection, in: text, within: 0..<text.length)
        if language.id == Language.xml.id {
            // (A bracket in one element has nothing to do with one in another.)
            let inText = TextPieces.read(text) { pieces in
                pairs.filter { pair in
                    let tag = pieces.firstIndex(of: 0x3C, in: pair) // <
                    return tag == nil
                }
            }
            return inText + elements(around: selection, in: text)
        }
        let hasSections = [Language.toml.id, Language.ini.id].contains(language.id)
        // (Without the indentation of the first line: that alone is no step.)
        return pairs + indentation(around: selection, in: text, lines: lines).map { trimmed($0, in: text, keeping: selection) }
            + (hasSections ? [section(around: selection, in: text, lines: lines, language: language)].compactMap(\.self) : [])
    }

    // MARK: Quotes and brackets

    /// The text in the nearest pair of quotes or brackets around `selection`,
    /// and the same with the marks, from small to large. (Beside a mark, a
    /// caret can have more than one pair.)
    ///
    /// `()`, `[]` and `{}` nest. One without its other half is left out.
    /// Quotes (`"`, `'` and a backtick) end on their line, and brackets in
    /// them don't count for the text around them. A `\` escapes what follows.
    public static func pairs(around selection: Range<Int>, in text: NSString, within bounds: Range<Int>) -> [Range<Int>] {
        guard contains(bounds, selection), selection.count <= pairLimit else { return [] }
        let near = max(bounds.lowerBound, selection.lowerBound - pairLimit)..<min(bounds.upperBound, selection.upperBound + pairLimit)
        return TextPieces.read(text) { pieces in
            let isCut = near.lowerBound > bounds.lowerBound && pieces[near.lowerBound - 1] != 0x0A
            // (Stable: what is between the marks comes before the marks.)
            return pairs(around: selection, in: near, isCut: isCut, pieces: &pieces).sorted { $0.count < $1.count }
        }
    }

    /// `isCut`: `bounds` starts in the middle of a line. There, nobody knows
    /// which quotes open.
    private static func pairs(around selection: Range<Int>, in bounds: Range<Int>, isCut: Bool, pieces: inout TextPieces) -> [Range<Int>] {
        var found: [Range<Int>] = []
        func add(_ inner: Range<Int>, _ outer: Range<Int>) {
            let inner = trimmed(inner, pieces: &pieces)
            if !inner.isEmpty, contains(inner, selection) { found.append(inner) }
            found.append(outer)
        }
        // The brackets on the lines of the selection.
        let start = pieces.lastIndex(of: 0x0A, in: bounds.lowerBound..<selection.lowerBound).map { $0 + 1 } ?? bounds.lowerBound
        var end = start
        var brackets: [Bracket] = [], quotes: [Range<Int>] = []
        var around = selection
        repeat {
            let line = end..<(pieces.firstIndex(of: 0x0A, in: end..<bounds.upperBound) ?? bounds.upperBound)
            quotes.removeAll(keepingCapacity: true)
            guard pieces.marks(in: line, brackets: &brackets, quotes: &quotes) else { return [] }
            if isCut, line.lowerBound == bounds.lowerBound, !quotes.isEmpty { return [] }
            for quoted in quotes where contains(quoted, selection) {
                let inner = quoted.lowerBound + 1..<quoted.upperBound - 1
                if contains(inner, selection) {
                    found += pairs(around: selection, in: inner, isCut: false, pieces: &pieces)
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
        var left = BracketSide(isLeft: true, edge: start, limit: bounds.lowerBound, isCut: isCut, found: brackets[..<first])
        var right = BracketSide(isLeft: false, edge: end, limit: bounds.upperBound, isCut: false, found: brackets[after...])
        // What a bracket in the selection belongs to is no pair around it.
        let inside = brackets[first..<after]
        var inLeft = BracketSide(isLeft: false, edge: 0, limit: 0, isCut: false, found: inside)
        var inRight = BracketSide(isLeft: true, edge: 0, limit: 0, isCut: false, found: inside)
        var halves: [Int] = []
        while let closing = inLeft.next(&pieces) { halves.append(closing.kind) }
        for kind in halves.reversed() { left.nest(kind) }
        halves = []
        while let opening = inRight.next(&pieces) { halves.append(opening.kind) }
        for kind in halves.reversed() { right.nest(kind) }

        // A bracket before or after a caret, or at an end of the selection:
        // also its pair.
        if around == selection {
            let last = selection.isEmpty ? first : after
            if last > 0, case let closing = brackets[last - 1], closing.offset == selection.upperBound - 1, !closing.isOpening {
                var side = BracketSide(isLeft: true, edge: start, limit: bounds.lowerBound, isCut: isCut, found: brackets[..<last])
                if let opening = side.other(&pieces), opening <= selection.lowerBound {
                    add(opening + 1..<closing.offset, opening..<closing.offset + 1)
                }
            }
            if first < brackets.count, case let opening = brackets[first], opening.offset == selection.lowerBound, opening.isOpening {
                var side = BracketSide(isLeft: false, edge: end, limit: bounds.upperBound, isCut: false, found: brackets[first...])
                if let closing = side.other(&pieces), closing >= selection.upperBound - 1 {
                    add(opening.offset + 1..<closing, opening.offset..<closing + 1)
                }
            }
        }

        // (What is found by now is in the brackets around it.)
        if found.contains(where: { $0.count > selection.count }) { return found }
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
            add(opening.offset + 1..<closing.offset, opening.offset..<closing.offset + 1)
            break
        }
        return found
    }

    // MARK: Indentation

    /// The lines around `selection` that are indented as much as its least
    /// indented line, or more, without empty lines at the ends; then the same
    /// with the line above them that is indented less. Nothing if that is all
    /// of the text, or has no end near. An empty line counts as one of the
    /// lines around it.
    public static func indentation(around selection: Range<Int>, in text: NSString, lines: LineIndex,
                                   limit: Int = pairLimit) -> [Range<Int>] {
        guard selection.count <= limit else { return [] }
        return TextPieces.read(text) { pieces in
            var (first, last) = touched(by: selection, lines: lines)
            var level = Int.max
            for line in first...last { level = min(level, pieces.indentation(of: lines.range(ofLine: line)) ?? .max) }
            // On empty lines: as in the lines around them.
            if level == .max {
                for step in [-1, 1] {
                    var line = step < 0 ? first - 1 : last + 1
                    var found: Int?
                    while found == nil, line >= 0, line < lines.lineCount,
                          max(selection.lowerBound - lines.starts[line], lines.starts[line] - selection.upperBound) <= limit {
                        found = pieces.indentation(of: lines.range(ofLine: line))
                        line += step
                    }
                    level = min(level, found ?? 0)
                }
            }
            guard level > 0 else { return [] }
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
    public static func section(around selection: Range<Int>, in text: NSString, lines: LineIndex, language: Language,
                               limit: Int = pairLimit) -> Range<Int>? {
        TextPieces.read(text) { pieces in
            var (first, last) = touched(by: selection, lines: lines)
            while !pieces.isHeader(first, lines: lines, language: language) {
                guard first > 0, selection.lowerBound - lines.starts[first] <= limit else { return nil }
                first -= 1
            }
            var bottom = last
            while last + 1 < lines.lineCount, !pieces.isHeader(last + 1, lines: lines, language: language) {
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

    /// The text in the nearest XML element around `selection`, and the same
    /// with its tags, from small to large. An element without its end tag is
    /// none. (Those that end beside a caret come with it.)
    public static func elements(around selection: Range<Int>, in text: NSString, limit: Int = pairLimit) -> [Range<Int>] {
        guard selection.count <= limit else { return [] }
        return TextPieces.read(text) { pieces in
            var found: [Range<Int>] = []
            var open: [XMLTag] = []
            var names = OpenNames()
            var count = 0
            var at = max(0, selection.lowerBound - limit)
            let end = min(text.length, selection.upperBound + limit)
            while let start = pieces.firstIndex(of: 0x3C, in: at..<end) { // <
                // What opens from here on starts after the selection.
                if start >= selection.upperBound, open.first.map({ $0.range.lowerBound > selection.lowerBound }) ?? (start > selection.lowerBound) { break }
                if start > selection.upperBound, found.contains(where: { $0.count > selection.count }) { break }
                count += 1
                guard count <= tagLimit, let tag = pieces.xmlTag(at: start, limit: end) else { break }
                at = tag.range.upperBound
                switch tag.kind {
                case .other: break
                case .empty:
                    if contains(tag.range, selection) { found.append(tag.range) }
                case .start:
                    open.append(tag)
                    names.open(tag.name)
                case .end:
                    guard names.isOpen(tag.name) else { continue }
                    while let last = open.popLast() {
                        names.close(last.name)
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
    private let isCut: Bool
    /// What is read, in the order of the text, and which of it is not used yet.
    private var found: [Bracket]
    private var unused: Range<Int>
    private var quotes: [Range<Int>] = []
    private var count = 0
    /// Pairs that are complete on this side: the kinds of their first halves.
    private var nested: [Int] = []
    private var counts = [0, 0, 0]

    init(isLeft: Bool, edge: Int, limit: Int, isCut: Bool, found: ArraySlice<Bracket>) {
        self.isLeft = isLeft
        self.edge = edge
        self.limit = limit
        self.isCut = isCut
        self.found = Array(found)
        unused = 0..<found.count
    }

    mutating func nest(_ kind: Int) {
        nested.append(kind)
        counts[kind] += 1
    }

    /// Ends the last nested pair of `kind`, and those in it, which have no
    /// other half.
    private mutating func unnest(_ kind: Int) {
        while let last = nested.popLast() {
            counts[last] -= 1
            if last == kind { break }
        }
    }

    /// The next bracket whose other half is not on this side.
    mutating func next(_ pieces: inout TextPieces) -> Bracket? {
        while let bracket = read(&pieces) {
            if bracket.isOpening != isLeft { nest(bracket.kind) } else if counts[bracket.kind] == 0 { return bracket } else { unnest(bracket.kind) }
        }
        return nil
    }

    /// Where the other half of the nearest bracket is.
    mutating func other(_ pieces: inout TextPieces) -> Int? {
        while let bracket = read(&pieces) {
            if bracket.isOpening != isLeft { nest(bracket.kind); continue }
            // (Without the other half: left out.)
            guard counts[bracket.kind] > 0 else { continue }
            unnest(bracket.kind)
            if nested.isEmpty { return bracket.offset }
        }
        return nil
    }

    private mutating func read(_ pieces: inout TextPieces) -> Bracket? {
        while unused.isEmpty {
            // (At the edge is the line break before or after what is read.)
            guard isLeft ? edge > limit : edge < limit, count < SelectionSteps.bracketLimit else { return nil }
            let line: Range<Int>
            if isLeft {
                let start = pieces.lastIndex(of: 0x0A, in: limit..<edge - 1).map { $0 + 1 } ?? limit
                line = start..<edge - 1
                edge = start
            } else {
                let end = pieces.firstIndex(of: 0x0A, in: edge + 1..<limit) ?? limit
                line = edge + 1..<end
                edge = end
            }
            found.removeAll(keepingCapacity: true)
            quotes.removeAll(keepingCapacity: true)
            guard pieces.marks(in: line, brackets: &found, quotes: &quotes) else {
                count = SelectionSteps.bracketLimit
                return nil
            }
            if isCut, isLeft, edge == limit, !quotes.isEmpty { return nil }
            count += found.count + 1
            unused = 0..<found.count
        }
        if isLeft {
            unused = unused.lowerBound..<unused.upperBound - 1
            return found[unused.upperBound]
        }
        unused = unused.lowerBound + 1..<unused.upperBound
        return found[unused.lowerBound - 1]
    }
}

private struct XMLTag {
    enum Kind { case start, end, empty, other }

    let range: Range<Int>
    let kind: Kind
    /// A hash of the name.
    let name: UInt64
}

/// How often each name is open. (A file has few names, so most are found
/// without the dictionary.)
private struct OpenNames {
    private var few: [(name: UInt64, count: Int)] = []
    private var more: [UInt64: Int] = [:]

    private func index(_ name: UInt64) -> Int? { few.firstIndex { $0.name == name } }

    func isOpen(_ name: UInt64) -> Bool { (index(name).map { few[$0].count } ?? more[name] ?? 0) > 0 }

    mutating func open(_ name: UInt64) { add(1, to: name) }
    mutating func close(_ name: UInt64) { add(-1, to: name) }

    private mutating func add(_ count: Int, to name: UInt64) {
        if let index = index(name) {
            few[index].count += count
        } else if few.count < 8 {
            few.append((name, count))
        } else {
            more[name, default: 0] += count
        }
    }
}

extension TextPieces {
    // MARK: Lines

    /// How far a line is indented, with a tab every eight columns; nil if
    /// there is only white space in it.
    fileprivate mutating func indentation(of line: Range<Int>) -> Int? {
        var column = 0
        // (A line of a million spaces is no empty line, but takes no time.)
        for at in line.prefix(SelectionSteps.spaceLimit) {
            switch self[at] {
            case 0x20: column += 1
            case 0x09: column += 8 - column % 8
            case 0x0A, 0x0D: return nil
            default: return column
            }
        }
        return line.count > SelectionSteps.spaceLimit ? column : nil
    }

    /// Whether a line is the `[name]` of a section, with nothing after it but
    /// a comment.
    fileprivate mutating func isHeader(_ number: Int, lines: LineIndex, language: Language) -> Bool {
        let line = lines.range(ofLine: number)
        let end = min(line.upperBound, line.lowerBound + SelectionSteps.spaceLimit)
        var at = line.lowerBound
        while at < end, isSpace(self[at]) { at += 1 }
        guard at < end, self[at] == 0x5B else { return false }
        at += 1
        guard language.id == Language.toml.id else {
            // Any name, also `*.{js,py}` and `*.[ch]`.
            while at < end {
                if self[at] == 0x5D, isLineEnd(after: at + 1, line: line, end: end) { return true }
                at += 1
            }
            return false
        }
        // `[name]` or `[[name]]`, also with quotes: `[a."b, c"]`.
        let count = at < end && self[at] == 0x5B ? 2 : 1
        at += count - 1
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
        guard at > name, at + count <= end, self[at + count - 1] == 0x5D, isLineEnd(after: at + count, line: line, end: end) else { return false }
        // A list in a list looks the same: `["a"]`. The lines around it tell.
        let before = neighbor(of: number, step: -1, lines: lines)
        if let before, let last = before.reversed().prefix(SelectionSteps.spaceLimit).first(where: { !isSpace(self[$0]) }),
           self[last] == 0x5B || self[last] == 0x2C { return false }
        let after = neighbor(of: number, step: 1, lines: lines)
        if let after, let first = after.prefix(SelectionSteps.spaceLimit).first(where: { !isSpace(self[$0]) }), self[first] == 0x5D { return false }
        return true
    }

    /// Whether only white space or a comment follows.
    private mutating func isLineEnd(after offset: Int, line: Range<Int>, end: Int) -> Bool {
        var at = offset
        while at < end, isSpace(self[at]) { at += 1 }
        return at == line.upperBound || at < end && (self[at] == 0x23 || self[at] == 0x3B) // # ;
    }

    /// The next line that is not empty and no comment.
    private mutating func neighbor(of number: Int, step: Int, lines: LineIndex) -> Range<Int>? {
        var number = number + step
        while number >= 0, number < lines.lineCount {
            let line = lines.range(ofLine: number)
            var first: unichar?
            for at in line.prefix(SelectionSteps.spaceLimit) where !isSpace(self[at]) {
                first = self[at]
                break
            }
            if let first, first != 0x23 { return line }
            number += step
        }
        return nil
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

    /// Adds the brackets of a line that are not in quotes, and what is in
    /// quotes, with them. False if there are too many brackets.
    fileprivate mutating func marks(in line: Range<Int>, brackets: inout [Bracket], quotes: inout [Range<Int>]) -> Bool {
        var quote: (unit: unichar, start: Int, brackets: Int)?
        /// Quotes that have no end on this line.
        var alone: (Int, Int, Int) = (-1, -1, -1)
        var next = line.lowerBound
        while true {
            while let at = next < line.upperBound ? firstMark(in: next..<line.upperBound) : nil {
                let unit = self[at]
                next = at + 1
                if unit == 0x5C { // \
                    next = at + 2
                } else if unit == 0x22 || unit == 0x27 || unit == 0x60 {
                    if let open = quote {
                        if open.unit == unit {
                            brackets.removeLast(brackets.count - open.brackets)
                            quotes.append(open.start..<at + 1)
                            quote = nil
                        }
                    } else if at != alone.0, at != alone.1, at != alone.2,
                              unit != 0x27 || at == line.lowerBound || wordCharacter(at: at - 1) == nil {
                        // (Not the one of "don't".)
                        quote = (unit, at, brackets.count)
                    }
                } else if let bracket = Bracket(unit, at: at) {
                    guard brackets.count < SelectionSteps.bracketLimit else { return false }
                    brackets.append(bracket)
                }
            }
            // The last quote stays open: the text after it again, without it.
            // (That is at most once for each kind.)
            guard let open = quote else { return true }
            brackets.removeLast(brackets.count - open.brackets)
            alone = (open.start, alone.0, alone.1)
            next = open.start
            quote = nil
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

        // (FNV-1a)
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        var isName = true
        var quote: unichar = 0
        // (The `[ ]` of a document type has declarations in it.)
        var depth = 0
        while at < limit {
            let unit = self[at]
            if quote != 0 {
                // A tag that has no end: no value has a `<` in it.
                if unit == 0x3C, !isDeclaration { return other(start + 1) }
                if unit == quote { quote = 0 }
            } else if unit == 0x3E, depth <= 0 { // >
                let isEmpty = !isEnd && self[at - 1] == 0x2F
                return XMLTag(range: start..<at + 1, kind: isDeclaration ? .other : isEnd ? .end : isEmpty ? .empty : .start, name: hash)
            } else if unit == 0x22 || unit == 0x27 {
                quote = unit
            } else if unit == 0x3C, !isDeclaration {
                return other(start + 1)
            } else if isDeclaration {
                if unit == 0x5B { depth += 1 } else if unit == 0x5D { depth -= 1 }
            }
            if isName, isSpace(unit) || unit == 0x2F { isName = false }
            if isName { hash = (hash ^ UInt64(unit)) &* 0x100_0000_01B3 }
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
